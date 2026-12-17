-- 0004_conversations_and_messages.sql
-- Conversations, membership, zero-plaintext message headers, per-device Signal
-- ciphertexts, atomic send RPC, strict RLS, and Realtime publication.

CREATE TABLE IF NOT EXISTS public.conversations (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  is_group boolean NOT NULL DEFAULT false,
  title text,
  direct_key text UNIQUE,
  created_by uuid NOT NULL REFERENCES public.profiles(id),
  created_at timestamptz NOT NULL DEFAULT now()
);

CREATE TABLE IF NOT EXISTS public.conversation_members (
  conversation_id uuid NOT NULL REFERENCES public.conversations(id) ON DELETE CASCADE,
  user_id uuid NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
  role text NOT NULL DEFAULT 'member' CHECK (role IN ('admin', 'member')),
  joined_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (conversation_id, user_id)
);

CREATE OR REPLACE FUNCTION public.is_conversation_member(conv_id uuid, uid uuid)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT EXISTS (
    SELECT 1
    FROM public.conversation_members cm
    WHERE cm.conversation_id = conv_id
      AND cm.user_id = uid
  );
$$;

CREATE OR REPLACE FUNCTION public.is_conversation_admin(conv_id uuid, uid uuid)
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public
AS $$
  SELECT EXISTS (
    SELECT 1
    FROM public.conversation_members cm
    WHERE cm.conversation_id = conv_id
      AND cm.user_id = uid
      AND cm.role = 'admin'
  );
$$;

REVOKE ALL ON FUNCTION public.is_conversation_member(uuid, uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.is_conversation_member(uuid, uuid) TO authenticated;
REVOKE ALL ON FUNCTION public.is_conversation_admin(uuid, uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.is_conversation_admin(uuid, uuid) TO authenticated;

ALTER TABLE public.conversations ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "conversations_select_member" ON public.conversations;
CREATE POLICY "conversations_select_member"
  ON public.conversations
  FOR SELECT
  TO authenticated
  USING (public.is_conversation_member(id, auth.uid()));

DROP POLICY IF EXISTS "conversations_insert_creator" ON public.conversations;
CREATE POLICY "conversations_insert_creator"
  ON public.conversations
  FOR INSERT
  TO authenticated
  WITH CHECK (auth.uid() = created_by);

DROP POLICY IF EXISTS "conversations_update_admin" ON public.conversations;
CREATE POLICY "conversations_update_admin"
  ON public.conversations
  FOR UPDATE
  TO authenticated
  USING (public.is_conversation_admin(id, auth.uid()))
  WITH CHECK (public.is_conversation_admin(id, auth.uid()));

ALTER TABLE public.conversation_members ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "conversation_members_select_member" ON public.conversation_members;
CREATE POLICY "conversation_members_select_member"
  ON public.conversation_members
  FOR SELECT
  TO authenticated
  USING (public.is_conversation_member(conversation_id, auth.uid()));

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
        AND c.created_by = auth.uid()
    )
    OR public.is_conversation_admin(conversation_id, auth.uid())
  );

DROP POLICY IF EXISTS "conversation_members_delete_self_or_admin" ON public.conversation_members;
CREATE POLICY "conversation_members_delete_self_or_admin"
  ON public.conversation_members
  FOR DELETE
  TO authenticated
  USING (
    auth.uid() = user_id
    OR public.is_conversation_admin(conversation_id, auth.uid())
  );

CREATE INDEX IF NOT EXISTS conversation_members_user_idx
  ON public.conversation_members (user_id, conversation_id);

-- Race-free 1-to-1 conversation lookup/creation.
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

  INSERT INTO public.conversations (is_group, direct_key, created_by)
  VALUES (false, v_dkey, v_uid)
  ON CONFLICT (direct_key) DO NOTHING;

  SELECT c.id INTO v_conv_id
  FROM public.conversations c
  WHERE c.direct_key = v_dkey;

  INSERT INTO public.conversation_members (conversation_id, user_id, role)
  VALUES
    (v_conv_id, v_uid, 'admin'),
    (v_conv_id, peer_user_id, 'member')
  ON CONFLICT (conversation_id, user_id) DO NOTHING;

  RETURN v_conv_id;
END;
$$;

