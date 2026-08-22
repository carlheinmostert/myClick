// Shared helpers for the owed-notice email drain.
//
// Same split as app-notifications.ts: every pure decision -- the copy, the request
// shape, the idempotency key, the retryable/terminal classification -- lives in
// email-core.mjs where `node --test` can reach it, and this file is the thin layer
// that holds the network call and the one secret it needs.
//
// Required Supabase secret:
//   RESEND_API_KEY — Resend API key for support@myclick.camera

import {
  buildOrganisationInvitationResendRequest,
  buildResendRequest,
  classifyEmailFailure,
  readResendMessageId,
  RigRecipientError,
  UnsendableRecipientError,
} from "./email-core.mjs";

export {
  assertSendableRecipient,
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
  ORGANISATION_INVITE_PATH,
  organisationInviteUrl,
  readResendMessageId,
  DEFAULT_RESEND_ENDPOINT,
  RESEND_ENDPOINT,
  RESERVED_RECIPIENT_DOMAINS,
  RESERVED_RECIPIENT_TLDS,
  reservedRecipientLabel,
  resolveResendEndpoint,
  RigRecipientError,
  isSandboxRecipient,
  SANDBOX_RECIPIENT_DOMAIN,
  assertRigRecipientIsSandboxed,
  UnsendableRecipientError,
} from "./email-core.mjs";

export type AccountNoticeKind = "sponsorship-withdrawn";

export interface AccountNoticeDelivery {
  delivery_id: string;
  kind: AccountNoticeKind;
  channel: string;
  organisation_id: string | null;
  organisation_name: string | null;
  // True only on an Organisation somebody deliberately flagged is_test_rig. The
  // builder refuses to mail anything outside Resend's sandbox when it is set.
  organisation_is_test_rig?: boolean;
  recipient_email: string | null;
  occurred_at: string;
  // Set by claim_account_notice_deliveries when the row must NOT be sent:
  // a closed account, a missing or unconfirmed address, a missing organisation.
  // Non-null means "mark this failed with this reason", never "skip it".
  undeliverable_reason: string | null;
}

export interface OrganisationInvitationDelivery {
  invitation_id: string;
  organisation_id: string | null;
  organisation_name: string | null;
  // True only on an Organisation somebody deliberately flagged is_test_rig. The
  // builder refuses to mail anything outside Resend's sandbox when it is set.
  organisation_is_test_rig?: boolean;
  recipient_email: string | null;
  occurred_at: string;
  undeliverable_reason: string | null;
  // A28. The seat actually reserved for this invitation, straight off the licence
  // row. NULL means no seat is held and the copy names no licence — a real state
  // (an admin can set an invited row's licence to None), not a missing value. An
  // invitation whose promised seat could not be found never reaches this shape: it
  // is held at email_state = 'awaiting_seat' and the claim does not pick it up.
  held_product: "photographer" | "streaming" | null;
  // A30. The administrator's own words, stored on the invitation row by the mint and
  // handed over by the claim — this is the only channel that carries them, and
  // peek_organisation_invitation deliberately does not, because it is anon-executable.
  // NULL is the ordinary case: most invitations carry no message and the block is
  // simply not drawn. Optional on the type so a pre-A30 delivery shape still compiles
  // and reads as "no message" rather than as a missing field.
  invitation_message?: string | null;
}

export interface EmailSendResult {
  ok: boolean;
  status: number;
  retry: boolean;
  reason?: string;
  // A48. Resend's id for an accepted send -- the only key a later bounce webhook has back
  // to the row this email belongs to. Present only when ok is true, and NULL even then if
  // Resend answered 2xx with a body carrying no readable id: the email went either way, so
  // that case is untrackable rather than failed.
  providerMessageId?: string | null;
}

function denoGetEnv(name: string): string | undefined {
  return Deno.env.get(name);
}

