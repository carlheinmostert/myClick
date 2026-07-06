import assert from "node:assert/strict";
import { test } from "node:test";

import {
  apnsHost,
  buildApprovalApnsRequest,
  buildApprovalDeepLink,
  buildApprovalPayload,
  buildStreamApnsRequest,
  buildStreamDeepLink,
  buildStreamLiveActivityApnsRequest,
  buildStreamLiveActivityUpdatePayload,
  buildStreamPokePayload,
  buildSilentStreamPokePayload,
  buildSilentStreamApnsRequest,
  classifyApnsFailure,
  isRequestOutcomeKind,
  LIVE_ACTIVITY_BURST_THRESHOLD,
  LIVE_ACTIVITY_QUIET_GAP_SECONDS,
  planLiveActivityPush,
  buildLiveActivitySendAttempts,
  isInvalidApnsDeviceToken,
  peekLiveActivityPushEvent,
  resolveLiveActivityEvent,
  selectLiveActivityDeliveryTargets,
  shouldSendLiveActivityUpdate,
  shouldSuppressStreamPokeForLiveActivity,
  orderStreamDeliveriesForLiveActivity,
  isBurstActiveInBatch,
} from "./app-notifications-core.mjs";

const delivery = {
  delivery_id: "33333333-3333-4333-8333-333333333333",
  token_hex: "001122aabbcc",
  environment: "sandbox",
  bundle_id: "camera.myclick.ios.dev",
  kind: "capture-request",
  click_id: "11111111-1111-4111-8111-111111111111",
  request_id: "22222222-2222-4222-8222-222222222222",
};

test("buildApprovalPayload keeps approval notifications content-light", () => {
  const payload = buildApprovalPayload(delivery);
  const encoded = JSON.stringify(payload);

  assert.match(encoded, /capture-request/);
  assert.match(encoded, /11111111-1111-4111-8111-111111111111/);
  assert.doesNotMatch(encoded, /(approve|reject|name|photo|person|child)/i);
});

test("buildApprovalDeepLink matches the iOS approval route", () => {
  const deepLink = buildApprovalDeepLink({
    kind: "member-request",
    click_id: "11111111-1111-4111-8111-111111111111",
    request_id: null,
  });

  assert.equal(
    deepLink,
    "myclick://approvals/member-request?click_id=11111111-1111-4111-8111-111111111111",
  );
});

test("buildApprovalPayload keeps request-outcome notifications content-light", () => {
  const payload = buildApprovalPayload({
    kind: "capture-request-approved",
    click_id: "11111111-1111-4111-8111-111111111111",
    request_id: "22222222-2222-4222-8222-222222222222",
  });
  const encoded = JSON.stringify(payload);

  assert.match(encoded, /capture-request-approved/);
  assert.match(encoded, /Request update/);
  assert.doesNotMatch(encoded, /(name|photo|person|child)/i);
  assert.doesNotMatch(payload.aps.alert.body, /approved|rejected/i);
  assert.equal(isRequestOutcomeKind("capture-request-approved"), true);
  assert.equal(isRequestOutcomeKind("member-request"), false);
});

test("buildApprovalDeepLink matches request-outcome routes", () => {
  const deepLink = buildApprovalDeepLink({
    kind: "member-request-rejected",
    click_id: "11111111-1111-4111-8111-111111111111",
    request_id: null,
  });

  assert.equal(
    deepLink,
    "myclick://approvals/member-request-rejected?click_id=11111111-1111-4111-8111-111111111111",
  );
});

test("buildApprovalApnsRequest constructs direct APNs alert requests", () => {
  const request = buildApprovalApnsRequest(delivery, "provider.jwt");

  assert.equal(request.url, "https://api.sandbox.push.apple.com/3/device/001122aabbcc");
  assert.equal(request.init.method, "POST");
  assert.equal(request.init.headers.authorization, "bearer provider.jwt");
  assert.equal(request.init.headers["apns-topic"], "camera.myclick.ios.dev");
  assert.equal(request.init.headers["apns-push-type"], "alert");
  assert.equal(request.init.headers["apns-priority"], "10");
  assert.equal(request.init.headers["apns-expiration"], "0");

  const body = JSON.parse(request.init.body);
  assert.equal(body.deep_link, "myclick://approvals/capture-request?click_id=11111111-1111-4111-8111-111111111111&request_id=22222222-2222-4222-8222-222222222222");
});

