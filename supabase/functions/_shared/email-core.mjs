// Pure logic for the owed-notice email drain: the copy, the request shape, and the
// retryable/terminal classification of a Resend response.
//
// WHY THIS IS A SEPARATE .mjs
// Same split as app-notifications-core.mjs / app-notifications.ts: everything that
// does no IO lives here so it can be exercised by `node --test` on a laptop, and
// email.ts is the thin Deno layer that actually reaches the network. There is no
// Deno test job in CI, so anything that can only be tested under Deno is, in
// practice, untested.

// The one place the sender's identity is written down.
// Display name + mailbox on the verified sending domain (DKIM/SPF: myclick.camera).
// Bare addresses look more like automated blast traffic to iCloud / Gmail.
export const NOTICE_FROM_MAILBOX = "support@myclick.camera";
export const NOTICE_FROM_ADDRESS = `myClick <${NOTICE_FROM_MAILBOX}>`;

// Production default, AND -- read this before trusting the override -- the value every
// deployment currently resolves, staging included.
//
// RESEND_ENDPOINT is a Supabase secret an operator would have to set by hand on a
// project. NOTHING IN THIS REPOSITORY SETS IT: not supabase/config.toml, not a
// workflow, not a deploy script. `grep -rIl RESEND_ENDPOINT` matches only this file,
// its test, email.ts, and two prose docs that describe the override as though someone
// had. So the honest reading of "staging may point at a fake" is "staging COULD, and
// does not" -- staging resolves this constant and posts to real Resend, with the real
// key, from the verified myclick.camera domain.
//
// That is how twelve of fifteen sends from the sending domain came to be hard bounces
// addressed to the portal E2E rig's throwaway invitees, and it is why the refusal below
// lives in the request BUILDER rather than in the rig: an endpoint override nobody sets
// protects nothing.
//
// The override still works and is still worth having for a local fake. It is simply not
// load-bearing, and this comment no longer implies that it is.
export const DEFAULT_RESEND_ENDPOINT = "https://api.resend.com/emails";
export const RESEND_ENDPOINT = DEFAULT_RESEND_ENDPOINT;

/** Resolve the Resend HTTP endpoint. Empty / missing env -> production default. */
export function resolveResendEndpoint(getEnv) {
  const raw = typeof getEnv === "function" ? getEnv("RESEND_ENDPOINT") : undefined;
  if (typeof raw === "string" && raw.trim().length > 0) return raw.trim();
  return DEFAULT_RESEND_ENDPOINT;
}

// ---------------------------------------------------------------------------
// THE RESERVED-NAME REFUSAL.
//
// WHAT IT PROTECTS. Every message this file builds is signed by the verified
// myclick.camera sending domain -- the same domain that will carry real invitations to
// real parents. A hard bounce is charged against that domain's reputation at the
// receiving providers, and reputation is the one asset here that cannot be rebuilt on
// demand: lose it and Gmail and iCloud begin filing a school's invitations as spam,
// which looks from the outside exactly like the product not working.
//
// WHY THESE NAMES AND NO OTHERS. RFC 6761 and RFC 2606 set aside .test, .invalid,
// .example and .localhost so they can never be delegated, and park example.com/.net/.org
// so they can never be registered. Mail addressed into them has exactly one possible
// outcome. There is no false positive to trade against: an address here is not
// "probably undeliverable", it is undeliverable by standards-track guarantee, which is
// what makes a blanket refusal safe where a heuristic would not be.
//
// WHY IT LIVES IN THE BUILDER AND NOT IN THE TEST RIG. The rig that caused this was
// only the first caller to reach for a throwaway address; the next one has not been
// written yet. A refusal inside the one function every send must pass through holds for
// callers nobody has thought of, which neither a tidier fixture nor an endpoint
// override does.
//
// IT FAILS LOUD, NOT QUIET. It throws rather than dropping the message, and email.ts
// turns the throw into a TERMINAL send result so the delivery row lands in 'failed'
// carrying this sentence in email_last_error -- readable from
// get_organisation_invitation_email_states and from the Members table. Nothing is
// swallowed, and nothing retries: a reserved name is not a bad minute, it is a bad
// address, which is the same reading classifyEmailFailure already gives every other 4xx.
// ---------------------------------------------------------------------------

// Reserved TOP-level labels (RFC 6761 section 6, RFC 2606 section 2). Never delegable.
export const RESERVED_RECIPIENT_TLDS = Object.freeze([
  "test",
  "invalid",
  "example",
  "localhost",
]);

// Reserved SECOND-level names (RFC 2606 section 3). IANA parks these for documentation:
// they resolve, but they accept no mail, so a send is still a bounce. Sub-domains count
// too -- they sit under a delegation nobody can receive on.
export const RESERVED_RECIPIENT_DOMAINS = Object.freeze([
  "example.com",
  "example.net",
  "example.org",
]);

