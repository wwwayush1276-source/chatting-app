-- 0011_calls_and_privacy.sql
-- Adds allow_incoming_calls privacy setting, minimal calls log table,
-- and ephemeral Signal-encrypted call_signals table with strict RLS and Realtime.

ALTER TABLE public.profiles
  ADD COLUMN IF NOT EXISTS allow_incoming_calls boolean NOT NULL DEFAULT true;

CREATE TABLE IF NOT EXISTS public.calls (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  conversation_id uuid NOT NULL REFERENCES public.conversations(id) ON DELETE CASCADE,
  caller_id uuid NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
  callee_id uuid NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
  type text NOT NULL CHECK (type IN ('audio', 'video')),
  status text NOT NULL DEFAULT 'ringing'
    CHECK (status IN ('ringing', 'accepted', 'declined', 'missed', 'ended', 'failed')),
  started_at timestamptz NOT NULL DEFAULT now(),
  answered_at timestamptz,
  ended_at timestamptz,
  CHECK (caller_id <> callee_id)
);

ALTER TABLE public.calls ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "calls_select_participant" ON public.calls;
CREATE POLICY "calls_select_participant"
  ON public.calls
  FOR SELECT
  TO authenticated
  USING (auth.uid() = caller_id OR auth.uid() = callee_id);

DROP POLICY IF EXISTS "calls_insert_caller" ON public.calls;
CREATE POLICY "calls_insert_caller"
  ON public.calls
  FOR INSERT
  TO authenticated
  WITH CHECK (
    auth.uid() = caller_id
    AND caller_id <> callee_id
    AND NOT public.is_blocked_between(caller_id, callee_id)
    AND EXISTS (
      SELECT 1
      FROM public.conversations c
      WHERE c.id = conversation_id
        AND c.is_group = false
    )
    AND public.is_conversation_member(conversation_id, caller_id)
    AND public.is_conversation_member(conversation_id, callee_id)
    AND EXISTS (
      SELECT 1
      FROM public.profiles p
      WHERE p.id = callee_id
        AND p.allow_incoming_calls = true
    )
  );

DROP POLICY IF EXISTS "calls_update_participant" ON public.calls;
CREATE POLICY "calls_update_participant"
  ON public.calls
  FOR UPDATE
  TO authenticated
  USING (auth.uid() = caller_id OR auth.uid() = callee_id)
  WITH CHECK (auth.uid() = caller_id OR auth.uid() = callee_id);

CREATE OR REPLACE FUNCTION public.calls_enforce_state_transitions()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = public
AS $$
DECLARE
  v_uid uuid := auth.uid();
BEGIN
  IF NEW.conversation_id IS DISTINCT FROM OLD.conversation_id
     OR NEW.caller_id IS DISTINCT FROM OLD.caller_id
     OR NEW.callee_id IS DISTINCT FROM OLD.callee_id
     OR NEW.type IS DISTINCT FROM OLD.type
     OR NEW.started_at IS DISTINCT FROM OLD.started_at THEN
    RAISE EXCEPTION 'Immutable call fields cannot be changed';
  END IF;

  IF OLD.status IN ('declined', 'missed', 'ended', 'failed')
     AND NEW.status IS DISTINCT FROM OLD.status THEN
    RAISE EXCEPTION 'Terminal call status cannot transition';
  END IF;

  IF NEW.status IN ('accepted', 'declined') AND v_uid IS DISTINCT FROM OLD.callee_id THEN
    RAISE EXCEPTION 'Only the callee may accept or decline a call';
  END IF;

  IF NEW.status = 'accepted' AND NEW.answered_at IS NULL THEN
    NEW.answered_at := now();
  END IF;

  IF NEW.status IN ('declined', 'missed', 'ended', 'failed') AND NEW.ended_at IS NULL THEN
    NEW.ended_at := now();
  END IF;

  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS calls_state_transitions ON public.calls;
CREATE TRIGGER calls_state_transitions
  BEFORE UPDATE ON public.calls
  FOR EACH ROW
  EXECUTE FUNCTION public.calls_enforce_state_transitions();

CREATE INDEX IF NOT EXISTS calls_conv_started_idx
  ON public.calls (conversation_id, started_at DESC);

CREATE INDEX IF NOT EXISTS calls_user_started_idx
  ON public.calls (caller_id, callee_id, started_at DESC);

-- Ephemeral Signal-encrypted call signaling envelopes (SDP offer/answer + ICE).
-- Zero plaintext is ever written to the server.
CREATE TABLE IF NOT EXISTS public.call_signals (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  call_id uuid NOT NULL REFERENCES public.calls(id) ON DELETE CASCADE,
  conversation_id uuid NOT NULL REFERENCES public.conversations(id) ON DELETE CASCADE,
  sender_id uuid NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
  sender_device_uuid uuid NOT NULL REFERENCES public.devices(id) ON DELETE CASCADE,
  recipient_user_id uuid NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
  recipient_device_uuid uuid NOT NULL REFERENCES public.devices(id) ON DELETE CASCADE,
  protocol_type text NOT NULL CHECK (protocol_type IN ('prekey', 'whisper')),
  ciphertext text NOT NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  expires_at timestamptz NOT NULL DEFAULT (now() + interval '2 minutes')
);

ALTER TABLE public.call_signals ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "call_signals_select_recipient" ON public.call_signals;
CREATE POLICY "call_signals_select_recipient"
  ON public.call_signals
  FOR SELECT
  TO authenticated
  USING (auth.uid() = recipient_user_id AND expires_at > now());

DROP POLICY IF EXISTS "call_signals_insert_sender" ON public.call_signals;
CREATE POLICY "call_signals_insert_sender"
  ON public.call_signals
  FOR INSERT
  TO authenticated
  WITH CHECK (
    auth.uid() = sender_id
    AND recipient_user_id <> auth.uid()
    AND NOT public.is_blocked_between(sender_id, recipient_user_id)
    AND EXISTS (
      SELECT 1
      FROM public.calls c
      WHERE c.id = call_id
        AND c.conversation_id = call_signals.conversation_id
        AND (c.caller_id = auth.uid() OR c.callee_id = auth.uid())
        AND (c.caller_id = recipient_user_id OR c.callee_id = recipient_user_id)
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

DROP POLICY IF EXISTS "call_signals_delete_recipient" ON public.call_signals;
CREATE POLICY "call_signals_delete_recipient"
  ON public.call_signals
  FOR DELETE
  TO authenticated
  USING (auth.uid() = recipient_user_id);

CREATE INDEX IF NOT EXISTS call_signals_recipient_expires_idx
  ON public.call_signals (recipient_device_uuid, expires_at DESC);

CREATE OR REPLACE FUNCTION public.prune_expired_call_signals()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
BEGIN
  DELETE FROM public.call_signals
  WHERE expires_at <= now();
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS call_signals_prune_on_call ON public.calls;
CREATE TRIGGER call_signals_prune_on_call
  AFTER INSERT ON public.calls
  FOR EACH STATEMENT
  EXECUTE FUNCTION public.prune_expired_call_signals();

DO $$
BEGIN
  ALTER PUBLICATION supabase_realtime ADD TABLE public.calls;
EXCEPTION
  WHEN duplicate_object THEN NULL;
END $$;

DO $$
BEGIN
  ALTER PUBLICATION supabase_realtime ADD TABLE public.call_signals;
EXCEPTION
  WHEN duplicate_object THEN NULL;
END $$;
