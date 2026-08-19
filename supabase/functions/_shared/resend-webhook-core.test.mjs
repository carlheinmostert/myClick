// A48 — the Resend delivery webhook's pure half.
//
// The signature tests build their expected value with node:crypto's HMAC rather than with
// the WebCrypto path the module itself uses, so a mistake inside computeSvixSignature
// cannot agree with itself and pass. That is the whole point of testing crypto twice.

import test from "node:test";
import assert from "node:assert/strict";
import { createHmac } from "node:crypto";

import {
  computeSvixSignature,
  decodeSvixSecret,
  HANDLED_EVENT_TYPES,
  normaliseBounceKind,
  parseDeliveryEvent,
  parseSvixSignatureHeader,
  svixSignedContent,
  svixTimestampIsFresh,
  SVIX_TIMESTAMP_TOLERANCE_SECONDS,
  timingSafeEqualStrings,
  verifySvixSignature,
  WebhookVerificationError,
} from "./resend-webhook-core.mjs";

const SECRET_BYTES = Buffer.from("a-test-signing-secret-32-bytes!!");
const SECRET = `whsec_${SECRET_BYTES.toString("base64")}`;

// An INDEPENDENT implementation of Svix's scheme, from the spec rather than from the
// module under test.
function signIndependently(secret, svixId, svixTimestamp, rawBody) {
  const key = Buffer.from(secret.replace(/^whsec_/, ""), "base64");
  return createHmac("sha256", key)
    .update(`${svixId}.${svixTimestamp}.${rawBody}`)
    .digest("base64");
}

// The bounce payload EXACTLY as Resend documents it, kept verbatim so a change to their
// shape shows up here as a failing test rather than as a silently unrecorded bounce.
const BOUNCED_PAYLOAD = {
  type: "email.bounced",
  created_at: "2026-11-22T23:41:12.126Z",
  data: {
    created_at: "2026-11-22T23:41:11.894Z",
    email_id: "56761188-7520-42d8-8898-ff6fc54ce618",
    message_id: "<111-222-333@email.example.com>",
    from: "myClick <support@myclick.camera>",
    to: ["parent@greenfield.test"],
    subject: "Invitation from Greenfield Primary",
    bounce: {
      message:
        "The recipient's email address is on the suppression list because it has a recent history of producing hard bounces.",
      subType: "Suppressed",
      type: "Permanent",
    },
  },
};

// ---------------------------------------------------------------------------
// The secret
// ---------------------------------------------------------------------------

test("the whsec_ prefix is stripped and the rest is base64-decoded", () => {
  assert.deepEqual(Buffer.from(decodeSvixSecret(SECRET)), SECRET_BYTES);
});

test("a bare base64 secret works too, because that is how it gets pasted", () => {
  assert.deepEqual(
    Buffer.from(decodeSvixSecret(SECRET_BYTES.toString("base64"))),
    SECRET_BYTES,
  );
});

test("a MISSING secret raises rather than waving the request through", () => {
  // The whole security model. A verification that turns itself off when unconfigured is
  // the no-silent-fallback failure this codebase refuses.
  for (const empty of [undefined, null, "", "   "]) {
    assert.throws(() => decodeSvixSecret(empty), WebhookVerificationError);
  }
});

test("a secret that is not base64 fails loud, and does not become a key that never matches", () => {
  // A silently wrong key looks exactly like an attacker probing the endpoint, and sends
  // whoever is debugging it to entirely the wrong question.
  assert.throws(() => decodeSvixSecret("whsec_!!!not base64!!!"), WebhookVerificationError);
});

// ---------------------------------------------------------------------------
// The signature
// ---------------------------------------------------------------------------

test("the signed content is id.timestamp.body, in that order", () => {
  assert.equal(svixSignedContent("msg_1", "1700000000", '{"a":1}'), 'msg_1.1700000000.{"a":1}');
});

test("computeSvixSignature agrees with an independent HMAC of the same scheme", async () => {
  const raw = JSON.stringify(BOUNCED_PAYLOAD);
  const mine = await computeSvixSignature(decodeSvixSecret(SECRET), svixSignedContent("msg_1", "1700000000", raw));
  assert.equal(mine, signIndependently(SECRET, "msg_1", "1700000000", raw));
});