test("apnsHost selects the APNs environment endpoint", () => {
  assert.equal(apnsHost("sandbox"), "https://api.sandbox.push.apple.com");
  assert.equal(apnsHost("production"), "https://api.push.apple.com");
});

test("classifyApnsFailure retries only transient APNs failures", () => {
  assert.deepEqual(classifyApnsFailure(429, "TooManyRequests"), {
    ok: false,
    status: 429,
    retry: true,
    reason: "TooManyRequests",
  });
  assert.equal(classifyApnsFailure(500, "InternalServerError").retry, true);
  assert.equal(classifyApnsFailure(400, "BadDeviceToken").retry, false);
  assert.equal(classifyApnsFailure(410, "Unregistered").retry, false);
});

const streamDelivery = {
  delivery_id: "44444444-4444-4444-8444-444444444444",
  token_hex: "001122aabbcc",
  environment: "sandbox",
  bundle_id: "camera.myclick.ios.dev",
  blob_id: "55555555-5555-4555-8555-555555555555",
  click_id: "11111111-1111-4111-8111-111111111111",
  group_key_version_id: "66666666-6666-4666-8666-666666666666",
  storage_path: "stream-blobs/test/blob.bin",
  wrapped_blob_key_b64: "d3JhcA==",
  recent_count: 3,
  signed_url: "https://example.test/signed",
};

test("buildStreamPokePayload carries mutable-content poke metadata only", () => {
  const payload = buildStreamPokePayload(streamDelivery);
  const encoded = JSON.stringify(payload);

  assert.equal(payload.aps["mutable-content"], 1);
  assert.equal(payload.aps["content-available"], undefined);
  assert.equal(payload.blob_id, streamDelivery.blob_id);
  assert.equal(payload.signed_url, streamDelivery.signed_url);
  assert.equal(payload.wrapped_blob_key, streamDelivery.wrapped_blob_key_b64);
  assert.equal(payload.gkv_id, streamDelivery.group_key_version_id);
  assert.equal(payload.count, 3);
  assert.equal(
    payload.deep_link,
    "myclick://stream?click_id=11111111-1111-4111-8111-111111111111&blob_id=55555555-5555-4555-8555-555555555555",
  );
  assert.match(encoded, /New photos/);
  assert.doesNotMatch(encoded, /(person|child|thumbnail|biometric)/i);
});

test("buildStreamApnsRequest constructs mutable-content alert requests", () => {
  const request = buildStreamApnsRequest(streamDelivery, "provider.jwt");

  assert.equal(request.url, "https://api.sandbox.push.apple.com/3/device/001122aabbcc");
  assert.equal(request.init.method, "POST");
  assert.equal(request.init.headers.authorization, "bearer provider.jwt");
  assert.equal(request.init.headers["apns-topic"], "camera.myclick.ios.dev");
  assert.equal(request.init.headers["apns-push-type"], "alert");
  assert.equal(request.init.headers["apns-priority"], "10");
  assert.equal(request.init.headers["apns-expiration"], "0");

  const body = JSON.parse(request.init.body);
  assert.equal(body.aps["mutable-content"], 1);
  assert.equal(body.signed_url, streamDelivery.signed_url);
});

test("buildSilentStreamPokePayload carries content-available only, no alert or sound", () => {
  const payload = buildSilentStreamPokePayload(streamDelivery);

  assert.equal(payload.aps["content-available"], 1);
  assert.equal(payload.aps.alert, undefined);
  assert.equal(payload.aps.sound, undefined);
  assert.equal(payload.aps["mutable-content"], undefined);
  assert.equal(payload.blob_id, streamDelivery.blob_id);
  assert.equal(payload.click_id, streamDelivery.click_id);
  assert.equal(payload.signed_url, streamDelivery.signed_url);
  assert.equal(payload.count, 3);
});

