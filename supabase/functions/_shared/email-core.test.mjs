// Sits beside its subject, exactly as app-notifications-core.test.mjs does.
//
// NOTE: there is no Deno test job in CI and no node --test job either, so this
// file is run by hand:
//     node --test supabase/functions/_shared/email-core.test.mjs

import assert from "node:assert/strict";
import { test } from "node:test";

import {
  buildAccountNoticeEmail,
  buildResendRequest,
  buildSponsorshipWithdrawnEmail,
  classifyEmailFailure,
  idempotencyKeyFor,
  isRetryableEmailStatus,
  NOTICE_FROM_ADDRESS,
  RESEND_ENDPOINT,
} from "./email-core.mjs";

const delivery = {
  delivery_id: "44444444-4444-4444-8444-444444444444",
  kind: "sponsorship-withdrawn",
  channel: "email",
  organisation_id: "55555555-5555-4555-8555-555555555555",
  organisation_name: "Greenfield Preparatory",
  recipient_email: "parent@example.test",
  occurred_at: "2026-07-29T09:00:00Z",
  undeliverable_reason: null,
};

// ---------------------------------------------------------------------------
// The copy
// ---------------------------------------------------------------------------

test("the subject names the organisation", () => {
  const email = buildSponsorshipWithdrawnEmail("Greenfield Preparatory");
  assert.equal(
    email.subject,
    "Greenfield Preparatory has stopped funding your Streaming licence",
  );
});

test("the body names the organisation twice and never a person", () => {
  const email = buildSponsorshipWithdrawnEmail("Greenfield Preparatory");
  const mentions = email.text.match(/Greenfield Preparatory/g) ?? [];
  assert.equal(mentions.length, 2, "body names the organisation twice");

  // The whole posture of this email: it explains what an organisation did, and
  // never who at that organisation did it. Staff names are E2EE and an
  // administrator's address is not a parent's business.
  assert.doesNotMatch(email.text, /administrator|admin |staff|teacher|on behalf of/i);
  assert.doesNotMatch(email.text, /[\w.+-]+@(?!myclick\.camera)[\w.-]+\.\w+/);
});

test("the body keeps the honest limit about photos already delivered", () => {
  const email = buildSponsorshipWithdrawnEmail("Greenfield Preparatory");
  assert.match(email.text, /Photos already on your phone stay there/);
  assert.match(email.text, /we can't reach into anyone's device to remove a photo, and we wouldn't\./);
});

test("the body signs off from the address a person actually reads", () => {
  const email = buildSponsorshipWithdrawnEmail("Greenfield Preparatory");
  assert.match(email.text, /If this looks wrong, just reply\. This address reaches a person\./);
  assert.match(email.text, /\nmyClick\nsupport@myclick\.camera\n/);
});

test("the copy carries no emoji", () => {
  const email = buildSponsorshipWithdrawnEmail("Greenfield Preparatory");
  assert.doesNotMatch(email.subject + email.text, /\p{Extended_Pictographic}/u);
});

test("a blank organisation name is refused rather than rendered as a gap", () => {
  assert.throws(() => buildSponsorshipWithdrawnEmail(""), /organisation name/);
  assert.throws(() => buildSponsorshipWithdrawnEmail("   "), /organisation name/);
  assert.throws(() => buildSponsorshipWithdrawnEmail(null), /organisation name/);
});

test("an unrecognised kind fails loud instead of sending something generic", () => {
  assert.throws(
    () => buildAccountNoticeEmail({ ...delivery, kind: "something-else" }),
    /unsupported account notice kind something-else/,
  );
});

// ---------------------------------------------------------------------------
// The duplicate-send guard
// ---------------------------------------------------------------------------

test("the idempotency key is the delivery row id, so a crash-window retry is deduplicated", () => {
  assert.equal(idempotencyKeyFor(delivery), delivery.delivery_id);
  // Stable across re-arms: a re-arm keeps the same row, so the key is unchanged.
  assert.equal(
    idempotencyKeyFor({ ...delivery, occurred_at: "2026-07-29T11:00:00Z" }),
    delivery.delivery_id,
  );
  // A genuinely new later notice is a NEW row, so it is not deduplicated.
  assert.notEqual(
    idempotencyKeyFor({ ...delivery, delivery_id: "66666666-6666-4666-8666-666666666666" }),
    delivery.delivery_id,
  );
});

test("a delivery with no id cannot produce a key", () => {
  assert.throws(() => idempotencyKeyFor({}), /idempotency key/);
});

test("the Resend request carries the idempotency header, the from address and the recipient", () => {
  const request = buildResendRequest(delivery, "re_test_key");
  assert.equal(request.url, RESEND_ENDPOINT);
  assert.equal(request.init.method, "POST");
  assert.equal(request.init.headers["Idempotency-Key"], delivery.delivery_id);
  assert.equal(request.init.headers.authorization, "Bearer re_test_key");

  const body = JSON.parse(request.init.body);
  assert.equal(body.from, NOTICE_FROM_ADDRESS);
  assert.equal(body.from, "support@myclick.camera");
  assert.deepEqual(body.to, ["parent@example.test"]);
  assert.match(body.subject, /^Greenfield Preparatory has stopped funding/);
  assert.match(body.text, /Greenfield Preparatory/);
});

test("a delivery with no recipient address is refused before it reaches the network", () => {
  assert.throws(
    () => buildResendRequest({ ...delivery, recipient_email: null }, "re_test_key"),
    /no recipient address/,
  );
});

// ---------------------------------------------------------------------------
// Retryable vs terminal
// ---------------------------------------------------------------------------

test("429 and 5xx are retryable; every other 4xx is terminal", () => {
  assert.equal(isRetryableEmailStatus(429), true);
  assert.equal(isRetryableEmailStatus(500), true);
  assert.equal(isRetryableEmailStatus(502), true);
  assert.equal(isRetryableEmailStatus(503), true);

  assert.equal(isRetryableEmailStatus(400), false);
  assert.equal(isRetryableEmailStatus(401), false);
  assert.equal(isRetryableEmailStatus(403), false);
  assert.equal(isRetryableEmailStatus(404), false);
  // Resend's validation failure. Retrying a bad address four more times only
  // delays the moment someone notices.
  assert.equal(isRetryableEmailStatus(422), false);
});

test("classifyEmailFailure carries the status and reason through", () => {
  assert.deepEqual(classifyEmailFailure(422, "Invalid `to` field"), {
    ok: false,
    status: 422,
    retry: false,
    reason: "Invalid `to` field",
  });
  assert.deepEqual(classifyEmailFailure(503, "Service Unavailable"), {
    ok: false,
    status: 503,
    retry: true,
    reason: "Service Unavailable",
  });
});
