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
  organisationInviteAcceptLine,
  organisationInviteLicenceSentence,
  organisationInviteUrl,
  readResendMessageId,
  assertSendableRecipient,
  DEFAULT_RESEND_ENDPOINT,
  RESEND_ENDPOINT,
  RESERVED_RECIPIENT_DOMAINS,
  RESERVED_RECIPIENT_TLDS,
  reservedRecipientLabel,
  resolveResendEndpoint,
  RigRecipientError,
  isSandboxRecipient,
  assertRigRecipientIsSandboxed,
  SANDBOX_RECIPIENT_DOMAIN,
  UnsendableRecipientError,
} from "./email-core.mjs";

const delivery = {
  delivery_id: "44444444-4444-4444-8444-444444444444",
  kind: "sponsorship-withdrawn",
  channel: "email",
  organisation_id: "55555555-5555-4555-8555-555555555555",
  organisation_name: "Greenfield Preparatory",
  recipient_email: "delivered+parent@resend.dev",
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
  recipient_email: "delivered+newparent@resend.dev",
  occurred_at: "2026-08-13T09:00:00Z",
  undeliverable_reason: null,
};

// A phrase that may straddle a line break in the plain-text half.
//
// The step details hang under a numbered heading and are hard-wrapped at around seventy
// columns so a client cannot re-wrap them to column zero and end the list early. That
// wrap is COMPUTED — the organisation name and the accept line are both variable length
// — so its position is not a thing a test can or should pin. Matching on \s+ asserts the
// sentence and leaves the wrap alone. It is used for `doesNotMatch` as well as `match`:
// a negative assertion pinned to single spaces would pass on a wrapped copy of the very
// phrase it exists to forbid.
const loose = (phrase) => new RegExp(phrase.trim().split(/\s+/).map(
  (word) => word.replace(/[.*+?^${}()|[\]\\]/g, "\\$&"),
).join("\\s+"));

// A30 CONVERTED THE BUILDER TO AN OPTIONS OBJECT, so every call below names what it
// passes. This helper carries the two fields that are the same in almost every case —
// the organisation and the address the mail is going to — so a test that is about the
// licence, or about the steps, reads as being about that and nothing else.
const invite = (over = {}) =>
  buildOrganisationInvitationEmail({
    organisationName: "Greenfield Preparatory",
    invitationId: inviteDelivery.invitation_id,
    recipientEmail: inviteDelivery.recipient_email,
    ...over,
  });

test("organisation invite subject reads as an org message, not a product blast", () => {
  const email = invite();
  assert.equal(email.subject, "Invitation from Greenfield Preparatory");
  // Double brand stacking ("myClick Organisation invited you to myClick") is a
  // common spam-filter cue when the org display name already contains myClick.
  const stacked = invite({ organisationName: "myClick Organisation" });
  assert.equal(stacked.subject, "Invitation from myClick Organisation");
  assert.doesNotMatch(stacked.subject, /invited you to myClick/i);
});

test("organisation invite carries plain text and simple HTML with the same link", () => {
  const email = invite();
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
  const email = invite({ organisationName: "<script>alert(1)</script> Prep" });
  assert.doesNotMatch(email.html, /<script>/);
  assert.match(email.html, /&lt;script&gt;alert\(1\)&lt;\/script&gt; Prep/);
});

test("organisation invite link is the org-invite page, not /join or console", () => {
  const email = invite();
  assert.match(email.text, /https:\/\/myclick\.camera\/org-invite\?invite=77777777-7777-4777-8777-777777777777/);
  assert.doesNotMatch(email.text, /\/join\?/);
  assert.doesNotMatch(email.text, /\/console\?invite=/);
});