test("buildSilentStreamApnsRequest constructs a background push request", () => {
  const request = buildSilentStreamApnsRequest(streamDelivery, "provider.jwt");

  assert.equal(request.init.headers["apns-push-type"], "background");
  assert.equal(request.init.headers["apns-priority"], "5");
  assert.equal(request.init.headers["apns-topic"], streamDelivery.bundle_id);
  assert.match(request.url, /\/3\/device\/001122aabbcc$/);
});

test("buildStreamLiveActivityUpdatePayload keeps Live Activity content opaque", () => {
  const payload = buildStreamLiveActivityUpdatePayload({
    ...streamDelivery,
    live_activity_event: "update",
  });
  const encoded = JSON.stringify(payload);

  assert.equal(payload.aps.event, "update");
  assert.equal(payload.aps["content-state"].photoCount, 3);
  assert.equal(payload.aps["content-state"].clickName, "");
  assert.equal(payload.aps["content-state"].showThumbnail, false);
  assert.equal(payload.aps["attributes-type"], undefined);
  assert.equal(payload.aps.attributes, undefined);
  assert.equal(payload.aps.alert, undefined);
  assert.doesNotMatch(encoded, /(person|child|biometric)/i);
  assert.doesNotMatch(payload.aps["content-state"].clickName, /.+/);
});

test("buildStreamLiveActivityUpdatePayload includes alert for push-to-start", () => {
  const payload = buildStreamLiveActivityUpdatePayload({
    ...streamDelivery,
    live_activity_event: "start",
  });

  assert.equal(payload.aps.event, "start");
  assert.equal(payload.aps["attributes-type"], "StreamLiveActivityAttributes");
  assert.equal(payload.aps.attributes.clickID, streamDelivery.click_id);
  assert.equal(payload.aps.alert.title, "Photos arriving");
  assert.equal(payload.aps.alert.body, "3 new photos");
});

test("buildStreamLiveActivityApnsRequest uses liveactivity push type", () => {
  const request = buildStreamLiveActivityApnsRequest(streamDelivery, "provider.jwt");

  assert.match(request.url, /001122aabbcc$/);
  assert.equal(request.init.headers["apns-push-type"], "liveactivity");
  assert.equal(
    request.init.headers["apns-topic"],
    "camera.myclick.ios.dev.push-type.liveactivity",
  );
});

test("shouldSendLiveActivityUpdate respects burst threshold", () => {
  assert.equal(LIVE_ACTIVITY_BURST_THRESHOLD, 3);
  assert.equal(shouldSendLiveActivityUpdate(2), false);
  assert.equal(shouldSendLiveActivityUpdate(3), true);
});

test("resolveLiveActivityEvent uses session start even with stale update token", () => {
  assert.equal(
    resolveLiveActivityEvent({ hasUpdateToken: true, sessionEvent: "start" }),
    "start",
  );
  assert.equal(
    resolveLiveActivityEvent({ hasUpdateToken: false, sessionEvent: "start" }),
    "start",
  );
  assert.equal(
    resolveLiveActivityEvent({ hasUpdateToken: true, sessionEvent: "update" }),
    "update",
  );
  assert.equal(
    resolveLiveActivityEvent({ hasUpdateToken: false, sessionEvent: "update" }),
    "start",
  );
});

test("resolveLiveActivityEvent re-starts at burst threshold on in-window retest", () => {
  assert.equal(
    resolveLiveActivityEvent({
      hasUpdateToken: false,
      sessionEvent: "update",
      recentCount: LIVE_ACTIVITY_BURST_THRESHOLD,
    }),
    "start",
  );
  assert.equal(
    resolveLiveActivityEvent({
      hasUpdateToken: true,
      sessionEvent: "update",
      recentCount: LIVE_ACTIVITY_BURST_THRESHOLD,
    }),
    "start",
  );
  assert.equal(
    resolveLiveActivityEvent({
      hasUpdateToken: false,
      sessionEvent: "update",
      recentCount: LIVE_ACTIVITY_BURST_THRESHOLD + 1,
    }),
    "start",
  );
  assert.equal(
    resolveLiveActivityEvent({
      hasUpdateToken: true,
      sessionEvent: "update",
      recentCount: LIVE_ACTIVITY_BURST_THRESHOLD + 1,
    }),
    "update",
  );
});

