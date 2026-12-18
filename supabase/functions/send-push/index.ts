// Supabase Edge Function: send-push
// Dispatches zero-plaintext FCM wake-up push notifications on new
// `message_ciphertexts` inserts.
//
// Required Edge Function secrets (NEVER put in Flutter .env):
// - SUPABASE_URL
// - SUPABASE_SERVICE_ROLE_KEY
// - PUSH_WEBHOOK_SECRET (shared header `x-webhook-secret` from Database Webhook)
// - FCM_PROJECT_ID
// - FCM_CLIENT_EMAIL
// - FCM_PRIVATE_KEY (PEM PKCS#8 private key from Firebase service account)

import { createClient } from 'https://esm.sh/@supabase/supabase-js@2';

interface CiphertextInsertRecord {
  id: string;
  message_id: string;
  conversation_id: string;
  sender_id: string;
  recipient_user_id: string;
  recipient_device_uuid: string;
}

interface CallInsertRecord {
  id: string;
  conversation_id: string;
  caller_id: string;
  callee_id: string;
  type: string;
  status: string;
}

function base64UrlEncode(data: Uint8Array): string {
  let binary = '';
  for (let i = 0; i < data.length; i++) {
    binary += String.fromCharCode(data[i]);
  }
  return btoa(binary).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '');
}

function pemToArrayBuffer(pem: string): ArrayBuffer {
  const cleaned = pem
    .replace(/\\n/g, '\n')
    .replace('-----BEGIN PRIVATE KEY-----', '')
    .replace('-----END PRIVATE KEY-----', '')
    .replace(/\s+/g, '');
  const binary = atob(cleaned);
  const bytes = new Uint8Array(binary.length);
  for (let i = 0; i < binary.length; i++) {
    bytes[i] = binary.charCodeAt(i);
  }
  return bytes.buffer;
}

async function getFcmAccessToken(
  clientEmail: string,
  privateKeyPem: string,
): Promise<string> {
  const now = Math.floor(Date.now() / 1000);
  const header = base64UrlEncode(
    new TextEncoder().encode(JSON.stringify({ alg: 'RS256', typ: 'JWT' })),
  );
  const claimSet = base64UrlEncode(
    new TextEncoder().encode(
      JSON.stringify({
        iss: clientEmail,
        scope: 'https://www.googleapis.com/auth/firebase.messaging',
        aud: 'https://oauth2.googleapis.com/token',
        iat: now,
        exp: now + 3600,
      }),
    ),
  );
  const unsignedJwt = `${header}.${claimSet}`;

  const cryptoKey = await crypto.subtle.importKey(
    'pkcs8',
    pemToArrayBuffer(privateKeyPem),
    { name: 'RSASSA-PKCS1-v1_5', hash: 'SHA-256' },
    false,
    ['sign'],
  );

  const signature = await crypto.subtle.sign(
    'RSASSA-PKCS1-v1_5',
    cryptoKey,
    new TextEncoder().encode(unsignedJwt),
  );

  const jwt = `${unsignedJwt}.${base64UrlEncode(new Uint8Array(signature))}`;

  const tokenResp = await fetch('https://oauth2.googleapis.com/token', {
    method: 'POST',
    headers: { 'Content-Type': 'application/x-www-form-urlencoded' },
    body: new URLSearchParams({
      grant_type: 'urn:ietf:params:oauth:grant-type:jwt-bearer',
      assertion: jwt,
    }),
  });

  if (!tokenResp.ok) {
    const errText = await tokenResp.text();
    throw new Error(`Google OAuth token exchange failed: ${errText}`);
  }

  const tokenJson = await tokenResp.json();
  return tokenJson.access_token as string;
}

function constantTimeEqual(a: string, b: string): boolean {
  const enc = new TextEncoder();
  const ab = enc.encode(a);
  const bb = enc.encode(b);
  if (ab.length !== bb.length) return false;
  let diff = 0;
  for (let i = 0; i < ab.length; i++) {
    diff |= ab[i] ^ bb[i];
  }
  return diff === 0;
}

