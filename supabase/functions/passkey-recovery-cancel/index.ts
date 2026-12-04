// supabase/functions/passkey-recovery-cancel/index.ts
//
// passkey-recovery-cancel (ADR-0017, passkey design spec §5.4) — NOT authenticated.
//
// The token-based abort for an armed recovery cooldown — the target of the (deferred) email
// cancel link. It carries no session: the unguessable cancel_token IS the credential, so the
// legitimate owner, seeing an unexpected recovery alert, can kill it with one tap from any
// device, even signed out. verify_jwt = false in config.toml.
//
//   GET  ?token=<cancel_token>  (the email link)      -> cancel + a minimal HTML confirmation page.
//   POST { cancel_token: <cancel_token> }             -> cancel + JSON { ok: true }.
//
// An unknown / missing token returns 400 (HTML for GET, JSON for POST). The token is single-
// account-scoped (UNIQUE), so a match identifies exactly one recovery. Canceling is idempotent.
//
// RESPONSE GET  200: text/html confirmation page.       400: text/html error page.
// RESPONSE POST 200: { ok: true }.                        400: { error }.

import { type SupabaseClient } from "npm:@supabase/supabase-js@2";
import { CORS_HEADERS, json, serviceClient } from "../_shared/passkey.ts";

/** A minimal, self-contained HTML page in myClick's plain, warm voice. No external assets. */
function htmlPage(title: string, body: string, status = 200): Response {
  const page = `<!DOCTYPE html>
<html lang="en">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1">
  <title>${title} — myClick</title>
  <style>
    :root { color-scheme: light dark; }
    html, body { height: 100%; margin: 0; }
    body {
      font: 17px/1.5 -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, sans-serif;
      display: flex; align-items: center; justify-content: center;
      padding: 24px; box-sizing: border-box;
    }
    main { max-width: 30rem; text-align: center; }
    h1 { font-size: 1.5rem; font-weight: 600; margin: 0 0 0.75rem; }
    p { margin: 0; opacity: 0.85; }
  </style>
</head>
<body>
  <main>
    <h1>${title}</h1>
    <p>${body}</p>
  </main>
</body>
</html>`;
  return new Response(page, {
    status,
    headers: { ...CORS_HEADERS, "Content-Type": "text/html; charset=utf-8" },
  });
}

// Cancel the recovery matching this token. Returns true if a (not-yet-canceled) row was found.
// Idempotent: an already-canceled match still returns true (the recovery is, in fact, canceled).
// Throws if the DB update fails — the caller must not return "canceled" without confirmation.
async function cancelByToken(svc: SupabaseClient, token: string): Promise<boolean> {
  const { data: rec, error: selErr } = await svc
    .from("webauthn_recovery")
    .select("id, canceled_at")
    .eq("cancel_token", token)
    .maybeSingle();
  if (selErr) throw new Error(`cancelByToken lookup failed: ${selErr.message}`);
  if (!rec) return false;
  if (!rec.canceled_at) {
    const { error: updErr } = await svc
      .from("webauthn_recovery")
      .update({ canceled_at: new Date().toISOString() })
      .eq("id", rec.id);
    if (updErr) throw new Error(`cancelByToken update failed: ${updErr.message}`);
  }
  return true;
}

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") {
    return new Response("ok", {
      headers: { ...CORS_HEADERS, "Access-Control-Allow-Methods": "GET, POST, OPTIONS" },
    });
  }

  const svc = serviceClient();

  if (req.method === "GET") {
    const token = new URL(req.url).searchParams.get("token")?.trim() ?? "";
    if (!token) {
      return htmlPage(
        "Link not recognised",
        "This cancel link is missing its code. Open the link straight from the recovery email.",
        400,
      );
    }
    let ok: boolean;
    try {
      ok = await cancelByToken(svc, token);
    } catch {
      return htmlPage("Something went wrong", "We couldn't process your cancel request. Please try again.", 500);
    }
    if (!ok) {
      return htmlPage(
        "Link not recognised",
        "This cancel link has already been used or has expired. If you weren't expecting a recovery, your account is safe — no new passkey was added.",
        400,
      );
    }
    return htmlPage(
      "Recovery canceled",
      "If you didn't start this, your account is safe — no new passkey was added.",
    );
  }

  if (req.method === "POST") {
    let body: { cancel_token?: string };
    try {
      body = await req.json();
    } catch {
      return json({ error: "invalid JSON body" }, 400);
    }
    const token = (body.cancel_token ?? "").trim();
    if (!token) return json({ error: "missing cancel_token" }, 400);
    let ok: boolean;
    try {
      ok = await cancelByToken(svc, token);
    } catch {
      return json({ error: "cancel failed" }, 500);
    }
    if (!ok) return json({ error: "unknown token" }, 400);
    return json({ ok: true });
  }

  return json({ error: "method not allowed" }, 405);
});
