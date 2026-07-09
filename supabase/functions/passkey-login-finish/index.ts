// supabase/functions/passkey-login-finish/index.ts
//
// passkey-login-finish (ADR-0017, passkey design spec §5.3 + §8) — NOT authenticated.
//
// Step 2 of passkey login, and the spec's "one fiddly piece" (§8): minting a real Supabase
// session from a verified passkey assertion. The device is signed OUT (verify_jwt = false).
// We: look the credential up by id, verify the assertion against the stored public key +
// challenge, enforce sign-counter monotonicity (clone detection), update sign_count +
// last_used_at, then MINT A SESSION and return it.
//
// ------------------------------------------------------------------------------------------
// SESSION-MINT METHOD (chosen 2026-06-26; spec §8 preference-ordered option 1).
//
//   We do NOT hand the device a hand-rolled custom JWT (that would be a 1-hour token with no
//   real refresh). Instead, after verifying the passkey, the service role calls
//       auth.admin.generateLink({ type: 'magiclink', email })
//   which returns properties.hashed_token (a.k.a. token_hash). We return THAT token_hash to
//   the device, which exchanges it with the standard client call
//       supabase.auth.verifyOtp({ type: 'email', token_hash })
//   to obtain a GENUINE, refreshable GoTrue session (access_token + refresh_token that the
//   SDK persists and auto-refreshes). No email is ever sent — generateLink only GENERATES the
//   link/OTP; we never deliver it, we consume the hashed token programmatically. The email is
//   already proven by the passkey assertion, so this is not a second factor, just the GoTrue-
//   supported way to turn a server-verified identity into a first-class session.
//
//   Version-sensitivity (for tomorrow's spike): the field name on generateLink's response
//   (`properties.hashed_token`) and the verifyOtp shape (`{ type: 'email', token_hash }`) are
//   the GoTrue v2 surface as of 2026-06. If a future GoTrue exposes a direct admin
//   "create session" call, prefer it (option 1 stays, mechanism simplifies). The fallback if
//   generateLink's token shape changes is spec §8 option 2 (sign a short-lived JWT with the
//   project JWT secret) — but that loses true refresh, so only as a last resort.
// ------------------------------------------------------------------------------------------
//
// REQUEST  (POST, no auth): { assertion: AuthenticationResponseJSON }
// RESPONSE 200: { token_hash: string, type: "email" }  // device calls verifyOtp with these
// RESPONSE 400: { error } verification failed / no challenge / counter regressed.

import { verifyAuthenticationResponse } from "npm:@simplewebauthn/server@^11";
import {
  clearChallenges,
  CORS_HEADERS,
  EXPECTED_ORIGIN,
  fromByteaHex,
  json,
  RP_ID,
  serviceClient,
} from "../_shared/passkey.ts";

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: CORS_HEADERS });
  if (req.method !== "POST") return json({ error: "method not allowed" }, 405);

  let body: { assertion?: { id?: string } & Record<string, unknown> };
  try {
    body = await req.json();
  } catch {
    return json({ error: "invalid JSON body" }, 400);
  }
  const assertion = body.assertion;
  if (!assertion || typeof assertion.id !== "string") {
    return json({ error: "missing assertion" }, 400);
  }

  const svc = serviceClient();

  // Look the credential up by its (base64url) id. The assertion.id IS the credential id.
  const { data: cred, error: credErr } = await svc
    .from("webauthn_credential")
    .select("id, account_id, public_key, sign_count")
    .eq("credential_id", assertion.id)
    .maybeSingle();
  if (credErr || !cred) return json({ error: "unknown credential" }, 400);

  // Load the live authentication challenge bound to this account at login-begin.
  const { data: ch, error: chErr } = await svc
    .from("webauthn_challenge")
    .select("challenge, expires_at")
    .eq("account_id", cred.account_id)
    .eq("kind", "authentication")
    .order("created_at", { ascending: false })
    .limit(1)
    .maybeSingle();
  if (chErr || !ch) return json({ error: "no authentication challenge" }, 400);
  if (new Date(ch.expires_at).getTime() < Date.now()) {
    await clearChallenges(svc, cred.account_id, "authentication");
    return json({ error: "challenge expired" }, 400);
  }

  let verification;
  try {
    verification = await verifyAuthenticationResponse({
      // deno-lint-ignore no-explicit-any
      response: assertion as any,
      expectedChallenge: ch.challenge,
      expectedOrigin: EXPECTED_ORIGIN,
      expectedRPID: RP_ID,
      requireUserVerification: true,
      credential: {
        id: assertion.id,
        publicKey: fromByteaHex(cred.public_key as string),
        counter: Number(cred.sign_count),
      },
    });
  } catch (_e) {
    return json({ error: "assertion verification failed" }, 400);
  }

  if (!verification.verified) {
    return json({ error: "assertion not verified" }, 400);
  }

  // Clone detection: the new counter must move strictly forward UNLESS the authenticator
  // doesn't use counters (BOTH old and new are 0, common for platform passkeys). Reject if:
  //   • newCounter < oldCounter        (counter regressed — classic clone)
  //   • newCounter === 0, oldCounter > 0 (counter was reset to zero — clone that wiped state)
  // Combined: reject when counters are not both-zero AND newCounter <= oldCounter.
  const newCounter = verification.authenticationInfo.newCounter;
  const oldCounter = Number(cred.sign_count);
  if ((newCounter !== 0 || oldCounter !== 0) && newCounter <= oldCounter) {
    return json({ error: "sign counter regressed" }, 400);
  }

  // Advance the counter + stamp last_used_at. Consume the challenge (one-shot).
  const { error: updateErr } = await svc.from("webauthn_credential").update({
    sign_count: newCounter,
    last_used_at: new Date().toISOString(),
  }).eq("id", cred.id);
  if (updateErr) {
    // Non-fatal: the assertion is verified. A stale counter weakens clone detection on the
    // next login (a clone at the same counter level would pass) but does not invalidate this
    // session. Log loudly so ops can diagnose and retry the update manually if needed.
    console.error(
      `passkey-login-finish: could not advance sign_count for credential ${cred.id}: ${updateErr.message}`,
    );
  }
  await clearChallenges(svc, cred.account_id, "authentication");

  // Resolve the account email (needed to generate the magiclink token).
  const { data: userRes, error: userErr } = await svc.auth.admin.getUserById(
    cred.account_id as string,
  );
  if (userErr || !userRes?.user?.email) {
    return json({ error: "account has no email" }, 500);
  }
  const email = userRes.user.email;

  // SESSION MINT (see the header block): generate a magiclink, return its hashed_token for the
  // device to exchange via verifyOtp. No email is sent.
  const { data: linkData, error: linkErr } = await svc.auth.admin.generateLink({
    type: "magiclink",
    email,
  });
  if (linkErr || !linkData?.properties?.hashed_token) {
    return json({ error: "could not mint session" }, 500);
  }

  return json({
    token_hash: linkData.properties.hashed_token,
    type: "email",
  });
});
