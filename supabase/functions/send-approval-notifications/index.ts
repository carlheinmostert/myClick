// send-approval-notifications
//
// Service-role APNs dispatcher for approval-required notifications. This is not
// user-callable app logic: it is intended for a scheduled/internal invocation
// carrying APP_NOTIFICATION_DISPATCH_SECRET. It claims opaque approval deliveries
// from the RPC boundary, sends APNs directly, then marks each row sent/failed/retry.
//
// Required Supabase secrets:
//   APP_NOTIFICATION_DISPATCH_SECRET — bearer/x-dispatch-secret for the scheduler
//   APNS_KEY_ID                     — Apple 10-character APNs key id
//   APNS_TEAM_ID                    — Apple 10-character developer team id
//   APNS_PRIVATE_KEY_P8             — APNs .p8 private key PEM; "\n" escapes are accepted
// Supabase also injects SUPABASE_URL and SUPABASE_SERVICE_ROLE_KEY.

import { createClient } from "npm:@supabase/supabase-js@2";
import {
  type ApprovalDelivery,
  sendApprovalApns,
} from "../_shared/app-notifications.ts";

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
  const { data, error } = await svc.rpc("claim_approval_notification_deliveries", {
    p_limit: limit,
  });
  if (error) return json({ error: "claim failed" }, 500);

  const deliveries = (data ?? []) as ApprovalDelivery[];
  const summary = { claimed: deliveries.length, sent: 0, failed: 0, retried: 0 };

  for (const delivery of deliveries) {
    try {
      const result = await sendApprovalApns(delivery);
      if (result.ok) {
        await mark(svc, delivery.delivery_id, "sent", null);
        summary.sent += 1;
      } else if (result.retry) {
        const finalState = await mark(svc, delivery.delivery_id, "pending", apnsError(result.status, result.reason));
        if (finalState === "failed") {
          summary.failed += 1;
        } else {
          summary.retried += 1;
        }
      } else {
        await mark(svc, delivery.delivery_id, "failed", apnsError(result.status, result.reason));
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
    throw new Error("app-notifications: missing SUPABASE_URL / SUPABASE_SERVICE_ROLE_KEY");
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
  const { data, error: markError } = await svc.rpc("mark_approval_notification_delivery", {
    p_delivery_id: deliveryId,
    p_state: state,
    p_error: error,
  });
  if (markError) {
    console.error(`failed to mark approval notification ${deliveryId}: ${markError.message}`);
    return null;
  }
  return data;
}

function apnsError(status: number, reason?: string): string {
  return reason ? `APNs ${status}: ${reason}` : `APNs ${status}`;
}

function json(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), { status, headers: JSON_HEADERS });
}