// ---------------------------------------------------------------------------
// THE TEST-RIG REFUSAL
// ---------------------------------------------------------------------------
// A SECOND REFUSAL, ON THE SAME PRINCIPLE AND IN THE SAME PLACE. The reserved-name
// guard above protects the sending domain from bounces. This one protects PEOPLE from
// the rig: an Organisation flagged is_test_rig may only mail Resend's sandbox.
//
// WHAT IT IS FOR, PRECISELY. The rig already picks sandbox addresses for the two
// recipients it invents -- the invitee and the billing address -- and the comment on
// the latter says why: "nothing mails it yet" is the assumption that put the invitee
// address on the bounce list. It was right, and it did not go far enough. The rig also
// mails recipients it does NOT invent: licence-allocate-return climbs the ladder on the
// admin self by design, so every run mails whatever real address that account carries.
// On 2026-08-22 that sent a live "has stopped funding your Streaming licence" notice to
// a real inbox. Nothing bounced, so no existing guard had anything to say about it.
//
// WHY THE FLAG AND NOT AN ADDRESS ALLOWLIST. The rig's members are ordinary accounts
// with ordinary addresses; there is nothing about one to recognise. is_test_rig is the
// only thing that knows this Organisation is not real, so it is the only honest
// predicate. It is read off the claim RPC, which already joins public.organisation.
//
// INERT IN PRODUCTION, BY CONSTRUCTION. A real Organisation has is_test_rig false and a
// personal account notice carries no organisation at all, so both read as "not a rig"
// and the guard returns without looking at the address. It can only ever fire on a row
// somebody deliberately flagged.
//
// IT FAILS LOUD, exactly like its sibling: a throw, turned into a TERMINAL send result,
// landing in email_last_error where a person reads it. A rig mailing a real person is
// not a bad minute to retry -- it is a fixture that needs fixing.
// ---------------------------------------------------------------------------

// Resend's own sandbox domain. delivered@, bounced@ and complained@ on it are addresses
// Resend documents as safe to send to; a plus-tag makes each send unique without
// leaving the sandbox. Sub-domains are NOT accepted -- resend.dev.example.com is not
// Resend's, and a suffix check that let it through would be the whole hole again.
export const SANDBOX_RECIPIENT_DOMAIN = "resend.dev";

/** -> true when the address is inside Resend's sandbox domain. */
export function isSandboxRecipient(address) {
  const value = String(address ?? "").trim().toLowerCase();
  const at = value.lastIndexOf("@");
  if (at < 0) return false;
  // Same trailing-root-dot normalisation as reservedRecipientLabel, for the same reason.
  const domain = value.slice(at + 1).replace(/\.+$/, "");
  return domain === SANDBOX_RECIPIENT_DOMAIN;
}

// Its own class, for the same reason UnsendableRecipientError has one: email.ts must be
// able to tell a rig refusal from a genuine defect, and both from a bad address.
export class RigRecipientError extends Error {
  constructor(recipient, organisationName) {
    super(
      `email: refusing to send to ${recipient} - ${organisationName ?? "this Organisation"} ` +
        `is flagged is_test_rig, and a test Organisation may only mail Resend's ` +
        `${SANDBOX_RECIPIENT_DOMAIN} sandbox. A real address here means the rig is ` +
        `about to mail a real person; give the fixture a sandbox address instead`,
    );
    this.name = "RigRecipientError";
    this.recipient = recipient;
    this.organisationName = organisationName ?? null;
  }
}

/**
 * Throws RigRecipientError when a test-rig Organisation is about to mail outside the
 * sandbox. A delivery with no rig flag, or the flag false, returns without inspecting
 * the address at all.
 */
export function assertRigRecipientIsSandboxed(delivery) {
  if (delivery?.organisation_is_test_rig !== true) return delivery;
  if (isSandboxRecipient(delivery.recipient_email)) return delivery;
  throw new RigRecipientError(
    String(delivery.recipient_email ?? "").trim(),
    delivery.organisation_name,
  );
}

// Its own class so email.ts can tell THIS refusal apart from the other things a build
// can throw (a missing organisation name, an unparseable occurred_at). Those are
// defects to surface as defects; this one is a known-terminal address, and the two
// deserve different endings.
export class UnsendableRecipientError extends Error {
  constructor(recipient, reservedLabel) {
    super(
      `email: refusing to send to ${recipient} - ${reservedLabel} is a reserved name ` +
        `(RFC 2606 / RFC 6761) that can never receive mail, so the send could only ` +
        `hard-bounce against the ${NOTICE_FROM_MAILBOX.split("@")[1]} sending domain`,
    );
    this.name = "UnsendableRecipientError";
    this.recipient = recipient;
    this.reservedLabel = reservedLabel;
  }
}

/**
 * -> the reserved label an address falls under (".test", "example.com"), or null when
 * the address is sendable.
 *
 * A string with no "@" returns null rather than a label: that is a different defect, and
 * the "no recipient address" guards in the two builders already own it. This answers one
 * question.
 */
export function reservedRecipientLabel(address) {
  const value = String(address ?? "").trim().toLowerCase();
  const at = value.lastIndexOf("@");
  if (at < 0) return null;
  // A trailing root dot ("parent@example.test.") is legal in a domain name and would
  // otherwise walk straight past a suffix check.
  const domain = value.slice(at + 1).replace(/\.+$/, "");
  if (domain.length === 0) return null;

  for (const reserved of RESERVED_RECIPIENT_DOMAINS) {
    if (domain === reserved || domain.endsWith(`.${reserved}`)) return reserved;
  }
  const tld = domain.slice(domain.lastIndexOf(".") + 1);
  if (RESERVED_RECIPIENT_TLDS.includes(tld)) return `.${tld}`;
  return null;
}

