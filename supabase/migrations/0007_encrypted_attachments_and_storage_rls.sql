-- 0007_encrypted_attachments_and_storage_rls.sql
-- Encrypted attachment metadata table (no decryption keys or filenames) and
-- private chat-media Storage bucket with strict member-only RLS.

CREATE TABLE IF NOT EXISTS public.encrypted_attachments (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  conversation_id uuid NOT NULL REFERENCES public.conversations(id) ON DELETE CASCADE,
  uploader_id uuid NOT NULL REFERENCES public.profiles(id),
  storage_path text NOT NULL UNIQUE,
  size_bytes bigint NOT NULL CHECK (size_bytes > 0),
  ciphertext_sha256 text NOT NULL,
  created_at timestamptz NOT NULL DEFAULT now()
);

ALTER TABLE public.encrypted_attachments ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "encrypted_attachments_select_member" ON public.encrypted_attachments;
CREATE POLICY "encrypted_attachments_select_member"
  ON public.encrypted_attachments
  FOR SELECT
  TO authenticated
  USING (public.is_conversation_member(conversation_id, auth.uid()));

DROP POLICY IF EXISTS "encrypted_attachments_insert_uploader_member" ON public.encrypted_attachments;
CREATE POLICY "encrypted_attachments_insert_uploader_member"
  ON public.encrypted_attachments
  FOR INSERT
  TO authenticated
  WITH CHECK (
    auth.uid() = uploader_id
    AND public.is_conversation_member(conversation_id, auth.uid())
  );

DROP POLICY IF EXISTS "encrypted_attachments_delete_uploader" ON public.encrypted_attachments;
CREATE POLICY "encrypted_attachments_delete_uploader"
  ON public.encrypted_attachments
  FOR DELETE
  TO authenticated
  USING (auth.uid() = uploader_id);

CREATE INDEX IF NOT EXISTS encrypted_attachments_conv_idx
  ON public.encrypted_attachments (conversation_id, created_at DESC);

-- Private storage bucket for client-encrypted media blobs (.bin only).
INSERT INTO storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
VALUES (
  'chat-media',
  'chat-media',
  false,
  26214400,
  ARRAY['application/octet-stream']
)
ON CONFLICT (id) DO UPDATE SET
  public = EXCLUDED.public,
  file_size_limit = EXCLUDED.file_size_limit,
  allowed_mime_types = EXCLUDED.allowed_mime_types;

DROP POLICY IF EXISTS "chat_media_select_member" ON storage.objects;
CREATE POLICY "chat_media_select_member"
  ON storage.objects
  FOR SELECT
  TO authenticated
  USING (
    bucket_id = 'chat-media'
    AND public.is_conversation_member((storage.foldername(name))[1]::uuid, auth.uid())
  );

DROP POLICY IF EXISTS "chat_media_insert_member" ON storage.objects;
CREATE POLICY "chat_media_insert_member"
  ON storage.objects
  FOR INSERT
  TO authenticated
  WITH CHECK (
    bucket_id = 'chat-media'
    AND public.is_conversation_member((storage.foldername(name))[1]::uuid, auth.uid())
  );

DROP POLICY IF EXISTS "chat_media_delete_owner" ON storage.objects;
CREATE POLICY "chat_media_delete_owner"
  ON storage.objects
  FOR DELETE
  TO authenticated
  USING (
    bucket_id = 'chat-media'
    AND owner = auth.uid()
  );
