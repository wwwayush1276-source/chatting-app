-- 0005_receipts_presence_and_unread.sql
-- Adds read_at receipts on message_ciphertexts and last_seen_at on profiles.
-- All edits, deletes, replies, and reactions travel inside E2EE Signal ciphertexts.

ALTER TABLE public.message_ciphertexts
  ADD COLUMN IF NOT EXISTS read_at timestamptz;

CREATE INDEX IF NOT EXISTS ciphertexts_unread_recipient_idx
  ON public.message_ciphertexts (recipient_device_uuid, conversation_id)
  WHERE read_at IS NULL;

ALTER TABLE public.profiles
  ADD COLUMN IF NOT EXISTS last_seen_at timestamptz NOT NULL DEFAULT now();

CREATE INDEX IF NOT EXISTS profiles_last_seen_idx
  ON public.profiles (id, last_seen_at);