/** Throws UnsendableRecipientError when the address can only bounce. */
export function assertSendableRecipient(address) {
  const reservedLabel = reservedRecipientLabel(address);
  if (reservedLabel) {
    throw new UnsendableRecipientError(String(address ?? "").trim(), reservedLabel);
  }
  return address;
}

// ---------------------------------------------------------------------------
// THE COPY. One place, so changing what a parent reads is a one-file edit.
//
// Two rules hold this text, and neither is a style preference:
//
//   1. It names the ORGANISATION and never a person (ADR-0056). A staff member's
//      display name is E2EE and organisation_membership has no name column, so
//      the acting administrator's EMAIL ADDRESS would be the only identifier the
//      server could resolve, and that is not something to hand to a parent.
//      "They" is the school.
//   2. It is honest about the limit. We cannot reach into anyone's device, so
//      the email says so rather than implying photos are recalled.
// ---------------------------------------------------------------------------
export function buildSponsorshipWithdrawnEmail(organisationName) {
  const org = requireOrganisationName(organisationName);
  return {
    subject: `${org} has stopped funding your Streaming licence`,
    text: [
      "Hi,",
      "",
      `${org} was paying for your myClick Streaming licence. They've stopped, so it has ended.`,
      "",
      "You're back exactly where you were before they started paying. Nothing of your own has been taken away.",
      "",
      `You'll stop receiving new streamed photos - not just ${org}'s, because the licence they funded covered your whole myClick. The exception is if you already pay for yourself, or if the free trial your account started with is still running. Photos already on your phone stay there - we can't reach into anyone's device to remove a photo, and we wouldn't.`,
      "",
      "If you'd like to keep receiving photos, you can subscribe in the app.",
      "",
      "If this looks wrong, just reply. This address reaches a person.",
      "",
      "myClick",
      NOTICE_FROM_MAILBOX,
      "",
    ].join("\n"),
  };
}

// No silent fallback: an unrecognised kind is a programming error, and sending a
// parent a generic email would be worse than failing loudly.
export function buildAccountNoticeEmail(delivery) {
  switch (delivery.kind) {
    case "sponsorship-withdrawn":
      return buildSponsorshipWithdrawnEmail(delivery.organisation_name);
    default:
      throw new Error(`email: unsupported account notice kind ${delivery.kind}`);
  }
}

// ---------------------------------------------------------------------------
// A20 — Organisation invitation email.
//
// Hung on organisation_invitation, not account_notice_delivery. Names the
// Organisation only (ADR-0056). Carries NO one-tap sign-in credential (register
// decision 4). The link is the org-invite landing page, not Click /join and not
// the console ?invite= path (that path stays for existing console sessions).
// ---------------------------------------------------------------------------
export const ORGANISATION_INVITE_PATH = "/org-invite";

// ---------------------------------------------------------------------------
// A28 — WHY THE LICENCE COPY STOPPED HEDGING. History, kept short because the rules
// it established are restated below where they now live.
//
// The sentence used to read "Your licence, if they held one for you, becomes active
// when you accept." That was not caution, it was a defect wearing caution's clothes:
// invite_organisation_members_by_email took no product, so the seat could only be
// reserved from the Members row AFTER the mail had been queued, and the email was
// licence-less BY CONSTRUCTION every single time. A28 moved the reservation into the
// mint and claim_organisation_invitation_emails now returns the product, so there is an
// answer and the reader gets it. A30 then moved that answer out of its own paragraph
// and into the first sentence — see the block below.
// ---------------------------------------------------------------------------

// ---------------------------------------------------------------------------
// A30 (founder decision 2026-08-15) — THE LICENCE MOVES INTO THE LEDE, AND THE MAIL
// BECOMES THREE STEPS.
//
// A28 put the licence in a paragraph of its own, below the greeting and above the link.
// A30 makes it the FIRST SENTENCE, joined to the invitation itself, because those are
// one fact and not two: this Organisation wants you, and they have already paid for you
// to be here. Splitting them made the reader do the joining.
//
// EVERY A28 DECISION SURVIVES THE MOVE, and they are restated here rather than left in
// the paragraph above because that paragraph now describes a shape that no longer
// exists:
//   * NAME THE PRODUCT, NEVER THE PRICE. The reader is not paying. A rand figure in a
//     sentence whose whole job is to remove the worry "am I being signed up for
//     something" is what would put the worry back.
//   * SAY WHAT THE LICENCE DOES, in one clause, because "a Streaming licence" means
//     nothing to somebody who has never heard of myClick.
//   * NO LICENCE IS A REAL STATE AND SAYS SO OUT LOUD. An administrator can set an
//     invited row's licence to None. What is NOT reachable is a mail promising a licence
//     nobody reserved: those are held UNSENT at email_state = 'awaiting_seat'.
//   * AN UNKNOWN PRODUCT THROWS. No silent fallback to whichever branch was written
//     last.
//
// THE SENTENCE IS BUILT ONCE AND HANDED TO BOTH HALVES. Two copies of a paragraph this
// careful is two paragraphs that drift, and the HTML twin is the one nobody reads while
// editing.
// ---------------------------------------------------------------------------
export function organisationInviteLicenceSentence(organisationName, heldProduct) {
  const org = requireOrganisationName(organisationName);
  if (heldProduct === null || heldProduct === undefined || heldProduct === "") {
    // THE NO-LICENCE LEDE. Written for the case A28 named and the mock never drew.
    // It has three jobs and does them in this order: say who invited you, say plainly
    // that no licence came with it, and make sure the reader does not conclude they
    // were sent nothing. The last clause is the honest limit — we genuinely do not know
    // whether their Organisation meant to include one, so it points at the person who
    // does rather than guessing on their behalf.
    return `${org} has invited you to join them on myClick. No licence comes with this invitation - nothing is billed to you either way, and you can still join them. If you were expecting one, ask whoever runs your Organisation.`;
  }
  const does = {
    photographer: "That lets you take and send photos for them, and receive photos too.",
    streaming: "That lets you receive the photos they send.",
  }[heldProduct];
  if (!does) {
    throw new Error(`email: unsupported organisation licence product ${heldProduct}`);
  }
  const label = heldProduct === "photographer" ? "Photographer" : "Streaming";
  return `${org} has invited you to join them on myClick, and they are covering a ${label} licence for you. ${does} They are paying for it, so nothing is billed to you.`;
}