test("organisation invite email carries no one-tap sign-in credential", () => {
  const email = invite();
  // "Sign in as <address>" is an INSTRUCTION, not a credential: A30 names the account
  // the invitation works from and still hands over nothing that signs anybody in.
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

// ---------------------------------------------------------------------------
// THE RESERVED-NAME REFUSAL.
//
// The defect these lock down was real and it was live: staging's portal E2E rig minted
// invitations to a19-invitee-<timestamp>@example.test, the every-minute drain claimed
// them, and the edge function posted them to REAL Resend -- because RESEND_ENDPOINT is
// set nowhere in this repository and resolves to the production default on every
// deployment. Twelve of fifteen sends from the verified myclick.camera domain were hard
// bounces, all of them the rig's.
//
// These tests are the half of the fix that holds no matter what a future caller does.
// They run in .github/workflows/console-tests.yml on every PR, which matters here: the
// portal E2E live path does NOT run in CI (its three PORTAL_* secrets are absent, and
// run.mjs exits before the cases load), so a guard that could only be exercised there
// would be a guard nobody ever runs.
// ---------------------------------------------------------------------------

test("every reserved name is refused, and the refusal names the address and the rule", () => {
  for (const address of [
    "a19-invitee-1755500000000@example.test", // the exact shape that bounced
    "someone@thing.invalid",
    "someone@thing.example",
    "root@localhost",
    "someone@example.com", // RFC 2606 second-level, IANA-parked
    "someone@example.net",
    "someone@example.org",
    "someone@mail.example.com", // and anything delegated beneath one
    "SOMEONE@EXAMPLE.TEST", // case is not a way round it
    "someone@example.test.", // nor is a trailing root dot
  ]) {
    assert.notEqual(reservedRecipientLabel(address), null, `${address} was let through`);
    assert.throws(
      () => assertSendableRecipient(address),
      (error) => {
        assert.ok(error instanceof UnsendableRecipientError, "wrong error class");
        assert.equal(error.recipient, address.trim());
        assert.match(error.message, /refusing to send/);
        assert.match(error.message, /reserved name/);
        assert.match(error.message, /myclick\.camera/);
        return true;
      },
      `${address} did not throw`,
    );
  }
});

test("an ordinary address, and Resend's own sandbox, are left alone", () => {
  for (const address of [
    "parent@gmail.com",
    "parent@icloud.com",
    "admin@greenfield-preparatory.co.za",
    // The addresses the portal E2E rig now uses. If this ever starts failing, the rig
    // has no safe address left and the fix has eaten itself.
    "delivered@resend.dev",
    "delivered+a19-invitee-1755500000000@resend.dev",
  ]) {
    assert.equal(reservedRecipientLabel(address), null, `${address} was wrongly refused`);
    assert.equal(assertSendableRecipient(address), address);
  }
});

test("the reserved TLD and domain lists are the RFC ones, and are frozen", () => {
  assert.deepEqual([...RESERVED_RECIPIENT_TLDS].sort(), [
    "example",
    "invalid",
    "localhost",
    "test",
  ]);
  assert.deepEqual([...RESERVED_RECIPIENT_DOMAINS].sort(), [
    "example.com",
    "example.net",
    "example.org",
  ]);
  assert.ok(Object.isFrozen(RESERVED_RECIPIENT_TLDS));
  assert.ok(Object.isFrozen(RESERVED_RECIPIENT_DOMAINS));
});

test("NO REQUEST IS BUILT for a reserved name, in either lane", () => {
  // The point is not that the throw happens. It is that there is no url, no
  // Authorization header and no body for anything downstream to post -- so the guard
  // cannot be defeated by a caller that catches the throw and sends anyway.
  for (const [lane, build] of [
    ["account notice", () => buildResendRequest({ ...delivery, recipient_email: "x@example.test" }, "re_test_key")],
    [
      "organisation invitation",
      () =>
        buildOrganisationInvitationResendRequest(
          { ...inviteDelivery, recipient_email: "x@example.test" },
          "re_test",
        ),
    ],
  ]) {
    let request = "NOTHING WAS ASSIGNED";
    assert.throws(
      () => {
        request = build();
      },
      UnsendableRecipientError,
      `${lane} built a request for a reserved name`,
    );
    assert.equal(request, "NOTHING WAS ASSIGNED", `${lane} produced a sendable request`);
  }
});

test("a string with no @ is not this guard's business", () => {
  // Deliberately null, not a label: "no address at all" is a different defect, and the
  // two builders' own no-recipient guards already own it. A guard that answers two
  // questions is a guard whose failures cannot be read.
  assert.equal(reservedRecipientLabel("not-an-address"), null);
  assert.equal(reservedRecipientLabel(""), null);
  assert.equal(reservedRecipientLabel(null), null);
  assert.equal(reservedRecipientLabel(undefined), null);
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
  assert.deepEqual(body.to, ["delivered+newparent@resend.dev"]);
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
  const email = invite({ heldProduct: "photographer" });
  for (const [part, body] of [["text", email.text], ["html", email.html]]) {
    assert.match(body, /Photographer licence/, `${part} does not name the licence`);
    // A30 FOLDED THIS INTO THE LEDE. It used to be its own paragraph reading
    // "Greenfield Preparatory is covering a Photographer licence for you"; the
    // invitation and the licence are one fact, so they are now one sentence. What is
    // asserted is unchanged: the Organisation is named as the one covering it.
    assert.match(
      body,
      /Greenfield Preparatory has invited you to join them on myClick, and they are covering a Photographer licence for you/,
      `${part} does not say the Organisation is covering it`,
    );
    assert.match(body, /nothing is billed to you/, `${part} does not say the reader is not billed`);
    // The hedge itself. It must not come back in any spelling.
    assert.doesNotMatch(body, /if they held one/i, `${part} still hedges`);
  }
});

test("A28: a streaming invite names streaming, and never the other product", () => {
  const email = invite({ heldProduct: "streaming" });
  assert.match(email.text, /Streaming licence/);
  assert.match(email.text, /receive the photos they send/);
  assert.doesNotMatch(email.text, /Photographer/);
  assert.doesNotMatch(email.html, /Photographer/);
});

test("A28: the licence paragraph NEVER carries a price", () => {
  // Founder decision, 2026-08-14: name the product, never the rand price. The reader
  // is not paying, and a number invites exactly the arithmetic the paragraph exists
  // to make unnecessary. A30 moved the sentence into the lede and re-states the licence
  // at the foot of step 3, so this now guards TWO places rather than one.
  for (const product of ["photographer", "streaming", null]) {
    const email = invite({ heldProduct: product });
    for (const body of [email.subject, email.text, email.html]) {
      assert.doesNotMatch(body, /\bR\s?\d/, `a rand figure reached the reader for ${product}`);
      assert.doesNotMatch(body, /[$€£]\s?\d/, `a currency figure reached the reader for ${product}`);
      assert.doesNotMatch(body, /\b\d+(\.\d+)?\s*(per month|a month|pm)\b/i, `a rate reached the reader for ${product}`);
      assert.doesNotMatch(body, /\bprice|\bcost\b|\bpay\s+\d/i, `the copy talks about price for ${product}`);
    }
  }
});

test("A28: no licence says so plainly rather than promising one", () => {
  const email = invite({ heldProduct: null });
  assert.match(email.text, /No licence comes with this invitation/);
  assert.match(email.html, /No licence comes with this invitation/);
  assert.doesNotMatch(email.text, /Photographer licence|Streaming licence/);
  // An invitation is still an invitation: the reader is not left thinking they were
  // sent nothing.
  assert.match(email.text, /you can still join them/);
});

test("A28: an unknown product fails loud rather than telling a stranger the wrong thing", () => {
  assert.throws(
    () => invite({ heldProduct: "concierge" }),
    /unsupported organisation licence product concierge/,
  );
  // The sentence builder is exported so the console-side copy and this can be checked
  // against one source, and it refuses the same way on its own.
  assert.throws(
    () => organisationInviteLicenceSentence("Greenfield Preparatory", "concierge"),
    /unsupported organisation licence product/,
  );
  // A30 added a SECOND place the product is spelled out — the last line of step 3 —
  // and it must refuse a stranger product too. A builder that threw in one place and
  // guessed in the other would be a half-guard.
  assert.throws(
    () => organisationInviteAcceptLine("Greenfield Preparatory", "concierge"),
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
  const email = invite({
    organisationName: "<script>alert(1)</script> Prep",
    heldProduct: "streaming",
  });
  assert.doesNotMatch(email.html, /<script>/);
  // THE ASSERTION MOVED WITH THE COPY, and this is the one that was not obvious.
  // It used to read "... Prep is covering a Streaming licence", a phrase that stopped
  // existing when A30 folded the licence into the lede. The PROPERTY is unchanged and
  // is the whole point of the test: the organisation name is escaped in the sentence
  // that names the licence, not only in a greeting line above it. So the phrase is
  // re-pointed at where that sentence now is, rather than the test being softened to
  // something that would pass without proving it.
  assert.match(
    email.html,
    /&lt;script&gt;alert\(1\)&lt;\/script&gt; Prep has invited you to join them on myClick, and they are covering a Streaming licence/,
  );
  // A30 puts the name in TWO more places — step 1's install-link line and, when there
  // is no licence, the accept line. Escaping has to hold in all of them.
  assert.match(
    email.html,
    loose("&lt;script&gt;alert(1)&lt;/script&gt; Prep will send you an install link"),
  );
  const noLicence = invite({
    organisationName: "<script>alert(1)</script> Prep",
    heldProduct: null,
  });
  assert.doesNotMatch(noLicence.html, /<script>/);
  assert.match(
    noLicence.html,
    loose("Accepting puts you in &lt;script&gt;alert(1)&lt;/script&gt; Prep"),
  );
});

test("A28: the licence copy carries no emoji and still names no person", () => {
  for (const product of ["photographer", "streaming", null]) {
    const email = invite({ heldProduct: product });
    assert.doesNotMatch(email.subject + email.text + email.html, /\p{Extended_Pictographic}/u);
    // ADR-0056: the email names the ORGANISATION and never a person at it.
    assert.doesNotMatch(email.text, /administrator|admin |staff member|on behalf of [A-Z]/);
  }
});

// ---------------------------------------------------------------------------
// A30 — THREE STEPS, AND THE ADDRESS SAID OUT LOUD.
//
// The defect these tests guard is not hypothetical and did not come from a code review.
// The founder tapped a real invitation link while signed in as a different account and
// the app reported success. An addressed invitation is not a bearer token — accept
// refuses any caller whose confirmed address does not match — and the mail never said
// which address it worked from. Step 2 is that fix, and it is the reason the rest of
// this rewrite happened at all.
// ---------------------------------------------------------------------------

test("A30: the mail is three numbered steps, in order, in both halves", () => {
  const email = invite({ heldProduct: "photographer" });

  assert.match(email.text, /\n1\. GET THE APP\n/);
  assert.match(email.text, /\n2\. SIGN IN AS delivered\+newparent@resend\.dev\n/);
  assert.match(email.text, /\n3\. OPEN YOUR INVITATION\n/);
  assert.ok(
    email.text.indexOf("1. GET THE APP") < email.text.indexOf("2. SIGN IN AS") &&
      email.text.indexOf("2. SIGN IN AS") < email.text.indexOf("3. OPEN YOUR INVITATION"),
    "the plain-text steps are out of order",
  );

  // An ordered list, so a client that strips the styling still numbers them.
  assert.match(email.html, /<ol[ >]/);
  assert.equal((email.html.match(/<li[ >]/g) ?? []).length, 3);
  assert.match(email.html, /<strong>Get the app<\/strong>/);
  assert.match(email.html, /<strong>Sign in as delivered\+newparent@resend\.dev<\/strong>/);
  assert.match(email.html, /<strong>Open your invitation<\/strong>/);
});

test("A30: STEP 2 NAMES THE ADDRESS THE INVITATION WORKS FROM", () => {
  // The whole change. Naming it costs nothing, because the mail is already sitting in
  // that inbox — and not naming it is what let somebody accept while signed in as
  // somebody else and be told it worked.
  const email = invite({ recipientEmail: "delivered+someone.else@resend.dev", heldProduct: "streaming" });
  for (const [part, body] of [["text", email.text], ["html", email.html]]) {
    assert.match(body, /delivered\+someone\.else@resend\.dev/, `${part} never names the address`);
    // \s+ rather than a literal space: the plain-text half hard-wraps the step details
    // at around seventy columns so the hanging indent survives a client that would
    // otherwise re-wrap them to column zero, and the sentence straddles a break.
    assert.match(
      body,
      /only works from that\s+account/,
      `${part} does not say the invitation is bound to that account`,
    );
  }
});

test("A30: a mail with no address to name is refused rather than sent with a gap", () => {
  // No silent fallback. "Sign in as " followed by nothing is worse than no email: it
  // reads as a broken message from a product whose entire pitch is that it is careful.
  for (const bad of [undefined, null, "", "   "]) {
    assert.throws(
      () => invite({ recipientEmail: bad, heldProduct: "photographer" }),
      /requires the address it was sent to/,
      `a recipient of ${JSON.stringify(bad)} was allowed through`,
    );
  }
});

test("A30: step 1 promises no link it cannot keep, and agrees with the landing page", () => {
  const email = invite({ heldProduct: "photographer" });
  for (const [part, body] of [["text", email.text], ["html", email.html]]) {
    assert.match(body, loose("not on the App Store yet"), `${part} does not say there is no listing`);
    assert.match(
      body,
      loose("Greenfield Preparatory will send you an install link"),
      `${part} does not say who sends the install link`,
    );
    // The two claims the old copy made and could not keep. web/org-invite/index.html
    // offers NO download by deliberate decision, and a public TestFlight link was
    // declined because anybody ever forwarded one could install the app.
    assert.doesNotMatch(
      body,
      /the page will offer the app download/i,
      `${part} still promises a download the landing page does not offer`,
    );
    assert.doesNotMatch(body, /testflight/i, `${part} leaks a TestFlight link`);
  }
});

test("A30: the licence is named again at the foot of step 3, where the thumb is", () => {
  assert.match(
    invite({ heldProduct: "photographer" }).text,
    loose("Your Photographer licence starts working the moment you accept."),
  );
  assert.match(
    invite({ heldProduct: "streaming" }).html,
    loose("Your Streaming licence starts working the moment you accept."),
  );
});

test("A30: with no licence, step 3 promises nothing and still says accepting is worth it", () => {
  const email = invite({ heldProduct: null });
  for (const [part, body] of [["text", email.text], ["html", email.html]]) {
    assert.match(
      body,
      loose("Accepting puts you in Greenfield Preparatory"),
      `${part} does not say what accepting does`,
    );
    assert.match(
      body,
      loose("If they add a licence for you later it starts working on its own"),
      `${part} does not say a later licence needs nothing from them`,
    );
    // It must not invent one. "starts working the moment you accept" is a promise
    // about a seat that was never reserved.
    assert.doesNotMatch(
      body,
      loose("licence starts working the moment you accept"),
      `${part} promises a licence nobody reserved`,
    );
  }
  assert.equal(
    organisationInviteAcceptLine("Greenfield Preparatory", null),
    organisationInviteAcceptLine("Greenfield Preparatory", ""),
    "an empty product and a null product are the same state",
  );
});

// ---------------------------------------------------------------------------
// A30 — THE ADMINISTRATOR'S OWN MESSAGE
// ---------------------------------------------------------------------------

const MESSAGE = "Sports day is on Friday.\nBring a hat.";

test("A30: the message is a block headed with the ORGANISATION, never a person", () => {
  const email = invite({ heldProduct: "photographer", adminMessage: MESSAGE });
  for (const [part, body] of [["text", email.text], ["html", email.html]]) {
    assert.match(body, /Message from Greenfield Preparatory/, `${part} has no heading`);
    assert.match(body, /Sports day is on Friday/, `${part} does not carry the message`);
    assert.match(body, /Bring a hat/, `${part} lost the second line`);
    // ADR-0056. Staff display names are E2EE and organisation_membership has no name
    // column, so the acting administrator is architecturally unnameable — the heading
    // says the school and could not say anything else even if we wanted it to.
    assert.doesNotMatch(
      body,
      /Message from [a-z0-9._%+-]+@/i,
      `${part} headed the block with an address`,
    );
  }
});

test("A30: the message sits under the lede and above our own description of myClick", () => {
  // The Organisation's words come before ours. A school's sentence about which shoot
  // this is beats our sentence about what a camera does, for a reader deciding in two
  // seconds whether the mail is for them.
  const email = invite({ heldProduct: "streaming", adminMessage: MESSAGE });
  for (const [part, body] of [["text", email.text], ["html", email.html]]) {
    const lede = body.indexOf("has invited you to join them on myClick");
    const block = body.indexOf("Message from Greenfield Preparatory");
    const ours = body.indexOf("myClick is a camera that keeps your people");
    assert.ok(lede >= 0 && block >= 0 && ours >= 0, `${part} is missing one of the three blocks`);
    assert.ok(lede < block, `${part} puts the message above the lede`);
    assert.ok(block < ours, `${part} puts our description above the Organisation's words`);
  }
});

test("A30: A HOSTILE MESSAGE IS ESCAPED, AND THE NEWLINES SURVIVE THE ESCAPING", () => {
  // THE ORDER OF THE TWO TRANSFORMS IS THE SAFETY PROPERTY. The message is multi-line
  // where the organisation name is not, so this is the one place in the mail where
  // escaping is not a single call: newline -> <br> must happen AFTER escaping, or a
  // writer doing it the other way round escapes their own <br> tags and then "fixes"
  // that by exempting them, which reopens the hole.
  const email = invite({
    heldProduct: "photographer",
    adminMessage: "<script>alert(1)</script>\n<b>bold</b> & \"quoted\"",
  });
  assert.doesNotMatch(email.html, /<script>/);
  assert.doesNotMatch(email.html, /<b>bold<\/b>/);
  assert.match(email.html, /&lt;script&gt;alert\(1\)&lt;\/script&gt;<br>&lt;b&gt;bold&lt;\/b&gt;/);
  assert.match(email.html, /&amp; &quot;quoted&quot;/);
  // And the <br> we inserted is a real tag, not an escaped one.
  assert.doesNotMatch(email.html, /&lt;br&gt;/);
  // The plain-text half keeps the break as a break.
  assert.match(email.text, /<script>alert\(1\)<\/script>\n<b>bold<\/b>/);
});

test("A30: a CRLF message does not smuggle a carriage return into the HTML", () => {
  const email = invite({ heldProduct: "photographer", adminMessage: "one\r\ntwo\rthree" });
  assert.doesNotMatch(email.html, /\r/);
  assert.match(email.html, /one<br>two<br>three/);
  assert.match(email.text, /one\ntwo\nthree/);
});

test("A30: no message, or a blank one, draws no heading at all", () => {
  // An empty "Message from Greenfield Preparatory" over nothing is exactly the sort of
  // thing that reaches an inbox once and is remembered for a year.
  for (const value of [undefined, null, "", "   ", "\n\n", 42]) {
    const email = invite({ heldProduct: "photographer", adminMessage: value });
    assert.doesNotMatch(
      email.text,
      /Message from/,
      `a message of ${JSON.stringify(value)} drew a plain-text heading`,
    );
    assert.doesNotMatch(
      email.html,
      /Message from/,
      `a message of ${JSON.stringify(value)} drew an HTML heading`,
    );
  }
});

test("A30: the plain-text heading is ruled to its own length, whatever the org is called", () => {
  const email = invite({ organisationName: "St Ann's", heldProduct: "streaming", adminMessage: "Hi." });
  assert.match(email.text, /Message from St Ann's\n---------------------\nHi\./);
});

test("A30: the Resend request carries the address in the body AND the envelope", () => {
  const request = buildOrganisationInvitationResendRequest(
    { ...inviteDelivery, held_product: "photographer", invitation_message: MESSAGE },
    "re_test",
  );
  const body = JSON.parse(request.init.body);
  assert.deepEqual(body.to, ["delivered+newparent@resend.dev"]);
  // The envelope alone was the old state of affairs, and it is what somebody signed in
  // as a different account never saw.
  assert.match(body.text, /2\. SIGN IN AS delivered\+newparent@resend\.dev/);
  assert.match(body.html, /<strong>Sign in as delivered\+newparent@resend\.dev<\/strong>/);
  assert.match(body.text, /Message from Greenfield Preparatory/);
  assert.match(body.html, /Message from Greenfield Preparatory/);
});

test("A30: a delivery with no invitation_message at all is the ordinary case", () => {
  // The pre-A30 delivery shape carries no such field, and most invitations after A30
  // still carry no message. `undefined` must draw no block and must not reach the copy.
  const request = buildOrganisationInvitationResendRequest(
    { ...inviteDelivery, held_product: "streaming" },
    "re_test",
  );
  const body = JSON.parse(request.init.body);
  assert.doesNotMatch(body.text, /Message from/);
  assert.doesNotMatch(body.html, /Message from/);
  assert.doesNotMatch(body.text + body.html, /undefined/);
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
  assert.deepEqual(body.to, ["delivered+parent@resend.dev"]);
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

// ---------------------------------------------------------------------------
// A48 — the id Resend hands back, which is the only key a bounce has.
//
// Established by probe against the live account on 2026-08-19: POST /emails answers
// `{ "id": "<uuid>" }` and nothing else, and the bounce webhook carries that same uuid as
// data.email_id. sendResend read the response body only on FAILURE and threw the success
// body away, so nothing on this side ever saw the id and a bounce had nothing to join to.
// ---------------------------------------------------------------------------

test("the id is read out of a real Resend success body", () => {
  assert.equal(
    readResendMessageId({ id: "49a3999c-0ce1-4ea6-ab68-afcd6dc2e794" }),
    "49a3999c-0ce1-4ea6-ab68-afcd6dc2e794",
  );
});

test("A BODY WITH NO USABLE ID ANSWERS NULL RATHER THAN THROWING, and that is deliberate", () => {
  // By the time this is called the email HAS BEEN SENT -- Resend answered 2xx and a message
  // is on its way to a real parent. Throwing would put the invitation back to 'pending' and
  // the drain would send it AGAIN. An untrackable send is a smaller failure than a
  // duplicated one, so the null propagates and the row is still marked sent.
  for (const body of [null, undefined, {}, { id: null }, { id: 42 }, { id: "" }, { id: "   " }, "a string"]) {
    assert.equal(readResendMessageId(body), null);
  }
});


// ---------------------------------------------------------------------------
// THE TEST-RIG REFUSAL
//
// These exist because a guard nobody can see fire is a guard nobody can trust. The
// hole they close is not hypothetical: on 2026-08-22 the portal rig sent a live
// "has stopped funding your Streaming licence" notice to a real inbox, because
// licence-allocate-return climbs the ladder on the admin self and that account
// carries a real address. Nothing bounced, so the reserved-name guard above had
// nothing to say about it.
// ---------------------------------------------------------------------------

test("a rig Organisation may not mail outside the sandbox, and the refusal says why", () => {
  for (const address of [
    "oxen_gravel0m@icloud.com", // the exact address that was mailed
    "parent@gmail.com",
    "someone@myclick.camera",
    "someone@resend.dev.example.com", // a suffix check would let this through
    "someone@notresend.dev",
  ]) {
    assert.equal(isSandboxRecipient(address), false, `${address} was read as sandbox`);
    assert.throws(
      () => assertRigRecipientIsSandboxed({
        organisation_is_test_rig: true,
        organisation_name: "A19 Portal E2E",
        recipient_email: address,
      }),
      (error) => {
        assert.ok(error instanceof RigRecipientError, "wrong error class");
        assert.equal(error.recipient, address);
        assert.equal(error.organisationName, "A19 Portal E2E");
        assert.match(error.message, /refusing to send/);
        assert.match(error.message, /is_test_rig/);
        assert.match(error.message, /resend\.dev/);
        return true;
      },
      `${address} did not throw`,
    );
  }
});

test("the sandbox itself is allowed, including plus-tags and case", () => {
  for (const address of [
    "delivered@resend.dev",
    "delivered+a19-invitee-1787383121069@resend.dev",
    "bounced@resend.dev",
    "DELIVERED+BILLING-A19@RESEND.DEV",
    "delivered@resend.dev.", // trailing root dot is legal and must not defeat it
  ]) {
    assert.equal(isSandboxRecipient(address), true, `${address} was refused`);
    assert.doesNotThrow(() => assertRigRecipientIsSandboxed({
      organisation_is_test_rig: true,
      organisation_name: "A19 Portal E2E",
      recipient_email: address,
    }));
  }
});

test("THE GUARD IS INERT OFF A RIG, which is what makes it safe in production", () => {
  // A real Organisation mailing a real parent. This is the production shape, and it
  // must not be touched by any of this.
  for (const flag of [false, null, undefined]) {
    assert.doesNotThrow(() => assertRigRecipientIsSandboxed({
      organisation_is_test_rig: flag,
      organisation_name: "Greenfield Preparatory",
      recipient_email: "a.real.parent@icloud.com",
    }), `flag ${String(flag)} was treated as a rig`);
  }
  // And a personal notice with no organisation at all.
  assert.doesNotThrow(() => assertRigRecipientIsSandboxed({
    recipient_email: "a.real.parent@icloud.com",
  }));
});

test("both builders refuse a rig delivery, not just one of them", () => {
  const rigNotice = {
    ...delivery,
    organisation_is_test_rig: true,
    organisation_name: "A19 Portal E2E",
    recipient_email: "oxen_gravel0m@icloud.com",
  };
  assert.throws(() => buildResendRequest(rigNotice, "re_key"), RigRecipientError);

  const rigInvite = {
    invitation_id: "66666666-6666-4666-8666-666666666666",
    organisation_id: "55555555-5555-4555-8555-555555555555",
    organisation_name: "A19 Portal E2E",
    organisation_is_test_rig: true,
    recipient_email: "someone.real@icloud.com",
    occurred_at: "2026-08-22T07:52:00Z",
    undeliverable_reason: null,
  };
  assert.throws(
    () => buildOrganisationInvitationResendRequest(rigInvite, "re_key", "https://myclick.camera"),
    RigRecipientError,
  );
});

test("the sandbox domain constant is the bare domain, not a pattern", () => {
  // A future edit that made this "@resend.dev" or ".resend.dev" would silently change
  // what isSandboxRecipient compares against, so the shape is asserted rather than assumed.
  assert.equal(SANDBOX_RECIPIENT_DOMAIN, "resend.dev");
});
