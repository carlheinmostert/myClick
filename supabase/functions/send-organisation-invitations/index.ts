// send-organisation-invitations
//
// A20. Service-role email dispatcher for invitation emails hung on
// organisation_invitation. Same secret check / claim / send / mark loop as
// send-account-notices. Not user-callable.
//
// Required Supabase secrets:
//   APP_NOTIFICATION_DISPATCH_SECRET — bearer/x-dispatch-secret for the scheduler
//   RESEND_API_KEY                  — Resend API key for support@myclick.camera
// Optional:
//   ORGANISATION_INVITE_ORIGIN      — override the https://myclick.camera origin
//                                     in the emailed link (staging / preview)

import { createClient } from "npm:@supabase/supabase-js@2";
import {
  type OrganisationInvitationDelivery,
  sendOrganisationInvitationEmail,
} from "../_shared/email.ts";

const JSON_HEADERS = { "Content-Type": "application/json" };

Deno.serve(async (req) => {
  if (req.method !== "POST") return json({ error: "method not allowed" }, 405);

  const secret = Deno.env.get("APP_NOTIFICATION_DISPATCH_SECRET");
  if (!secret) return json({ error: "dispatcher secret is not configured" }, 500);
  if (dispatchSecret(req) !== secret) return json({ error: "not authorized" }, 401);

  let limit = 50;
  try {
    const body = await req.json().catch(() => ({}));
    if (Number.isInteger(body?.limit)) limit = Math.max(1, Math.min(body.limit, 100));
  } catch {
    return json({ error: "invalid json" }, 400);
  }

  const svc = serviceClient();
  const { data, error } = await svc.rpc("claim_organisation_invitation_emails", {
    p_limit: limit,
  });
  if (error) return json({ error: "claim failed" }, 500);

  const deliveries = (data ?? []) as OrganisationInvitationDelivery[];
  const summary = {
    claimed: deliveries.length,
    sent: 0,
    failed: 0,
    retried: 0,
    undeliverable: 0,
  };

  for (const delivery of deliveries) {
    if (delivery.undeliverable_reason) {
      await mark(svc, delivery.invitation_id, "failed", delivery.undeliverable_reason);
      summary.undeliverable += 1;
      summary.failed += 1;
      continue;
    }

    try {
      const result = await sendOrganisationInvitationEmail(delivery);
      if (result.ok) {
        // A48. Resend's id for this send travels with the mark, because the mark is the
        // one atomic write that follows a send and that id is the only join a later
        // bounce webhook has back to this invitation. It may legitimately be null -- a
        // 2xx whose body carried no readable id -- and the RPC never overwrites a real
        // id with a null.
        const finalState = await mark(
          svc,
          delivery.invitation_id,
          "sent",
          null,
          result.providerMessageId ?? null,
        );
        if (finalState === "pending") {
          summary.retried += 1;
        } else {
          summary.sent += 1;
        }
      } else if (result.retry) {
        const finalState = await mark(
          svc,
          delivery.invitation_id,
          "pending",
          emailError(result.status, result.reason),
        );
        if (finalState === "failed") {
          summary.failed += 1;
        } else {
          summary.retried += 1;
        }
      } else {
        await mark(svc, delivery.invitation_id, "failed", emailError(result.status, result.reason));
        summary.failed += 1;
      }
    } catch (error) {
      const finalState = await mark(svc, delivery.invitation_id, "pending", String(error));
      if (finalState === "failed") {
        summary.failed += 1;
      } else {
        summary.retried += 1;
      }
    }
  }

  return json(summary);
});

function dispatchSecret(req: Request): string | null {
  const header = req.headers.get("x-dispatch-secret");
  if (header) return header;

  const auth = req.headers.get("authorization");
  const match = auth?.match(/^Bearer\s+(.+)$/i);
  return match?.[1] ?? null;
}

function serviceClient() {
  const url = Deno.env.get("SUPABASE_URL");
  const serviceKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY");
  if (!url || !serviceKey) {
    throw new Error("send-organisation-invitations: missing SUPABASE_URL / SUPABASE_SERVICE_ROLE_KEY");
  }
  return createClient(url, serviceKey, {
    auth: { persistSession: false, autoRefreshToken: false },
  });
}

async function mark(
  svc: ReturnType<typeof serviceClient>,
  invitationId: string,
  state: "sent" | "failed" | "pending",
  error: string | null,
  providerMessageId: string | null = null,
): Promise<string | null> {
  const { data, error: rpcError } = await svc.rpc("mark_organisation_invitation_email", {
    p_invitation_id: invitationId,
    p_state: state,
    p_error: error,
    // A48. Only ever non-null on a 'sent' mark. The RPC coalesces, so a failed or
    // retrying attempt cannot erase the id of an attempt that did reach Resend.
    p_provider_message_id: providerMessageId,
  });
  if (rpcError) throw rpcError;
  return (data as string | null) ?? null;
}

// status 0 means the send never reached Resend -- sendOrganisationInvitationEmail
// refused it locally, today only for a reserved-name recipient that could not have been
// delivered to. The reason is already a whole sentence naming the address and the rule,
// so prefixing "Resend 0:" would put Resend's name on a refusal it never saw and send
// the next reader to the wrong dashboard.
function emailError(status: number, reason?: string): string {
  if (status === 0) return reason ?? "refused before send";
  return reason ? `Resend ${status}: ${reason}` : `Resend ${status}`;
}

function json(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), { status, headers: JSON_HEADERS });
}