REVOKE ALL ON FUNCTION public.get_or_create_direct_conversation(uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.get_or_create_direct_conversation(uuid) TO authenticated;

-- Message headers (NO plaintext columns).
CREATE TABLE IF NOT EXISTS public.messages (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  conversation_id uuid NOT NULL REFERENCES public.conversations(id) ON DELETE CASCADE,
  sender_id uuid NOT NULL REFERENCES public.profiles(id),
  sender_device_uuid uuid NOT NULL REFERENCES public.devices(id),
  client_msg_id uuid NOT NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (sender_device_uuid, client_msg_id)
);

ALTER TABLE public.messages ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "messages_select_member" ON public.messages;
CREATE POLICY "messages_select_member"
  ON public.messages
  FOR SELECT
  TO authenticated
  USING (public.is_conversation_member(conversation_id, auth.uid()));

DROP POLICY IF EXISTS "messages_insert_sender_member" ON public.messages;
CREATE POLICY "messages_insert_sender_member"
  ON public.messages
  FOR INSERT
  TO authenticated
  WITH CHECK (
    auth.uid() = sender_id
    AND public.is_conversation_member(conversation_id, auth.uid())
    AND EXISTS (
      SELECT 1
      FROM public.devices d
      WHERE d.id = sender_device_uuid
        AND d.user_id = auth.uid()
        AND d.revoked_at IS NULL
    )
  );

CREATE INDEX IF NOT EXISTS messages_conv_created_idx
  ON public.messages (conversation_id, created_at DESC);

-- Per-device Signal Protocol ciphertexts (NO plaintext).
CREATE TABLE IF NOT EXISTS public.message_ciphertexts (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  message_id uuid NOT NULL REFERENCES public.messages(id) ON DELETE CASCADE,
  conversation_id uuid NOT NULL REFERENCES public.conversations(id) ON DELETE CASCADE,
  sender_id uuid NOT NULL REFERENCES public.profiles(id),
  sender_device_uuid uuid NOT NULL REFERENCES public.devices(id),
  recipient_user_id uuid NOT NULL REFERENCES public.profiles(id),
  recipient_device_uuid uuid NOT NULL REFERENCES public.devices(id) ON DELETE CASCADE,
  protocol_type text NOT NULL CHECK (protocol_type IN ('prekey', 'whisper', 'sender_key')),
  ciphertext text NOT NULL,
  delivered_at timestamptz,
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (message_id, recipient_device_uuid)
);

ALTER TABLE public.message_ciphertexts ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "ciphertexts_select_recipient_or_sender" ON public.message_ciphertexts;
CREATE POLICY "ciphertexts_select_recipient_or_sender"
  ON public.message_ciphertexts
  FOR SELECT
  TO authenticated
  USING (
    public.is_conversation_member(conversation_id, auth.uid())
    AND (auth.uid() = recipient_user_id OR auth.uid() = sender_id)
  );

DROP POLICY IF EXISTS "ciphertexts_insert_sender_member" ON public.message_ciphertexts;
CREATE POLICY "ciphertexts_insert_sender_member"
  ON public.message_ciphertexts
  FOR INSERT
  TO authenticated
  WITH CHECK (
    auth.uid() = sender_id
    AND public.is_conversation_member(conversation_id, auth.uid())
  );

DROP POLICY IF EXISTS "ciphertexts_update_recipient" ON public.message_ciphertexts;
CREATE POLICY "ciphertexts_update_recipient"
  ON public.message_ciphertexts
  FOR UPDATE
  TO authenticated
  USING (auth.uid() = recipient_user_id)
  WITH CHECK (auth.uid() = recipient_user_id);

DROP POLICY IF EXISTS "ciphertexts_delete_recipient" ON public.message_ciphertexts;
CREATE POLICY "ciphertexts_delete_recipient"
  ON public.message_ciphertexts
  FOR DELETE
  TO authenticated
  USING (auth.uid() = recipient_user_id);

CREATE INDEX IF NOT EXISTS ciphertexts_recipient_device_created_idx
  ON public.message_ciphertexts (recipient_device_uuid, created_at DESC);

CREATE INDEX IF NOT EXISTS ciphertexts_message_idx
  ON public.message_ciphertexts (message_id);

-- Atomic message + ciphertext fan-out insert (runs under caller's RLS).
CREATE OR REPLACE FUNCTION public.send_encrypted_message(
  p_conversation_id uuid,
  p_sender_device_uuid uuid,
  p_client_msg_id uuid,
  p_envelopes jsonb
)
RETURNS TABLE (
  message_id uuid,
  created_at timestamptz
)
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = public
AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_msg_id uuid;
  v_created_at timestamptz;
BEGIN
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'Authentication required';
  END IF;

  INSERT INTO public.messages (
    conversation_id,
    sender_id,
    sender_device_uuid,
    client_msg_id
  )
  VALUES (
    p_conversation_id,
    v_uid,
    p_sender_device_uuid,
    p_client_msg_id
  )
  ON CONFLICT (sender_device_uuid, client_msg_id) DO NOTHING
  RETURNING id, public.messages.created_at
  INTO v_msg_id, v_created_at;

  IF v_msg_id IS NULL THEN
    SELECT m.id, m.created_at
    INTO v_msg_id, v_created_at
    FROM public.messages m
    WHERE m.sender_device_uuid = p_sender_device_uuid
      AND m.client_msg_id = p_client_msg_id;
    RETURN QUERY SELECT v_msg_id, v_created_at;
    RETURN;
  END IF;

  INSERT INTO public.message_ciphertexts (
    message_id,
    conversation_id,
    sender_id,
    sender_device_uuid,
    recipient_user_id,
    recipient_device_uuid,
    protocol_type,
    ciphertext
  )
  SELECT
    v_msg_id,
    p_conversation_id,
    v_uid,
    p_sender_device_uuid,
    (env ->> 'recipient_user_id')::uuid,
    (env ->> 'recipient_device_uuid')::uuid,
    env ->> 'protocol_type',
    env ->> 'ciphertext'
  FROM jsonb_array_elements(coalesce(p_envelopes, '[]'::jsonb)) AS env;

  RETURN QUERY SELECT v_msg_id, v_created_at;
END;
$$;

REVOKE ALL ON FUNCTION public.send_encrypted_message(uuid, uuid, uuid, jsonb) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.send_encrypted_message(uuid, uuid, uuid, jsonb) TO authenticated;

-- Enable Supabase Realtime on encrypted envelopes & membership changes.
DO $$
BEGIN
  ALTER PUBLICATION supabase_realtime ADD TABLE public.message_ciphertexts;
EXCEPTION
  WHEN duplicate_object THEN NULL;
END $$;

DO $$
BEGIN
  ALTER PUBLICATION supabase_realtime ADD TABLE public.conversation_members;
EXCEPTION
  WHEN duplicate_object THEN NULL;
END $$;
