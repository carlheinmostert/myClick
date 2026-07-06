// supabase/functions/passkey-login-begin/index.ts
//
// passkey-login-begin (ADR-0017, passkey design spec §5.3) — NOT authenticated.
//
// Step 1 of passkey login. The device is signed OUT (verify_jwt = false in config.toml).
// Input is an email; we resolve it to an account SERVER-SIDE (with the service role —
// never trusting a client-supplied account id), generate authentication options with
// allowCredentials built from that account's stored credentials, store the challenge
// (kind=authentication, account_id = the resolved account), and return the options.
//
// PRIVACY NOTE: to avoid leaking which emails have accounts, an unknown email still returns
// a well-formed options object (empty allowCredentials). The ceremony then simply can't be
// completed at finish (no matching credential), which is indistinguishable from a wrong key.
//
// REQUEST  (POST, no auth): { email: string }
// RESPONSE 200: PublicKeyCredentialRequestOptionsJSON (`challenge`, `allowCredentials`, `rpId`, ...).
// RESPONSE 400: { error } missing/invalid email.

import { generateAuthenticationOptions } from "npm:@simplewebauthn/server@^11";
import {
  CHALLENGE_TTL_MS,
  clearChallenges,
  CORS_HEADERS,
  json,
  RP_ID,
  serviceClient,
} from "../_shared/passkey.ts";

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: CORS_HEADERS });
  if (req.method !== "POST") return json({ error: "method not allowed" }, 405);

  let body: { email?: string };
  try {
    body = await req.json();
  } catch {
    return json({ error: "invalid JSON body" }, 400);
  }
  const email = (body.email ?? "").trim().toLowerCase();
  if (!email) return json({ error: "missing email" }, 400);

  const svc = serviceClient();

  // Resolve email -> account id server-side via the get_account_id_by_email RPC (#521): a
  // single case-insensitive indexed lookup on auth.users. This replaces the old
  // admin.listUsers scan, which was hard-capped at 10,000 accounts and silently failed to
  // find anyone sorting beyond that. A NULL result is an expected "no such account" (we fall
  // closed and return options with no challenge). A genuine RPC error fails loud (no silent
  // fallback): we cannot tell "unknown email" from "lookup broken", so we do not pretend the
  // email is unknown — we surface a 500.
  let accountId: string | null;
  {
    const { data, error } = await svc.rpc("get_account_id_by_email", {
      p_email: email,
    });
    if (error) return json({ error: "could not resolve account" }, 500);
    accountId = (data as string | null) ?? null;
  }

  // Build allowCredentials from the account's stored credentials (empty for an unknown email).
  let allow: { id: string; transports?: string[] }[] = [];
  if (accountId) {
    const { data: creds } = await svc
      .from("webauthn_credential")
      .select("credential_id, transports")
      .eq("account_id", accountId);
    allow = (creds ?? []).map((c) => ({
      id: c.credential_id,
      transports: c.transports ?? undefined,
    }));
  }

  const options = await generateAuthenticationOptions({
    rpID: RP_ID,
    userVerification: "required",
    // deno-lint-ignore no-explicit-any
    allowCredentials: allow as any,
  });

  // Store the challenge only when we have a real account to bind it to. An unknown email
  // returns options but writes no challenge (so finish has nothing to match — fail-closed).
  if (accountId) {
    await clearChallenges(svc, accountId, "authentication");
    const { error: insErr } = await svc.from("webauthn_challenge").insert({
      account_id: accountId,
      challenge: options.challenge,
      kind: "authentication",
      expires_at: new Date(Date.now() + CHALLENGE_TTL_MS).toISOString(),
    });
    if (insErr) return json({ error: "could not store challenge" }, 500);
  }

  return json(options);
});
