-- 0003_devices_and_prekeys.sql
-- Public Signal Protocol device directory and one-time prekeys with strict RLS.
-- Private keys, signed prekey private parts, and session states NEVER leave the device.

CREATE TABLE IF NOT EXISTS public.devices (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id uuid NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
  signal_device_id integer NOT NULL CHECK (signal_device_id > 0),
  device_name text NOT NULL CHECK (char_length(trim(device_name)) BETWEEN 1 AND 80),
  platform text NOT NULL CHECK (platform IN ('android', 'web')),
  registration_id integer NOT NULL CHECK (registration_id > 0),
  identity_key_pub text NOT NULL,
  signed_prekey_id integer NOT NULL CHECK (signed_prekey_id >= 0),
  signed_prekey_pub text NOT NULL,
  signed_prekey_sig text NOT NULL,
  signed_prekey_updated_at timestamptz NOT NULL DEFAULT now(),
  revoked_at timestamptz,
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (user_id, signal_device_id)
);

ALTER TABLE public.devices ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "devices_select_active_or_own" ON public.devices;
CREATE POLICY "devices_select_active_or_own"
  ON public.devices
  FOR SELECT
  TO authenticated
  USING (revoked_at IS NULL OR auth.uid() = user_id);

DROP POLICY IF EXISTS "devices_insert_own" ON public.devices;
CREATE POLICY "devices_insert_own"
  ON public.devices
  FOR INSERT
  TO authenticated
  WITH CHECK (auth.uid() = user_id);

DROP POLICY IF EXISTS "devices_update_own" ON public.devices;
CREATE POLICY "devices_update_own"
  ON public.devices
  FOR UPDATE
  TO authenticated
  USING (auth.uid() = user_id)
  WITH CHECK (auth.uid() = user_id);

DROP POLICY IF EXISTS "devices_delete_own" ON public.devices;
CREATE POLICY "devices_delete_own"
  ON public.devices
  FOR DELETE
  TO authenticated
  USING (auth.uid() = user_id);

CREATE INDEX IF NOT EXISTS devices_active_user_idx
  ON public.devices (user_id)
  WHERE revoked_at IS NULL;

CREATE TABLE IF NOT EXISTS public.one_time_prekeys (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  device_uuid uuid NOT NULL REFERENCES public.devices(id) ON DELETE CASCADE,
  user_id uuid NOT NULL REFERENCES public.profiles(id) ON DELETE CASCADE,
  key_id integer NOT NULL CHECK (key_id > 0),
  public_key text NOT NULL,
  consumed_at timestamptz,
  created_at timestamptz NOT NULL DEFAULT now(),
  UNIQUE (device_uuid, key_id)
);

ALTER TABLE public.one_time_prekeys ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "one_time_prekeys_select_own" ON public.one_time_prekeys;
CREATE POLICY "one_time_prekeys_select_own"
  ON public.one_time_prekeys
  FOR SELECT
  TO authenticated
  USING (auth.uid() = user_id);

DROP POLICY IF EXISTS "one_time_prekeys_insert_own" ON public.one_time_prekeys;
CREATE POLICY "one_time_prekeys_insert_own"
  ON public.one_time_prekeys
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

DROP POLICY IF EXISTS "one_time_prekeys_delete_own" ON public.one_time_prekeys;
CREATE POLICY "one_time_prekeys_delete_own"
  ON public.one_time_prekeys
  FOR DELETE
  TO authenticated
  USING (auth.uid() = user_id);

CREATE INDEX IF NOT EXISTS one_time_prekeys_unconsumed_idx
  ON public.one_time_prekeys (device_uuid, key_id)
  WHERE consumed_at IS NULL;

-- Atomically claim at most one unconsumed one-time prekey + public bundle for X3DH.
CREATE OR REPLACE FUNCTION public.claim_prekey_bundle(target_device_uuid uuid)
RETURNS TABLE (
  device_uuid uuid,
  user_id uuid,
  signal_device_id integer,
  registration_id integer,
  identity_key_pub text,
  signed_prekey_id integer,
  signed_prekey_pub text,
  signed_prekey_sig text,
  one_time_prekey_id integer,
  one_time_prekey_pub text
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_device public.devices%ROWTYPE;
  v_prekey_id integer;
  v_prekey_pub text;
BEGIN
  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'Authentication required';
  END IF;

  SELECT *
  INTO v_device
  FROM public.devices d
  WHERE d.id = target_device_uuid
    AND d.revoked_at IS NULL;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Active target device not found';
  END IF;

  UPDATE public.one_time_prekeys otp
  SET consumed_at = now()
  WHERE otp.id = (
    SELECT candidate.id
    FROM public.one_time_prekeys candidate
    WHERE candidate.device_uuid = target_device_uuid
      AND candidate.consumed_at IS NULL
    ORDER BY candidate.key_id ASC
    FOR UPDATE SKIP LOCKED
    LIMIT 1
  )
  RETURNING otp.key_id, otp.public_key
  INTO v_prekey_id, v_prekey_pub;

  RETURN QUERY SELECT
    v_device.id,
    v_device.user_id,
    v_device.signal_device_id,
    v_device.registration_id,
    v_device.identity_key_pub,
    v_device.signed_prekey_id,
    v_device.signed_prekey_pub,
    v_device.signed_prekey_sig,
    v_prekey_id,
    v_prekey_pub;
END;
$$;

REVOKE ALL ON FUNCTION public.claim_prekey_bundle(uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.claim_prekey_bundle(uuid) TO authenticated;
