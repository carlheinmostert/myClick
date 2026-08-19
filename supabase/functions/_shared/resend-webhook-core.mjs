// A48 — every pure decision the Resend delivery webhook makes.
//
// Same split as email-core.mjs and app-notifications-core.mjs: the signature check, the
// replay window and the payload reading live here where `node --test` can reach them, and
// resend-delivery-events/index.ts is the thin layer holding the network boundary and the
// two secrets. The crypto is WebCrypto, which Node and Deno both expose as
// globalThis.crypto.subtle, so the verification that runs in production is the one the
// tests run -- not a re-implementation that agrees with it today.
//
// ===========================================================================
// WHAT THIS ENDPOINT IS FOR, ESTABLISHED BY PROBE AND NOT BY ASSUMPTION (2026-08-19)
// ===========================================================================
// Against the live Resend account, before any of this was designed:
//
//   POST /emails answers `{ "id": "<uuid>" }` and nothing else.
//   email.bounced carries data.email_id -- THE SAME UUID -- plus data.to[] and a
//   data.bounce of { type, subType, message }, where type is 'Permanent' or 'Transient'.
//   email.delivered carries the same identifiers without the bounce object.
//   ZERO webhooks were configured. This is greenfield, not a broken pipe.
//
// So data.email_id is the only join back to an invitation, which is why the send path now
// stores it (see readResendMessageId in email-core.mjs) and why this file treats a payload
// without one as unusable rather than guessing from the address.
//
// ===========================================================================
// THE SIGNATURE IS THE WHOLE SECURITY MODEL, AND IT IS NOT OPTIONAL
// ===========================================================================
// This endpoint cannot require a bearer secret the way the dispatchers do: Resend chooses
// what it sends, and it sends Svix headers. Unverified, ANY caller who learned the URL
// could post a bounce for any message id -- writing an audit row a school reads as fact and
// putting "not delivered" on a healthy invitation. So an unverified request is refused
// before the body is looked at, and a MISSING SECRET is a 500 rather than a skipped check:
// a verification that silently turns itself off when unconfigured is the no-silent-fallback
// failure this codebase refuses, and it would do it at exactly the moment the endpoint is
// newest and least watched.
//
// Svix's scheme, which Resend uses unchanged:
//   signed content = `${svix-id}.${svix-timestamp}.${raw body}`
//   signature      = base64(HMAC-SHA256(base64decode(secret without 'whsec_'), content))
//   svix-signature = a SPACE-SEPARATED list of `v1,<sig>` -- more than one during a
//                    secret rotation, and any match is a pass.
//
// THE RAW BODY, BYTE FOR BYTE. Re-serialising parsed JSON changes key order and spacing
// and breaks the HMAC for reasons that look nothing like a signature problem, so index.ts
// reads req.text() once and hands the same string to both the check and the parse.

// Five minutes each way, which is Svix's own documented tolerance. It is what stops a
// signed request captured off the wire being replayed indefinitely; the signature alone
// would accept it forever.
export const SVIX_TIMESTAMP_TOLERANCE_SECONDS = 300;

export class WebhookVerificationError extends Error {
  constructor(message) {
    super(message);
    this.name = "WebhookVerificationError";
  }
}

// Accepts the `whsec_`-prefixed form Resend shows in its dashboard and the bare base64 the
// same secret is sometimes pasted as. Anything else fails loud here rather than producing
// a key that silently never matches -- which would look exactly like an attacker probing
// the endpoint, and would send whoever is debugging it to entirely the wrong question.
export function decodeSvixSecret(secret) {
  if (typeof secret !== "string" || secret.trim().length === 0) {
    throw new WebhookVerificationError(
      "resend webhook: RESEND_WEBHOOK_SECRET is not set, and the signature check is the only thing standing between this endpoint and a forged bounce",
    );
  }
  const base64 = secret.trim().startsWith("whsec_") ? secret.trim().slice(6) : secret.trim();
  let bytes;
  try {
    bytes = base64ToBytes(base64);
  } catch {
    throw new WebhookVerificationError(
      "resend webhook: RESEND_WEBHOOK_SECRET is not valid base64 (expected the whsec_... value from the Resend dashboard)",
    );
  }
  if (bytes.length === 0) {
    throw new WebhookVerificationError("resend webhook: RESEND_WEBHOOK_SECRET decoded to nothing");
  }
  return bytes;
}

function base64ToBytes(value) {
  const binary = atob(value);
  const bytes = new Uint8Array(binary.length);
  for (let i = 0; i < binary.length; i += 1) bytes[i] = binary.charCodeAt(i);
  return bytes;
}

function bytesToBase64(bytes) {
  let binary = "";
  for (const byte of bytes) binary += String.fromCharCode(byte);
  return btoa(binary);
}

export function svixSignedContent(svixId, svixTimestamp, rawBody) {
  return `${svixId}.${svixTimestamp}.${rawBody}`;
}

// The header may carry several versioned signatures during a rotation. Anything that is
// not a `v1` entry is ignored rather than rejected: a future `v2` alongside a v1 we can
// still check is not a reason to refuse a legitimate delivery.
export function parseSvixSignatureHeader(header) {
  if (typeof header !== "string") return [];
  return header
    .split(" ")
    .map((part) => part.trim())
    .filter((part) => part.startsWith("v1,"))
    .map((part) => part.slice(3))
    .filter((part) => part.length > 0);
}

