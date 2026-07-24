// send-stream-notifications
//
// Service-role APNs dispatcher for Stream publish pokes. Invoked by a scheduled
// job carrying APP_NOTIFICATION_DISPATCH_SECRET. Claims opaque Stream deliveries
// from the RPC boundary, mints a short-lived signed URL per blob, sends mutable-
// content APNs pokes directly, then marks each row sent/failed/retry.
//
// The per-blob URL is a Cloudflare R2 pre-signed GET (ADR-0041 byte plane), signed by the shared
// `_shared/r2.ts` helper — the SAME store and signer the device deliver path uses. It must NOT sign
// the retired Supabase `stream-blobs` bucket: after the R2 cutover those URLs 404 fleet-wide, and the
// NSE-prefetched poke blob would fail to load for every recipient (SB4). This function must therefore
// be redeployed as part of the ADR-0041 cutover set (see 0075_shred_reroute_to_r2.sql).
//
// Required Supabase secrets:
//   APP_NOTIFICATION_DISPATCH_SECRET — bearer/x-dispatch-secret for the scheduler
//   APNS_KEY_ID                     — Apple 10-character APNs key id
//   APNS_TEAM_ID                    — Apple 10-character developer team id
//   APNS_PRIVATE_KEY_P8             — APNs .p8 private key PEM; "\n" escapes are accepted
//   R2_ACCOUNT_ID, R2_BUCKET, R2_ACCESS_KEY_ID, R2_SECRET_ACCESS_KEY — R2 byte-plane pre-signing
//     (already provisioned project-wide for stream-blob-url / stream-blob-shred)
// Supabase also injects SUPABASE_URL and SUPABASE_SERVICE_ROLE_KEY.

import { createClient } from "npm:@supabase/supabase-js@2";
import { presignR2 } from "../_shared/r2.ts";
import {
  type StreamPokeDelivery,
  type LiveActivityTokenRow,
  apnsProviderToken,
  sendStreamLiveActivityApns,
  sendStreamPokeApns,
  sendSilentStreamPokeApns,
  LIVE_ACTIVITY_QUIET_GAP_SECONDS,
  peekLiveActivityPushEvent,
  planLiveActivityPush,
  buildLiveActivitySendAttempts,
  isInvalidApnsDeviceToken,
  shouldSendLiveActivityUpdate,
  shouldSuppressStreamPokeForLiveActivity,
  orderStreamDeliveriesForLiveActivity,
  isBurstActiveInBatch,
} from "../_shared/app-notifications.ts";

