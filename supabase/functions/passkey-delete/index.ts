// supabase/functions/passkey-delete/index.ts
//
// passkey-delete (ADR-0017, passkey design spec §5.5) — AUTHENTICATED.
//
// Remove a passkey from the caller's account. The caller must be signed in (verify_jwt = true
// AND we resolve the user from the bearer JWT). The delete is scoped to BOTH account_id = caller
// AND the supplied credential_id, so a caller can only ever delete their OWN credential.
//
// Does NOT touch webauthn_account_state: the durable "this account has EVER had a passkey" marker
// must persist even when the LAST credential is removed — that is exactly what makes a later
// "all passkeys lost" state recognisable as recovery (spec §5.4). Removing every passkey leaves
// email magic-link as the only way in (the iOS UI warns before the last delete).
//
// REQUEST  (POST, Authorization: Bearer <session jwt>): { credential_id: string }
// RESPONSE 200: { ok: true, remaining: <int> }  // count of the caller's remaining credentials
// RESPONSE 400: { error } missing/invalid credential_id.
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

  let body: { credential_id?: string };
  try {
    body = await req.json();
  } catch {
    return json({ error: "invalid JSON body" }, 400);
  }
  const credentialId = (body.credential_id ?? "").trim();
  if (!credentialId) return json({ error: "missing credential_id" }, 400);

  // Delete scoped to the caller AND this credential. A non-matching id (or someone else's
  // credential) simply deletes nothing — never an error, never a cross-account reach.
  const { error: delErr } = await svc
    .from("webauthn_credential")
    .delete()
    .eq("account_id", user.id)
    .eq("credential_id", credentialId);
  if (delErr) return json({ error: "could not delete credential" }, 500);

  // Report how many the caller has left, so the UI can reflect the new state. We deliberately
  // do NOT clear webauthn_account_state even at remaining === 0 (see the header).
  const { count, error: cntErr } = await svc
    .from("webauthn_credential")
    .select("id", { count: "exact", head: true })
    .eq("account_id", user.id);
  if (cntErr) return json({ error: "lookup failed" }, 500);

  return json({ ok: true, remaining: count ?? 0 });
});
