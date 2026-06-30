// supabase/functions/stream-poke/index.ts
//
// Live Notifications Flavor A — the stream-blob publish POKE sender (ADR-0030, PROTOCOL.md §12).
//
// !!! NOT DEPLOYED BY THIS PR. !!!
// This function CANNOT deliver until the APNs auth-key secrets are provisioned (APNS_KEY_ID,
// APNS_TEAM_ID, APNS_AUTH_KEY=the .p8 contents, APNS_TOPIC=the app bundle id, APNS_ENV). It is also
// reached only via the `_notify_stream_blob_published` trigger (migration 0058), which needs the
// project's function URL + service-role bearer set as DB settings. Deploy + secrets + the migration
// apply are explicit follow-ups (see the PR body). Source-only here.
//
// FLOW. The trigger fire-and-forgets `{ blob_id }` here on every stream_blob INSERT (a publish):
//   1. Authn: this is a SERVICE-ROLE caller (the trigger sends the service-role bearer). We verify the
//      bearer is the service-role key and use the service client for all DB reads (it bypasses RLS,
//      which is why the deny-all push_token / stream_blob tables are reachable only from here).
//   2. Load the stream_blob row → click_id, uploaded_by, storage_path, wrapped_blob_key,
//      group_key_version_id. Compute a small `count` (live blobs in this click in the recent window).
//   3. Recipients = ACTIVE members of the click EXCEPT the uploader, with receive_scope <> 'off',
//      joined to push_token (one row per registered device).
//   4. Mint ONE signed URL (~5 min) for storage_path from the private stream-blobs bucket.
//   5. Build the CONTENT-FREE APNs payload (mutable-content=1; NO names, NO image; carries blob_id,
//      click_id, signed_url, wrapped_blob_key b64, gkv_id, count) and send to APNs over HTTP/2 token
//      auth (.p8). On a 410/BadDeviceToken → scrub_push_token (dead device).
//
// The structure (user/service-role authn → service client → error handling) mirrors the existing
// stream-blob-url function; the shared service-client / CORS / json / bytea helpers are reused from
// _shared/passkey.ts (they are generic, not passkey-specific).

import {
  CORS_HEADERS,
  fromByteaHex,
  json,
  serviceClient,
  toBase64url,
} from "../_shared/passkey.ts";

// --- APNs config (secrets — NOT provisioned by this PR) -------------------------------
//
// APNS_AUTH_KEY is the FULL contents of the .p8 token-auth key (the PEM block). APNS_KEY_ID is its
// 10-char key id; APNS_TEAM_ID is the Apple team id (J9R837QRR6). APNS_TOPIC is the app bundle id
// (`camera.myclick.ios` for prod, `camera.myclick.ios.dev` for dev). APNS_ENV selects the gateway.
const APNS_KEY_ID = Deno.env.get("APNS_KEY_ID") ?? "";
const APNS_TEAM_ID = Deno.env.get("APNS_TEAM_ID") ?? "";
const APNS_AUTH_KEY = Deno.env.get("APNS_AUTH_KEY") ?? "";
const APNS_TOPIC = Deno.env.get("APNS_TOPIC") ?? "";
const APNS_ENV = Deno.env.get("APNS_ENV") ?? "sandbox"; // "sandbox" | "prod"

function apnsHost(): string {
  return APNS_ENV === "prod"
    ? "https://api.push.apple.com"
    : "https://api.sandbox.push.apple.com";
}

/** True when every APNs secret is present — otherwise we resolve recipients but cannot deliver. */
function apnsConfigured(): boolean {
  return !!(APNS_KEY_ID && APNS_TEAM_ID && APNS_AUTH_KEY && APNS_TOPIC);
}

// --- APNs JWT (token-based auth, ES256 over the .p8) -----------------------------------
//
// APNs HTTP/2 token auth wants a short-lived ES256 JWT signed with the .p8 key. We build it with the
// Web Crypto API (the .p8 is a PKCS#8 EC P-256 private key). Cached for <1h per the APNs guidance.
let cachedJwt: { token: string; mintedAt: number } | null = null;

