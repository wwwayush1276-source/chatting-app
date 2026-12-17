-- 0006_group_chats_and_sender_key_rotation.sql
-- Adds group avatar_url, sender_key_epoch rotation trigger, admin member
-- role updates, create_group_conversation RPC, and private group-avatars bucket RLS.

ALTER TABLE public.conversations
  ADD COLUMN IF NOT EXISTS avatar_url text,
  ADD COLUMN IF NOT EXISTS sender_key_epoch integer NOT NULL DEFAULT 1
  CHECK (sender_key_epoch >= 1);

-- Allow group admins to promote/demote member roles.
DROP POLICY IF EXISTS "conversation_members_update_admin" ON public.conversation_members;
CREATE POLICY "conversation_members_update_admin"
  ON public.conversation_members
  FOR UPDATE
  TO authenticated
  USING (public.is_conversation_admin(conversation_id, auth.uid()))
  WITH CHECK (public.is_conversation_admin(conversation_id, auth.uid()));

-- Automatically rotate sender_key_epoch whenever a group member leaves or is removed.
CREATE OR REPLACE FUNCTION public.bump_group_epoch_on_member_removed()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  UPDATE public.conversations
  SET sender_key_epoch = sender_key_epoch + 1
  WHERE id = OLD.conversation_id
    AND is_group = true;
  RETURN OLD;
END;
$$;

DROP TRIGGER IF EXISTS conversation_members_rotate_epoch ON public.conversation_members;
CREATE TRIGGER conversation_members_rotate_epoch
  AFTER DELETE ON public.conversation_members
  FOR EACH ROW
  EXECUTE FUNCTION public.bump_group_epoch_on_member_removed();

-- Atomic group creation RPC.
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

  INSERT INTO public.conversations (is_group, title, avatar_url, created_by, sender_key_epoch)
  VALUES (true, v_clean_title, p_avatar_url, v_uid, 1)
  RETURNING id INTO v_conv_id;

  INSERT INTO public.conversation_members (conversation_id, user_id, role)
  VALUES (v_conv_id, v_uid, 'admin')
  ON CONFLICT (conversation_id, user_id) DO NOTHING;

  IF p_member_ids IS NOT NULL THEN
    FOREACH v_member_id IN ARRAY p_member_ids LOOP
      IF v_member_id IS NOT NULL
         AND v_member_id <> v_uid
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

REVOKE ALL ON FUNCTION public.create_group_conversation(text, uuid[], text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.create_group_conversation(text, uuid[], text) TO authenticated;

-- Private storage bucket for group photos (RLS enforced).
INSERT INTO storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
VALUES (
  'group-avatars',
  'group-avatars',
  false,
  2097152,
  ARRAY['image/jpeg', 'image/png', 'image/webp']
)
ON CONFLICT (id) DO UPDATE SET
  public = EXCLUDED.public,
  file_size_limit = EXCLUDED.file_size_limit,
  allowed_mime_types = EXCLUDED.allowed_mime_types;

DROP POLICY IF EXISTS "group_avatars_select_member" ON storage.objects;
CREATE POLICY "group_avatars_select_member"
  ON storage.objects
  FOR SELECT
  TO authenticated
  USING (
    bucket_id = 'group-avatars'
    AND public.is_conversation_member((storage.foldername(name))[1]::uuid, auth.uid())
  );

DROP POLICY IF EXISTS "group_avatars_insert_admin" ON storage.objects;
CREATE POLICY "group_avatars_insert_admin"
  ON storage.objects
  FOR INSERT
  TO authenticated
  WITH CHECK (
    bucket_id = 'group-avatars'
    AND public.is_conversation_admin((storage.foldername(name))[1]::uuid, auth.uid())
  );

DROP POLICY IF EXISTS "group_avatars_update_admin" ON storage.objects;
CREATE POLICY "group_avatars_update_admin"
  ON storage.objects
  FOR UPDATE
  TO authenticated
  USING (
    bucket_id = 'group-avatars'
    AND public.is_conversation_admin((storage.foldername(name))[1]::uuid, auth.uid())
  )
  WITH CHECK (
    bucket_id = 'group-avatars'
    AND public.is_conversation_admin((storage.foldername(name))[1]::uuid, auth.uid())
  );

DROP POLICY IF EXISTS "group_avatars_delete_admin" ON storage.objects;
CREATE POLICY "group_avatars_delete_admin"
  ON storage.objects
  FOR DELETE
  TO authenticated
  USING (
    bucket_id = 'group-avatars'
    AND public.is_conversation_admin((storage.foldername(name))[1]::uuid, auth.uid())
  );

DO $$
BEGIN
  ALTER PUBLICATION supabase_realtime ADD TABLE public.conversations;
EXCEPTION
  WHEN duplicate_object THEN NULL;
END $$;
