// Pure app-notification helpers shared by Edge Functions and local Node tests.
//
// Keep this module free of Deno/Supabase/APNs side effects so payload and request
// construction can be verified without live Apple credentials.

const REQUEST_OUTCOME_KINDS = new Set([
  "member-request-approved",
  "member-request-rejected",
  "capture-request-approved",
  "capture-request-rejected",
]);

export function isRequestOutcomeKind(kind) {
  return REQUEST_OUTCOME_KINDS.has(kind);
}

export function buildApprovalDeepLink(delivery) {
  const params = new URLSearchParams({ click_id: delivery.click_id });
  if (delivery.request_id) params.set("request_id", delivery.request_id);
  return `myclick://approvals/${delivery.kind}?${params.toString()}`;
}

export function buildApprovalPayload(delivery) {
  const isOutcome = isRequestOutcomeKind(delivery.kind);
  const payload = {
    aps: {
      alert: {
        title: isOutcome ? "Request update" : "Approval needed",
        body: isOutcome
          ? "Open myClick to see your request status."
          : "Open myClick to review a request.",
      },
      sound: "default",
    },
    kind: delivery.kind,
    click_id: delivery.click_id,
    deep_link: buildApprovalDeepLink(delivery),
  };

  if (delivery.request_id) payload.request_id = delivery.request_id;
  return payload;
}

export function apnsHost(environment) {
  return environment === "production"
    ? "https://api.push.apple.com"
    : "https://api.sandbox.push.apple.com";
}

export function buildApprovalApnsRequest(delivery, providerToken) {
  return {
    url: `${apnsHost(delivery.environment)}/3/device/${delivery.token_hex}`,
    init: {
      method: "POST",
      headers: {
        authorization: `bearer ${providerToken}`,
        "apns-topic": delivery.bundle_id,
        "apns-push-type": "alert",
        "apns-priority": "10",
        "apns-expiration": "0",
        "content-type": "application/json",
      },
      body: JSON.stringify(buildApprovalPayload(delivery)),
    },
  };
}

export function isRetryableApnsStatus(status) {
  return status === 429 || status >= 500;
}

export function classifyApnsFailure(status, reason) {
  return {
    ok: false,
    status,
    retry: isRetryableApnsStatus(status),
    reason,
  };
}

export function buildStreamDeepLink(delivery) {
  const params = new URLSearchParams({
    click_id: delivery.click_id,
    blob_id: delivery.blob_id,
  });
  return `myclick://stream?${params.toString()}`;
}

export function buildStreamPokePayload(delivery) {
  const count = delivery.recent_count ?? 1;
  return {
    aps: {
      "mutable-content": 1,
      alert: {
        title: "New photos",
        body: `${count} new`,
      },
      sound: "default",
    },
    blob_id: delivery.blob_id,
    click_id: delivery.click_id,
    signed_url: delivery.signed_url,
    wrapped_blob_key: delivery.wrapped_blob_key_b64,
    gkv_id: delivery.group_key_version_id,
    count,
    deep_link: buildStreamDeepLink(delivery),
  };
}

export function buildStreamApnsRequest(delivery, providerToken) {
  return {
    url: `${apnsHost(delivery.environment)}/3/device/${delivery.token_hex}`,
    init: {
      method: "POST",
      headers: {
        authorization: `bearer ${providerToken}`,
        "apns-topic": delivery.bundle_id,
        "apns-push-type": "alert",
        "apns-priority": "10",
        "apns-expiration": "0",
        "content-type": "application/json",
      },
      body: JSON.stringify(buildStreamPokePayload(delivery)),
    },
  };
}

/** ADR-0029 — silent background poke: wakes the app to stage obscured thumbnails during a
 *  suppressed burst. No alert/sound, so nothing shows; the app stages thumbs while locked. */
export function buildSilentStreamPokePayload(delivery) {
  const count = delivery.recent_count ?? 1;
  return {
    aps: { "content-available": 1 },
    blob_id: delivery.blob_id,
    click_id: delivery.click_id,
    signed_url: delivery.signed_url,
    wrapped_blob_key: delivery.wrapped_blob_key_b64,
    gkv_id: delivery.group_key_version_id,
    count,
    deep_link: buildStreamDeepLink(delivery),
  };
}