test("the signature header may carry several versions, and any v1 match passes", () => {
  assert.deepEqual(parseSvixSignatureHeader("v1,abc v1,def"), ["abc", "def"]);
  // A future v2 beside a v1 we can still check is not a reason to refuse a real delivery.
  assert.deepEqual(parseSvixSignatureHeader("v2,zzz v1,abc"), ["abc"]);
  assert.deepEqual(parseSvixSignatureHeader("v2,zzz"), []);
  assert.deepEqual(parseSvixSignatureHeader(undefined), []);
});

test("timingSafeEqualStrings answers correctly for equal, different and different-length inputs", () => {
  assert.equal(timingSafeEqualStrings("abc", "abc"), true);
  assert.equal(timingSafeEqualStrings("abc", "abd"), false);
  assert.equal(timingSafeEqualStrings("abc", "abcd"), false);
  assert.equal(timingSafeEqualStrings("", ""), true);
  assert.equal(timingSafeEqualStrings("", "a"), false);
});

test("a genuine Resend-shaped request verifies", async () => {
  const raw = JSON.stringify(BOUNCED_PAYLOAD);
  const ts = "1700000000";
  await verifySvixSignature({
    secret: SECRET,
    headers: {
      "svix-id": "msg_1",
      "svix-timestamp": ts,
      "svix-signature": `v1,${signIndependently(SECRET, "msg_1", ts, raw)}`,
    },
    rawBody: raw,
    nowMs: Number(ts) * 1000,
  });
});

test("A FORGED BOUNCE IS REFUSED -- the reason this endpoint has a signature at all", async () => {
  // Unverified, anyone who learned the URL could post a bounce for any message id: an
  // audit row a school reads as fact, and "not delivered" on a healthy invitation.
  const raw = JSON.stringify(BOUNCED_PAYLOAD);
  const ts = "1700000000";
  await assert.rejects(
    verifySvixSignature({
      secret: SECRET,
      headers: {
        "svix-id": "msg_1",
        "svix-timestamp": ts,
        "svix-signature": `v1,${signIndependently("whsec_" + Buffer.from("some-other-secret").toString("base64"), "msg_1", ts, raw)}`,
      },
      rawBody: raw,
      nowMs: Number(ts) * 1000,
    }),
    WebhookVerificationError,
  );
});

test("A BODY CHANGED AFTER SIGNING IS REFUSED", async () => {
  const raw = JSON.stringify(BOUNCED_PAYLOAD);
  const ts = "1700000000";
  const signature = signIndependently(SECRET, "msg_1", ts, raw);
  const tampered = JSON.stringify({
    ...BOUNCED_PAYLOAD,
    data: { ...BOUNCED_PAYLOAD.data, email_id: "somebody-elses-invitation" },
  });
  await assert.rejects(
    verifySvixSignature({
      secret: SECRET,
      headers: { "svix-id": "msg_1", "svix-timestamp": ts, "svix-signature": `v1,${signature}` },
      rawBody: tampered,
      nowMs: Number(ts) * 1000,
    }),
    WebhookVerificationError,
  );
});

test("missing svix headers are refused", async () => {
  const raw = JSON.stringify(BOUNCED_PAYLOAD);
  await assert.rejects(
    verifySvixSignature({
      secret: SECRET,
      headers: { "svix-id": "", "svix-timestamp": "", "svix-signature": "" },
      rawBody: raw,
      nowMs: 1700000000000,
    }),
    WebhookVerificationError,
  );
});

test("A CAPTURED REQUEST CANNOT BE REPLAYED FOREVER -- the timestamp window", async () => {
  // The signature alone would accept a request lifted off the wire indefinitely.
  const raw = JSON.stringify(BOUNCED_PAYLOAD);
  const ts = "1700000000";
  const headers = {
    "svix-id": "msg_1",
    "svix-timestamp": ts,
    "svix-signature": `v1,${signIndependently(SECRET, "msg_1", ts, raw)}`,
  };
  const wellPast = (Number(ts) + SVIX_TIMESTAMP_TOLERANCE_SECONDS + 60) * 1000;
  await assert.rejects(
    verifySvixSignature({ secret: SECRET, headers, rawBody: raw, nowMs: wellPast }),
    WebhookVerificationError,
  );
});

