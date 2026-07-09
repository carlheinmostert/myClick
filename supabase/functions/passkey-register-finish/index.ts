// supabase/functions/passkey-register-finish/index.ts
//
// passkey-register-finish (ADR-0017, passkey design spec §5.2) — AUTHENTICATED.
//
// Step 2 of passkey registration. The caller (same session as begin) returns the device's
// attestation. We verify it against the stored registration challenge (origin = RP ID,
// challenge matches), then INSERT the webauthn_credential row (credential_id, public_key,
// sign_count, transports, aaguid) for this account and consume the challenge.
//
// REQUEST  (POST, Authorization: Bearer <session jwt>): {
//   attestation: RegistrationResponseJSON,   // the credential the device produced
//   label?: string                           // optional human label for the passkey
// }
// RESPONSE 200: { ok: true }
// RESPONSE 400: { error } verification failed / no live challenge.
// RESPONSE 401: { error } not authenticated.

import { verifyRegistrationResponse } from "npm:@simplewebauthn/server@^11";
import { type SupabaseClient } from "npm:@supabase/supabase-js@2";
import {
  clearChallenges,
  CORS_HEADERS,
  EXPECTED_ORIGIN,
  json,
  RP_ID,
  serviceClient,
  toByteaHex,
  userFromAuthHeader,
} from "../_shared/passkey.ts";

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: CORS_HEADERS });
  if (req.method !== "POST") return json({ error: "method not allowed" }, 405);

  const svc = serviceClient();
  const user = await userFromAuthHeader(req, svc);
  if (!user) return json({ error: "not authenticated" }, 401);

  let body: { attestation?: unknown; label?: string };
  try {
    body = await req.json();
  } catch {
    return json({ error: "invalid JSON body" }, 400);
  }
  if (!body.attestation) return json({ error: "missing attestation" }, 400);

  // Load the live registration challenge for this account.
  const { data: ch, error: chErr } = await svc
    .from("webauthn_challenge")
    .select("challenge, expires_at")
    .eq("account_id", user.id)
    .eq("kind", "registration")
    .order("created_at", { ascending: false })
    .limit(1)
    .maybeSingle();
  if (chErr || !ch) return json({ error: "no registration challenge" }, 400);
  if (new Date(ch.expires_at).getTime() < Date.now()) {
    await clearChallenges(svc, user.id, "registration");
    return json({ error: "challenge expired" }, 400);
  }

  let verification;
  try {
    verification = await verifyRegistrationResponse({
      // deno-lint-ignore no-explicit-any
      response: body.attestation as any,
      expectedChallenge: ch.challenge,
      expectedOrigin: EXPECTED_ORIGIN,
      expectedRPID: RP_ID,
      requireUserVerification: true,
    });
  } catch (_e) {
    return json({ error: "attestation verification failed" }, 400);
  }

  if (!verification.verified || !verification.registrationInfo) {
    return json({ error: "attestation not verified" }, 400);
  }

  const info = verification.registrationInfo;
  // @simplewebauthn v11 nests the credential under registrationInfo.credential.
  const cred = info.credential;
  const credentialIdB64url = cred.id; // base64url string
  const publicKeyBytes = cred.publicKey as Uint8Array;
  const counter = cred.counter ?? 0;
  const transports = body.attestation &&
      typeof body.attestation === "object" &&
      "response" in (body.attestation as Record<string, unknown>)
    ? ((body.attestation as { response?: { transports?: string[] } }).response
      ?.transports ?? null)
    : null;

  const { error: insErr } = await svc.from("webauthn_credential").insert({
    account_id: user.id,
    credential_id: credentialIdB64url,
    public_key: toByteaHex(publicKeyBytes),
    sign_count: counter,
    transports,
    aaguid: info.aaguid ?? null,
    label: body.label ?? null,
  });
  if (insErr) {
    // Unique violation on credential_id => the passkey is already registered. Treat as
    // success-idempotent rather than a hard error; still consume the challenge + settle state.
    if ((insErr as { code?: string }).code === "23505") {
      await clearChallenges(svc, user.id, "registration");
      try {
        await settleAccountStateOnSuccess(svc, user.id);
      } catch {
        return json({ error: "could not settle account state" }, 500);
      }
      return json({ ok: true });
    }
    return json({ error: "could not store credential" }, 500);
  }

  await clearChallenges(svc, user.id, "registration");
  try {
    await settleAccountStateOnSuccess(svc, user.id);
  } catch {
    return json({ error: "could not settle account state" }, 500);
  }
  return json({ ok: true });
});

// On a successful credential insert (Slice D, spec §5.4): (1) set the durable ever-bootstrapped
// marker if absent — written ONCE, never cleared by deletion, so a future "all passkeys lost"
// state is distinguishable from a brand-new account; and (2) clear any armed recovery for the
// account, since a passkey now exists (this is the finish of either a normal enrolment or an
// elapsed-cooldown recovery). Both steps are idempotent.
async function settleAccountStateOnSuccess(svc: SupabaseClient, accountId: string): Promise<void> {
  // Insert the marker if it isn't there yet. ignoreDuplicates so an existing row (first
  // registered earlier) is left untouched — first_registered_at must never be overwritten.
  const { error: stateErr } = await svc
    .from("webauthn_account_state")
    .upsert({ account_id: accountId }, { onConflict: "account_id", ignoreDuplicates: true });
  if (stateErr) {
    // This is the durable "ever-bootstrapped" marker. If it fails to write, a future
    // "all passkeys deleted" recovery won't be detected and the 6h cooldown will be skipped.
    // Log loudly; don't suppress the error so the caller can propagate a 500.
    throw new Error(`settleAccountStateOnSuccess: could not write account_state: ${stateErr.message}`);
  }

  // Any recovery cooldown is now resolved — the account has a passkey again.
  // A delete failure here is less critical (just a stale row) — log but don't throw.
  const { error: recErr } = await svc.from("webauthn_recovery").delete().eq("account_id", accountId);
  if (recErr) {
    console.warn(`settleAccountStateOnSuccess: could not clear recovery row for ${accountId}: ${recErr.message}`);
  }
}