export function buildSilentStreamApnsRequest(delivery, providerToken) {
  return {
    url: `${apnsHost(delivery.environment)}/3/device/${delivery.token_hex}`,
    init: {
      method: "POST",
      headers: {
        authorization: `bearer ${providerToken}`,
        "apns-topic": delivery.bundle_id,
        "apns-push-type": "background",
        "apns-priority": "5",
        "apns-expiration": "0",
        "content-type": "application/json",
      },
      body: JSON.stringify(buildSilentStreamPokePayload(delivery)),
    },
  };
}

/** ADR-0029 Flavor C — content-free Live Activity update (opaque click_id + count only). */
export function buildStreamLiveActivityUpdatePayload(delivery) {
  const count = delivery.recent_count ?? 1;
  const event = delivery.live_activity_event ?? "update";
  const aps = {
    timestamp: Math.floor(Date.now() / 1000),
    event,
    "content-state": {
      photoCount: count,
      clickName: "",
      showThumbnail: false,
      recentBlobIDs: [],
    },
  };

  // Push-to-start requires immutable attributes plus a visible alert; without alert iOS
  // silently drops the start event (ActivityKit push-to-start, iOS 17.2+).
  if (event === "start") {
    aps["attributes-type"] = "StreamLiveActivityAttributes";
    aps.attributes = {
      clickID: delivery.click_id,
    };
    aps.alert = {
      title: "Photos arriving",
      body: count === 1 ? "1 new photo" : `${count} new photos`,
    };
  }

  return {
    aps,
    click_id: delivery.click_id,
    blob_id: delivery.blob_id,
    gkv_id: delivery.group_key_version_id,
    count,
  };
}

export function buildStreamLiveActivityApnsRequest(delivery, providerToken) {
  return {
    url: `${apnsHost(delivery.environment)}/3/device/${delivery.token_hex}`,
    init: {
      method: "POST",
      headers: {
        authorization: `bearer ${providerToken}`,
        "apns-topic": `${delivery.bundle_id}.push-type.liveactivity`,
        "apns-push-type": "liveactivity",
        "apns-priority": "10",
        "apns-expiration": "0",
        "content-type": "application/json",
      },
      body: JSON.stringify(buildStreamLiveActivityUpdatePayload(delivery)),
    },
  };
}

/** Default burst threshold — tunable dial (ADR-0029 §13 OPEN). */
export const LIVE_ACTIVITY_BURST_THRESHOLD = 3;

/** Quiet gap before a new push-to-start window (matches iOS StreamLiveActivityConstants). */
export const LIVE_ACTIVITY_QUIET_GAP_SECONDS = 15 * 60;

export function shouldSendLiveActivityUpdate(recentCount) {
  return (recentCount ?? 1) >= LIVE_ACTIVITY_BURST_THRESHOLD;
}

/** Read-only burst routing — matches resolve_live_activity_push_event without advancing session. */
export function peekLiveActivityPushEvent(lastPokedAt, quietGapSeconds = LIVE_ACTIVITY_QUIET_GAP_SECONDS) {
  if (!lastPokedAt) return "start";
  const gapMs = quietGapSeconds * 1000;
  if (Date.now() - new Date(lastPokedAt).getTime() < gapMs) return "update";
  return "start";
}

/**
 * Pick start vs update for the next Live Activity APNs push.
 * Session "start" always uses push-to-start (new burst window — stale update tokens
 * must not block a fresh tile). In-window updates use the per-activity token when
 * registered; without one, re-start at the burst threshold so a retest or locked-phone
 * gap still lights the tile (ActivityKit rejects update on push_to_start).
 */
export function resolveLiveActivityEvent({
  hasUpdateToken,
  sessionEvent,
  recentCount = null,
}) {
  if (sessionEvent === "start") return "start";
  // Normal bursts hit the server first at count=3 with session "start". In-window + count 3
  // only happens on a quick retest — always re-start; stale update tokens must not block it.
  if (sessionEvent === "update" && recentCount === LIVE_ACTIVITY_BURST_THRESHOLD) {
    return "start";
  }
  // Locked phone often has no per-activity update token yet after push-to-start. ActivityKit
  // rejects update on push_to_start, but event "start" on push_to_start refreshes photoCount
  // on the existing tile (same attributes) until the device registers an update token.
  if (sessionEvent === "update" && !hasUpdateToken) {
    return "start";
  }
  return "update";
}

