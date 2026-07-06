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
  target_account_id?: string;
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
  live_activity_event?: "start" | "update" | "end";
}

export interface LiveActivityTokenRow {
  token_hex: string;
  environment: ApnsEnvironment;
  bundle_id: string;
  token_role: "push_to_start" | "update";
  click_id: string | null;
  activity_id: string | null;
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
  buildStreamDeepLink,
  buildStreamLiveActivityApnsRequest,
  buildStreamLiveActivityUpdatePayload,
  buildStreamPokePayload,
  buildSilentStreamPokePayload,
  buildSilentStreamApnsRequest,
  classifyApnsFailure,
  isRetryableApnsStatus,
  LIVE_ACTIVITY_BURST_THRESHOLD,
  LIVE_ACTIVITY_QUIET_GAP_SECONDS,
  peekLiveActivityPushEvent,
  planLiveActivityPush,
  buildLiveActivitySendAttempts,
  isInvalidApnsDeviceToken,
  resolveLiveActivityEvent,
  selectLiveActivityDeliveryTargets,
  shouldSendLiveActivityUpdate,
  shouldSuppressStreamPokeForLiveActivity,
  orderStreamDeliveriesForLiveActivity,
  isBurstActiveInBatch,
  streamDeliveryGroupKey,
} from "./app-notifications-core.mjs";

import {
  buildApprovalApnsRequest,
  buildStreamApnsRequest,
  buildSilentStreamApnsRequest,
  buildStreamLiveActivityApnsRequest,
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

export async function sendStreamPokeApns(
  delivery: StreamPokeDelivery,
  providerToken?: string,
): Promise<ApnsSendResult> {
  if (!delivery.signed_url) {
    throw new Error("app-notifications: stream poke requires signed_url at dispatch time");
  }

  const token = providerToken ?? await apnsProviderToken();
  const request = buildStreamApnsRequest(delivery, token);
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

export async function sendSilentStreamPokeApns(
  delivery: StreamPokeDelivery,
  providerToken?: string,
): Promise<ApnsSendResult> {
  if (!delivery.signed_url) {
    throw new Error("app-notifications: silent stream poke requires signed_url at dispatch time");
  }
  const token = providerToken ?? await apnsProviderToken();
  const request = buildSilentStreamApnsRequest(delivery, token);
  const response = await fetch(request.url, request.init);
  if (response.ok) return { ok: true, status: response.status, retry: false };
  let reason = response.statusText;
  try { const body = await response.json(); if (typeof body?.reason === "string") reason = body.reason; } catch {}
  return classifyApnsFailure(response.status, reason);
}

export async function sendStreamLiveActivityApns(
  delivery: StreamPokeDelivery,
  providerToken?: string,
): Promise<ApnsSendResult> {
  const token = providerToken ?? await apnsProviderToken();
  const request = buildStreamLiveActivityApnsRequest(delivery, token);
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

// Apple accepts a provider JWT for up to 60 minutes but rate-limits how often a new
// token may be minted (429 TooManyProviderTokenUpdates). Reuse one JWT per worker.
const APNS_PROVIDER_TOKEN_TTL_SECONDS = 50 * 60;
let cachedApnsProviderToken: { token: string; expiresAt: number } | null = null;
let importedApnsPrivateKey: CryptoKey | null = null;

export async function apnsProviderToken(): Promise<string> {
  const now = Math.floor(Date.now() / 1000);
  if (cachedApnsProviderToken && cachedApnsProviderToken.expiresAt > now) {
    return cachedApnsProviderToken.token;
  }

  const keyId = requiredEnv("APNS_KEY_ID");
  const teamId = requiredEnv("APNS_TEAM_ID");
  const privateKey = requiredEnv("APNS_PRIVATE_KEY_P8");

  const header = base64urlJson({ alg: "ES256", kid: keyId });
  const claims = base64urlJson({
    iss: teamId,
    iat: now,
  });
  const signingInput = `${header}.${claims}`;

  if (!importedApnsPrivateKey) {
    importedApnsPrivateKey = await crypto.subtle.importKey(
      "pkcs8",
      pemToDer(privateKey),
      { name: "ECDSA", namedCurve: "P-256" },
      false,
      ["sign"],
    );
  }
  const signature = await crypto.subtle.sign(
    { name: "ECDSA", hash: "SHA-256" },
    importedApnsPrivateKey,
    new TextEncoder().encode(signingInput),
  );

  const token = `${signingInput}.${base64urlBytes(new Uint8Array(signature))}`;
  cachedApnsProviderToken = { token, expiresAt: now + APNS_PROVIDER_TOKEN_TTL_SECONDS };
  return token;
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