Deno.serve(async (req: Request) => {
  if (req.method !== 'POST') {
    return new Response('Method not allowed', { status: 405 });
  }

  const webhookSecret = Deno.env.get('PUSH_WEBHOOK_SECRET');
  const providedSecret = req.headers.get('x-webhook-secret') ?? '';
  if (!webhookSecret || !constantTimeEqual(providedSecret, webhookSecret)) {
    return new Response(JSON.stringify({ error: 'Unauthorized' }), {
      status: 401,
      headers: { 'Content-Type': 'application/json' },
    });
  }

  const supabaseUrl = Deno.env.get('SUPABASE_URL')!;
  const serviceRoleKey = Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!;
  const fcmProjectId = Deno.env.get('FCM_PROJECT_ID');
  const fcmClientEmail = Deno.env.get('FCM_CLIENT_EMAIL');
  const fcmPrivateKey = Deno.env.get('FCM_PRIVATE_KEY');

  if (!fcmProjectId || !fcmClientEmail || !fcmPrivateKey) {
    return new Response(
      JSON.stringify({ error: 'FCM service account secrets not configured' }),
      { status: 500, headers: { 'Content-Type': 'application/json' } },
    );
  }

  const body = await req.json();
  const tableName: string | undefined = body?.table;
  const rawRecord = body?.record ?? body;

  // Dispatch zero-plaintext incoming call wake-ups when a `calls` row is inserted.
  if (
    tableName === 'calls' ||
    (rawRecord?.caller_id && rawRecord?.callee_id && rawRecord?.type && !rawRecord?.message_id)
  ) {
    const callRec = rawRecord as CallInsertRecord;
    if (callRec.status !== 'ringing' || callRec.caller_id === callRec.callee_id) {
      return new Response(JSON.stringify({ skipped: 'not_ringing' }), {
        status: 200,
        headers: { 'Content-Type': 'application/json' },
      });
    }

    const admin = createClient(supabaseUrl, serviceRoleKey);
    const { data: member } = await admin
      .from('conversation_members')
      .select('user_id')
      .eq('conversation_id', callRec.conversation_id)
      .eq('user_id', callRec.callee_id)
      .maybeSingle();

    if (!member) {
      return new Response(JSON.stringify({ skipped: 'not_a_member' }), {
        status: 200,
        headers: { 'Content-Type': 'application/json' },
      });
    }

    const { data: devices } = await admin
      .from('devices')
      .select('id')
      .eq('user_id', callRec.callee_id)
      .is('revoked_at', null);

    const deviceIds = (devices ?? []).map((d) => d.id as string);
    if (deviceIds.length === 0) {
      return new Response(JSON.stringify({ skipped: 'no_active_devices' }), {
        status: 200,
        headers: { 'Content-Type': 'application/json' },
      });
    }

    const { data: tokens } = await admin
      .from('device_push_tokens')
      .select('device_uuid, fcm_token')
      .in('device_uuid', deviceIds);

    if (!tokens || tokens.length === 0) {
      return new Response(JSON.stringify({ skipped: 'no_fcm_tokens' }), {
        status: 200,
        headers: { 'Content-Type': 'application/json' },
      });
    }

    const accessToken = await getFcmAccessToken(fcmClientEmail, fcmPrivateKey);
    let sentCount = 0;

    for (const row of tokens) {
      const fcmResp = await fetch(
        `https://fcm.googleapis.com/v1/projects/${fcmProjectId}/messages:send`,
        {
          method: 'POST',
          headers: {
            Authorization: `Bearer ${accessToken}`,
            'Content-Type': 'application/json',
          },
          body: JSON.stringify({
            message: {
              token: row.fcm_token,
              data: {
                type: 'incoming_call',
                call_id: callRec.id,
                conversation_id: callRec.conversation_id,
                call_type: callRec.type,
              },
              android: {
                priority: 'high',
                ttl: '45s',
              },
              webpush: {
                headers: {
                  Urgency: 'high',
                  TTL: '45',
                },
              },
            },
          }),
        },
      );

      if (fcmResp.status === 404 || fcmResp.status === 410) {
        await admin
          .from('device_push_tokens')
          .delete()
          .eq('device_uuid', row.device_uuid);
      } else if (fcmResp.ok) {
        sentCount++;
      }
    }

    return new Response(JSON.stringify({ sentCount }), {
      status: 200,
      headers: { 'Content-Type': 'application/json' },
    });
  }

  const record: CiphertextInsertRecord | undefined = rawRecord;

  if (
    !record?.recipient_device_uuid ||
    !record?.conversation_id ||
    !record?.message_id
  ) {
    return new Response(JSON.stringify({ error: 'Invalid payload' }), {
      status: 400,
      headers: { 'Content-Type': 'application/json' },
    });
  }

  // Skip self-sync pushes to sender's own other devices? Optional; keep wake-up
  // only for recipient_user_id != sender_id so sender doesn't get buzzed.
  if (record.recipient_user_id === record.sender_id) {
    return new Response(JSON.stringify({ skipped: 'sender_own_device' }), {
      status: 200,
      headers: { 'Content-Type': 'application/json' },
    });
  }

  const admin = createClient(supabaseUrl, serviceRoleKey);

  // Verify target device is active (not revoked), owned by recipient_user_id,
  // and recipient is still a member of the conversation.
  const { data: device } = await admin
    .from('devices')
    .select('id, user_id, revoked_at')
    .eq('id', record.recipient_device_uuid)
    .maybeSingle();

  if (
    !device ||
    device.revoked_at !== null ||
    device.user_id !== record.recipient_user_id
  ) {
    return new Response(JSON.stringify({ skipped: 'device_inactive' }), {
      status: 200,
      headers: { 'Content-Type': 'application/json' },
    });
  }

  const { data: membership } = await admin
    .from('conversation_members')
    .select('user_id')
    .eq('conversation_id', record.conversation_id)
    .eq('user_id', record.recipient_user_id)
    .maybeSingle();

  if (!membership) {
    return new Response(JSON.stringify({ skipped: 'not_a_member' }), {
      status: 200,
      headers: { 'Content-Type': 'application/json' },
    });
  }

  const { data: tokenRow } = await admin
    .from('device_push_tokens')
    .select('fcm_token')
    .eq('device_uuid', record.recipient_device_uuid)
    .maybeSingle();

  if (!tokenRow?.fcm_token) {
    return new Response(JSON.stringify({ skipped: 'no_fcm_token' }), {
      status: 200,
      headers: { 'Content-Type': 'application/json' },
    });
  }

  const accessToken = await getFcmAccessToken(fcmClientEmail, fcmPrivateKey);

  // Zero-plaintext wake-up payload: NO message text, NO sender preview.
  const fcmPayload = {
    message: {
      token: tokenRow.fcm_token,
      data: {
        type: 'new_encrypted_message',
        conversation_id: record.conversation_id,
        message_id: record.message_id,
      },
      android: {
        priority: 'high',
      },
      webpush: {
        headers: {
          Urgency: 'high',
        },
      },
    },
  };

  const fcmResp = await fetch(
    `https://fcm.googleapis.com/v1/projects/${fcmProjectId}/messages:send`,
    {
      method: 'POST',
      headers: {
        Authorization: `Bearer ${accessToken}`,
        'Content-Type': 'application/json',
      },
      body: JSON.stringify(fcmPayload),
    },
  );

  if (fcmResp.status === 404 || fcmResp.status === 410) {
    await admin
      .from('device_push_tokens')
      .delete()
      .eq('device_uuid', record.recipient_device_uuid);
    return new Response(JSON.stringify({ pruned: true }), {
      status: 200,
      headers: { 'Content-Type': 'application/json' },
    });
  }

  if (!fcmResp.ok) {
    console.error('FCM dispatch failed', fcmResp.status);
    return new Response(JSON.stringify({ error: 'Upstream push dispatch failed' }), {
      status: 502,
      headers: { 'Content-Type': 'application/json' },
    });
  }

  return new Response(JSON.stringify({ sent: true }), {
    status: 200,
    headers: { 'Content-Type': 'application/json' },
  });
});