function base64urlOfString(s: string): string {
  return toBase64url(new TextEncoder().encode(s));
}

function pemToPkcs8(pem: string): Uint8Array {
  const body = pem
    .replace(/-----BEGIN[^-]+-----/g, "")
    .replace(/-----END[^-]+-----/g, "")
    .replace(/\s+/g, "");
  const bin = atob(body);
  const out = new Uint8Array(bin.length);
  for (let i = 0; i < bin.length; i++) out[i] = bin.charCodeAt(i);
  return out;
}

async function apnsJwt(): Promise<string> {
  const now = Math.floor(Date.now() / 1000);
  // Reuse a token for up to 50 minutes (APNs requires < 1h).
  if (cachedJwt && now - cachedJwt.mintedAt < 50 * 60) return cachedJwt.token;

  const header = { alg: "ES256", kid: APNS_KEY_ID };
  const claims = { iss: APNS_TEAM_ID, iat: now };
  const signingInput = `${base64urlOfString(JSON.stringify(header))}.${
    base64urlOfString(JSON.stringify(claims))
  }`;

  const key = await crypto.subtle.importKey(
    "pkcs8",
    pemToPkcs8(APNS_AUTH_KEY),
    { name: "ECDSA", namedCurve: "P-256" },
    false,
    ["sign"],
  );
  const sig = new Uint8Array(
    await crypto.subtle.sign(
      { name: "ECDSA", hash: "SHA-256" },
      key,
      new TextEncoder().encode(signingInput),
    ),
  );
  const token = `${signingInput}.${toBase64url(sig)}`;
  cachedJwt = { token, mintedAt: now };
  return token;
}

// --- Main handler ----------------------------------------------------------------------

