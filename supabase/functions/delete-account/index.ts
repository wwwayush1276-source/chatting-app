// Supabase Edge Function: delete-account
// Deletes the authenticated caller's Supabase Auth account using service_role
// strictly after verifying the caller's JWT. Cascades through profiles,
// devices, prekeys, memberships, blocks, and reports.

import { createClient } from 'https://esm.sh/@supabase/supabase-js@2';

const corsHeaders = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Headers': 'authorization, x-client-info, apikey, content-type',
  'Access-Control-Allow-Methods': 'POST, OPTIONS',
};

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

  // Best-effort cleanup of user's avatar folder and uploaded encrypted attachments.
  try {
    const { data: avatarFiles } = await admin.storage.from('avatars').list(uid);
    if (avatarFiles && avatarFiles.length > 0) {
      await admin.storage
        .from('avatars')
        .remove(avatarFiles.map((f) => `${uid}/${f.name}`));
    }
    const { data: mediaRows } = await admin
      .from('encrypted_attachments')
      .select('storage_path')
      .eq('uploader_id', uid);
    if (mediaRows && mediaRows.length > 0) {
      await admin.storage
        .from('chat-media')
        .remove(mediaRows.map((m) => m.storage_path as string));
    }
  } catch (_) {
    // Non-fatal storage cleanup.
  }

  const { error: deleteErr } = await admin.auth.admin.deleteUser(uid);
  if (deleteErr) {
    console.error('delete-account failed', deleteErr.message);
    return new Response(JSON.stringify({ error: 'Account deletion failed' }), {
      status: 500,
      headers: { ...corsHeaders, 'Content-Type': 'application/json' },
    });
  }

  return new Response(JSON.stringify({ deleted: true }), {
    status: 200,
    headers: { ...corsHeaders, 'Content-Type': 'application/json' },
  });
});
