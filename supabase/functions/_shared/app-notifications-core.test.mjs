import assert from "node:assert/strict";
import { test } from "node:test";

import {
  apnsHost,
  buildApprovalApnsRequest,
  buildApprovalDeepLink,
  buildApprovalPayload,
  classifyApnsFailure,
  isRequestOutcomeKind,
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
