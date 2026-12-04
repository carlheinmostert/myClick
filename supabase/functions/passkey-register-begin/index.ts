// supabase/functions/passkey-register-begin/index.ts
//
// passkey-register-begin (ADR-0017, passkey design spec §5.2 + §5.4) — AUTHENTICATED.
//
// Step 1 of registering a new passkey onto an EXISTING session. The caller must already
// be signed in (verify_jwt = true in config.toml AND we resolve the user from the bearer
// JWT). Generates WebAuthn registration options (userID = account UUID bytes, userName =
// email), stores the challenge row (kind=registration) with a short TTL, and returns the
// options JSON the device feeds to ASAuthorizationPlatformPublicKeyCredentialProvider.
//
// RECOVERY GATE (Slice D, spec §5.4). Before generating options, we check whether this is a
// "lost all passkeys" recovery rather than ordinary enrolment, and if so enforce the cooldown:
//   * current        = the caller's current credential count.
//   * everBootstrapped = a webauthn_account_state row exists (the durable "this account has
//                        EVER had a passkey" marker — never cleared by credential deletion).
//   Decision:
//   - current > 0  OR  !everBootstrapped  -> NORMAL. Adding another passkey, OR a brand-new
//     account enrolling its FIRST passkey (no marker yet) -> no cooldown. Proceed as before.
//   - current == 0 AND everBootstrapped   -> RECOVERY. The account had passkeys and lost them
//     all; a fresh magic-link session reached here. Gate behind the cooldown (default 6h):
//       * canceled + still fresh        -> 403 recovery_canceled (the owner aborted it).
//       * armed, cooldown not elapsed   -> 425 recovery_cooldown { available_at }.
//       * armed, cooldown elapsed       -> ALLOW (issue the passkey; finish clears the row).
//       * no row                        -> ARM (insert a recovery row), then 425 recovery_cooldown.
//   The notify-all-devices email/push on arming is DEFERRED (see the TODO at the arm branch).
//
// REQUEST  (POST, Authorization: Bearer <session jwt>): {}  (no body needed)
// RESPONSE 200: PublicKeyCredentialCreationOptionsJSON (the @simplewebauthn options object,
//               with `challenge`, `user.id`, `rp`, `pubKeyCredParams`, `excludeCredentials`, ...).
// RESPONSE 401: { error } if no/invalid session.
// RESPONSE 403: { error: "recovery_canceled" } the armed recovery was canceled (still fresh).
// RESPONSE 425: { error: "recovery_cooldown", available_at } cooldown armed / still running.

