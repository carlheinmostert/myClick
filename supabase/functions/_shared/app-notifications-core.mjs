// Pure app-notification helpers shared by Edge Functions and local Node tests.
//
// Keep this module free of Deno/Supabase/APNs side effects so payload and request
// construction can be verified without live Apple credentials.

export function buildApprovalDeepLink(delivery) {
  const params = new URLSearchParams({ click_id: delivery.click_id });
  if (delivery.request_id) params.set("request_id", delivery.request_id);
  return `myclick://approvals/${delivery.kind}?${params.toString()}`;
}

export function buildApprovalPayload(delivery) {
  const payload = {
    aps: {
      alert: {
        title: "Approval needed",
        body: "Open myClick to review a request.",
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
