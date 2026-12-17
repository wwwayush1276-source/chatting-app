-- 0008_device_push_tokens.sql
-- Isolates FCM device push tokens with strict owner-only RLS.
-- Push notifications send ONLY { conversation_id, message_id } (zero plaintext).

CREATE TABLE IF NOT EXISTS public.device_push_tokens (
  device_uuid uuid PRIMARY KEY REFERENCES public.devices(id) ON DELETE CASCADE,
  user_id uuid NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
  fcm_token text NOT NULL,
  updated_at timestamptz NOT NULL DEFAULT now()
);

ALTER TABLE public.device_push_tokens ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "device_push_tokens_select_own" ON public.device_push_tokens;
CREATE POLICY "device_push_tokens_select_own"
  ON public.device_push_tokens
  FOR SELECT
  TO authenticated
  USING (auth.uid() = user_id);

DROP POLICY IF EXISTS "device_push_tokens_insert_own" ON public.device_push_tokens;
CREATE POLICY "device_push_tokens_insert_own"
  ON public.device_push_tokens
  FOR INSERT
  TO authenticated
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

DROP POLICY IF EXISTS "device_push_tokens_update_own" ON public.device_push_tokens;
CREATE POLICY "device_push_tokens_update_own"
  ON public.device_push_tokens
  FOR UPDATE
  TO authenticated
  USING (auth.uid() = user_id)
  WITH CHECK (auth.uid() = user_id);

DROP POLICY IF EXISTS "device_push_tokens_delete_own" ON public.device_push_tokens;
CREATE POLICY "device_push_tokens_delete_own"
  ON public.device_push_tokens
  FOR DELETE
  TO authenticated
  USING (auth.uid() = user_id);

DROP TRIGGER IF EXISTS device_push_tokens_set_updated_at ON public.device_push_tokens;
CREATE TRIGGER device_push_tokens_set_updated_at
  BEFORE UPDATE ON public.device_push_tokens
  FOR EACH ROW
  EXECUTE FUNCTION public.set_updated_at();
