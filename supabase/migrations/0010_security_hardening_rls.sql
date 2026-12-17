-- 0010_security_hardening_rls.sql
-- Comprehensive database & storage security hardening:
-- 1. Enforce ON DELETE CASCADE so account deletion never fails on foreign keys.
-- 2. Tighten message_ciphertexts INSERT RLS (parent message, device ownership, recipient membership).
-- 3. Prevent tampering with 1-to-1 conversations and block adding blocked users to groups.
-- 4. Enforce show_last_seen privacy server-side on profiles.
-- 5. Disallow external http(s) avatar URLs & harden Storage UUID folder RLS + attachment bounds.

-- 1) Ensure cascading deletes on user/device deletion -----------------------------
DO $$
DECLARE
  r record;
BEGIN
  FOR r IN
    SELECT conname, conrelid::regclass AS tbl, a.attname AS col, confrelid::regclass AS ref_tbl
    FROM pg_constraint c
    JOIN pg_attribute a ON a.attrelid = c.conrelid AND a.attnum = ANY(c.conkey)
    WHERE c.contype = 'f'
      AND c.connamespace = 'public'::regnamespace
      AND (
        (c.conrelid = 'public.conversations'::regclass AND a.attname = 'created_by') OR
        (c.conrelid = 'public.messages'::regclass AND a.attname IN ('sender_id', 'sender_device_uuid')) OR
        (c.conrelid = 'public.message_ciphertexts'::regclass AND a.attname IN ('sender_id', 'sender_device_uuid', 'recipient_user_id')) OR
        (c.conrelid = 'public.encrypted_attachments'::regclass AND a.attname = 'uploader_id')
      )
  LOOP
    EXECUTE format('ALTER TABLE %s DROP CONSTRAINT %I', r.tbl, r.conname);
    EXECUTE format(
      'ALTER TABLE %s ADD CONSTRAINT %I FOREIGN KEY (%I) REFERENCES %s(id) ON DELETE CASCADE',
      r.tbl, r.conname, r.col, r.ref_tbl
    );
  END LOOP;
END $$;

-- 2) Tighten message_ciphertexts INSERT RLS ------------------------------------
DROP POLICY IF EXISTS "ciphertexts_insert_sender_member" ON public.message_ciphertexts;
CREATE POLICY "ciphertexts_insert_sender_member"
  ON public.message_ciphertexts
  FOR INSERT
  TO authenticated
  WITH CHECK (
    auth.uid() = sender_id
    AND public.is_conversation_member(conversation_id, auth.uid())
    AND public.is_conversation_member(conversation_id, recipient_user_id)
    AND EXISTS (
      SELECT 1
      FROM public.messages m
      WHERE m.id = message_id
        AND m.conversation_id = message_ciphertexts.conversation_id
        AND m.sender_id = auth.uid()
        AND m.sender_device_uuid = message_ciphertexts.sender_device_uuid
    )
    AND EXISTS (
      SELECT 1
      FROM public.devices sd
      WHERE sd.id = sender_device_uuid
        AND sd.user_id = auth.uid()
        AND sd.revoked_at IS NULL
    )
    AND EXISTS (
      SELECT 1
      FROM public.devices rd
      WHERE rd.id = recipient_device_uuid
        AND rd.user_id = recipient_user_id
        AND rd.revoked_at IS NULL
    )
  );

-- Restrict push token mutations strictly to active devices owned by caller.
DROP POLICY IF EXISTS "device_push_tokens_update_own" ON public.device_push_tokens;
CREATE POLICY "device_push_tokens_update_own"
  ON public.device_push_tokens
  FOR UPDATE
  TO authenticated
  USING (auth.uid() = user_id)
  WITH CHECK (
    auth.uid() = user_id
    AND EXISTS (
      SELECT 1
      FROM public.devices d
      WHERE d.id = device_uuid
        AND d.user_id = auth.uid()
        AND d.revoked_at IS NULL
    )
  );