import { generateRegistrationOptions } from "npm:@simplewebauthn/server@^11";
import { type SupabaseClient } from "npm:@supabase/supabase-js@2";
import {
  CHALLENGE_TTL_MS,
  clearChallenges,
  CORS_HEADERS,
  json,
  randomCancelToken,
  recoveryCooldownSeconds,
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

  // --- Recovery gate (spec §5.4) ------------------------------------------------------
  // Count current credentials and read the durable ever-bootstrapped marker.
  const { count: current, error: cntErr } = await svc
    .from("webauthn_credential")
    .select("id", { count: "exact", head: true })
    .eq("account_id", user.id);
  if (cntErr) return json({ error: "lookup failed" }, 500);

  const { data: stateRow, error: stateErr } = await svc
    .from("webauthn_account_state")
    .select("account_id")
    .eq("account_id", user.id)
    .maybeSingle();
  if (stateErr) return json({ error: "lookup failed" }, 500);
  const everBootstrapped = stateRow != null;

  if ((current ?? 0) === 0 && everBootstrapped) {
    // RECOVERY MODE. The account lost all its passkeys; gate a new one behind the cooldown.
    const now = Date.now();

    // The latest recovery row for this account (most recent arm).
    const { data: rec, error: recErr } = await svc
      .from("webauthn_recovery")
      .select("id, expires_at, canceled_at, cancel_token")
      .eq("account_id", user.id)
      .order("armed_at", { ascending: false })
      .limit(1)
      .maybeSingle();
    if (recErr) return json({ error: "lookup failed" }, 500);

    if (rec) {
      const expiresMs = new Date(rec.expires_at).getTime();
      const isFresh = now < expiresMs;
      if (rec.canceled_at && isFresh) {
        // The owner aborted this recovery and it hasn't expired — keep it blocked. They must
        // wait it out (or it can be re-armed only after it expires), so a cancel can't be
        // trivially walked around by immediately retrying.
        return json({ error: "recovery_canceled" }, 403);
      }
      if (!rec.canceled_at && isFresh) {
        // Armed, cooldown still running — tell the device when it unlocks.
        return json(
          { error: "recovery_cooldown", available_at: rec.expires_at },
          425,
        );
      }
      if (!rec.canceled_at && !isFresh) {
        // Armed and ELAPSED — fall through to issue the passkey. register-finish deletes the
        // recovery row on success. (A canceled+expired row falls through to a fresh ARM below.)
      } else {
        // Canceled + expired: treat as no active recovery -> arm a fresh one.
        try {
          await armRecovery(svc, user.id, now);
        } catch {
          return json({ error: "could not arm recovery" }, 500);
        }
        const availableAt = new Date(now + recoveryCooldownSeconds() * 1000).toISOString();
        return json({ error: "recovery_cooldown", available_at: availableAt }, 425);
      }
    } else {
      // No recovery row yet — ARM one and make the caller wait out the cooldown.
      try {
        await armRecovery(svc, user.id, now);
      } catch {
        return json({ error: "could not arm recovery" }, 500);
      }
      const availableAt = new Date(now + recoveryCooldownSeconds() * 1000).toISOString();
      return json({ error: "recovery_cooldown", available_at: availableAt }, 425);
    }
  }
  // else NORMAL: current > 0 (adding another passkey) OR !everBootstrapped (first-ever
  // enrolment on a brand-new account) -> no cooldown. Proceed exactly as before.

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

// Arm a fresh recovery cooldown for an account (spec §5.4). Clears any prior rows (one active
// record per account) and inserts a new one with a fresh unguessable cancel_token, expiring
// after RECOVERY_COOLDOWN_SECONDS. The notify-all-devices email/push is DEFERRED.
async function armRecovery(svc: SupabaseClient, accountId: string, nowMs: number): Promise<void> {
  // One active record per account: drop any earlier recovery rows before arming a new one.
  // A delete failure is non-fatal (the insert's unique constraint will catch duplicates).
  await svc.from("webauthn_recovery").delete().eq("account_id", accountId);

  const cancelToken = randomCancelToken();
  const expiresAt = new Date(nowMs + recoveryCooldownSeconds() * 1000).toISOString();
  const { error: insErr } = await svc.from("webauthn_recovery").insert({
    account_id: accountId,
    armed_at: new Date(nowMs).toISOString(),
    expires_at: expiresAt,
    cancel_token: cancelToken,
  });
  if (insErr) {
    // If the insert failed the cooldown was never persisted — throw so the caller returns 500
    // rather than 425 with a calculated available_at that references a non-existent row.
    throw new Error(`armRecovery insert failed: ${insErr.message}`);
  }

  // TODO(notify): deliver recovery alert (email/APNs) with cancel link
  // <FUNCTIONS_URL>/passkey-recovery-cancel?token=<cancel_token> once a provider is wired
  // (Carl gate). Cooldown + cancel endpoint are already in place.
  const functionsUrl = Deno.env.get("SUPABASE_URL") ?? "<FUNCTIONS_URL>";
  console.log(
    `passkey-recovery armed for account ${accountId}; cancel link: ${functionsUrl}/functions/v1/passkey-recovery-cancel?token=${cancelToken} (DEFERRED: no email/push sent — TODO(notify))`,
  );
}