const JSON_HEADERS = { "Content-Type": "application/json" };
// The poke URL rides an APNs push that can sit before the recipient's NSE prefetches the blob, so it
// keeps a longer window than the device deliver path (~60s). Preserved across the R2 cutover — v7
// used this same 5-minute TTL against Supabase Storage.
const SIGNED_URL_TTL_SECONDS = 5 * 60;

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
  const { data, error } = await svc.rpc("claim_stream_notification_deliveries", {
    p_limit: limit,
  });
  if (error) return json({ error: "claim failed" }, 500);

  const deliveries = (data ?? []) as StreamPokeDelivery[];
  const orderedDeliveries = orderStreamDeliveriesForLiveActivity(deliveries);
  const liveActivityWindowCache = new Map<string, boolean>();
  const summary = {
    claimed: deliveries.length,
    sent: 0,
    failed: 0,
    retried: 0,
    streamPokeSuppressed: 0,
    silentPokeSent: 0,
    silentPokeFailed: 0,
    liveActivitySent: 0,
    liveActivityFailed: 0,
    liveActivitySkipped: 0,
    liveActivitySkipReasons: {} as Record<string, number>,
  };

  // Mint one APNs provider JWT for the whole batch — Apple 429s per-token refresh storms.
  let providerToken: string | null = null;
  if (deliveries.length > 0) {
    try {
      providerToken = await apnsProviderToken();
    } catch (error) {
      return json({ error: `apns provider token: ${error}` }, 500);
    }
  }

  for (const delivery of orderedDeliveries) {
    try {
      const liveActivityPlan = await resolveLiveActivityPlan(svc, delivery, summary);
      const windowActive = await isLiveActivityWindowActive(
        svc,
        delivery,
        liveActivityWindowCache,
      );
      const suppressStreamPoke = liveActivityPlan
        ? shouldSuppressStreamPokeForLiveActivity(
            delivery.recent_count,
            liveActivityPlan.targets,
            {
              sessionEvent: liveActivityPlan.sessionEvent,
              windowActive,
              burstActiveInBatch: isBurstActiveInBatch(deliveries, delivery),
            },
          )
        : windowActive || isBurstActiveInBatch(deliveries, delivery);

      if (suppressStreamPoke) {
        summary.streamPokeSuppressed += 1;
        if (liveActivityPlan) {
          const liveSent = await sendLiveActivityFromPlan(
            svc,
            delivery,
            liveActivityPlan,
            providerToken!,
            summary,
          );
          if (liveSent) {
            // Wake the recipient app (silently, no banner) so it stages obscured thumbnails for the
            // unlock collage while Flavor A stays suppressed. Best-effort spike; never fails the delivery.
            try {
              const silentUrl = await mintSignedUrl(delivery.storage_path);
              if (silentUrl) {
                const silentRes = await sendSilentStreamPokeApns(
                  { ...delivery, signed_url: silentUrl },
                  providerToken!,
                );
                if (silentRes.ok) summary.silentPokeSent += 1;
                else summary.silentPokeFailed += 1;
              }
            } catch (_e) {
              summary.silentPokeFailed += 1;
            }
            await mark(svc, delivery.delivery_id, "sent", null);
            summary.sent += 1;
            continue;
          }
          // Live Activity failed after suppression — fall through to Flavor A so the poke is not lost.
        } else if (!shouldSendLiveActivityUpdate(delivery.recent_count)) {
          // Sub-burst poke (count 1–2) during an active burst window — nothing to deliver.
          await mark(svc, delivery.delivery_id, "sent", null);
          summary.sent += 1;
          continue;
        }
        // Burst-threshold poke but no Live Activity plan (missing tokens / session error) —
        // fall through to Flavor A so the tile can still advance on-device.
      }

      const signedUrl = await mintSignedUrl(delivery.storage_path);
      if (!signedUrl) {
        const finalState = await mark(
          svc,
          delivery.delivery_id,
          "pending",
          "signed url mint failed",
        );
        if (finalState === "failed") summary.failed += 1;
        else summary.retried += 1;
        continue;
      }

      const result = await sendStreamPokeApns(
        { ...delivery, signed_url: signedUrl },
        providerToken!,
      );
      if (result.ok) {
        await mark(svc, delivery.delivery_id, "sent", null);
        summary.sent += 1;
        if (liveActivityPlan && !suppressStreamPoke) {
          await sendLiveActivityFromPlan(svc, delivery, liveActivityPlan, providerToken!, summary);
        }
      } else if (result.retry) {
        const finalState = await mark(
          svc,
          delivery.delivery_id,
          "pending",
          apnsError(result.status, result.reason),
        );
        if (finalState === "failed") summary.failed += 1;
        else summary.retried += 1;
      } else {
        await mark(svc, delivery.delivery_id, "failed", apnsError(result.status, result.reason));
        summary.failed += 1;
      }
    } catch (error) {
      const finalState = await mark(svc, delivery.delivery_id, "pending", String(error));
      if (finalState === "failed") summary.failed += 1;
      else summary.retried += 1;
    }
  }

  return json(summary);
});

interface LiveActivityPlan {
  event: "start" | "update";
  sessionEvent: "start" | "update";
  targets: LiveActivityTokenRow[];
  attempts: Array<{
    event: "start" | "update";
    sessionEvent: "start" | "update";
    targets: LiveActivityTokenRow[];
    attempt: string;
  }>;
}