-- 3) Protect 1-to-1 DMs from group-like tampering & enforce block rules --------
DROP POLICY IF EXISTS "conversations_update_admin" ON public.conversations;
CREATE POLICY "conversations_update_admin"
  ON public.conversations
  FOR UPDATE
  TO authenticated
  USING (is_group = true AND public.is_conversation_admin(id, auth.uid()))
  WITH CHECK (is_group = true AND public.is_conversation_admin(id, auth.uid()));

CREATE OR REPLACE FUNCTION public.conversations_lock_immutable_fields()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = public
AS $$
BEGIN
  IF NEW.is_group IS DISTINCT FROM OLD.is_group
     OR NEW.direct_key IS DISTINCT FROM OLD.direct_key
     OR NEW.created_by IS DISTINCT FROM OLD.created_by THEN
    RAISE EXCEPTION 'Immutable conversation fields cannot be changed';
  END IF;
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS conversations_immutable_fields ON public.conversations;
CREATE TRIGGER conversations_immutable_fields
  BEFORE UPDATE ON public.conversations
  FOR EACH ROW
  EXECUTE FUNCTION public.conversations_lock_immutable_fields();

DROP POLICY IF EXISTS "conversation_members_insert_creator_or_admin" ON public.conversation_members;
CREATE POLICY "conversation_members_insert_creator_or_admin"
  ON public.conversation_members
  FOR INSERT
  TO authenticated
  WITH CHECK (
    EXISTS (
      SELECT 1
      FROM public.conversations c
      WHERE c.id = conversation_id
        AND c.is_group = true
        AND (
          c.created_by = auth.uid()
          OR public.is_conversation_admin(conversation_id, auth.uid())
        )
    )
    AND NOT public.is_blocked_between(auth.uid(), user_id)
  );

DROP POLICY IF EXISTS "conversation_members_update_admin" ON public.conversation_members;
CREATE POLICY "conversation_members_update_admin"
  ON public.conversation_members
  FOR UPDATE
  TO authenticated
  USING (
    EXISTS (
      SELECT 1
      FROM public.conversations c
      WHERE c.id = conversation_id
        AND c.is_group = true
    )
    AND public.is_conversation_admin(conversation_id, auth.uid())
  )
  WITH CHECK (
    EXISTS (
      SELECT 1
      FROM public.conversations c
      WHERE c.id = conversation_id
        AND c.is_group = true
    )
    AND public.is_conversation_admin(conversation_id, auth.uid())
  );

DROP POLICY IF EXISTS "conversation_members_delete_self_or_admin" ON public.conversation_members;
CREATE POLICY "conversation_members_delete_self_or_admin"
  ON public.conversation_members
  FOR DELETE
  TO authenticated
  USING (
    auth.uid() = user_id
    OR (
      EXISTS (
        SELECT 1
        FROM public.conversations c
        WHERE c.id = conversation_id
          AND c.is_group = true
      )
      AND public.is_conversation_admin(conversation_id, auth.uid())
    )
  );

CREATE OR REPLACE FUNCTION public.get_or_create_direct_conversation(peer_user_id uuid)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_dkey text;
  v_conv_id uuid;
BEGIN
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'Authentication required';
  END IF;

  IF peer_user_id IS NULL OR peer_user_id = v_uid THEN
    RAISE EXCEPTION 'Choose another user to chat with';
  END IF;

  IF NOT EXISTS (SELECT 1 FROM public.profiles WHERE id = peer_user_id) THEN
    RAISE EXCEPTION 'Target user profile not found';
  END IF;

  v_dkey := least(v_uid::text, peer_user_id::text) || ':' ||
            greatest(v_uid::text, peer_user_id::text);

  SELECT c.id INTO v_conv_id
  FROM public.conversations c
  WHERE c.direct_key = v_dkey;

  IF v_conv_id IS NULL AND public.is_blocked_between(v_uid, peer_user_id) THEN
    RAISE EXCEPTION 'Cannot start conversation with a blocked user';
  END IF;

  IF v_conv_id IS NULL THEN
    INSERT INTO public.conversations (is_group, direct_key, created_by)
    VALUES (false, v_dkey, v_uid)
    ON CONFLICT (direct_key) DO NOTHING;

    SELECT c.id INTO v_conv_id
    FROM public.conversations c
    WHERE c.direct_key = v_dkey;
  END IF;

  INSERT INTO public.conversation_members (conversation_id, user_id, role)
  VALUES
    (v_conv_id, v_uid, 'member'),
    (v_conv_id, peer_user_id, 'member')
  ON CONFLICT (conversation_id, user_id) DO NOTHING;

  RETURN v_conv_id;