test("resolveLiveActivityEvent refreshes via push-to-start when update token missing", () => {
  assert.equal(
    resolveLiveActivityEvent({
      hasUpdateToken: false,
      sessionEvent: "update",
      recentCount: 5,
    }),
    "start",
  );
});

test("selectLiveActivityDeliveryTargets routes start to push-to-start only", () => {
  const tokens = [
    {
      token_hex: "aa",
      environment: "sandbox",
      bundle_id: "camera.myclick.ios.dev",
      token_role: "push_to_start",
      click_id: null,
      activity_id: null,
    },
    {
      token_hex: "bb",
      environment: "sandbox",
      bundle_id: "camera.myclick.ios.dev",
      token_role: "update",
      click_id: streamDelivery.click_id,
      activity_id: "act-1",
    },
  ];

  const targets = selectLiveActivityDeliveryTargets(tokens, streamDelivery.click_id, "start");
  assert.equal(targets.length, 1);
  assert.equal(targets[0].token_role, "push_to_start");
});

test("selectLiveActivityDeliveryTargets routes update to update token when present", () => {
  const tokens = [
    {
      token_hex: "aa",
      environment: "sandbox",
      bundle_id: "camera.myclick.ios.dev",
      token_role: "push_to_start",
      click_id: null,
      activity_id: null,
    },
    {
      token_hex: "bb",
      environment: "sandbox",
      bundle_id: "camera.myclick.ios.dev",
      token_role: "update",
      click_id: streamDelivery.click_id,
      activity_id: "act-1",
    },
  ];

  const targets = selectLiveActivityDeliveryTargets(tokens, streamDelivery.click_id, "update");
  assert.equal(targets.length, 1);
  assert.equal(targets[0].token_role, "update");
  assert.equal(targets[0].token_hex, "bb");
});

test("selectLiveActivityDeliveryTargets skips update when no per-activity token", () => {
  const tokens = [
    {
      token_hex: "aa",
      environment: "sandbox",
      bundle_id: "camera.myclick.ios.dev",
      token_role: "push_to_start",
      click_id: null,
      activity_id: null,
    },
  ];

  const targets = selectLiveActivityDeliveryTargets(tokens, streamDelivery.click_id, "update");
  assert.equal(targets.length, 0);
});

test("LIVE_ACTIVITY_QUIET_GAP_SECONDS matches iOS client default", () => {
  assert.equal(LIVE_ACTIVITY_QUIET_GAP_SECONDS, 15 * 60);
});

test("peekLiveActivityPushEvent mirrors resolve routing without writes", () => {
  const now = Date.now();
  assert.equal(peekLiveActivityPushEvent(null), "start");
  assert.equal(peekLiveActivityPushEvent(new Date(now - 60_000).toISOString()), "update");
  assert.equal(
    peekLiveActivityPushEvent(new Date(now - LIVE_ACTIVITY_QUIET_GAP_SECONDS * 1000 - 1).toISOString()),
    "start",
  );
});

test("shouldSuppressStreamPokeForLiveActivity skips Flavor A when Live Activity will fire", () => {
  const pushToStartTarget = [
    {
      token_hex: "aa",
      environment: "sandbox",
      bundle_id: "camera.myclick.ios.dev",
      token_role: "push_to_start",
      click_id: null,
      activity_id: null,
    },
  ];

  assert.equal(
    shouldSuppressStreamPokeForLiveActivity(2, pushToStartTarget),
    false,
  );
  assert.equal(shouldSuppressStreamPokeForLiveActivity(3, []), false);
  assert.equal(
    shouldSuppressStreamPokeForLiveActivity(3, pushToStartTarget),
    true,
  );
  assert.equal(
    shouldSuppressStreamPokeForLiveActivity(4, pushToStartTarget),
    true,
  );
});