// The last line of step 3. It is the licence sentence's other half: the lede says a
// licence is being shared with you, and this says WHEN it starts, at the exact moment
// the reader is about to press the link.
//
// THE NO-LICENCE VARIANT DOES NOT PROMISE ONE, and does not leave the reader wondering
// whether accepting was worth it either. Accepting really does do something — it puts
// them in the Organisation — and a licence added afterwards really does start working on
// its own, because set_organisation_member_licence assigns the seat server-side and
// nothing is asked of them a second time. Both halves of that are true, so both are said.
export function organisationInviteAcceptLine(organisationName, heldProduct) {
  const org = requireOrganisationName(organisationName);
  if (heldProduct === null || heldProduct === undefined || heldProduct === "") {
    return `Accepting puts you in ${org}. If they add a licence for you later it starts working on its own - you will not have to do any of this again.`;
  }
  const label = { photographer: "Photographer", streaming: "Streaming" }[heldProduct];
  if (!label) {
    throw new Error(`email: unsupported organisation licence product ${heldProduct}`);
  }
  return `Your ${label} licence starts working the moment you accept.`;
}

export function organisationInviteUrl(invitationId, baseOrigin = "https://myclick.camera") {
  if (!invitationId || typeof invitationId !== "string") {
    throw new Error("email: organisation invitation requires an invitation id");
  }
  const origin = typeof baseOrigin === "string" && baseOrigin.trim().length > 0
    ? baseOrigin.replace(/\/$/, "")
    : "https://myclick.camera";
  return `${origin}${ORGANISATION_INVITE_PATH}?invite=${encodeURIComponent(invitationId)}`;
}

// ---------------------------------------------------------------------------
// A30 — THE MAIL IS THREE STEPS, AND STEP 2 IS WHY.
//
// THE DEFECT IT PAYS OFF, which happened to the founder on 2026-08-15 with a real
// invitation in a real inbox: he tapped the link while signed in as a DIFFERENT
// account, and the app reported success. An addressed invitation is not a bearer token
// — accept_organisation_invitation refuses any caller whose own confirmed address does
// not match — and the mail NEVER SAID WHICH ADDRESS IT WORKED FROM. Naming it costs
// nothing, because the mail is already sitting in that exact inbox. That is the whole
// of step 2 and it is the reason this change exists.
//
// THE PROSE BECAME A LIST because there are genuinely three acts, they must happen in
// order, and two of them are things the reader does somewhere other than in this email.
// A paragraph asking somebody to install an app, sign in as a particular person and then
// come back to a link is a paragraph they will get half-right.
//
// STEP 1 PROMISES NO LINK IT CANNOT KEEP. There is no App Store listing and a public
// TestFlight link was declined — a public link would let anybody ever forwarded one
// install the app. So the honest step is that the Organisation sends one. The
// /org-invite landing page already says exactly this ("whoever invited you will send you
// an install link"), and the two surfaces staying in agreement is the point: a reader who
// follows the link must not be told something different by the page they land on. The day
// a listing exists, this one line becomes the link and nothing else in the mail moves.
//
// WHAT IT REPLACED WAS ALSO WRONG. The old closing line read "If you do not have myClick
// yet, the page will offer the app download" — and the page offers no download, by
// deliberate decision. The mail was promising something the landing page had already
// decided not to do.
//
// THE LICENCE IS NOW SAID TWICE, ON PURPOSE, and that is not the repetition this
// codebase usually refuses. Once in the lede, because it is the reason to keep reading;
// once at the foot of step 3, because that is the instant the reader's thumb is over
// the link and "starts working the moment you accept" answers the question they are
// holding right then. Both come from ONE builder each, so they cannot drift.
// ---------------------------------------------------------------------------

