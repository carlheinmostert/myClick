// supabase/functions/_shared/passkey.ts
//
// Shared helpers for the four passkey edge functions (ADR-0017, passkey design spec
// §4 / §6). One place for: the relying-party (RP) config, the service-role Supabase
// client factory, base64url <-> bytea helpers, CORS, and JSON responses.
//
// RP config is LOCKED (spec §4): the RP ID is the forever domain `myclick.camera` and
// must stay stable for the life of every credential, regardless of which domain
// marketing later fronts on. expectedOrigin is the https origin the app's associated
// domain points at.

import { createClient, type SupabaseClient } from "npm:@supabase/supabase-js@2";

export type { SupabaseClient };

// --- Relying-party configuration (spec §4, locked 2026-06-26) -------------------------

/** The WebAuthn relying-party id — the forever passkey domain. NEVER change this: it is
 *  baked into every issued credential and changing it invalidates them all. */
export const RP_ID = "myclick.camera";

/** Human-readable RP name shown in the platform passkey UI. */
export const RP_NAME = "myClick";

/** The origin(s) the assertion/attestation must have come from. The iOS associated-domain
 *  (`webcredentials:myclick.camera`) makes the app present this origin. */
export const EXPECTED_ORIGIN = ["https://myclick.camera"];

/** Challenge time-to-live. Short by design — a ceremony completes in seconds. */
export const CHALLENGE_TTL_MS = 5 * 60 * 1000; // 5 minutes

// --- Recovery cooldown (spec §5.4 / §12, resolved 2026-06-26: 6 hours) ----------------

/** The lost-all-passkeys recovery cooldown, in SECONDS. A magic-link-verified register-begin
 *  ARMS the cooldown; a new passkey may only be issued once it has elapsed (and the recovery
 *  wasn't canceled). Overridable per-environment via RECOVERY_COOLDOWN_SECONDS so staging can
 *  test the elapsed-cooldown path with a short window; default 21600 (6 hours). */
export function recoveryCooldownSeconds(): number {
  const raw = Deno.env.get("RECOVERY_COOLDOWN_SECONDS") ?? "21600"; // 6h default
  const n = parseInt(raw, 10);
  // Fail safe (not loud): a malformed env value falls back to the secure 6h default rather
  // than to 0 (which would defeat the whole cooldown). A 0 / NaN window is never honoured.
  return Number.isFinite(n) && n > 0 ? n : 21600;
}

/** A fresh, unguessable cancel token for an armed recovery — carried in the (deferred) email
 *  cancel link and matched by passkey-recovery-cancel. 32 random bytes, base64url. */
export function randomCancelToken(): string {
  const bytes = new Uint8Array(32);
  crypto.getRandomValues(bytes);
  return toBase64url(bytes);
}

// --- Supabase service-role client -----------------------------------------------------

/** A service-role Supabase client. It BYPASSES RLS, which is exactly why the deny-all
 *  webauthn_* tables (migration 0037) are reachable only from these functions. Never
 *  expose this client or its key to the device. */
export function serviceClient(): SupabaseClient {
  const url = Deno.env.get("SUPABASE_URL");
  const serviceKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
  if (!url || !serviceKey) {
    // Fail loud: a misconfigured function must not silently fall back to a weaker client.
    throw new Error("passkey: missing SUPABASE_URL / SUPABASE_SERVICE_ROLE_KEY in env");
  }
  return createClient(url, serviceKey, {
    auth: { autoRefreshToken: false, persistSession: false },
  });
}

// --- base64url helpers ----------------------------------------------------------------
//
// WebAuthn wire fields (challenge, credential id, attestation/assertion blobs) are
// base64url with no padding. Postgres `bytea` round-trips through the JS client as a
// `\x...` hex string on read and accepts a hex string on write, but we keep the public
// key as base64url end to end and only convert at the table boundary.

/** Encode bytes to base64url (no padding). */
export function toBase64url(bytes: Uint8Array): string {
  let bin = "";
  for (const b of bytes) bin += String.fromCharCode(b);
  return btoa(bin).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/g, "");
}

