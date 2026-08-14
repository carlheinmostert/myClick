// Sits beside its subject, exactly as app-notifications-core.test.mjs does.
//
// A28 (2026-08-14) PUT THIS FILE IN CI. It had run in NO workflow, ever — this note
// used to end "so this file is run by hand", which is the same "a test nobody runs is
// worse than no test" that console-tests.yml and supabase-sql-tests.yml were each
// written to end, sitting on the one artefact in this repo that goes to a stranger's
// inbox and cannot be corrected afterwards. It is now a step of its own in
// .github/workflows/console-tests.yml, under that check's name.
//
// Locally, unchanged:
//     node --test supabase/functions/_shared/email-core.test.mjs

import assert from "node:assert/strict";
import { test } from "node:test";

import {
  buildAccountNoticeEmail,
  buildOrganisationInvitationEmail,
  buildOrganisationInvitationResendRequest,
  buildResendRequest,
  buildSponsorshipWithdrawnEmail,
  canonicalOccurredAt,
  classifyEmailFailure,
  idempotencyKeyFor,
  isRetryableEmailStatus,
  NOTICE_FROM_ADDRESS,
  NOTICE_FROM_MAILBOX,
  organisationInviteLicenceSentence,
  organisationInviteUrl,
  DEFAULT_RESEND_ENDPOINT,
  RESEND_ENDPOINT,
  resolveResendEndpoint,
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
// A20 — Organisation invitation email
// ---------------------------------------------------------------------------

const inviteDelivery = {
  invitation_id: "77777777-7777-4777-8777-777777777777",
  organisation_id: "55555555-5555-4555-8555-555555555555",
  organisation_name: "Greenfield Preparatory",
  recipient_email: "newparent@example.test",
  occurred_at: "2026-08-13T09:00:00Z",
  undeliverable_reason: null,
};

test("organisation invite subject reads as an org message, not a product blast", () => {
  const email = buildOrganisationInvitationEmail(
    "Greenfield Preparatory",
    inviteDelivery.invitation_id,
  );
  assert.equal(email.subject, "Invitation from Greenfield Preparatory");
  // Double brand stacking ("myClick Organisation invited you to myClick") is a
  // common spam-filter cue when the org display name already contains myClick.
  const stacked = buildOrganisationInvitationEmail(
    "myClick Organisation",
    inviteDelivery.invitation_id,
  );
  assert.equal(stacked.subject, "Invitation from myClick Organisation");
  assert.doesNotMatch(stacked.subject, /invited you to myClick/i);
});

test("organisation invite carries plain text and simple HTML with the same link", () => {
  const email = buildOrganisationInvitationEmail(
    "Greenfield Preparatory",
    inviteDelivery.invitation_id,
  );
  assert.match(email.text, /https:\/\/myclick\.camera\/org-invite\?invite=77777777-7777-4777-8777-777777777777/);
  assert.match(email.html, /https:\/\/myclick\.camera\/org-invite\?invite=77777777-7777-4777-8777-777777777777/);
  assert.match(email.html, /<a href=/);
  assert.doesNotMatch(email.html, /\/join\?/);
  assert.doesNotMatch(email.html, /\/console\?invite=/);
  assert.equal(
    organisationInviteUrl(inviteDelivery.invitation_id),
    "https://myclick.camera/org-invite?invite=77777777-7777-4777-8777-777777777777",
  );
});

test("organisation invite HTML escapes a hostile organisation name", () => {
  const email = buildOrganisationInvitationEmail(
    '<script>alert(1)</script> Prep',
    inviteDelivery.invitation_id,
  );
  assert.doesNotMatch(email.html, /<script>/);
  assert.match(email.html, /&lt;script&gt;alert\(1\)&lt;\/script&gt; Prep/);
});

test("organisation invite link is the org-invite page, not /join or console", () => {
  const email = buildOrganisationInvitationEmail(
    "Greenfield Preparatory",
    inviteDelivery.invitation_id,
  );
  assert.match(email.text, /https:\/\/myclick\.camera\/org-invite\?invite=77777777-7777-4777-8777-777777777777/);
  assert.doesNotMatch(email.text, /\/join\?/);
  assert.doesNotMatch(email.text, /\/console\?invite=/);
});

test("organisation invite email carries no one-tap sign-in credential", () => {
  const email = buildOrganisationInvitationEmail(
    "Greenfield Preparatory",
    inviteDelivery.invitation_id,
  );
  assert.doesNotMatch(email.text + email.html, /magic.?link|one-tap|sign-in link|password/i);
  assert.doesNotMatch(email.subject + email.text + email.html, /\p{Extended_Pictographic}/u);
});

test("RESEND_ENDPOINT resolves to the production default when unset", () => {
  assert.equal(resolveResendEndpoint(() => undefined), DEFAULT_RESEND_ENDPOINT);
  assert.equal(resolveResendEndpoint(() => "   "), DEFAULT_RESEND_ENDPOINT);
  assert.equal(RESEND_ENDPOINT, DEFAULT_RESEND_ENDPOINT);
});

test("RESEND_ENDPOINT env override wins for a local fake", () => {
  const fake = "http://127.0.0.1:9/resend-fake";
  assert.equal(resolveResendEndpoint((name) => (name === "RESEND_ENDPOINT" ? fake : undefined)), fake);
  const request = buildOrganisationInvitationResendRequest(inviteDelivery, "re_test", undefined, {
    getEnv: (name) => (name === "RESEND_ENDPOINT" ? fake : undefined),
  });
  assert.equal(request.url, fake);
});

test("organisation invite Resend request uses the invitation id for idempotency", () => {
  const request = buildOrganisationInvitationResendRequest(inviteDelivery, "re_test");
  assert.equal(request.url, RESEND_ENDPOINT);
  assert.equal(request.init.headers["Idempotency-Key"], idempotencyKeyFor({
    delivery_id: inviteDelivery.invitation_id,
    occurred_at: inviteDelivery.occurred_at,
  }));
  const body = JSON.parse(request.init.body);
  assert.equal(body.from, NOTICE_FROM_ADDRESS);
  assert.equal(body.from, "myClick <support@myclick.camera>");
  assert.match(body.from, new RegExp(NOTICE_FROM_MAILBOX.replace(".", "\\.")));
  assert.deepEqual(body.to, ["newparent@example.test"]);
  assert.equal(body.subject, "Invitation from Greenfield Preparatory");
  assert.equal(typeof body.text, "string");
  assert.equal(typeof body.html, "string");
  assert.match(body.html, /Greenfield Preparatory/);
});

// ---------------------------------------------------------------------------
// A28 — THE COPY STOPS HEDGING.
//
// The sentence these tests replace was "Your licence, if they held one for you,
// becomes active when you accept." It hedged because the server genuinely did not
// know: the seat could only be reserved from the Members row AFTER the mail had
// already been queued, so every invitation email was licence-less by construction.
// The seat is now reserved by the same transaction that mints the invitation and the
// claim returns it, so the copy names it.
//
// The tests below are the guard on the two things the founder decided about that
// paragraph — NAME THE PRODUCT, NEVER THE PRICE — plus the one it must keep being
// honest about: an invitation with no licence says so, rather than promising one.
// ---------------------------------------------------------------------------

test("A28: the invite names the licence and says who is paying, in text and HTML alike", () => {
  const email = buildOrganisationInvitationEmail(
    "Greenfield Preparatory",
    inviteDelivery.invitation_id,
    undefined,
    "photographer",
  );
  for (const [part, body] of [["text", email.text], ["html", email.html]]) {
    assert.match(body, /Photographer licence/, `${part} does not name the licence`);
    assert.match(
      body,
      /Greenfield Preparatory is covering a Photographer licence for you/,
      `${part} does not say the Organisation is covering it`,
    );
    assert.match(body, /nothing is billed to you/, `${part} does not say the reader is not billed`);
    // The hedge itself. It must not come back in any spelling.
    assert.doesNotMatch(body, /if they held one/i, `${part} still hedges`);
  }
});

test("A28: a streaming invite names streaming, and never the other product", () => {
  const email = buildOrganisationInvitationEmail(
    "Greenfield Preparatory",
    inviteDelivery.invitation_id,
    undefined,
    "streaming",
  );
  assert.match(email.text, /Streaming licence/);
  assert.match(email.text, /receive the photos they send/);
  assert.doesNotMatch(email.text, /Photographer/);
  assert.doesNotMatch(email.html, /Photographer/);
});

test("A28: the licence paragraph NEVER carries a price", () => {
  // Founder decision, 2026-08-14: name the product, never the rand price. The reader
  // is not paying, and a number invites exactly the arithmetic the paragraph exists
  // to make unnecessary.
  for (const product of ["photographer", "streaming", null]) {
    const email = buildOrganisationInvitationEmail(
      "Greenfield Preparatory",
      inviteDelivery.invitation_id,
      undefined,
      product,
    );
    for (const body of [email.subject, email.text, email.html]) {
      assert.doesNotMatch(body, /\bR\s?\d/, `a rand figure reached the reader for ${product}`);
      assert.doesNotMatch(body, /[$€£]\s?\d/, `a currency figure reached the reader for ${product}`);
      assert.doesNotMatch(body, /\b\d+(\.\d+)?\s*(per month|a month|pm)\b/i, `a rate reached the reader for ${product}`);
      assert.doesNotMatch(body, /\bprice|\bcost\b|\bpay\s+\d/i, `the copy talks about price for ${product}`);
    }
  }
});

test("A28: no licence says so plainly rather than promising one", () => {
  const email = buildOrganisationInvitationEmail(
    "Greenfield Preparatory",
    inviteDelivery.invitation_id,
    undefined,
    null,
  );
  assert.match(email.text, /No licence comes with this invitation/);
  assert.match(email.html, /No licence comes with this invitation/);
  assert.doesNotMatch(email.text, /Photographer licence|Streaming licence/);
  // An invitation is still an invitation: the reader is not left thinking they were
  // sent nothing.
  assert.match(email.text, /you can still join them/);
});

test("A28: an unknown product fails loud rather than telling a stranger the wrong thing", () => {
  assert.throws(
    () =>
      buildOrganisationInvitationEmail(
        "Greenfield Preparatory",
        inviteDelivery.invitation_id,
        undefined,
        "concierge",
      ),
    /unsupported organisation licence product concierge/,
  );
  // The sentence builder is exported so the console-side copy and this can be checked
  // against one source, and it refuses the same way on its own.
  assert.throws(
    () => organisationInviteLicenceSentence("Greenfield Preparatory", "concierge"),
    /unsupported organisation licence product/,
  );
});

test("A28: the Resend request carries the product the claim handed the mailer", () => {
  const request = buildOrganisationInvitationResendRequest(
    { ...inviteDelivery, held_product: "photographer" },
    "re_test",
  );
  const body = JSON.parse(request.init.body);
  assert.match(body.text, /Photographer licence/);
  assert.match(body.html, /Photographer licence/);
});

test("A28: a delivery with no held_product at all reads as no licence, never as a promise", () => {
  // The pre-A28 delivery shape, which carries no such field. `undefined` must not
  // reach the copy as a product name, and must not throw either: an invitation with
  // no seat is a real state.
  const request = buildOrganisationInvitationResendRequest(inviteDelivery, "re_test");
  const body = JSON.parse(request.init.body);
  assert.match(body.text, /No licence comes with this invitation/);
  assert.doesNotMatch(body.text, /undefined/);
});

test("A28: the licence paragraph escapes a hostile organisation name in the HTML", () => {
  const email = buildOrganisationInvitationEmail(
    "<script>alert(1)</script> Prep",
    inviteDelivery.invitation_id,
    undefined,
    "streaming",
  );
  assert.doesNotMatch(email.html, /<script>/);
  // The name appears in the licence sentence too, so escaping has to hold there and
  // not only in the greeting line above it.
  assert.match(email.html, /&lt;script&gt;alert\(1\)&lt;\/script&gt; Prep is covering a Streaming licence/);
});

test("A28: the licence copy carries no emoji and still names no person", () => {
  for (const product of ["photographer", "streaming", null]) {
    const email = buildOrganisationInvitationEmail(
      "Greenfield Preparatory",
      inviteDelivery.invitation_id,
      undefined,
      product,
    );
    assert.doesNotMatch(email.subject + email.text + email.html, /\p{Extended_Pictographic}/u);
    // ADR-0056: the email names the ORGANISATION and never a person at it.
    assert.doesNotMatch(email.text, /administrator|admin |staff member|on behalf of [A-Z]/);
  }
});

// ---------------------------------------------------------------------------
// The duplicate-send guard
// ---------------------------------------------------------------------------

// BOTH HALVES. These two assertions are the reason the key is a pair, and they
// are what should stop anyone "simplifying" it back to the bare row id.

test("SAME row and SAME occurred_at yields the SAME key, so a crash-window retry is deduplicated", () => {
  // The crash window: sender died between "Resend accepted" and "mark committed",
  // the row is reclaimed fifteen minutes later, occurred_at is untouched.
  assert.equal(
    idempotencyKeyFor({ ...delivery }),
    idempotencyKeyFor({ ...delivery }),
  );
});

test("SAME row and a LATER occurred_at yields a DIFFERENT key, so a second lapse is not swallowed", () => {
  // A re-arm: re-sponsored, then dropped again. Same row (0108 re-arms rather
  // than inserting), new occurred_at, and the parent is owed a second email.
  const rearmed = { ...delivery, occurred_at: "2026-07-29T11:00:00Z" };
  assert.notEqual(idempotencyKeyFor(rearmed), idempotencyKeyFor(delivery));
});

test("a different row is never deduplicated against an older one", () => {
  assert.notEqual(
    idempotencyKeyFor({ ...delivery, delivery_id: "66666666-6666-4666-8666-666666666666" }),
    idempotencyKeyFor(delivery),
  );
});

test("the key carries both halves and stays short enough to send as a header", () => {
  const key = idempotencyKeyFor(delivery);
  assert.match(key, /^44444444-4444-4444-8444-444444444444:\d+$/);
  assert.ok(key.length < 256, `key is ${key.length} chars`);
});

// FORMATTING DRIFT. One instant spelled several ways must collapse to one key --
// otherwise two reads of a single event send the parent two emails, which is the
// exact failure the header exists to prevent.
test("the same instant spelled differently yields the same key", () => {
  const spellings = [
    "2026-07-29T09:00:00Z",
    "2026-07-29T09:00:00z",
    "2026-07-29T09:00:00+00:00",
    "2026-07-29T09:00:00+0000",
    "2026-07-29T09:00:00.0Z",
    "2026-07-29T09:00:00.000000Z",
    "2026-07-29 09:00:00+00",
    // Same instant, expressed in another zone.
    "2026-07-29T11:00:00+02:00",
    "2026-07-29T06:00:00-03:00",
  ];
  const keys = new Set(
    spellings.map((occurred_at) => idempotencyKeyFor({ ...delivery, occurred_at })),
  );
  assert.equal(keys.size, 1, `expected one key, got ${[...keys].join(", ")}`);
});

// Grounded in reality rather than in invented spellings: these four strings are
// what `to_json` on staging actually produced for a timestamptz on 2026-07-29.
// Note the first one -- Postgres TRIMS trailing zeros, so now() came back with
// four fractional digits, not six. That is the drift this normalisation exists
// for, and '.6181' must read as 618100 microseconds rather than 6181.
test("the real PostgREST timestamptz renderings all parse", () => {
  assert.equal(canonicalOccurredAt("2026-07-29T15:41:55.6181+00:00"), "1785339715618100");
  assert.equal(canonicalOccurredAt("2026-07-29T09:00:00+00:00"), "1785315600000000");
  assert.equal(canonicalOccurredAt("2026-07-29T09:00:00.5+00:00"), "1785315600500000");
  assert.equal(canonicalOccurredAt("2026-07-29T09:00:00.000001+00:00"), "1785315600000001");

  // A trimmed fraction and its padded twin are the same instant.
  assert.equal(
    canonicalOccurredAt("2026-07-29T15:41:55.6181+00:00"),
    canonicalOccurredAt("2026-07-29T15:41:55.618100+00:00"),
  );
});

test("microsecond precision is preserved, so two near-simultaneous events still differ", () => {
  assert.notEqual(
    canonicalOccurredAt("2026-07-29T09:00:00.000001Z"),
    canonicalOccurredAt("2026-07-29T09:00:00Z"),
  );
  // ...and the fraction is read as a fraction, not as an integer count.
  assert.equal(
    canonicalOccurredAt("2026-07-29T09:00:00.5Z"),
    canonicalOccurredAt("2026-07-29T09:00:00.500000Z"),
  );
});

test("canonicalOccurredAt returns epoch microseconds", () => {
  // 2026-07-29T09:00:00Z as seconds, verified independently of the implementation.
  const seconds = Math.floor(Date.parse("2026-07-29T09:00:00Z") / 1000);
  assert.equal(canonicalOccurredAt("2026-07-29T09:00:00Z"), `${seconds}000000`);
});

test("a delivery with no id cannot produce a key", () => {
  assert.throws(() => idempotencyKeyFor({}), /idempotency key/);
});

test("a missing or unparseable occurred_at fails loud instead of falling back to the bare id", () => {
  // A fallback to the id alone would silently re-merge the retry and the re-arm,
  // and swallow a second lapse.
  assert.throws(() => idempotencyKeyFor({ delivery_id: delivery.delivery_id }), /occurred_at/);
  assert.throws(
    () => idempotencyKeyFor({ ...delivery, occurred_at: "" }),
    /occurred_at/,
  );
  assert.throws(
    () => idempotencyKeyFor({ ...delivery, occurred_at: "last Tuesday" }),
    /unparseable occurred_at/,
  );
});

test("the Resend request carries the idempotency header, the from address and the recipient", () => {
  const request = buildResendRequest(delivery, "re_test_key");
  assert.equal(request.url, RESEND_ENDPOINT);
  assert.equal(request.init.method, "POST");
  assert.equal(request.init.headers["Idempotency-Key"], idempotencyKeyFor(delivery));
  // Spelled out once here too, so this test fails if the pair silently becomes
  // the bare row id again.
  assert.match(
    request.init.headers["Idempotency-Key"],
    /^44444444-4444-4444-8444-444444444444:\d+$/,
  );
  assert.equal(request.init.headers.authorization, "Bearer re_test_key");

  const body = JSON.parse(request.init.body);
  assert.equal(body.from, NOTICE_FROM_ADDRESS);
  assert.equal(body.from, "myClick <support@myclick.camera>");
  assert.equal(NOTICE_FROM_MAILBOX, "support@myclick.camera");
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