// AN OPTIONS OBJECT, NOT A SIXTH POSITIONAL ARGUMENT. It already carried four, and
// `build(org, id, undefined, "streaming", "a@b.test", null)` is a call nobody can read
// and everybody eventually mis-orders — two of those four are strings that would swap
// silently. Every call site names what it passes.
export function buildOrganisationInvitationEmail({
  organisationName,
  invitationId,
  recipientEmail,
  baseOrigin,
  heldProduct = null,
  adminMessage = null,
} = {}) {
  const org = requireOrganisationName(organisationName);
  const link = organisationInviteUrl(invitationId, baseOrigin);
  const licence = organisationInviteLicenceSentence(org, heldProduct);
  const accept = organisationInviteAcceptLine(org, heldProduct);
  // NO SILENT FALLBACK ON THE ADDRESS. Step 2 is the entire point of this rewrite, and
  // "Sign in as " with a gap after it is worse than no email at all: it would read as a
  // broken message from a product whose whole pitch is that it is careful. The claim
  // guarantees a non-null recipient_email by the time the mailer runs (an unaddressed
  // row comes back with an undeliverable_reason and is never sent), so reaching here
  // without one is a programming error and is treated as one.
  const recipient = typeof recipientEmail === "string" ? recipientEmail.trim() : "";
  if (recipient.length === 0) {
    throw new Error(
      "email: organisation invitation requires the address it was sent to; the mail names it in step 2",
    );
  }
  const message = normaliseAdminMessage(adminMessage);

  // Subject reads as an organisation message, not a product blast. Avoid stacking
  // the brand name twice (e.g. "myClick Organisation invited you to myClick"),
  // which iCloud and Gmail treat more like marketing than a person-to-person invite.
  //
  // THE ORDER OF THE FIRST THREE BLOCKS IS A DECISION. Lede (who wants you, and what
  // they have paid for), then THE ORGANISATION'S OWN WORDS, then ours. A school's
  // sentence about which shoot this is beats our sentence about what a camera does,
  // every time, for a reader deciding in two seconds whether this mail is for them.
  const text = [
    "Hi,",
    "",
    licence,
    ...(message ? ["", ...adminMessageTextBlock(org, message)] : []),
    "",
    "myClick is a camera that keeps your people in the photo and quietly obscures everyone else's children. On-device, end-to-end encrypted.",
    "",
    "1. GET THE APP",
    ...indentWrap(
      `myClick is in closed testing, so it is not on the App Store yet. ${org} will send you an install link.`,
    ),
    "",
    `2. SIGN IN AS ${recipient}`,
    ...indentWrap(
      "This invitation was sent to that address and only works from that account. Signing in as anybody else will not let you accept it.",
    ),
    "",
    "3. OPEN YOUR INVITATION",
    // NOT wrapped. A link broken across two lines is a link half the clients in the
    // world will not turn into one target, and the reader is left assembling it by hand.
    `   ${link}`,
    "",
    ...indentWrap(accept),
    "",
    "If this looks wrong, just reply. This address reaches a person.",
    "",
    "myClick",
    NOTICE_FROM_MAILBOX,
    "",
  ].join("\n");
  return {
    subject: `Invitation from ${org}`,
    text,
    html: organisationInvitationHtml({ org, link, licence, accept, recipient, message }),
  };
}

// HARD-WRAP FOR THE INDENTED STEP DETAILS, and only for those.
//
// The ordinary paragraphs above are left as single long lines, which is what every
// other email in this file does and what a mail client handles perfectly well. The step
// details cannot be: they hang under a numbered heading, and a client re-wrapping a long
// one starts the continuation at column zero, which reads as the list having ended.
// The org name and the accept line are both variable length, so the wrap has to be
// computed rather than typed in.
//
// A WORD LONGER THAN THE WIDTH IS NEVER BROKEN. The only such word here would be a URL,
// and a link split across two lines is a link half the clients in the world will not
// turn into one target — so it overhangs instead. (The link itself is not passed through
// this function at all; this is the guarantee for anything that ever is.)
function indentWrap(value, indent = "   ", width = 69) {
  const words = String(value).split(/\s+/).filter(Boolean);
  const lines = [];
  let line = "";
  for (const word of words) {
    if (line === "") line = word;
    else if (line.length + 1 + word.length <= width) line += ` ${word}`;
    else {
      lines.push(line);
      line = word;
    }
  }
  if (line !== "") lines.push(line);
  return lines.map((one) => indent + one);
}

// The plain-text half of the administrator's block. A ruled heading rather than an
// indent, because the message is the one part of this mail somebody else wrote and it
// has to be unmistakably theirs — a reader must never take a school's sentence for one
// of ours, or the reverse.
//
// THE RULE IS THE HEADING'S OWN LENGTH, so it fits whatever the Organisation is called
// without a wrapping guess. The message's own line breaks are kept exactly as typed:
// somebody who wrote a list wrote a list.
function adminMessageTextBlock(org, message) {
  const heading = `Message from ${org}`;
  return [heading, "-".repeat(heading.length), ...message.split("\n")];
}

// Blank, whitespace and the wrong type all mean "no message". The server already
// normalises a blank to NULL and 0130's CHECK makes that the only representable form,
// so this is the second lock on a door that should be shut — but an empty
// "Message from Greenfield Preparatory" heading over nothing is exactly the sort of
// thing that reaches an inbox once and is remembered for a year.
//
// CRLF IS FOLDED TO LF because a textarea on Windows submits \r\n, and a stray \r
// inside the HTML half would otherwise ride through the escape untouched.
function normaliseAdminMessage(value) {
  if (typeof value !== "string") return null;
  const trimmed = value.replace(/\r\n?/g, "\n").trim();
  return trimmed.length === 0 ? null : trimmed;
}

