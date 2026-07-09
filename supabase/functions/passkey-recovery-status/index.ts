// supabase/functions/passkey-recovery-status/index.ts
//
// passkey-recovery-status (ADR-0017, passkey design spec §5.4) — AUTHENTICATED.
//
// The in-app side of the recovery cooldown. The caller must be signed in (verify_jwt = true AND
// we resolve the user from the bearer JWT — this is the magic-link session that armed the
// recovery). Two methods:
//
//   GET  -> the caller's current recovery state, derived from their latest NON-EXPIRED recovery
//           row. Lets the set-up-passkey screen show "you can add a passkey after <time>" with a
//           cancel affordance.
//   POST { action: "cancel" } -> self-cancel: stamp canceled_at on the caller's active recovery
//           row (the in-app equivalent of tapping the email cancel link).
//
// REQUEST  GET  (Authorization: Bearer <session jwt>)
// RESPONSE 200: { state: "none" | "cooldown" | "canceled", available_at?: ISO }
//
// REQUEST  POST (Authorization: Bearer <session jwt>): { action: "cancel" }
// RESPONSE 200: { ok: true }
// RESPONSE 400: { error } unknown action.
// RESPONSE 401: { error } if no/invalid session.

import {
  CORS_HEADERS,
  json,
  serviceClient,
  userFromAuthHeader,
} from "../_shared/passkey.ts";

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") {
    // This endpoint accepts both GET and POST — override the shared CORS headers which only
    // list POST so that cross-origin GET preflights (e.g. from the set-up-passkey screen
    // checking recovery state) are not rejected by the browser.
    return new Response("ok", {
      headers: { ...CORS_HEADERS, "Access-Control-Allow-Methods": "GET, POST, OPTIONS" },
    });
  }

  const svc = serviceClient();
  const user = await userFromAuthHeader(req, svc);
  if (!user) return json({ error: "not authenticated" }, 401);

  // The latest recovery row for the account (most recent arm).
  async function latestRecovery() {
    const { data } = await svc
      .from("webauthn_recovery")
      .select("id, expires_at, canceled_at")
      .eq("account_id", user!.id)
      .order("armed_at", { ascending: false })
      .limit(1)
      .maybeSingle();
    return data as
      | { id: string; expires_at: string; canceled_at: string | null }
      | null;
  }

  if (req.method === "GET") {
    const rec = await latestRecovery();
    const now = Date.now();
    // Only a NON-EXPIRED row is "active". Anything elapsed reads as "none".
    if (!rec || new Date(rec.expires_at).getTime() <= now) {
      return json({ state: "none" });
    }
    if (rec.canceled_at) {
      return json({ state: "canceled", available_at: rec.expires_at });
    }
    return json({ state: "cooldown", available_at: rec.expires_at });
  }

  if (req.method === "POST") {
    let body: { action?: string };
    try {
      body = await req.json();
    } catch {
      return json({ error: "invalid JSON body" }, 400);
    }
    if (body.action !== "cancel") return json({ error: "unknown action" }, 400);

    const rec = await latestRecovery();
    // Idempotent: with no active row (or one already canceled) there is simply nothing to do.
    if (rec && !rec.canceled_at) {
      await svc
        .from("webauthn_recovery")
        .update({ canceled_at: new Date().toISOString() })
        .eq("id", rec.id);
    }
    return json({ ok: true });
  }

  return json({ error: "method not allowed" }, 405);
});