END;
$$;

CREATE OR REPLACE FUNCTION public.create_group_conversation(
  p_title text,
  p_member_ids uuid[],
  p_avatar_url text DEFAULT NULL
)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_clean_title text := trim(coalesce(p_title, ''));
  v_conv_id uuid;
  v_member_id uuid;
BEGIN
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'Authentication required';
  END IF;

  IF char_length(v_clean_title) < 1 OR char_length(v_clean_title) > 80 THEN
    RAISE EXCEPTION 'Group name must be 1 to 80 characters';
  END IF;

  IF p_avatar_url IS NOT NULL THEN
    RAISE EXCEPTION 'Upload group avatar after group creation';
  END IF;

  INSERT INTO public.conversations (is_group, title, avatar_url, created_by, sender_key_epoch)
  VALUES (true, v_clean_title, NULL, v_uid, 1)
  RETURNING id INTO v_conv_id;

  INSERT INTO public.conversation_members (conversation_id, user_id, role)
  VALUES (v_conv_id, v_uid, 'admin')
  ON CONFLICT (conversation_id, user_id) DO NOTHING;

  IF p_member_ids IS NOT NULL THEN
    FOREACH v_member_id IN ARRAY p_member_ids LOOP
      IF v_member_id IS NOT NULL
         AND v_member_id <> v_uid
         AND NOT public.is_blocked_between(v_uid, v_member_id)
         AND EXISTS (SELECT 1 FROM public.profiles WHERE id = v_member_id) THEN
        INSERT INTO public.conversation_members (conversation_id, user_id, role)
        VALUES (v_conv_id, v_member_id, 'member')
        ON CONFLICT (conversation_id, user_id) DO NOTHING;
      END IF;
    END LOOP;
  END IF;

  RETURN v_conv_id;
END;
$$;

-- 4) Server-side show_last_seen privacy enforcement ----------------------------
ALTER TABLE public.profiles
  ALTER COLUMN last_seen_at DROP NOT NULL;

CREATE OR REPLACE FUNCTION public.profiles_enforce_last_seen_privacy()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = public
AS $$
BEGIN
  IF NEW.show_last_seen = false THEN
    NEW.last_seen_at := NULL;
  ELSIF NEW.last_seen_at IS NULL THEN
    NEW.last_seen_at := now();
  END IF;
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS profiles_last_seen_privacy ON public.profiles;
CREATE TRIGGER profiles_last_seen_privacy
  BEFORE INSERT OR UPDATE ON public.profiles
  FOR EACH ROW
  EXECUTE FUNCTION public.profiles_enforce_last_seen_privacy();

UPDATE public.profiles
SET last_seen_at = NULL
WHERE show_last_seen = false
  AND last_seen_at IS NOT NULL;

-- 5) Avatar path & attachment validation + hardened Storage RLS ----------------
UPDATE public.profiles
SET avatar_url = NULL
WHERE avatar_url IS NOT NULL
  AND avatar_url !~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/[A-Za-z0-9._-]+$';

ALTER TABLE public.profiles
  DROP CONSTRAINT IF EXISTS profiles_avatar_path_format;
ALTER TABLE public.profiles
  ADD CONSTRAINT profiles_avatar_path_format
  CHECK (
    avatar_url IS NULL
    OR (
      avatar_url ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/[A-Za-z0-9._-]+$'
      AND split_part(avatar_url, '/', 1) = id::text
    )
  );

UPDATE public.conversations
SET avatar_url = NULL
WHERE avatar_url IS NOT NULL
  AND avatar_url !~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/[A-Za-z0-9._-]+$';

ALTER TABLE public.conversations
  DROP CONSTRAINT IF EXISTS conversations_avatar_path_format;