// Simple multipart HTML twin of the plain-text invite. No tracking pixels, no
// marketing layout — filters prefer text+html alignment over HTML-only blasts.
//
// EVERY SENTENCE IS BUILT ONCE AND HANDED TO BOTH HALVES, rather than written out
// twice. Two copies of copy this careful is two copies that drift, and the HTML twin is
// the one nobody reads while editing.
function organisationInvitationHtml({ org, link, licence, accept, recipient, message }) {
  const safeOrg = escapeHtml(org);
  const safeLink = escapeHtml(link);
  const step = "margin: 0 0 0.9rem;";
  const detail = "margin: 0.15rem 0 0; color: #555;";
  return [
    "<!DOCTYPE html>",
    '<html lang="en"><head><meta charset="utf-8"><title>Invitation</title></head>',
    '<body style="font-family: -apple-system, Helvetica, Arial, sans-serif; font-size: 16px; line-height: 1.5; color: #111; max-width: 40rem;">',
    "<p>Hi,</p>",
    `<p>${escapeHtml(licence)}</p>`,
    ...(message ? [adminMessageHtmlBlock(safeOrg, message)] : []),
    "<p>myClick is a camera that keeps your people in the photo and quietly obscures everyone else's children. On-device, end-to-end encrypted.</p>",
    // <ol> rather than three paragraphs: the order is the instruction, and a mail
    // client that strips the styling still renders 1, 2, 3.
    '<ol style="padding-left: 1.2rem;">',
    `<li style="${step}"><strong>Get the app</strong>`,
    `<p style="${detail}">myClick is in closed testing, so it is not on the App Store yet. ${safeOrg} will send you an install link.</p></li>`,
    `<li style="${step}"><strong>Sign in as ${escapeHtml(recipient)}</strong>`,
    `<p style="${detail}">This invitation was sent to that address and only works from that account. Signing in as anybody else will not let you accept it.</p></li>`,
    `<li style="${step}"><strong>Open your invitation</strong>`,
    `<p style="${detail}"><a href="${safeLink}">${safeLink}</a></p>`,
    `<p style="${detail}">${escapeHtml(accept)}</p></li>`,
    "</ol>",
    "<p>If this looks wrong, just reply. This address reaches a person.</p>",
    `<p>myClick<br>${escapeHtml(NOTICE_FROM_MAILBOX)}</p>`,
    "</body></html>",
  ].join("");
}

// THE ADMINISTRATOR'S OWN WORDS, AND THE ORDER OF THE TWO TRANSFORMS IS THE WHOLE
// SAFETY PROPERTY.
//
// ESCAPE FIRST, THEN NEWLINE TO <br>. Done the other way round the <br> tags we insert
// are themselves escaped into visible &lt;br&gt; — which is merely ugly — but worse,
// any writer who "fixes" that by escaping first-except-the-breaks has reopened the hole.
// The message is MULTI-LINE where the organisation name is not, which is exactly why
// this is the one place in this file where escaping is not a single call: the org name
// could never carry a newline, so nothing before A30 had to think about the order.
//
// IT IS HEADED WITH THE ORGANISATION AND NEVER A PERSON (ADR-0056). A staff member's
// display name is E2EE and organisation_membership has no name column, so the acting
// administrator's EMAIL ADDRESS would be the only identifier the server could resolve —
// which is not something to hand to a parent. The administrator is architecturally
// unnameable, and the heading says "the school", which is also the truer statement of
// who is speaking.
function adminMessageHtmlBlock(safeOrg, message) {
  const body = escapeHtml(message).replace(/\n/g, "<br>");
  return [
    '<div style="border-left: 3px solid #d4d4d8; padding: 0.1rem 0 0.1rem 0.9rem; margin: 1.1rem 0;">',
    `<p style="margin: 0 0 0.35rem; font-weight: 600;">Message from ${safeOrg}</p>`,
    `<p style="margin: 0;">${body}</p>`,
    "</div>",
  ].join("");
}

