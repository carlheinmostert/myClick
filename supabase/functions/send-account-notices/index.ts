// send-account-notices
//
// Service-role email dispatcher for the owed-notice outbox. This is not
// user-callable app logic: it is intended for a scheduled/internal invocation
// carrying APP_NOTIFICATION_DISPATCH_SECRET (private.dispatch_account_notices_from_cron).
// It claims owed notices from the RPC boundary, sends one email each via Resend,
// then marks each row sent/failed/retry.
//
// Structure copied from send-approval-notifications: same secret check, same
// service client, same claim -> send -> mark loop, same summary counters. The one
// addition is the undeliverable branch, which is why the counters carry a fourth
// bucket.
//
// Required Supabase secrets:
//   APP_NOTIFICATION_DISPATCH_SECRET — bearer/x-dispatch-secret for the scheduler
//   RESEND_API_KEY                  — Resend API key for support@myclick.camera
// Supabase also injects SUPABASE_URL and SUPABASE_SERVICE_ROLE_KEY.

import { createClient } from "npm:@supabase/supabase-js@2";
import {
  type AccountNoticeDelivery,
  sendAccountNoticeEmail,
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
  const { data, error } = await svc.rpc("claim_account_notice_deliveries", {
    p_limit: limit,
  });
  if (error) return json({ error: "claim failed" }, 500);

  const deliveries = (data ?? []) as AccountNoticeDelivery[];
  const summary = {
    claimed: deliveries.length,
    sent: 0,
    failed: 0,
    retried: 0,
    undeliverable: 0,
  };

  for (const delivery of deliveries) {
    // UNDELIVERABLE FIRST, and never as a silent skip. A closed account, a
    // missing address or an unconfirmed one is a permanent refusal, so the row is
    // marked failed with the database's own words attached. Filtering these out
    // of the claim instead would leave them cycling through the 15-minute
    // stale-sending reclaim with nobody ever finding out.
    if (delivery.undeliverable_reason) {
      await mark(svc, delivery.delivery_id, "failed", delivery.undeliverable_reason);
      summary.undeliverable += 1;
      summary.failed += 1;
      continue;
    }

    try {
      const result = await sendAccountNoticeEmail(delivery);
      if (result.ok) {
        // The row may still refuse to go to 'sent' here: mark_* rejects it when a
        // newer event landed while this send was in flight, and returns 'pending'
        // so the notice is sent again rather than swallowed.
        const finalState = await mark(svc, delivery.delivery_id, "sent", null);
        if (finalState === "pending") {
          summary.retried += 1;
        } else {
          summary.sent += 1;
        }
      } else if (result.retry) {
        const finalState = await mark(svc, delivery.delivery_id, "pending", emailError(result.status, result.reason));
        if (finalState === "failed") {
          summary.failed += 1;
        } else {
          summary.retried += 1;
        }
      } else {
        await mark(svc, delivery.delivery_id, "failed", emailError(result.status, result.reason));
        summary.failed += 1;
      }
    } catch (error) {
      const finalState = await mark(svc, delivery.delivery_id, "pending", String(error));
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
    throw new Error("send-account-notices: missing SUPABASE_URL / SUPABASE_SERVICE_ROLE_KEY");
  }
  return createClient(url, serviceKey, {
    auth: { autoRefreshToken: false, persistSession: false },
  });
}

// deno-lint-ignore no-explicit-any
async function mark(
  svc: any,
  deliveryId: string,
  state: "sent" | "failed" | "pending",
  error: string | null,
): Promise<"sent" | "failed" | "pending" | null> {
  const { data, error: markError } = await svc.rpc("mark_account_notice_delivery", {
    p_delivery_id: deliveryId,
    p_state: state,
    p_error: error,
  });
  if (markError) {
    console.error(`failed to mark account notice ${deliveryId}: ${markError.message}`);
    return null;
  }
  return data;
}

// status 0 means the send never reached Resend -- sendAccountNoticeEmail refused it
// locally, today only for a reserved-name recipient that could not have been delivered
// to. The reason is already a whole sentence naming the address and the rule, so
// prefixing "Resend 0:" would put Resend's name on a refusal it never saw and send the
// next reader to the wrong dashboard.
function emailError(status: number, reason?: string): string {
  if (status === 0) return reason ?? "refused before send";
  return reason ? `Resend ${status}: ${reason}` : `Resend ${status}`;
}

function json(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), { status, headers: JSON_HEADERS });
}