// Length-independent, and constant-time across equal-length inputs. A byte-by-byte early
// return would leak how much of a forged signature was right, one request at a time.
export function timingSafeEqualStrings(a, b) {
  const left = String(a);
  const right = String(b);
  let diff = left.length ^ right.length;
  const max = Math.max(left.length, right.length);
  for (let i = 0; i < max; i += 1) {
    diff |= left.charCodeAt(i % (left.length || 1)) ^ right.charCodeAt(i % (right.length || 1));
  }
  return diff === 0;
}

export async function computeSvixSignature(secretBytes, signedContent) {
  const key = await crypto.subtle.importKey(
    "raw",
    secretBytes,
    { name: "HMAC", hash: "SHA-256" },
    false,
    ["sign"],
  );
  const mac = await crypto.subtle.sign("HMAC", key, new TextEncoder().encode(signedContent));
  return bytesToBase64(new Uint8Array(mac));
}

export function svixTimestampIsFresh(
  svixTimestamp,
  nowMs,
  toleranceSeconds = SVIX_TIMESTAMP_TOLERANCE_SECONDS,
) {
  const seconds = Number(svixTimestamp);
  if (!Number.isFinite(seconds)) return false;
  const driftSeconds = Math.abs(nowMs / 1000 - seconds);
  return driftSeconds <= toleranceSeconds;
}

/**
 * Throws WebhookVerificationError on any failure, and returns nothing on success. There is
 * deliberately no boolean return: a caller that forgets to check a boolean ships an open
 * endpoint, and a caller that forgets to catch this ships a 500.
 */
export async function verifySvixSignature({ secret, headers, rawBody, nowMs }) {
  const secretBytes = decodeSvixSecret(secret);
  const svixId = headers["svix-id"];
  const svixTimestamp = headers["svix-timestamp"];
  const svixSignature = headers["svix-signature"];

  if (!svixId || !svixTimestamp || !svixSignature) {
    throw new WebhookVerificationError("resend webhook: missing svix-id / svix-timestamp / svix-signature");
  }
  if (!svixTimestampIsFresh(svixTimestamp, nowMs)) {
    throw new WebhookVerificationError(
      `resend webhook: svix-timestamp is outside the ${SVIX_TIMESTAMP_TOLERANCE_SECONDS}s replay window`,
    );
  }

  const offered = parseSvixSignatureHeader(svixSignature);
  if (offered.length === 0) {
    throw new WebhookVerificationError("resend webhook: svix-signature carried no v1 signature");
  }

  const expected = await computeSvixSignature(
    secretBytes,
    svixSignedContent(svixId, svixTimestamp, rawBody),
  );
  for (const candidate of offered) {
    if (timingSafeEqualStrings(candidate, expected)) return;
  }
  throw new WebhookVerificationError("resend webhook: no offered signature matched");
}

// The two event types this endpoint acts on. Resend sends a good deal more --
// email.sent, email.opened, email.clicked, email.complained, email.delivery_delayed --
// and every one of them is a well-formed event we simply have nothing to do with.
export const HANDLED_EVENT_TYPES = Object.freeze(["email.bounced", "email.delivered"]);

// Resend words bounce.type as 'Permanent' / 'Transient'. We lowercase, because every other
// closed vocabulary in this schema is lowercase and a reader should not have to remember
// which one borrowed a vendor's capitalisation. Anything else becomes 'unknown', which is a
// real arm and not a fallback: a bounce whose type Resend has not named is still a bounce,
// and losing the fact to protect the vocabulary would be the wrong trade.
export function normaliseBounceKind(value) {
  const word = typeof value === "string" ? value.trim().toLowerCase() : "";
  if (word === "permanent" || word === "transient") return word;
  return "unknown";
}

/**
 * -> { event, providerMessageId, bounceKind, bounceDetail } for an event worth recording,
 *    or null for one this endpoint does not act on.
 *
 * NULL IS "not ours", NOT "malformed". The caller answers 200 to both, and for the same
 * reason: Resend retries any non-2xx and eventually disables an endpoint that keeps
 * failing, so refusing an email.opened would eventually take the bounces we DO care about
 * down with it. The caller counts what it skipped so a summary can still show it.
 */
export function parseDeliveryEvent(payload) {
  if (!payload || typeof payload !== "object") return null;
  const type = payload.type;
  if (!HANDLED_EVENT_TYPES.includes(type)) return null;

  const data = payload.data;
  if (!data || typeof data !== "object") return null;

  const providerMessageId = typeof data.email_id === "string" ? data.email_id.trim() : "";
  // Without the id there is nothing to join to. data.to is deliberately NOT a fallback:
  // an address is not unique on organisation_invitation -- one Organisation may invite it
  // twice and two Organisations may invite it independently -- so an address match would
  // silently stamp a bounce onto the wrong school's invitation.
  if (!providerMessageId) return null;

  if (type === "email.delivered") {
    return { event: "delivered", providerMessageId, bounceKind: null, bounceDetail: null };
  }

  const bounce = data.bounce && typeof data.bounce === "object" ? data.bounce : {};
  const detail = typeof bounce.message === "string" ? bounce.message.trim() : "";
  return {
    event: "bounced",
    providerMessageId,
    bounceKind: normaliseBounceKind(bounce.type),
    bounceDetail: detail.length > 0 ? detail : null,
  };
}