/**
 * When Flavor C Live Activity will fire for this poke, skip redundant Flavor A alert APNs
 * for the same burst window (ADR-0029 — Carl 2026-07-05 device feedback build 1269).
 *
 * Also suppresses when:
 * - the server burst window is already active (sessionEvent "update" or windowActive),
 * - or another delivery in the same dispatcher batch already hit the burst threshold.
 */
export function shouldSuppressStreamPokeForLiveActivity(
  recentCount,
  liveActivityTargets,
  { sessionEvent = null, windowActive = false, burstActiveInBatch = false } = {},
) {
  if (burstActiveInBatch) return true;
  if (windowActive) return true;
  if (sessionEvent === "update") return true;
  // At burst threshold, suppress Flavor A only when a Live Activity APNs push will fire.
  if (shouldSendLiveActivityUpdate(recentCount)) {
    return liveActivityTargets.length > 0;
  }
  return false;
}

/** Group key for coalescing Stream deliveries in one dispatcher batch. */
export function streamDeliveryGroupKey(delivery) {
  return `${delivery.target_account_id ?? ""}:${delivery.click_id ?? ""}`;
}

/** Order deliveries so burst-threshold pokes run before lower counts in the same Click window. */
export function orderStreamDeliveriesForLiveActivity(deliveries) {
  const groups = new Map();
  for (const delivery of deliveries) {
    const key = streamDeliveryGroupKey(delivery);
    if (!groups.has(key)) groups.set(key, []);
    groups.get(key).push(delivery);
  }
  const ordered = [];
  for (const group of groups.values()) {
    group.sort((a, b) => (b.recent_count ?? 0) - (a.recent_count ?? 0));
    ordered.push(...group);
  }
  return ordered;
}

/** True when any delivery in this batch for the same recipient+Click reaches the LA burst threshold. */
export function isBurstActiveInBatch(deliveries, delivery) {
  const key = streamDeliveryGroupKey(delivery);
  return deliveries.some(
    (row) =>
      streamDeliveryGroupKey(row) === key &&
      shouldSendLiveActivityUpdate(row.recent_count),
  );
}

/** Resolve start|update event and token targets for one Live Activity push. */
export function planLiveActivityPush({ tokens, clickId, sessionEvent, recentCount }) {
  const hasUpdateToken = tokens.some(
    (row) => row.token_role === "update" && row.click_id === clickId,
  );
  const event = resolveLiveActivityEvent({ hasUpdateToken, sessionEvent, recentCount });
  const targets = selectLiveActivityDeliveryTargets(tokens, clickId, event);
  return { event, targets, sessionEvent };
}

/** True when APNs rejected the device token — routing row should be purged. */
export function isInvalidApnsDeviceToken(status, reason) {
  if (status === 410) return true;
  return status === 400 && reason === "BadDeviceToken";
}

/**
 * Ordered Live Activity send attempts for one poke. Primary routing first; when that would
 * use a per-activity update token, also queue push-to-start so a stale update token cannot
 * block the tile (Carl build 1317 — Flavor A fallback, no LA).
 */
export function buildLiveActivitySendAttempts({ tokens, clickId, sessionEvent, recentCount }) {
  const primary = planLiveActivityPush({ tokens, clickId, sessionEvent, recentCount });
  const attempts = [];

  if (primary.targets.length > 0) {
    attempts.push({ ...primary, attempt: "primary" });
  }

  const pushToStartTargets = selectLiveActivityDeliveryTargets(tokens, clickId, "start");
  if (pushToStartTargets.length === 0) return attempts;

  const primaryUsesPushToStart =
    primary.event === "start" &&
    primary.targets.length > 0 &&
    primary.targets.every((row) => row.token_role === "push_to_start");

  if (!primaryUsesPushToStart) {
    attempts.push({
      event: "start",
      targets: pushToStartTargets,
      sessionEvent: primary.sessionEvent,
      attempt: "push_to_start_fallback",
    });
  }

  return attempts;
}

/** Token rows to receive one Live Activity push for this event. */
export function selectLiveActivityDeliveryTargets(tokens, clickId, event) {
  const updateRows = tokens.filter(
    (row) => row.token_role === "update" && row.click_id === clickId,
  );

  if (event === "start") {
    return tokens.filter((row) => row.token_role === "push_to_start");
  }

  // ActivityKit accepts update/end only on the per-activity push token — never push_to_start.
  // list_live_activity_tokens_for_recipient orders update rows by last_seen_at desc.
  if (updateRows.length > 0) return [updateRows[0]];
  return [];
}