ALTER TABLE public.conversations
  ADD CONSTRAINT conversations_avatar_path_format
  CHECK (
    avatar_url IS NULL
    OR (
      avatar_url ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/[A-Za-z0-9._-]+$'
      AND split_part(avatar_url, '/', 1) = id::text
    )
  );

ALTER TABLE public.encrypted_attachments
  DROP CONSTRAINT IF EXISTS encrypted_attachments_max_size;
ALTER TABLE public.encrypted_attachments
  ADD CONSTRAINT encrypted_attachments_max_size
  CHECK (size_bytes > 0 AND size_bytes <= 26214400);

ALTER TABLE public.encrypted_attachments
  DROP CONSTRAINT IF EXISTS encrypted_attachments_path_format;
ALTER TABLE public.encrypted_attachments
  ADD CONSTRAINT encrypted_attachments_path_format
  CHECK (
    storage_path ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\.bin$'
    AND split_part(storage_path, '/', 1) = conversation_id::text
  );

-- Safe UUID folder checks on Storage buckets so non-UUID object names never throw cast errors.
DROP POLICY IF EXISTS "avatars_insert_own_folder" ON storage.objects;
CREATE POLICY "avatars_insert_own_folder"
  ON storage.objects
  FOR INSERT
  TO authenticated
  WITH CHECK (
    bucket_id = 'avatars'
    AND owner = auth.uid()
    AND (storage.foldername(name))[1] = auth.uid()::text
  );

DROP POLICY IF EXISTS "group_avatars_select_member" ON storage.objects;
CREATE POLICY "group_avatars_select_member"
  ON storage.objects
  FOR SELECT
  TO authenticated
  USING (
    bucket_id = 'group-avatars'
    AND (storage.foldername(name))[1] ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
    AND public.is_conversation_member(((storage.foldername(name))[1])::uuid, auth.uid())
  );

DROP POLICY IF EXISTS "group_avatars_insert_admin" ON storage.objects;
CREATE POLICY "group_avatars_insert_admin"
  ON storage.objects
  FOR INSERT
  TO authenticated
  WITH CHECK (
    bucket_id = 'group-avatars'
    AND owner = auth.uid()
    AND (storage.foldername(name))[1] ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
    AND public.is_conversation_admin(((storage.foldername(name))[1])::uuid, auth.uid())
  );

DROP POLICY IF EXISTS "group_avatars_update_admin" ON storage.objects;
CREATE POLICY "group_avatars_update_admin"
  ON storage.objects
  FOR UPDATE
  TO authenticated
  USING (
    bucket_id = 'group-avatars'
    AND (storage.foldername(name))[1] ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
    AND public.is_conversation_admin(((storage.foldername(name))[1])::uuid, auth.uid())
  )
  WITH CHECK (
    bucket_id = 'group-avatars'
    AND (storage.foldername(name))[1] ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
    AND public.is_conversation_admin(((storage.foldername(name))[1])::uuid, auth.uid())
  );

DROP POLICY IF EXISTS "group_avatars_delete_admin" ON storage.objects;
CREATE POLICY "group_avatars_delete_admin"
  ON storage.objects
  FOR DELETE
  TO authenticated
  USING (
    bucket_id = 'group-avatars'
    AND (storage.foldername(name))[1] ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
    AND public.is_conversation_admin(((storage.foldername(name))[1])::uuid, auth.uid())
  );

DROP POLICY IF EXISTS "chat_media_select_member" ON storage.objects;
CREATE POLICY "chat_media_select_member"
  ON storage.objects
  FOR SELECT
  TO authenticated
  USING (
    bucket_id = 'chat-media'
    AND (storage.foldername(name))[1] ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
    AND public.is_conversation_member(((storage.foldername(name))[1])::uuid, auth.uid())
  );

DROP POLICY IF EXISTS "chat_media_insert_member" ON storage.objects;
CREATE POLICY "chat_media_insert_member"
  ON storage.objects
  FOR INSERT
  TO authenticated
  WITH CHECK (
    bucket_id = 'chat-media'
    AND owner = auth.uid()
    AND name ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\.bin$'
    AND public.is_conversation_member(((storage.foldername(name))[1])::uuid, auth.uid())
  );
