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
export const NOTICE_FROM_ADDRESS = "support@myclick.camera";

export const RESEND_ENDPOINT = "https://api.resend.com/emails";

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
      `From now on you won't receive new photos streamed from ${org}. Photos already on your phone stay there - we can't reach into anyone's device to remove a photo, and we wouldn't.`,
      "",
      "If you'd like to keep receiving photos, you can subscribe in the app.",
      "",
      "If this looks wrong, just reply. This address reaches a person.",
      "",
      "myClick",
      "support@myclick.camera",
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
// message. The delivery row's id is the correct key because its lifetime is
// exactly the lifetime of "this notice":
//
//   * a re-arm (_enqueue_account_notice's ON CONFLICT ... DO UPDATE) keeps the
//     SAME row and therefore the same id, so a retry is deduplicated;
//   * a genuinely new later notice cannot reuse a live row -- the partial unique
//     index in 0108 only covers 'pending' and 'sending' -- so it gets a new row,
//     a new id, and is NOT deduplicated against the old one.
//
// KNOWN TENSION WITH THE NEWER-EVENT GUARD, recorded rather than papered over.
// mark_account_notice_delivery refuses to mark 'sent' when a re-arm landed
// mid-send, and pushes the row back to pending so it is sent AGAIN. That re-send
// carries the SAME key, so Resend collapses it into the first message and the
// parent receives one email, not two.
//
// That is survivable, and deliberately left as it is:
//   * the body is byte-identical either way -- it carries no date and no event
//     id, it says "they were paying, they've stopped" -- so the single email the
//     parent already has still describes the current truth exactly;
//   * there is no retry loop. The re-send returns 2xx from Resend's replay, the
//     row is marked sent, and occurred_at is now behind locked_at so the guard
//     does not fire a second time;
//   * the guard is still doing real work: it stops the outbox recording an event
//     as delivered when the send that "delivered" it began before that event
//     existed, and it forces at least one more real attempt.
// Keying on the id ALONE is what makes the crash window safe, and the crash
// window is the failure that actually reaches a parent twice. If the copy ever
// grows a date, a licence reference, or anything else event-specific, this key
// must grow occurred_at with it -- at that point the two mechanisms genuinely do
// conflict and the key is the half that has to move.
//
// Resend expires idempotency keys after 24 hours. Every retry path here is
// bounded well inside that (five attempts, backoff capped at an hour), so the
// window that matters is always covered.
// ---------------------------------------------------------------------------
export function idempotencyKeyFor(delivery) {
  if (!delivery?.delivery_id) {
    throw new Error("email: cannot build an idempotency key without a delivery id");
  }
  return delivery.delivery_id;
}

export function buildResendRequest(delivery, apiKey) {
  const email = buildAccountNoticeEmail(delivery);
  if (!delivery.recipient_email) {
    throw new Error("email: refusing to send an account notice with no recipient address");
  }
  return {
    url: RESEND_ENDPOINT,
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