// THE REFUSAL IS TERMINAL, AND THAT IS THE WHOLE POINT OF CATCHING IT HERE.
//
// Left to propagate, the dispatchers' generic catch marks the row 'pending' and the
// cron retries it five times over an hour before giving up. A reserved name will not
// have become deliverable in that hour -- it cannot -- so those retries only delay the
// honest verdict and hide the reason behind four more attempts. classifyEmailFailure
// already draws exactly this line for HTTP statuses ("a bad address ... fails
// immediately with the reason attached"); this is that same line drawn one step earlier,
// before the request is even shaped.
//
// status 0 is deliberate and is read by emailError() in both dispatchers: it means the
// send NEVER REACHED RESEND. Any real HTTP status here would blame Resend in
// email_last_error for a refusal it never saw.
//
// It catches THIS class only. Every other build failure -- a missing organisation name,
// an unparseable occurred_at -- still throws, because those are defects and must stay
// loud rather than being reshaped into a tidy delivery outcome.
//
// THE RIG REFUSAL IS TERMINAL ON THE SAME REASONING. A test Organisation pointed at a
// real address will still be pointed at it in an hour; retrying only mails that person
// five times instead of once. Same status 0 -- the send never reached Resend.
function unsendableRecipientResult(error: unknown): EmailSendResult | null {
  if (error instanceof RigRecipientError) {
    return { ok: false, status: 0, retry: false, reason: error.message };
  }
  if (!(error instanceof UnsendableRecipientError)) return null;
  return { ok: false, status: 0, retry: false, reason: error.message };
}

export async function sendAccountNoticeEmail(
  delivery: AccountNoticeDelivery,
): Promise<EmailSendResult> {
  const apiKey = requiredEnv("RESEND_API_KEY");
  // RESEND_ENDPOINT is optional and, on every deployment today, unset -> real Resend.
  // The reserved-name refusal in the builder is what actually keeps a throwaway address
  // off the sending domain; the endpoint override is a convenience for a local fake.
  let request: { url: string; init: RequestInit };
  try {
    request = buildResendRequest(delivery, apiKey, { getEnv: denoGetEnv });
  } catch (error) {
    const refused = unsendableRecipientResult(error);
    if (refused) return refused;
    throw error;
  }
  return sendResend(request);
}

export async function sendOrganisationInvitationEmail(
  delivery: OrganisationInvitationDelivery,
): Promise<EmailSendResult> {
  const apiKey = requiredEnv("RESEND_API_KEY");
  // Optional override for preview / staging origins; production leaves it unset
  // so the email carries https://myclick.camera/org-invite?...
  const baseOrigin = Deno.env.get("ORGANISATION_INVITE_ORIGIN") ?? undefined;
  let request: { url: string; init: RequestInit };
  try {
    request = buildOrganisationInvitationResendRequest(delivery, apiKey, baseOrigin, {
      getEnv: denoGetEnv,
    });
  } catch (error) {
    const refused = unsendableRecipientResult(error);
    if (refused) return refused;
    throw error;
  }
  return sendResend(request);
}

async function sendResend(request: { url: string; init: RequestInit }): Promise<EmailSendResult> {
  const response = await fetch(request.url, request.init);

  // A48. THE SUCCESS BODY IS READ NOW, WHERE IT USED TO BE THROWN AWAY.
  //
  // Resend answers a successful send with exactly `{ "id": "<uuid>" }`, and the bounce
  // webhook carries that same uuid as data.email_id. It is the ONLY join a delivery event
  // has back to an invitation row -- the recipient address cannot serve, because one
  // Organisation may invite an address twice and two Organisations may invite it
  // independently. Discarding this body is why, before A48, a bounce had nothing to
  // attach itself to and a failed invitation was invisible in the console.
  //
  // A body we cannot read an id out of does NOT fail the send: see readResendMessageId.
  // The message has already gone; re-sending it would be the worse outcome.
  if (response.ok) {
    let providerMessageId: string | null = null;
    try {
      providerMessageId = readResendMessageId(await response.json());
    } catch {
      // A 2xx with an unreadable body. The email went; we simply cannot track it.
    }
    if (!providerMessageId) {
      console.error(
        "email: Resend accepted the send but returned no usable id, so a later bounce " +
          "cannot be joined to this row",
      );
    }
    return { ok: true, status: response.status, retry: false, providerMessageId };
  }

  let reason = response.statusText;
  try {
    const body = await response.json();
    // Resend returns { name, message } on error; message is the human half.
    if (typeof body?.message === "string") reason = body.message;
    else if (typeof body?.error === "string") reason = body.error;
  } catch {
    // Resend usually returns JSON errors, but statusText is enough if it does not.
  }

  return classifyEmailFailure(response.status, reason);
}

function requiredEnv(name: string): string {
  const value = Deno.env.get(name);
  if (!value || value.trim().length === 0) {
    throw new Error(`email: missing ${name}`);
  }
  return value;
}