test("shouldSuppressStreamPokeForLiveActivity skips Flavor A during active burst window", () => {
  const pushToStartTarget = [
    {
      token_hex: "aa",
      environment: "sandbox",
      bundle_id: "camera.myclick.ios.dev",
      token_role: "push_to_start",
      click_id: null,
      activity_id: null,
    },
  ];

  assert.equal(
    shouldSuppressStreamPokeForLiveActivity(2, pushToStartTarget, { sessionEvent: "update" }),
    true,
  );
  assert.equal(
    shouldSuppressStreamPokeForLiveActivity(1, pushToStartTarget, { windowActive: true }),
    true,
  );
  assert.equal(
    shouldSuppressStreamPokeForLiveActivity(2, pushToStartTarget, { burstActiveInBatch: true }),
    true,
  );
  assert.equal(
    shouldSuppressStreamPokeForLiveActivity(4, [], { sessionEvent: "update" }),
    true,
  );
  assert.equal(
    shouldSuppressStreamPokeForLiveActivity(4, [], { windowActive: true }),
    true,
  );
});

test("orderStreamDeliveriesForLiveActivity processes higher recent_count first per Click", () => {
  const account = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa";
  const click = "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb";
  const deliveries = [
    { target_account_id: account, click_id: click, recent_count: 2, delivery_id: "d2" },
    { target_account_id: account, click_id: click, recent_count: 3, delivery_id: "d3" },
    { target_account_id: account, click_id: click, recent_count: 1, delivery_id: "d1" },
  ];

  const ordered = orderStreamDeliveriesForLiveActivity(deliveries);
  assert.deepEqual(
    ordered.map((row) => row.delivery_id),
    ["d3", "d2", "d1"],
  );
  assert.equal(isBurstActiveInBatch(deliveries, deliveries[0]), true);
});

test("planLiveActivityPush uses push-to-start refresh when update token missing in-window", () => {
  const tokens = [
    {
      token_hex: "aa",
      environment: "sandbox",
      bundle_id: "camera.myclick.ios.dev",
      token_role: "push_to_start",
      click_id: null,
      activity_id: null,
    },
  ];

  const refreshPlan = planLiveActivityPush({
    tokens,
    clickId: streamDelivery.click_id,
    sessionEvent: "update",
    recentCount: 5,
  });
  assert.equal(refreshPlan.event, "start");
  assert.equal(refreshPlan.targets.length, 1);
  assert.equal(refreshPlan.targets[0].token_role, "push_to_start");
});

test("planLiveActivityPush combines session routing with token targets", () => {
  const tokens = [
    {
      token_hex: "aa",
      environment: "sandbox",
      bundle_id: "camera.myclick.ios.dev",
      token_role: "push_to_start",
      click_id: null,
      activity_id: null,
    },
    {
      token_hex: "bb",
      environment: "sandbox",
      bundle_id: "camera.myclick.ios.dev",
      token_role: "update",
      click_id: streamDelivery.click_id,
      activity_id: "act-1",
    },
  ];

  const startPlan = planLiveActivityPush({
    tokens,
    clickId: streamDelivery.click_id,
    sessionEvent: "start",
    recentCount: 3,
  });
  assert.equal(startPlan.event, "start");
  assert.equal(startPlan.targets.length, 1);
  assert.equal(startPlan.targets[0].token_role, "push_to_start");

  const updatePlan = planLiveActivityPush({
    tokens,
    clickId: streamDelivery.click_id,
    sessionEvent: "update",
    recentCount: 4,
  });
  assert.equal(updatePlan.event, "update");
  assert.equal(updatePlan.targets.length, 1);
  assert.equal(updatePlan.targets[0].token_role, "update");
});