function noteLiveActivitySkip(
  summary: { liveActivitySkipped: number; liveActivitySkipReasons: Record<string, number> },
  reason: string,
) {
  summary.liveActivitySkipped += 1;
  summary.liveActivitySkipReasons[reason] = (summary.liveActivitySkipReasons[reason] ?? 0) + 1;
}

// deno-lint-ignore no-explicit-any
async function readLiveActivitySessionLastPoked(
  svc: any,
  delivery: StreamPokeDelivery,
): Promise<string | null> {
  if (!delivery.target_account_id || !delivery.click_id) return null;

  const { data, error } = await svc
    .from("live_activity_push_session")
    .select("last_poked_at")
    .eq("account_id", delivery.target_account_id)
    .eq("click_id", delivery.click_id)
    .maybeSingle();

  if (error || !data?.last_poked_at) return null;
  return data.last_poked_at as string;
}

// deno-lint-ignore no-explicit-any
async function resolveLiveActivityPlan(
  svc: any,
  delivery: StreamPokeDelivery,
  summary: { liveActivitySkipped: number; liveActivitySkipReasons: Record<string, number> },
): Promise<LiveActivityPlan | null> {
  if (!delivery.target_account_id) {
    noteLiveActivitySkip(summary, "missing_target_account");
    return null;
  }
  if (!shouldSendLiveActivityUpdate(delivery.recent_count)) {
    return null;
  }

  const { data, error } = await svc.rpc("list_live_activity_tokens_for_recipient", {
    p_account_id: delivery.target_account_id,
    p_click_id: delivery.click_id,
  });
  if (error) {
    console.error(
      `live activity token list failed for ${delivery.target_account_id}/${delivery.click_id}: ` +
        error.message,
    );
    noteLiveActivitySkip(summary, "token_list_error");
    return null;
  }
  if (!data?.length) {
    console.warn(
      `live activity skipped for ${delivery.target_account_id}/${delivery.click_id}: ` +
        "no push-to-start or update tokens registered",
    );
    noteLiveActivitySkip(summary, "no_tokens_registered");
    return null;
  }

  const tokens = data as LiveActivityTokenRow[];
  const lastPokedAt = await readLiveActivitySessionLastPoked(svc, delivery);
  const sessionEvent = peekLiveActivityPushEvent(lastPokedAt, LIVE_ACTIVITY_QUIET_GAP_SECONDS);

  const attempts = buildLiveActivitySendAttempts({
    tokens,
    clickId: delivery.click_id,
    sessionEvent,
    recentCount: delivery.recent_count,
  });

  if (attempts.length === 0) {
    const probe = planLiveActivityPush({
      tokens,
      clickId: delivery.click_id,
      sessionEvent,
      recentCount: delivery.recent_count,
    });
    console.warn(
      `live activity skipped for ${delivery.target_account_id}/${delivery.click_id}: ` +
        `no ${probe.event} token targets (session ${sessionEvent})`,
    );
    noteLiveActivitySkip(summary, "no_token_targets");
    return null;
  }

  const primary = attempts[0];
  return {
    event: primary.event,
    sessionEvent: primary.sessionEvent,
    targets: primary.targets,
    attempts,
  };
}

// deno-lint-ignore no-explicit-any
async function isLiveActivityWindowActive(
  svc: any,
  delivery: StreamPokeDelivery,
  cache: Map<string, boolean>,
): Promise<boolean> {
  if (!delivery.target_account_id || !delivery.click_id) return false;
  const key = `${delivery.target_account_id}:${delivery.click_id}`;
  if (cache.has(key)) return cache.get(key)!;

  const { data, error } = await svc
    .from("live_activity_push_session")
    .select("last_poked_at")
    .eq("account_id", delivery.target_account_id)
    .eq("click_id", delivery.click_id)
    .maybeSingle();

  if (error || !data?.last_poked_at) {
    cache.set(key, false);
    return false;
  }

  const gapMs = LIVE_ACTIVITY_QUIET_GAP_SECONDS * 1000;
  const active = Date.now() - new Date(data.last_poked_at).getTime() < gapMs;
  cache.set(key, active);
  return active;
}