Deno.serve(async (req) => {
  if (req.method === "OPTIONS") return new Response("ok", { headers: CORS_HEADERS });
  if (req.method !== "POST") return json({ error: "method not allowed" }, 405);

  // Authn: the trigger calls with the service-role bearer. Verify it matches before doing any work,
  // so a stray unauthenticated call can never enumerate recipients or push tokens.
  const serviceRoleKey = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY") ?? "";
  const authHeader = req.headers.get("Authorization") ?? "";
  const bearer = authHeader.replace(/^Bearer\s+/i, "");
  if (!serviceRoleKey || bearer !== serviceRoleKey) {
    return json({ error: "not authorized" }, 401);
  }

  let blobId: string;
  try {
    const body = await req.json();
    blobId = String(body.blob_id ?? "");
    if (!blobId) return json({ error: "missing blob_id" }, 400);
  } catch {
    return json({ error: "bad request" }, 400);
  }

  const svc = serviceClient();

  // 1. Load the blob row (service role bypasses RLS on the deny-all stream_blob table).
  const { data: blob, error: blobErr } = await svc
    .from("stream_blob")
    .select(
      "id, click_id, uploaded_by, storage_path, wrapped_blob_key, group_key_version_id, state",
    )
    .eq("id", blobId)
    .single();
  if (blobErr || !blob) return json({ error: "blob not found" }, 404);
  // Only poke for a live blob (a superseded/shredded one shouldn't notify).
  if (blob.state && blob.state !== "live") return json({ ok: true, skipped: "not live" });

  // 2. A small recent-window count for the body ("N new in <Click>"). Keep it cheap: count live blobs
  //    in this click published in the last few minutes (the publish burst the user is reacting to).
  const sinceISO = new Date(Date.now() - 5 * 60 * 1000).toISOString();
  const { count: recentCount } = await svc
    .from("stream_blob")
    .select("id", { count: "exact", head: true })
    .eq("click_id", blob.click_id)
    .eq("state", "live")
    .gte("uploaded_at", sinceISO);
  const count = Math.max(recentCount ?? 1, 1);

  // 3. Recipients: active members of the click EXCEPT the uploader, with receive_scope <> 'off',
  //    joined to their registered push tokens. Two reads (membership → tokens) keep it portable
  //    across PostgREST embeddings.
  const { data: members, error: memErr } = await svc
    .from("membership")
    .select("account_id, state, receive_scope")
    .eq("click_id", blob.click_id)
    .eq("state", "active")
    .neq("receive_scope", "off")
    .neq("account_id", blob.uploaded_by);
  if (memErr) return json({ error: "membership lookup failed" }, 500);

  const recipientAccountIds = (members ?? []).map((m) => m.account_id);
  if (recipientAccountIds.length === 0) return json({ ok: true, recipients: 0 });

  const { data: tokens, error: tokErr } = await svc
    .from("push_token")
    .select("account_id, device_token, env")
    .in("account_id", recipientAccountIds);
  if (tokErr) return json({ error: "token lookup failed" }, 500);
  const deviceTokens = (tokens ?? []);
  if (deviceTokens.length === 0) return json({ ok: true, recipients: 0 });

  // 4. Mint ONE signed URL (~5 min) for the ciphertext object in the private bucket.
  const { data: signed, error: signErr } = await svc.storage
    .from("stream-blobs")
    .createSignedUrl(blob.storage_path, 5 * 60);
  if (signErr || !signed?.signedUrl) {
    return json({ error: "signed url failed" }, 500);
  }

  // wrapped_blob_key crosses the JS client as a `\x..` bytea hex string; re-encode it as base64 for
  // the poke (the NSE decodes base64 → KeyWrap input).
  const wrappedBlobKeyB64 = toBase64url(
    fromByteaHex(String(blob.wrapped_blob_key ?? "")),
  );

  // 5. Build the CONTENT-FREE poke payload + send to APNs. No names, no image — only references.
  //    `mutable-content: 1` is what wakes the Notification Service Extension.
  const apsPayload = {
    aps: {
      "mutable-content": 1,
      // A neutral placeholder the NSE overwrites once it decrypts; if the NSE can't run, the user sees
      // this generic line (never a name or a thumbnail leaked by the server).
      alert: { title: "New photos", body: `${count} new` },
      sound: "default",
    },
    // Opaque references — useless without the device-local cached group key (ADR-0030).
    blob_id: blob.id,
    click_id: blob.click_id,
    signed_url: signed.signedUrl,
    wrapped_blob_key: wrappedBlobKeyB64,
    gkv_id: blob.group_key_version_id,
    count,
  };

  // If the APNs secrets aren't provisioned, stop here having resolved everything — the function is
  // wired but cannot deliver (the documented NOT-DEPLOYED state).
  if (!apnsConfigured()) {
    return json({
      ok: true,
      delivered: 0,
      recipients: deviceTokens.length,
      note: "APNs secrets not provisioned — payload built but not sent",
    });
  }

  const jwt = await apnsJwt();
  let delivered = 0;
  for (const t of deviceTokens) {
    try {
      const res = await fetch(`${apnsHost()}/3/device/${t.device_token}`, {
        method: "POST",
        headers: {
          "authorization": `bearer ${jwt}`,
          "apns-topic": APNS_TOPIC,
          "apns-push-type": "alert",
          "content-type": "application/json",
        },
        body: JSON.stringify(apsPayload),
      });
      if (res.status === 200) {
        delivered++;
      } else if (res.status === 410) {
        // Unregistered device — scrub the dead token (service-role RPC).
        await svc.rpc("scrub_push_token", { p_device_token: t.device_token });
      } else {
        // 400 BadDeviceToken (and other 4xx) also mean the token is unusable — scrub on those reasons.
        const txt = await res.text().catch(() => "");
        if (res.status === 400 && /BadDeviceToken|Unregistered/i.test(txt)) {
          await svc.rpc("scrub_push_token", { p_device_token: t.device_token });
        }
      }
    } catch (_e) {
      // A single device's transport failure never aborts the rest.
    }
  }

  return json({ ok: true, delivered, recipients: deviceTokens.length });
});
