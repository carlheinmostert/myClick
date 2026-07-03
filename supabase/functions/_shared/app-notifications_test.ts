import {
  apnsHost,
  buildApprovalDeepLink,
  buildApprovalPayload,
} from "./app-notifications.ts";

Deno.test("buildApprovalPayload keeps approval notifications content-light", () => {
  const payload = buildApprovalPayload({
    kind: "capture-request",
    click_id: "11111111-1111-4111-8111-111111111111",
    request_id: "22222222-2222-4222-8222-222222222222",
  });

  const encoded = JSON.stringify(payload);

  if (!encoded.includes("capture-request")) {
    throw new Error("payload should carry the opaque approval kind");
  }
  if (!encoded.includes("11111111-1111-4111-8111-111111111111")) {
    throw new Error("payload should carry the opaque click id");
  }
  if (/(approve|reject|name|photo|person|child)/i.test(encoded)) {
    throw new Error(`payload contains readable/sensitive/action text: ${encoded}`);
  }
});

Deno.test("buildApprovalDeepLink matches the iOS approval route", () => {
  const deepLink = buildApprovalDeepLink({
    kind: "member-request",
    click_id: "11111111-1111-4111-8111-111111111111",
    request_id: null,
  });

  if (deepLink !== "myclick://approvals/member-request?click_id=11111111-1111-4111-8111-111111111111") {
    throw new Error(`unexpected deep link: ${deepLink}`);
  }
});

Deno.test("apnsHost selects the APNs environment endpoint", () => {
  if (apnsHost("sandbox") !== "https://api.sandbox.push.apple.com") {
    throw new Error("sandbox host mismatch");
  }
  if (apnsHost("production") !== "https://api.push.apple.com") {
    throw new Error("production host mismatch");
  }
});