function escapeHtml(value) {
  return String(value)
    .replace(/&/g, "&amp;")
    .replace(/</g, "&lt;")
    .replace(/>/g, "&gt;")
    .replace(/"/g, "&quot;")
    .replace(/'/g, "&#39;");
}

export function buildOrganisationInvitationResendRequest(delivery, apiKey, baseOrigin, opts = {}) {
  if (!delivery?.invitation_id) {
    throw new Error("email: organisation invitation requires an invitation id");
  }
  if (!delivery.recipient_email) {
    throw new Error("email: refusing to send an organisation invitation with no recipient address");
  }
  // Before a single byte of copy is composed. See THE RESERVED-NAME REFUSAL above: an
  // address in a reserved name can only hard-bounce, and the bounce is charged to the
  // domain that will carry real invitations.
  assertSendableRecipient(delivery.recipient_email);
  // And see THE TEST-RIG REFUSAL: a flagged Organisation may only mail the sandbox.
  // Inert on every real Organisation, so this costs a boolean read in production.
  assertRigRecipientIsSandboxed(delivery);
  // held_product is the seat ACTUALLY reserved for this invitation (A28), read off
  // the licence row by claim_organisation_invitation_emails. Undefined on a delivery
  // shape that predates A28 is read as "no licence", which is the honest reading:
  // the copy then names none rather than promising one nobody reserved.
  //
  // recipient_email is passed as WELL as being the envelope's `to`, because A30's step 2
  // names it in the body: the mail now says which account the invitation works from,
  // which is the one thing it never said and the reason somebody tapped it while signed
  // in as the wrong person. Guaranteed non-null by the guard immediately above.
  //
  // invitation_message is undefined on a pre-A30 delivery shape and is read as "no
  // message", which needs no branch: the block simply is not drawn.
  const email = buildOrganisationInvitationEmail({
    organisationName: delivery.organisation_name,
    invitationId: delivery.invitation_id,
    recipientEmail: delivery.recipient_email,
    baseOrigin,
    heldProduct: delivery.held_product ?? null,
    adminMessage: delivery.invitation_message ?? null,
  });
  // Same idempotency shape as account notices: id + occurred_at, so a crash
  // reclaim collapses and a genuinely new invite (new row / new occurred_at) sends.
  const keyBody = {
    delivery_id: delivery.invitation_id,
    occurred_at: delivery.occurred_at,
  };
  return {
    url: resolveResendEndpoint(opts.getEnv),
    init: {
      method: "POST",
      headers: {
        authorization: `Bearer ${apiKey}`,
        "content-type": "application/json",
        "Idempotency-Key": idempotencyKeyFor(keyBody),
      },
      body: JSON.stringify({
        from: NOTICE_FROM_ADDRESS,
        to: [delivery.recipient_email],
        subject: email.subject,
        text: email.text,
        html: email.html,
      }),
    },
  };
}

function requireOrganisationName(name) {
  const trimmed = typeof name === "string" ? name.trim() : "";
  if (trimmed.length === 0) {
    // The name appears in the subject and twice in the body. A blank would read
    // as " has stopped funding your Streaming licence" -- send nothing instead.
    throw new Error("email: account notice requires an organisation name");
  }
  return trimmed;
}

// ---------------------------------------------------------------------------
// THE DUPLICATE-SEND GUARD.
//
// The dangerous window is between "Resend accepted the message" and
// "mark_account_notice_delivery committed". A crash in there leaves the row in
// 'sending'; fifteen minutes later the claim reclaims it and the drain sends
// again. The push dispatchers tolerate exactly this because a duplicate push is
// free. A second email telling a parent their child's licence has lapsed is not
// free: it reads as a second lapse, and it is the kind of thing that makes
// someone distrust everything else the product says.
//
// Resend's Idempotency-Key header collapses a repeat send into the original
// message. The key is the delivery row's id PLUS its occurred_at, and it needs
// both halves because there are two situations that look identical from the row
// id alone and must NOT be treated the same:
//
//   * A RETRY OF THE SAME EVENT. The crash window above: the row is reclaimed
//     fifteen minutes later with occurred_at UNCHANGED, so the key is identical
//     and Resend collapses the repeat. This is the case the key exists for, and
//     it is fully covered.
//
//   * A GENUINELY DIFFERENT EVENT ON THE SAME ROW. A parent is re-sponsored and
//     then dropped a second time. _enqueue_account_notice RE-ARMS the live row
//     rather than inserting a new one (0108's partial unique index covers only
//     'pending' and 'sending'), so the id is unchanged -- but it updates
//     occurred_at. That is a second lapse and the parent is owed a second email.
//     The changed occurred_at changes the key, so it sends.
//
// This is the half that makes mark_account_notice_delivery's newer-event guard
// mean something. That guard pushes a mid-send re-arm back to pending precisely
// so it is sent again; keying on the id alone would have let Resend swallow that
// re-send, and the guard would have been decorative.
//
// A genuinely new NOTICE (rather than a re-arm) gets a new row and a new id
// anyway, so it is never deduplicated against an older one.
//
// WHY occurred_at IS NORMALISED RATHER THAN INTERPOLATED RAW.
// The key must not vary for the same logical event because of formatting drift.
// A timestamptz can legitimately reach us as '2026-07-29T09:00:00+00:00',
// '...Z', or with a different number of fractional digits depending on the
// serialiser and on whether the stored value has trailing zeros. Interpolating
// the raw string would make two reads of ONE event produce two keys and send a
// duplicate -- the exact failure this header exists to prevent. Normalising to
// epoch MICROSECONDS collapses every such spelling to one value while keeping
// full timestamptz precision (Postgres stores microseconds, so nothing is lost
// and two events a microsecond apart still differ).
//
// Resend expires idempotency keys after 24 hours. Every retry path here is
// bounded well inside that (five attempts, backoff capped at an hour), so the
// window that matters is always covered.
// ---------------------------------------------------------------------------

// Accepts the ISO-8601 shapes Postgres/PostgREST emit for a timestamptz.
const TIMESTAMPTZ = /^(\d{4})-(\d{2})-(\d{2})[T ](\d{2}):(\d{2}):(\d{2})(?:\.(\d{1,9}))?(Z|z|[+-]\d{2}(?::?\d{2})?)?$/;

// -> epoch microseconds as a decimal string. Deterministic for one instant, no
// matter how that instant was spelled on the wire.
export function canonicalOccurredAt(value) {
  if (typeof value !== "string" || value.trim().length === 0) {
    // No silent fallback to the bare id: that would quietly re-merge the two
    // cases above and swallow a second lapse.
    throw new Error("email: account notice requires an occurred_at to build an idempotency key");
  }
  const m = TIMESTAMPTZ.exec(value.trim());
  if (!m) {
    throw new Error(`email: unparseable occurred_at ${value}`);
  }
  const [, year, month, day, hour, minute, second, fraction = "", offset] = m;

  // setUTCFullYear rather than Date.UTC: Date.UTC maps a two-digit-looking year
  // like 0026 into 1926.
  const at = new Date(0);
  at.setUTCFullYear(Number(year), Number(month) - 1, Number(day));
  at.setUTCHours(Number(hour), Number(minute), Number(second), 0);
  let seconds = BigInt(Math.floor(at.getTime() / 1000));

  // A missing offset is treated as UTC. Postgres always sends one for a
  // timestamptz; this is the documented reading, not a guess left implicit.
  if (offset && offset !== "Z" && offset !== "z") {
    const sign = offset[0] === "-" ? -1n : 1n;
    const digits = offset.slice(1).replace(":", "");
    const offsetSeconds =
      BigInt(Number(digits.slice(0, 2))) * 3600n +
      BigInt(Number(digits.slice(2) || "0")) * 60n;
    seconds -= sign * offsetSeconds;
  }

  // Pad/truncate the fraction to exactly 6 digits so '.1' and '.100000' agree.
  const micros = BigInt((fraction + "000000").slice(0, 6));
  return (seconds * 1000000n + micros).toString();
}

export function idempotencyKeyFor(delivery) {
  if (!delivery?.delivery_id) {
    throw new Error("email: cannot build an idempotency key without a delivery id");
  }
  // A uuid contains no colon, so the pair cannot be ambiguous. Left readable
  // rather than hashed: the key is short and bounded, and being able to read the
  // row and the event straight off Resend's dashboard is worth more than the
  // fixed length a hash would buy.
  return `${delivery.delivery_id}:${canonicalOccurredAt(delivery.occurred_at)}`;
}

export function buildResendRequest(delivery, apiKey, opts = {}) {
  const email = buildAccountNoticeEmail(delivery);
  if (!delivery.recipient_email) {
    throw new Error("email: refusing to send an account notice with no recipient address");
  }
  // See THE RESERVED-NAME REFUSAL above. Same guard as the invitation builder, because
  // the protection is of the SENDING DOMAIN and both lanes sign with it.
  assertSendableRecipient(delivery.recipient_email);
  // See THE TEST-RIG REFUSAL. THIS is the lane that carried the live notice to a real
  // inbox on 2026-08-22 -- the sponsorship-withdrawal mail the rig sends to the admin
  // self every time licence-allocate-return runs.
  assertRigRecipientIsSandboxed(delivery);
  return {
    url: resolveResendEndpoint(opts.getEnv),
    init: {
      method: "POST",
      headers: {
        authorization: `Bearer ${apiKey}`,
        "content-type": "application/json",
        "Idempotency-Key": idempotencyKeyFor(delivery),
      },
      body: JSON.stringify({
        from: NOTICE_FROM_ADDRESS,
        to: [delivery.recipient_email],
        subject: email.subject,
        text: email.text,
      }),
    },
  };
}

// ---------------------------------------------------------------------------
// Retryable vs terminal, same shape as isRetryableApnsStatus/classifyApnsFailure.
//
// 429 is rate limiting and 5xx is Resend having a bad minute: both are worth
// another attempt. Every other 4xx is us -- a bad address, a rejected sender, a
// malformed body -- and retrying it four more times only delays the moment
// someone notices, so it fails immediately with the reason attached.
// ---------------------------------------------------------------------------
export function isRetryableEmailStatus(status) {
  return status === 429 || status >= 500;
}

export function classifyEmailFailure(status, reason) {
  return {
    ok: false,
    status,
    retry: isRetryableEmailStatus(status),
    reason,
  };
}

// ---------------------------------------------------------------------------
// A48 — THE ID RESEND HANDS BACK, WHICH IS THE ONLY KEY A BOUNCE HAS.
//
// The A48 probe against the live account established the whole of Resend's success
// contract: POST /emails answers `{ "id": "<uuid>" }` and nothing else. The bounce
// webhook then carries that same uuid as data.email_id. sendResend was reading the
// response body only on FAILURE, to pull a human reason out of it, and throwing the
// success body away -- so nothing on this side of the wire ever saw the id, and a bounce
// arriving an hour later had nothing to join back to.
//
// IT RETURNS NULL RATHER THAN THROWING, and that is a deliberate trade rather than a
// missing guard. By the time this is called the email HAS BEEN SENT: Resend answered 2xx
// and a message is on its way to a real parent. Throwing here would put the invitation
// back to 'pending' and the drain would send it AGAIN. A send we cannot later join to a
// bounce is a smaller failure than a duplicate email, so the null propagates, the row is
// still marked sent, and the dispatcher logs the shape it could not read.
// ---------------------------------------------------------------------------
export function readResendMessageId(body) {
  if (!body || typeof body !== "object") return null;
  const id = body.id;
  if (typeof id !== "string") return null;
  const trimmed = id.trim();
  return trimmed.length > 0 ? trimmed : null;
}
