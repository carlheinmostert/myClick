#!/usr/bin/env node
// Reset BOTH A-B test-rig accounts' worlds to baseline before a run.
// Usage: SUPABASE_URL=... SUPABASE_SERVICE_ROLE_KEY=... \
//        AB_ACCOUNT_A_EMAIL=... AB_ACCOUNT_B_EMAIL=... \
//        node scripts/ab-rig/reset-world.mjs [--dry-run] [A] [B]
// Resolves each email to its account id via get_account_id_by_email, then calls
// reset_test_account_world(p_account_id). That RPC itself refuses any account not
// flagged is_test_rig (see migration 0100, which flags the two accounts below), so
// a mis-pointed run cannot wipe a real account's world.
//
// The two rig accounts are sourced entirely from env (single source of truth —
// AB_ACCOUNT_A_EMAIL / AB_ACCOUNT_B_EMAIL) and must match the accounts flagged
// by migration 0100's is_test_rig:
//   A: $AB_ACCOUNT_A_EMAIL
//   B: $AB_ACCOUNT_B_EMAIL
//
// R10: optional positional label args restrict the reset to just A, just B, or
// both (e.g. `reset-world.mjs A`); with no label args, both accounts are reset.
// Duplicate labels (e.g. `A A`) are deduped before resetting.
const { SUPABASE_URL, SUPABASE_SERVICE_ROLE_KEY, AB_ACCOUNT_A_EMAIL, AB_ACCOUNT_B_EMAIL } = process.env;
const args = process.argv.slice(2);
const dryRun = args.includes('--dry-run');
const requestedLabels = [...new Set(args.filter(a => a === 'A' || a === 'B'))];

function die(msg) { console.error('reset-world: ' + msg); process.exit(1); }
if (!SUPABASE_URL || !SUPABASE_SERVICE_ROLE_KEY)
  die('SUPABASE_URL and SUPABASE_SERVICE_ROLE_KEY must be set (staging, service role)');
if (!AB_ACCOUNT_A_EMAIL || !AB_ACCOUNT_B_EMAIL)
  die('AB_ACCOUNT_A_EMAIL and AB_ACCOUNT_B_EMAIL must be set');

const unknownArgs = args.filter(a => a !== '--dry-run' && a !== 'A' && a !== 'B');
if (unknownArgs.length) die(`unrecognised argument(s): ${unknownArgs.join(', ')} (usage: reset-world.mjs [--dry-run] [A] [B])`);

const base = SUPABASE_URL.replace(/\/+$/, '');
const headers = {
  'apikey': SUPABASE_SERVICE_ROLE_KEY,
  'Authorization': `Bearer ${SUPABASE_SERVICE_ROLE_KEY}`,
  'Content-Type': 'application/json',
};

async function rpc(fn, body, context) {
  // context identifies which account this call is for (e.g. { label: 'A',
  // email: 'a@example.com' }) so a failure — especially an is_test_rig
  // refusal — names the account that triggered it, not just the RPC name.
  const who = context ? ` for ${context.label} (${context.email})` : '';
  const res = await fetch(`${base}/rest/v1/rpc/${fn}`, {
    method: 'POST', headers, body: JSON.stringify(body),
  }).catch(e => die(`network error calling ${fn}${who}: ${e.message}`));
  const text = await res.text();
  if (!res.ok) {
    // Surface the RPC's own refusal (e.g. "account is not flagged is_test_rig")
    // verbatim and clearly — never swallow it or fall back silently. Point at
    // migration 0100 so the fix is obvious.
    die(`${fn} failed${who} (${res.status}): ${text}\n  -> if this is an is_test_rig refusal, check migration 0100 flags this account`);
  }
  return text ? JSON.parse(text) : null;
}

const allEmails = { A: AB_ACCOUNT_A_EMAIL, B: AB_ACCOUNT_B_EMAIL };
// R10: no label args => reset both; otherwise reset only the requested labels.
const labels = requestedLabels.length ? requestedLabels : ['A', 'B'];
const emails = labels.map(label => [label, allEmails[label]]);

if (dryRun) {
  console.log('reset-world --dry-run: config OK. Would reset:');
  for (const [label, email] of emails) console.log(`  ${label}: get_account_id_by_email("${email}") -> reset_test_account_world(<id>)`);
  process.exit(0);
}

for (const [label, email] of emails) {
  const context = { label, email };
  const id = await rpc('get_account_id_by_email', { p_email: email }, context);
  if (!id) die(`no account for ${label} email "${email}" (get_account_id_by_email returned null)`);
  await rpc('reset_test_account_world', { p_account_id: id }, context);
  console.log(`reset ${label}: ${email} (${id}) -> baseline`);
}
console.log(labels.length === 2 ? 'reset-world: both test accounts reset.' : `reset-world: ${labels.join(', ')} reset.`);