/** Decode a base64url (no padding) string to bytes. Throws on malformed input. */
export function fromBase64url(s: string): Uint8Array {
  const b64 = s.replace(/-/g, "+").replace(/_/g, "/").padEnd(
    s.length + (4 - (s.length % 4)) % 4,
    "=",
  );
  const bin = atob(b64);
  const out = new Uint8Array(bin.length);
  for (let i = 0; i < bin.length; i++) out[i] = bin.charCodeAt(i);
  return out;
}

/** Encode bytes as the Postgres bytea hex-literal the JS client writes back as bytea. */
export function toByteaHex(bytes: Uint8Array): string {
  let hex = "\\x";
  for (const b of bytes) hex += b.toString(16).padStart(2, "0");
  return hex;
}

/** Decode a Postgres bytea value (the `\x..` hex string the JS client returns) to bytes. */
export function fromByteaHex(hex: string): Uint8Array {
  const h = hex.startsWith("\\x") ? hex.slice(2) : hex;
  const out = new Uint8Array(h.length / 2);
  for (let i = 0; i < out.length; i++) out[i] = parseInt(h.slice(i * 2, i * 2 + 2), 16);
  return out;
}

/** The 16 raw bytes of an account UUID (canonical 8-4-4-4-12 hex). Used as the opaque,
 *  non-PII WebAuthn user handle (spec §2.1) — never the email. */
export function uuidToBytes(uuid: string): Uint8Array {
  const hex = uuid.replace(/-/g, "");
  const bytes = new Uint8Array(16);
  for (let i = 0; i < 16; i++) bytes[i] = parseInt(hex.slice(i * 2, i * 2 + 2), 16);
  return bytes;
}

// --- HTTP helpers ---------------------------------------------------------------------

export const CORS_HEADERS: Record<string, string> = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers":
    "authorization, x-client-info, apikey, content-type",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};

/** JSON response with CORS headers. */
export function json(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { ...CORS_HEADERS, "Content-Type": "application/json" },
  });
}

/** Resolve the calling user from the request's bearer JWT using the service client.
 *  Used by the authenticated register-* functions. Returns null if absent/invalid. */
export async function userFromAuthHeader(
  req: Request,
  svc: SupabaseClient,
): Promise<{ id: string; email: string | null } | null> {
  const authHeader = req.headers.get("Authorization");
  if (!authHeader) return null;
  const token = authHeader.replace(/^Bearer\s+/i, "");
  const { data, error } = await svc.auth.getUser(token);
  if (error || !data?.user) return null;
  return { id: data.user.id, email: data.user.email ?? null };
}

/** Delete every challenge row for an account of a given kind. Called at begin time (to
 *  drop a stale challenge before writing a fresh one) and at finish time (to make the
 *  consumed challenge strictly one-shot). */
export async function clearChallenges(
  svc: SupabaseClient,
  accountId: string,
  kind: "registration" | "authentication",
): Promise<void> {
  await svc.from("webauthn_challenge").delete().eq("account_id", accountId).eq(
    "kind",
    kind,
  );
}

/** Load and validate the most-recent live challenge for an account.
 *  Returns `{ challenge: string }` on success, or a ready-to-return `Response` on failure
 *  (no challenge row, DB error, or expired challenge). Expired challenges are cleared.
 *
 *  Callers use the discriminant pattern:
 *    const ch = await loadChallenge(svc, accountId, "registration");
 *    if (ch instanceof Response) return ch;
 *    // ch.challenge is the base64url challenge string
 */
export async function loadChallenge(
  svc: SupabaseClient,
  accountId: string,
  kind: "registration" | "authentication",
): Promise<{ challenge: string } | Response> {
  const { data: ch, error: chErr } = await svc
    .from("webauthn_challenge")
    .select("challenge, expires_at")
    .eq("account_id", accountId)
    .eq("kind", kind)
    .order("created_at", { ascending: false })
    .limit(1)
    .maybeSingle();
  if (chErr || !ch) return json({ error: `no ${kind} challenge` }, 400);
  if (new Date(ch.expires_at).getTime() < Date.now()) {
    await clearChallenges(svc, accountId, kind);
    return json({ error: "challenge expired" }, 400);
  }
  return { challenge: ch.challenge };
}