test("the replay window accepts clock drift in both directions", () => {
  const ts = 1700000000;
  assert.equal(svixTimestampIsFresh(String(ts), ts * 1000), true);
  assert.equal(svixTimestampIsFresh(String(ts), (ts + 299) * 1000), true);
  assert.equal(svixTimestampIsFresh(String(ts), (ts - 299) * 1000), true);
  assert.equal(svixTimestampIsFresh(String(ts), (ts + 301) * 1000), false);
  assert.equal(svixTimestampIsFresh(String(ts), (ts - 301) * 1000), false);
  assert.equal(svixTimestampIsFresh("not-a-number", ts * 1000), false);
});

// ---------------------------------------------------------------------------
// Reading the payload
// ---------------------------------------------------------------------------

test("a documented bounce payload yields the id, the kind and the reason", () => {
  const event = parseDeliveryEvent(BOUNCED_PAYLOAD);
  assert.equal(event.event, "bounced");
  assert.equal(event.providerMessageId, "56761188-7520-42d8-8898-ff6fc54ce618");
  assert.equal(event.bounceKind, "permanent");
  assert.match(event.bounceDetail, /suppression list/);
});

test("a delivered payload records the confirmation and carries no bounce", () => {
  // This is the one that A58's fail-closed billing rule will stand on: 'sent' means
  // Resend's API took the request, and only this means a mail server did.
  const event = parseDeliveryEvent({
    type: "email.delivered",
    data: { email_id: "abc-123", to: ["parent@greenfield.test"] },
  });
  assert.deepEqual(event, {
    event: "delivered",
    providerMessageId: "abc-123",
    bounceKind: null,
    bounceDetail: null,
  });
});

test("Resend's capitalisation is normalised, and an unnamed type still records", () => {
  assert.equal(normaliseBounceKind("Permanent"), "permanent");
  assert.equal(normaliseBounceKind("Transient"), "transient");
  // A bounce whose type Resend has not named is still a bounce that happened; losing the
  // fact to protect the vocabulary would be the wrong trade.
  assert.equal(normaliseBounceKind("Undetermined"), "unknown");
  assert.equal(normaliseBounceKind(undefined), "unknown");
});

test("a bounce with no message records the bounce and no invented reason", () => {
  const event = parseDeliveryEvent({
    type: "email.bounced",
    data: { email_id: "abc-123", bounce: { type: "Transient" } },
  });
  assert.equal(event.bounceKind, "transient");
  assert.equal(event.bounceDetail, null);
});

test("the event types we do not act on are skipped, not failed", () => {
  // Resend sends a good deal more than two. Every one of these is a well-formed event we
  // have nothing to do with, and the caller answers 200 so Resend does not eventually
  // disable the endpoint and take the bounces down with it.
  for (const type of ["email.sent", "email.opened", "email.clicked", "email.complained", "email.delivery_delayed"]) {
    assert.equal(parseDeliveryEvent({ type, data: { email_id: "abc-123" } }), null);
  }
  assert.deepEqual(HANDLED_EVENT_TYPES, ["email.bounced", "email.delivered"]);
});

test("AN EVENT WITH NO email_id IS SKIPPED, AND THE ADDRESS IS NOT USED INSTEAD", () => {
  // The address is the tempting fallback and the wrong one: it is not unique on
  // organisation_invitation -- one Organisation may invite it twice and two Organisations
  // may invite it independently -- so matching on it would silently stamp a bounce onto
  // the wrong school's invitation, with no way to tell afterwards.
  assert.equal(
    parseDeliveryEvent({ type: "email.bounced", data: { to: ["parent@greenfield.test"] } }),
    null,
  );
  assert.equal(parseDeliveryEvent({ type: "email.bounced", data: { email_id: "   " } }), null);
});

test("junk payloads are skipped rather than throwing", () => {
  for (const junk of [null, undefined, "a string", 42, {}, { type: "email.bounced" }]) {
    assert.equal(parseDeliveryEvent(junk), null);
  }
});
