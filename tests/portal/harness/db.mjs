// Service-role helpers for the portal harness. Every write goes through an
// enumerated RPC (or GoTrue admin) — never a direct table touch from Node.

import { requireEnv } from "./env.mjs";

function baseAndHeaders() {
  const url = requireEnv("PORTAL_SUPABASE_URL").replace(/\/+$/, "");
  const key = requireEnv("PORTAL_SUPABASE_SERVICE_ROLE_KEY");
  return {
    url,
    headers: {
      apikey: key,
      Authorization: `Bearer ${key}`,
      "Content-Type": "application/json",
    },
  };
}

export async function rpc(fn, body, context = "") {
  const { url, headers } = baseAndHeaders();
  const who = context ? ` (${context})` : "";
  const res = await fetch(`${url}/rest/v1/rpc/${fn}`, {
    method: "POST",
    headers,
    body: JSON.stringify(body ?? {}),
  }).catch((cause) => {
    throw new Error(`portal-e2e: network error calling ${fn}${who}: ${cause.message}`);
  });
  const text = await res.text();
  if (!res.ok) {
    throw new Error(`portal-e2e: ${fn} failed${who} (${res.status}): ${text}`);
  }
  if (!text) return null;
  try {
    return JSON.parse(text);
  } catch {
    throw new Error(`portal-e2e: ${fn} returned non-JSON${who}: ${text}`);
  }
}

/** Mint a magic-link token_hash for the named email (same shape passkey-login-finish returns). */
export async function mintTokenHash(email) {
  const { url, headers } = baseAndHeaders();
  const res = await fetch(`${url}/auth/v1/admin/generate_link`, {
    method: "POST",
    headers,
    body: JSON.stringify({ type: "magiclink", email }),
  }).catch((cause) => {
    throw new Error(`portal-e2e: generate_link network error: ${cause.message}`);
  });
  const text = await res.text();
  if (!res.ok) {
    throw new Error(`portal-e2e: generate_link failed (${res.status}): ${text}`);
  }
  let body;
  try {
    body = JSON.parse(text);
  } catch {
    throw new Error(`portal-e2e: generate_link returned non-JSON: ${text}`);
  }
  const hashedToken = body.hashed_token ?? body.properties?.hashed_token;
  if (!hashedToken) {
    throw new Error(`portal-e2e: generate_link returned no hashed_token: ${text}`);
  }
  return hashedToken;
}

export async function getAccountIdByEmail(email) {
  const id = await rpc("get_account_id_by_email", { p_email: email }, email);
  if (!id) {
    throw new Error(`portal-e2e: no account for ${email} (is_test_rig backfill / sign-in once first)`);
  }
  return id;
}

export async function markTestOrganisation(organisationId) {
  await rpc("mark_test_organisation", { p_organisation_id: organisationId }, organisationId);
}

export async function resetTestOrganisation(organisationId) {
  await rpc("reset_test_organisation", { p_organisation_id: organisationId }, organisationId);
}

/** Authenticated RPC using a user access token (not service role). */
export async function userRpc(accessToken, fn, body, context = "") {
  const url = requireEnv("PORTAL_SUPABASE_URL").replace(/\/+$/, "");
  // apikey must be a project API key (anon or service_role). A user JWT is not
  // valid there — PostgREST returns 401 Invalid API key. Prefer anon when set;
  // otherwise the service_role key already required for the harness is fine as
  // the project key while Authorization stays the user JWT (RLS still applies).
  const apikey =
    process.env.PORTAL_SUPABASE_ANON_KEY?.trim() ||
    requireEnv("PORTAL_SUPABASE_SERVICE_ROLE_KEY");
  const who = context ? ` (${context})` : "";
  const headers = {
    apikey,
    Authorization: `Bearer ${accessToken}`,
    "Content-Type": "application/json",
  };
  const res = await fetch(`${url}/rest/v1/rpc/${fn}`, {
    method: "POST",
    headers,
    body: JSON.stringify(body ?? {}),
  }).catch((cause) => {
    throw new Error(`portal-e2e: network error calling ${fn} as user${who}: ${cause.message}`);
  });
  const text = await res.text();
  if (!res.ok) {
    throw new Error(`portal-e2e: user ${fn} failed${who} (${res.status}): ${text}`);
  }
  if (!text) return null;
  try {
    return JSON.parse(text);
  } catch {
    throw new Error(`portal-e2e: user ${fn} returned non-JSON${who}: ${text}`);
  }
}