test("buildLiveActivitySendAttempts queues push-to-start fallback for stale update routing", () => {
  const tokens = [
    {
      token_hex: "aa",
      environment: "sandbox",
      bundle_id: "camera.myclick.ios.dev",
      token_role: "push_to_start",
      click_id: null,
      activity_id: null,
    },
    {
      token_hex: "bb",
      environment: "sandbox",
      bundle_id: "camera.myclick.ios.dev",
      token_role: "update",
      click_id: streamDelivery.click_id,
      activity_id: "act-1",
    },
  ];

  const attempts = buildLiveActivitySendAttempts({
    tokens,
    clickId: streamDelivery.click_id,
    sessionEvent: "update",
    recentCount: 4,
  });

  assert.equal(attempts.length, 2);
  assert.equal(attempts[0].attempt, "primary");
  assert.equal(attempts[0].event, "update");
  assert.equal(attempts[0].targets[0].token_role, "update");
  assert.equal(attempts[1].attempt, "push_to_start_fallback");
  assert.equal(attempts[1].event, "start");
  assert.equal(attempts[1].targets[0].token_role, "push_to_start");
});

test("buildLiveActivitySendAttempts uses push-to-start only when no update token", () => {
  const tokens = [
    {
      token_hex: "aa",
      environment: "sandbox",
      bundle_id: "camera.myclick.ios.dev",
      token_role: "push_to_start",
      click_id: null,
      activity_id: null,
    },
  ];

  const attempts = buildLiveActivitySendAttempts({
    tokens,
    clickId: streamDelivery.click_id,
    sessionEvent: "update",
    recentCount: 3,
  });

  assert.equal(attempts.length, 1);
  assert.equal(attempts[0].event, "start");
  assert.equal(attempts[0].targets[0].token_role, "push_to_start");
});

test("Carl burst batch: count 3 suppresses Flavor A when push-to-start exists", () => {
  const account = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa";
  const click = streamDelivery.click_id;
  const pushToStartTarget = [
    {
      token_hex: "aa",
      environment: "sandbox",
      bundle_id: "camera.myclick.ios.dev",
      token_role: "push_to_start",
      click_id: null,
      activity_id: null,
    },
  ];
  const deliveries = [
    { target_account_id: account, click_id: click, recent_count: 1, delivery_id: "d1" },
    { target_account_id: account, click_id: click, recent_count: 2, delivery_id: "d2" },
    { target_account_id: account, click_id: click, recent_count: 3, delivery_id: "d3" },
  ];
  const ordered = orderStreamDeliveriesForLiveActivity(deliveries);
  assert.equal(ordered[0].delivery_id, "d3");

  const count3 = ordered[0];
  assert.equal(shouldSendLiveActivityUpdate(count3.recent_count), true);
  const attempts = buildLiveActivitySendAttempts({
    tokens: pushToStartTarget,
    clickId: click,
    sessionEvent: "start",
    recentCount: 3,
  });
  assert.equal(attempts.length, 1);
  assert.equal(
    shouldSuppressStreamPokeForLiveActivity(3, attempts[0].targets, {
      sessionEvent: "start",
      burstActiveInBatch: isBurstActiveInBatch(deliveries, count3),
    }),
    true,
  );

  for (const sub of ordered.slice(1)) {
    assert.equal(
      shouldSuppressStreamPokeForLiveActivity(sub.recent_count, [], {
        burstActiveInBatch: isBurstActiveInBatch(deliveries, sub),
      }),
      true,
    );
  }
});

test("empty push-to-start does not produce LA attempts", () => {
  const attempts = buildLiveActivitySendAttempts({
    tokens: [],
    clickId: streamDelivery.click_id,
    sessionEvent: "start",
    recentCount: 3,
  });
  assert.equal(attempts.length, 0);
  assert.equal(shouldSuppressStreamPokeForLiveActivity(3, []), false);
});

test("isInvalidApnsDeviceToken detects dead routing rows", () => {
  assert.equal(isInvalidApnsDeviceToken(410, "Unregistered"), true);
  assert.equal(isInvalidApnsDeviceToken(400, "BadDeviceToken"), true);
  assert.equal(isInvalidApnsDeviceToken(429, "TooManyRequests"), false);
});
