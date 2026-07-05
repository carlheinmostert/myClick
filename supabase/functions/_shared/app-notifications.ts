// Shared helpers for app notification Edge Functions.
//
// Approval pushes stay deliberately content-light: APNs receives only a generic
// alert plus opaque route identifiers. Names/photos/biometrics are resolved, if
// allowed, inside the authenticated app after the user taps the notification.

export type ApprovalNotificationKind =
  | "member-request"
  | "capture-request"
  | "member-request-approved"
  | "member-request-rejected"
  | "capture-request-approved"
  | "capture-request-rejected";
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

export interface StreamPokeDelivery {
  delivery_id: string;
  token_hex: string;
  environment: ApnsEnvironment;
  bundle_id: string;
  blob_id: string;
  click_id: string;
  group_key_version_id: string;
  storage_path: string;
  wrapped_blob_key_b64: string;
  recent_count: number;
  signed_url?: string;
}

export interface ApnsSendResult {
  ok: boolean;
  status: number;
  retry: boolean;
  reason?: string;
}

export {
  apnsHost,
  buildApprovalApnsRequest,
  buildApprovalDeepLink,
  buildApprovalPayload,
  buildStreamApnsRequest,
  buildStreamPokePayload,
  classifyApnsFailure,
  isRetryableApnsStatus,
} from "./app-notifications-core.mjs";

import {
  buildApprovalApnsRequest,
  buildStreamApnsRequest,
  classifyApnsFailure,
} from "./app-notifications-core.mjs";

export async function sendApprovalApns(delivery: ApprovalDelivery): Promise<ApnsSendResult> {
  const providerToken = await apnsProviderToken();
  const request = buildApprovalApnsRequest(delivery, providerToken);
  const response = await fetch(request.url, request.init);

  if (response.ok) return { ok: true, status: response.status, retry: false };

  let reason = response.statusText;
  try {
    const body = await response.json();
    if (typeof body?.reason === "string") reason = body.reason;
  } catch {
    // APNs usually returns JSON errors, but statusText is enough if it does not.
  }

  return classifyApnsFailure(response.status, reason);
}

export async function sendStreamPokeApns(delivery: StreamPokeDelivery): Promise<ApnsSendResult> {
  if (!delivery.signed_url) {
    throw new Error("app-notifications: stream poke requires signed_url at dispatch time");
  }

  const providerToken = await apnsProviderToken();
  const request = buildStreamApnsRequest(delivery, providerToken);
  const response = await fetch(request.url, request.init);

  if (response.ok) return { ok: true, status: response.status, retry: false };

  let reason = response.statusText;
  try {
    const body = await response.json();
    if (typeof body?.reason === "string") reason = body.reason;
  } catch {
    // APNs usually returns JSON errors, but statusText is enough if it does not.
  }

  return classifyApnsFailure(response.status, reason);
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
