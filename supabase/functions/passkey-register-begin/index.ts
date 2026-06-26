// supabase/functions/passkey-register-begin/index.ts
//
// passkey-register-begin (ADR-0017, passkey design spec §5.2) — AUTHENTICATED.
//
// Step 1 of registering a new passkey onto an EXISTING session. The caller must already
// be signed in (verify_jwt = true in config.toml AND we resolve the user from the bearer
// JWT). Generates WebAuthn registration options (userID = account UUID bytes, userName =
// email), stores the challenge row (kind=registration) with a short TTL, and returns the
// options JSON the device feeds to ASAuthorizationPlatformPublicKeyCredentialProvider.
//
// REQUEST  (POST, Authorization: Bearer <session jwt>): {}  (no body needed)
// RESPONSE 200: PublicKeyCredentialCreationOptionsJSON (the @simplewebauthn options object,
//               with `challenge`, `user.id`, `rp`, `pubKeyCredParams`, `excludeCredentials`, ...).
// RESPONSE 401: { error } if no/invalid session.

import { generateRegistrationOptions } from "npm:@simplewebauthn/server@^11";
import {
  CHALLENGE_TTL_MS,
  clearChallenges,
  CORS_HEADERS,
  json,
  RP_ID,
  RP_NAME,
  serviceClient,
  userFromAuthHeader,
  uuidToBytes,
} from "../_shared/passkey.ts";

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: CORS_HEADERS });
  if (req.method !== "POST") return json({ error: "method not allowed" }, 405);

  const svc = serviceClient();
  const user = await userFromAuthHeader(req, svc);
  if (!user) return json({ error: "not authenticated" }, 401);

  // Exclude already-registered credentials so the platform won't re-enrol the same one.
  const { data: existing, error: exErr } = await svc
    .from("webauthn_credential")
    .select("credential_id, transports")
    .eq("account_id", user.id);
  if (exErr) return json({ error: "lookup failed" }, 500);

  const options = await generateRegistrationOptions({
    rpName: RP_NAME,
    rpID: RP_ID,
    // The WebAuthn user handle is the opaque account UUID bytes — never the email (spec §2.1).
    userID: uuidToBytes(user.id),
    userName: user.email ?? user.id,
    attestationType: "none",
    excludeCredentials: (existing ?? []).map((c) => ({
      id: c.credential_id,
      transports: (c.transports ?? undefined) as
        | ("internal" | "hybrid" | "usb" | "nfc" | "ble")[]
        | undefined,
    })),
    authenticatorSelection: {
      residentKey: "preferred",
      userVerification: "required",
    },
  });

  // Persist the challenge (one live registration challenge per account at a time).
  await clearChallenges(svc, user.id, "registration");
  const { error: insErr } = await svc.from("webauthn_challenge").insert({
    account_id: user.id,
    challenge: options.challenge, // already base64url from the library
    kind: "registration",
    expires_at: new Date(Date.now() + CHALLENGE_TTL_MS).toISOString(),
  });
  if (insErr) return json({ error: "could not store challenge" }, 500);

  return json(options);
});
