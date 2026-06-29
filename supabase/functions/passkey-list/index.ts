// supabase/functions/passkey-list/index.ts
//
// passkey-list (ADR-0017, passkey design spec §5.5) — AUTHENTICATED.
//
// The passkey-management list. Returns the caller's registered credentials for the Settings
// "Passkeys" screen. The caller must be signed in (verify_jwt = true in config.toml AND we
// resolve the user from the bearer JWT). NEVER returns the public_key — only the metadata the
// management UI needs (label, last-used, model, transports).
//
// REQUEST  (POST, Authorization: Bearer <session jwt>): {}  (no body needed)
// RESPONSE 200: { passkeys: [{ credential_id, label, aaguid, transports, created_at, last_used_at }] }
// RESPONSE 401: { error } if no/invalid session.

import {
  CORS_HEADERS,
  json,
  serviceClient,
  userFromAuthHeader,
} from "../_shared/passkey.ts";

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: CORS_HEADERS });
  if (req.method !== "POST") return json({ error: "method not allowed" }, 405);

  const svc = serviceClient();
  const user = await userFromAuthHeader(req, svc);
  if (!user) return json({ error: "not authenticated" }, 401);

  // Deliberately NOT selecting public_key — it is verification-only key material and never
  // leaves the server. The management UI only needs the human-readable metadata.
  const { data, error } = await svc
    .from("webauthn_credential")
    .select("credential_id, label, aaguid, transports, created_at, last_used_at")
    .eq("account_id", user.id)
    .order("created_at", { ascending: true });
  if (error) return json({ error: "lookup failed" }, 500);

  return json({ passkeys: data ?? [] });
});
