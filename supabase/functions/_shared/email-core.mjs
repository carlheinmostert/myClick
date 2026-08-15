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

// Production default. Staging / portal E2E may override via RESEND_ENDPOINT so
// a test run can point at a local fake and never mail real parents. The override
// is read at request-build time (see resolveResendEndpoint); this constant stays
// the documented default and the value every unit test that does not opt in sees.
export const DEFAULT_RESEND_ENDPOINT = "https://api.resend.com/emails";
export const RESEND_ENDPOINT = DEFAULT_RESEND_ENDPOINT;

/** Resolve the Resend HTTP endpoint. Empty / missing env -> production default. */
export function resolveResendEndpoint(getEnv) {
  const raw = typeof getEnv === "function" ? getEnv("RESEND_ENDPOINT") : undefined;
  if (typeof raw === "string" && raw.trim().length > 0) return raw.trim();
  return DEFAULT_RESEND_ENDPOINT;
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
// A28 — THE LICENCE PARAGRAPH, AND WHY IT STOPPED HEDGING.
//
// This paragraph used to read: "Your licence, if they held one for you, becomes
// active when you accept." That sentence was not caution, it was a defect wearing
// caution's clothes. invite_organisation_members_by_email took no product, so the
// seat could only be reserved from the Members row AFTER the mail had been queued —
// the email was licence-less by construction, every time, and the copy hedged
// because the server genuinely did not know. A28 moved the reservation into the
// mint and claim_organisation_invitation_emails now returns the product, so there
// is an answer and the reader gets it.
//
// IT NAMES THE PRODUCT AND NEVER THE PRICE (founder decision, 2026-08-14). The
// reader is not paying. A rand figure in a paragraph whose entire job is to remove
// the worry "am I being signed up for something" is the thing that would put the
// worry back — a number invites arithmetic, and there is nothing here for them to
// work out.
//
// IT SAYS WHAT THE LICENCE DOES, in one clause, because "a Streaming licence" means
// nothing to somebody who has never heard of myClick and is being asked to install
// an app. Those clauses track the two Organisation seats as the console describes
// them: photographer publishes under the Organisation AND receives (A21 —
// photographer includes streaming); streaming receives.
//
// NO LICENCE IS A REAL STATE AND IT SAYS SO OUT LOUD. An administrator can set an
// invited row's licence to None from the Members table, and that invitation is still
// sent. What is NOT reachable is the reverse — a mail promising a licence nobody
// reserved — because an invitation whose seat could not be found is held UNSENT at
// email_state = 'awaiting_seat' and the drain never claims it.
//
// AN UNKNOWN PRODUCT THROWS. A third value added to licence_product would otherwise
// silently fall through to whichever branch was written last, and a parent would be
// told the wrong thing about somebody paying for them. No silent fallback.
// ---------------------------------------------------------------------------
export function organisationInviteLicenceSentence(organisationName, heldProduct) {
  const org = requireOrganisationName(organisationName);
  if (heldProduct === null || heldProduct === undefined || heldProduct === "") {
    return "No licence comes with this invitation. Nothing is billed to you either way, and you can still join them - if you were expecting one, ask whoever runs your Organisation.";
  }
  const does = {
    photographer: "That lets you take and send photos for them, and receive photos too.",
    streaming: "That lets you receive the photos they send.",
  }[heldProduct];
  if (!does) {
    throw new Error(`email: unsupported organisation licence product ${heldProduct}`);
  }
  const label = heldProduct === "photographer" ? "Photographer" : "Streaming";
  return `${org} is covering a ${label} licence for you. ${does} They are paying for it, so nothing is billed to you, and it starts working the moment you accept.`;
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

export function buildOrganisationInvitationEmail(
  organisationName,
  invitationId,
  baseOrigin,
  heldProduct = null,
) {
  const org = requireOrganisationName(organisationName);
  const link = organisationInviteUrl(invitationId, baseOrigin);
  const licence = organisationInviteLicenceSentence(org, heldProduct);
  // Subject reads as an organisation message, not a product blast. Avoid stacking
  // the brand name twice (e.g. "myClick Organisation invited you to myClick"),
  // which iCloud and Gmail treat more like marketing than a person-to-person invite.
  //
  // THE LICENCE PARAGRAPH SITS ABOVE THE LINK, deliberately: it is the reason to
  // press it, and a reader who stops at the link should already have been told
  // nobody is asking them for money.
  const text = [
    "Hi,",
    "",
    `${org} has invited you to join them on myClick.`,
    "",
    "myClick is a camera that keeps your people in the photo and quietly obscures everyone else's children. On-device, end-to-end encrypted.",
    "",
    licence,
    "",
    `Open this link to continue: ${link}`,
    "",
    "If you do not have myClick yet, the page will offer the app download. Accept there or in the app once you have an account at this address.",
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
    html: organisationInvitationHtml(org, link, licence),
  };
}

// Simple multipart HTML twin of the plain-text invite. No tracking pixels, no
// marketing layout — filters prefer text+html alignment over HTML-only blasts.
//
// THE LICENCE SENTENCE IS BUILT ONCE AND HANDED TO BOTH HALVES, rather than written
// out twice. Two copies of a paragraph this careful is two paragraphs that drift, and
// the HTML twin is the one nobody reads while editing.
function organisationInvitationHtml(org, link, licence) {
  const safeOrg = escapeHtml(org);
  const safeLink = escapeHtml(link);
  return [
    "<!DOCTYPE html>",
    '<html lang="en"><head><meta charset="utf-8"><title>Invitation</title></head>',
    '<body style="font-family: -apple-system, Helvetica, Arial, sans-serif; font-size: 16px; line-height: 1.5; color: #111; max-width: 40rem;">',
    "<p>Hi,</p>",
    `<p>${safeOrg} has invited you to join them on myClick.</p>`,
    "<p>myClick is a camera that keeps your people in the photo and quietly obscures everyone else's children. On-device, end-to-end encrypted.</p>",
    `<p>${escapeHtml(licence)}</p>`,
    `<p>Open this link to continue:<br><a href="${safeLink}">${safeLink}</a></p>`,
    "<p>If you do not have myClick yet, the page will offer the app download. Accept there or in the app once you have an account at this address.</p>",
    "<p>If this looks wrong, just reply. This address reaches a person.</p>",
    `<p>myClick<br>${escapeHtml(NOTICE_FROM_MAILBOX)}</p>`,
    "</body></html>",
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
  // held_product is the seat ACTUALLY reserved for this invitation (A28), read off
  // the licence row by claim_organisation_invitation_emails. Undefined on a delivery
  // shape that predates A28 is read as "no licence", which is the honest reading:
  // the copy then names none rather than promising one nobody reserved.
  const email = buildOrganisationInvitationEmail(
    delivery.organisation_name,
    delivery.invitation_id,
    baseOrigin,
    delivery.held_product ?? null,
  );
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
