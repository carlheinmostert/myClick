#!/usr/bin/env node
// Mint a short-lived magic-link token hash for ONE named test-rig account.
// Usage: SUPABASE_URL=... SUPABASE_SERVICE_ROLE_KEY=... \
//        node scripts/ab-rig/mint-session.mjs <email>
// STDOUT carries ONLY the bare token hash (the value the driver passes as
// -ABTestTokenHash) — nothing else, so `TOKEN=$(node mint-session.mjs <email>)`
// yields the hash directly. All human-facing context (which email, verification
// type, success/failure narration) goes to STDERR. Service-role key comes from
// env only; nothing is written to disk. Fails loud (no silent fallback) on
// missing env/arg or API error.
//
// Pass the actual email as the arg — the caller sources it from
// AB_ACCOUNT_A_EMAIL / AB_ACCOUNT_B_EMAIL (the two rig accounts, which must
// match the accounts flagged by migration 0100's is_test_rig; see
// reset-world.mjs for the reset side of this pairing).
const { SUPABASE_URL, SUPABASE_SERVICE_ROLE_KEY } = process.env;
const email = process.argv[2];

function die(msg) { console.error('mint-session: ' + msg); process.exit(1); }
if (!SUPABASE_URL || !SUPABASE_SERVICE_ROLE_KEY)
  die('SUPABASE_URL and SUPABASE_SERVICE_ROLE_KEY must be set (staging, service role)');
if (!email) die('usage: mint-session.mjs <email>');

const base = SUPABASE_URL.replace(/\/+$/, '');
const res = await fetch(`${base}/auth/v1/admin/generate_link`, {
  method: 'POST',
  headers: {
    'apikey': SUPABASE_SERVICE_ROLE_KEY,
    'Authorization': `Bearer ${SUPABASE_SERVICE_ROLE_KEY}`,
    'Content-Type': 'application/json',
  },
  body: JSON.stringify({ type: 'magiclink', email }),
}).catch(e => die(`network error reaching GoTrue admin: ${e.message}`));

const text = await res.text();
if (!res.ok) die(`generate_link failed (${res.status}): ${text}`);

let body;
try { body = JSON.parse(text); } catch { die(`generate_link returned non-JSON: ${text}`); }
// GoTrue flattens properties to top-level on the admin REST endpoint; older shapes
// nest them under .properties. Accept either.
const hashedToken = body.hashed_token ?? body.properties?.hashed_token;
const verificationType = body.verification_type ?? body.properties?.verification_type ?? 'magiclink';
if (!hashedToken) die(`no hashed_token in response: ${text}`);

console.error(`mint-session: minted ${verificationType} token for ${email}`);
process.stdout.write(hashedToken + '\n');
