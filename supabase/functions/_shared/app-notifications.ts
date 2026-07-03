// Shared helpers for app notification Edge Functions.
//
// Approval pushes stay deliberately content-light: APNs receives only a generic
// alert plus opaque route identifiers. Names/photos/biometrics are resolved, if
// allowed, inside the authenticated app after the user taps the notification.

export type ApprovalNotificationKind = "member-request" | "capture-request";
export type ApnsEnvironment = "sandbox" | "production";

export interface ApprovalDelivery {
  delivery_id: string;
  token_hex: string;
  environment: ApnsEnvironment;
  bundle_id: string;
  kind: ApprovalNotificationKind;
  click_id: string;
  request_id?: string | null;
}

export interface ApnsSendResult {
  ok: boolean;
  status: number;
  retry: boolean;
  reason?: string;
}

export function buildApprovalDeepLink(delivery: Pick<ApprovalDelivery, "kind" | "click_id" | "request_id">): string {
  const params = new URLSearchParams({ click_id: delivery.click_id });
  if (delivery.request_id) params.set("request_id", delivery.request_id);
  return `myclick://approvals/${delivery.kind}?${params.toString()}`;
}

export function buildApprovalPayload(delivery: Pick<ApprovalDelivery, "kind" | "click_id" | "request_id">): Record<string, unknown> {
  const payload: Record<string, unknown> = {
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

export function apnsHost(environment: ApnsEnvironment): string {
  return environment === "production"
    ? "https://api.push.apple.com"
    : "https://api.sandbox.push.apple.com";
}

export async function sendApprovalApns(delivery: ApprovalDelivery): Promise<ApnsSendResult> {
  const providerToken = await apnsProviderToken();
  const response = await fetch(`${apnsHost(delivery.environment)}/3/device/${delivery.token_hex}`, {
    method: "POST",
    headers: {
      "authorization": `bearer ${providerToken}`,
      "apns-topic": delivery.bundle_id,
      "apns-push-type": "alert",
      "apns-priority": "10",
      "apns-expiration": "0",
      "content-type": "application/json",
    },
    body: JSON.stringify(buildApprovalPayload(delivery)),
  });

  if (response.ok) return { ok: true, status: response.status, retry: false };

  let reason = response.statusText;
  try {
    const body = await response.json();
    if (typeof body?.reason === "string") reason = body.reason;
  } catch {
    // APNs usually returns JSON errors, but statusText is enough if it does not.
  }

  return {
    ok: false,
    status: response.status,
    retry: response.status >= 500 || response.status === 429,
    reason,
  };
}

async function apnsProviderToken(): Promise<string> {
  const keyId = requiredEnv("APNS_KEY_ID");
  const teamId = requiredEnv("APNS_TEAM_ID");
  const privateKey = requiredEnv("APNS_PRIVATE_KEY_P8");

  const header = base64urlJson({ alg: "ES256", kid: keyId });
  const claims = base64urlJson({
    iss: teamId,
    iat: Math.floor(Date.now() / 1000),
  });
  const signingInput = `${header}.${claims}`;

  const key = await crypto.subtle.importKey(
    "pkcs8",
    pemToDer(privateKey),
    { name: "ECDSA", namedCurve: "P-256" },
    false,
    ["sign"],
  );
  const signature = await crypto.subtle.sign(
    { name: "ECDSA", hash: "SHA-256" },
    key,
    new TextEncoder().encode(signingInput),
  );

  return `${signingInput}.${base64urlBytes(new Uint8Array(signature))}`;
}

function requiredEnv(name: string): string {
  const value = Deno.env.get(name);
  if (!value || value.trim().length === 0) {
    throw new Error(`app-notifications: missing ${name}`);
  }
  return value;
}

function base64urlJson(value: unknown): string {
  return base64urlBytes(new TextEncoder().encode(JSON.stringify(value)));
}

function base64urlBytes(bytes: Uint8Array): string {
  let binary = "";
  for (const byte of bytes) binary += String.fromCharCode(byte);
  return btoa(binary).replace(/\+/g, "-").replace(/\//g, "_").replace(/=+$/g, "");
}

function pemToDer(pem: string): ArrayBuffer {
  const normalized = pem
    .replace(/\\n/g, "\n")
    .replace("-----BEGIN PRIVATE KEY-----", "")
    .replace("-----END PRIVATE KEY-----", "")
    .replace(/\s/g, "");
  const binary = atob(normalized);
  const bytes = new Uint8Array(binary.length);
  for (let i = 0; i < binary.length; i++) bytes[i] = binary.charCodeAt(i);
  return bytes.buffer;
}
