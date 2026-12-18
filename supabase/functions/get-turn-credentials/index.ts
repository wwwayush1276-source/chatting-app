// Supabase Edge Function: get-turn-credentials
// Issues short-lived Metered TURN credentials strictly to authenticated users.
// Secrets live ONLY in Supabase Edge Function secrets (never in client .env):
// - SUPABASE_URL
// - SUPABASE_SERVICE_ROLE_KEY
// - METERED_APP_DOMAIN (e.g. yourapp.metered.live)
// - METERED_API_KEY (Metered TURN API key)

import { createClient } from 'https://esm.sh/@supabase/supabase-js@2';

const corsHeaders = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Headers': 'authorization, x-client-info, apikey, content-type',
  'Access-Control-Allow-Methods': 'POST, OPTIONS',
};

const PUBLIC_STUN_SERVERS = [
  { urls: 'stun:stun.l.google.com:19302' },
  { urls: 'stun:stun1.l.google.com:19302' },
];

Deno.serve(async (req: Request) => {
  if (req.method === 'OPTIONS') {
    return new Response('ok', { headers: corsHeaders });
  }

  if (req.method !== 'POST') {
    return new Response('Method not allowed', { status: 405, headers: corsHeaders });
  }

  const authHeader = req.headers.get('Authorization');
  if (!authHeader || !authHeader.startsWith('Bearer ')) {
    return new Response(JSON.stringify({ error: 'Missing bearer token' }), {
      status: 401,
      headers: { ...corsHeaders, 'Content-Type': 'application/json' },
    });
  }

  const jwt = authHeader.slice('Bearer '.length).trim();
  const supabaseUrl = Deno.env.get('SUPABASE_URL')!;
  const serviceRoleKey = Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!;
  const admin = createClient(supabaseUrl, serviceRoleKey);

  const { data: userData, error: userErr } = await admin.auth.getUser(jwt);
  if (userErr || !userData?.user) {
    return new Response(JSON.stringify({ error: 'Invalid session' }), {
      status: 401,
      headers: { ...corsHeaders, 'Content-Type': 'application/json' },
    });
  }

  const uid = userData.user.id;

  let conversationId: string | undefined;
  try {
    const body = await req.json();
    if (body && typeof body.conversationId === 'string') {
      conversationId = body.conversationId;
    }
  } catch (_) {
    // Optional JSON body.
  }

  if (conversationId) {
    const { data: member } = await admin
      .from('conversation_members')
      .select('user_id')
      .eq('conversation_id', conversationId)
      .eq('user_id', uid)
      .maybeSingle();

    if (!member) {
      return new Response(JSON.stringify({ error: 'Forbidden' }), {
        status: 403,
        headers: { ...corsHeaders, 'Content-Type': 'application/json' },
      });
    }
  }

  const rawDomain = (Deno.env.get('METERED_APP_DOMAIN') ?? '').trim();
  const apiKey = (Deno.env.get('METERED_API_KEY') ?? '').trim();

  if (!rawDomain || !apiKey) {
    return new Response(
      JSON.stringify({
        iceServers: PUBLIC_STUN_SERVERS,
        turnConfigured: false,
        ttlSeconds: 300,
      }),
      {
        status: 200,
        headers: { ...corsHeaders, 'Content-Type': 'application/json' },
      },
    );
  }

  const cleanDomain = rawDomain
    .replace(/^https?:\/\//i, '')
    .replace(/\/+$/, '');

  try {
    const meteredResp = await fetch(
      `https://${cleanDomain}/api/v1/turn/credentials?apiKey=${encodeURIComponent(apiKey)}`,
      { method: 'GET' },
    );

    if (!meteredResp.ok) {
      console.error('Metered TURN lookup failed with status:', meteredResp.status);
      return new Response(
        JSON.stringify({
          iceServers: PUBLIC_STUN_SERVERS,
          turnConfigured: false,
          ttlSeconds: 300,
        }),
        {
          status: 200,
          headers: { ...corsHeaders, 'Content-Type': 'application/json' },
        },
      );
    }

    const meteredServers = await meteredResp.json();
    const list = Array.isArray(meteredServers) ? meteredServers : [];

    // Do not log TURN credentials or usernames.
    return new Response(
      JSON.stringify({
        iceServers: [...PUBLIC_STUN_SERVERS, ...list],
        turnConfigured: list.length > 0,
        ttlSeconds: 86400,
      }),
      {
        status: 200,
        headers: { ...corsHeaders, 'Content-Type': 'application/json' },
      },
    );
  } catch (_) {
    return new Response(
      JSON.stringify({
        iceServers: PUBLIC_STUN_SERVERS,
        turnConfigured: false,
        ttlSeconds: 300,
      }),
      {
        status: 200,
        headers: { ...corsHeaders, 'Content-Type': 'application/json' },
      },
    );
  }
});
