-- 0002_profiles_bio_avatars_search.sql
-- Adds bio column, username search indexes/RPC, and private avatars bucket with RLS.

ALTER TABLE public.profiles
  ADD COLUMN IF NOT EXISTS bio text NOT NULL DEFAULT ''
  CHECK (char_length(bio) <= 280);

CREATE EXTENSION IF NOT EXISTS pg_trgm;

CREATE INDEX IF NOT EXISTS profiles_username_prefix_idx
  ON public.profiles (username text_pattern_ops);

CREATE INDEX IF NOT EXISTS profiles_username_trgm_idx
  ON public.profiles USING gin (username gin_trgm_ops);

-- Escape LIKE wildcards and search usernames via RLS (SECURITY INVOKER).
CREATE OR REPLACE FUNCTION public.search_profiles_by_username(
  search_query text,
  result_limit integer DEFAULT 25
)
RETURNS SETOF public.profiles
LANGUAGE sql
STABLE
SECURITY INVOKER
SET search_path = public
AS $$
  WITH sanitized AS (
    SELECT
      regexp_replace(
        lower(ltrim(trim(coalesce(search_query, '')), '@')),
        '([%_\\])',
        '\\\1',
        'g'
      ) AS pattern,
      least(greatest(coalesce(result_limit, 25), 1), 25) AS lim
  )
  SELECT p.*
  FROM public.profiles p, sanitized s
  WHERE s.pattern <> ''
    AND p.username ILIKE '%' || s.pattern || '%' ESCAPE '\'
  ORDER BY
    (p.username = s.pattern) DESC,
    (p.username ILIKE s.pattern || '%' ESCAPE '\') DESC,
    p.username ASC
  LIMIT (SELECT lim FROM sanitized);
$$;

REVOKE ALL ON FUNCTION public.search_profiles_by_username(text, integer) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.search_profiles_by_username(text, integer) TO authenticated;

-- Private storage bucket for profile avatars (signed URLs only; RLS enforced).
INSERT INTO storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
VALUES (
  'avatars',
  'avatars',
  false,
  2097152,
  ARRAY['image/jpeg', 'image/png', 'image/webp']
)
ON CONFLICT (id) DO UPDATE SET
  public = EXCLUDED.public,
  file_size_limit = EXCLUDED.file_size_limit,
  allowed_mime_types = EXCLUDED.allowed_mime_types;

DROP POLICY IF EXISTS "avatars_select_authenticated" ON storage.objects;
CREATE POLICY "avatars_select_authenticated"
  ON storage.objects
  FOR SELECT
  TO authenticated
  USING (bucket_id = 'avatars');

DROP POLICY IF EXISTS "avatars_insert_own_folder" ON storage.objects;
CREATE POLICY "avatars_insert_own_folder"
  ON storage.objects
  FOR INSERT
  TO authenticated
  WITH CHECK (
    bucket_id = 'avatars'
    AND (storage.foldername(name))[1] = auth.uid()::text
  );

DROP POLICY IF EXISTS "avatars_update_own_folder" ON storage.objects;
CREATE POLICY "avatars_update_own_folder"
  ON storage.objects
  FOR UPDATE
  TO authenticated
  USING (
    bucket_id = 'avatars'
    AND (storage.foldername(name))[1] = auth.uid()::text
  )
  WITH CHECK (
    bucket_id = 'avatars'
    AND (storage.foldername(name))[1] = auth.uid()::text
  );

DROP POLICY IF EXISTS "avatars_delete_own_folder" ON storage.objects;
CREATE POLICY "avatars_delete_own_folder"
  ON storage.objects
  FOR DELETE
  TO authenticated
  USING (
    bucket_id = 'avatars'
    AND (storage.foldername(name))[1] = auth.uid()::text
  );