// deno-lint-ignore no-explicit-any
async function purgeInvalidLiveActivityToken(
  svc: any,
  accountId: string,
  row: LiveActivityTokenRow,
): Promise<void> {
  const { error } = await svc
    .from("live_activity_push_token")
    .delete()
    .eq("account_id", accountId)
    .eq("token_hex", row.token_hex)
    .eq("token_role", row.token_role);
  if (error) {
    console.error(
      `live activity token purge failed (${row.token_role}, ${row.token_hex.slice(0, 8)}…): ` +
        error.message,
    );
  }
}

// deno-lint-ignore no-explicit-any
async function sendLiveActivityFromPlan(
  svc: any,
  delivery: StreamPokeDelivery,
  plan: LiveActivityPlan,
  providerToken: string,
  summary: {
    liveActivitySent: number;
    liveActivityFailed: number;
    liveActivitySkipReasons: Record<string, number>;
  },
): Promise<boolean> {
  if (plan.attempts.length === 0) return false;

  for (const attempt of plan.attempts) {
    for (const row of attempt.targets) {
      const liveDelivery: StreamPokeDelivery = {
        ...delivery,
        token_hex: row.token_hex,
        environment: row.environment,
        bundle_id: row.bundle_id,
        live_activity_event: attempt.event,
      };

      const result = await sendStreamLiveActivityApns(liveDelivery, providerToken);
      if (result.ok) {
        summary.liveActivitySent += 1;
        const { error: sessionError } = await svc.rpc("resolve_live_activity_push_event", {
          p_account_id: delivery.target_account_id,
          p_click_id: delivery.click_id,
          p_quiet_gap_seconds: LIVE_ACTIVITY_QUIET_GAP_SECONDS,
        });
        if (sessionError) {
          console.error(
            `live activity session advance failed for ${delivery.target_account_id}/${delivery.click_id}: ` +
              sessionError.message,
          );
        }
        return true;
      }

      summary.liveActivityFailed += 1;
      const reasonKey = `apns_${result.status}${result.reason ? `_${result.reason}` : ""}`;
      summary.liveActivitySkipReasons[reasonKey] =
        (summary.liveActivitySkipReasons[reasonKey] ?? 0) + 1;
      console.error(
        `live activity APNs failed (${attempt.attempt}/${attempt.event}, ${row.token_role}): ` +
          `${result.status}${result.reason ? ` ${result.reason}` : ""}`,
      );

      if (isInvalidApnsDeviceToken(result.status, result.reason)) {
        await purgeInvalidLiveActivityToken(svc, delivery.target_account_id!, row);
      }
    }
  }

  return false;
}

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

// Mint the device-fetchable blob URL for a poke. Signs against Cloudflare R2 (the byte plane after the
// ADR-0041 cutover), the SAME store and shared signer the device deliver path (stream-blob-url) uses —
// NOT the retired Supabase `stream-blobs` bucket, whose signed URLs would 404 fleet-wide post-cutover
// (SB4). `storagePath` is the opaque R2 object key <click_id>/<uuid>.enc carried on the delivery row.
// R2 pre-signing needs no Supabase privilege, so no service client is threaded through here.
async function mintSignedUrl(storagePath: string): Promise<string | null> {
  try {
    return await presignR2(storagePath, "GET", SIGNED_URL_TTL_SECONDS);
  } catch (e) {
    console.error(`R2 presign failed for stream poke ${storagePath}: ${String(e)}`);
    return null;
  }
}

// deno-lint-ignore no-explicit-any
async function mark(
  svc: any,
  deliveryId: string,
  state: "sent" | "failed" | "pending",
  error: string | null,
): Promise<"sent" | "failed" | "pending" | null> {
  const { data, error: markError } = await svc.rpc("mark_stream_notification_delivery", {
    p_delivery_id: deliveryId,
    p_state: state,
    p_error: error,
  });
  if (markError) {
    console.error(`failed to mark stream notification ${deliveryId}: ${markError.message}`);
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
