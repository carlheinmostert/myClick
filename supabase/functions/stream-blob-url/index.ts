// stream-blob-url — the BYTE-PLANE for the myClick streaming relay (upload + delivery).
//
// Contract (PROTOCOL.md §11.2 publish / §11.4 delivery gate / §11.7 re-blur; data-model §7.10):
//   POST { path: "deliver" | "reblur" | "upload" }   (path defaults to "deliver")
//   Authorization: Bearer <the CALLER's Supabase JWT>   (required; verify_jwt = true)
//
//   deliver  body { path?: "deliver", blob_id: uuid }
//     -> 200 { signed_url, wrapped_blob_key_b64, group_key_version_id, face_regions_ciphertext_b64?, expires_at }
//   reblur   body { path: "reblur", blob_id: uuid }
//     -> 200 { signed_url, wrapped_blob_key_b64, expires_at, face_regions_ciphertext_b64? }
//   upload   body { path: "upload", click_id: uuid }
//     -> 200 { storage_path, token }   // device uploads ciphertext via uploadToSignedURL(path,token,data)
//
//   ->  401 if no/invalid JWT
//   ->  403 if the gating RPC denies the caller (membership / entitlement / scope /
//          liveness / standing-withdrawal — for deliver; member ∧ guardian-of-subject ∧
//          live — for reblur; member ∧ can_capture ∧ streaming_enabled — for upload).
//   ->  400 on a malformed request; 404 if the blob row is gone; 500 on a signing failure.
//
// The relay stays BLIND. This function never holds a key, never decrypts:
//   - deliver/reblur: run the gating RPC *as the caller* (forward the caller's JWT, so
//     auth.uid() inside the SECURITY DEFINER RPC resolves to the caller and the gate runs
//     under the caller's identity — never service-role authz); ONLY if authorized, mint a
//     short-lived Storage SIGNED DOWNLOAD url for the returned storage_path against the
//     PRIVATE stream-blobs bucket using the service-role key for the signing step ALONE.
//     The group-key-wrapped per-blob key is returned as opaque base64 for the device to
//     unwrap locally.
//   - upload: authorize_stream_upload(click_id) *as the caller* (boolean gate); ONLY if
//     authorized, mint a service-role signed UPLOAD url for a fresh opaque object key and
//     return { storage_path, token }. The device uploads ciphertext directly; we never see
//     cleartext, never a key.
//
// deliver  -> fetch_stream_blob_ciphertext(p_blob_id)   (also performs the latent-trial
//             bootstrap, server-side, inside that RPC's own transaction)
// reblur   -> fetch_for_reblur(p_blob_id)                (entitlement-exempt, withdrawal-
//             denial-exempt; never stamps the trial — a privacy op starts no paid clock)
// upload   -> authorize_stream_upload(p_click_id)        (member ∧ can_capture ∧ streaming)

import { createClient } from "jsr:@supabase/supabase-js@2";

const SUPABASE_URL = Deno.env.get("SUPABASE_URL")!;
const ANON_KEY = Deno.env.get("SUPABASE_ANON_KEY")!;
const SERVICE_ROLE_KEY = Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!;

const BUCKET = "stream-blobs";
const SIGNED_URL_TTL_SECONDS = 120; // short-lived: just long enough for one download

const json = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), {
    status,
    headers: { "Content-Type": "application/json", "Connection": "keep-alive" },
  });

const isUuid = (s: unknown): s is string =>
  typeof s === "string" &&
  /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(s);

Deno.serve(async (req: Request) => {
  if (req.method !== "POST") {
    return json({ error: "method_not_allowed" }, 405);
  }

  // The caller's JWT must be present (verify_jwt = true already enforces a valid JWT,
  // but we read it explicitly to forward it to the gating RPC as the caller's identity).
  const authHeader = req.headers.get("Authorization") ?? "";
  if (!authHeader.toLowerCase().startsWith("bearer ")) {
    return json({ error: "missing_bearer_token" }, 401);
  }

  let body: { blob_id?: string; click_id?: string; path?: string };
  try {
    body = await req.json();
  } catch {
    return json({ error: "invalid_json" }, 400);
  }
  const which = (body.path ?? "deliver").toLowerCase();
  if (which !== "deliver" && which !== "reblur" && which !== "upload") {
    return json({ error: "path_must_be_deliver_reblur_or_upload" }, 400);
  }

  // A client bound to the caller's JWT, so every gating SECURITY DEFINER RPC sees
  // auth.uid() = the caller and runs its full gate under the caller's identity.
  const asCaller = createClient(SUPABASE_URL, ANON_KEY, {
    global: { headers: { Authorization: authHeader } },
    auth: { persistSession: false, autoRefreshToken: false },
  });

  // The service-role client is used ONLY for the Storage signing step (download or upload
  // url minting) on an already-authorized path. The bucket stays private; no listing, no
  // broad grant; the function never decrypts.
  const asService = createClient(SUPABASE_URL, SERVICE_ROLE_KEY, {
    auth: { persistSession: false, autoRefreshToken: false },
  });

  // =====================================================================
  // UPLOAD — authorize the caller to publish under this Click, then hand back a
  // signed UPLOAD slot for a fresh opaque object key. The device uploads the
  // AES-256-GCM ciphertext directly; the relay never sees cleartext or a key.
  // =====================================================================
  if (which === "upload") {
    const clickId = body.click_id;
    if (!isUuid(clickId)) {
      return json({ error: "click_id_required" }, 400);
    }

    const { data: authorized, error: authzErr } = await asCaller.rpc(
      "authorize_stream_upload",
      { p_click_id: clickId },
    );
    if (authzErr) {
      return json({ error: "rpc_error", detail: authzErr.message }, 400);
    }
    if (authorized !== true) {
      return json({ error: "not authorized to upload to this click" }, 403);
    }

    // Opaque object key: <click_id>/<random>.enc. Click-scoped prefix only — no
    // identity, no ordering signal. The bucket is private; this key is never listable.
    const objectKey = `${clickId}/${crypto.randomUUID()}.enc`;

    const { data: signed, error: signErr } = await asService.storage
      .from(BUCKET)
      .createSignedUploadUrl(objectKey);

    if (signErr || !signed?.token) {
      return json({ error: "sign_failed", detail: signErr?.message ?? "no_token" }, 500);
    }

    // The device uploads via supabase.storage.from(BUCKET)
    //   .uploadToSignedURL(path: storage_path, token: token, data: ciphertext).
    return json({ storage_path: objectKey, token: signed.token }, 200);
  }

  // =====================================================================
  // DELIVER / REBLUR — the byte-DOWNLOAD plane. Authorize via the gating RPC as the
  // caller, then mint a short-lived signed DOWNLOAD url for the authorized blob.
  // =====================================================================
  const blobId = body.blob_id;
  if (!isUuid(blobId)) {
    return json({ error: "blob_id_required" }, 400);
  }

  const rpcName = which === "deliver" ? "fetch_stream_blob_ciphertext" : "fetch_for_reblur";
  const { data, error } = await asCaller.rpc(rpcName, { p_blob_id: blobId });

  if (error) {
    // RPC raised: an authz denial (membership/entitlement/scope/liveness/withdrawal, or
    // member/guardian for reblur) is a 403; a missing blob is a 404; otherwise 400.
    const code = (error as { code?: string }).code;
    if (code === "no_data_found") return json({ error: "blob_not_found" }, 404);
    if (code === "42501") return json({ error: "not_authorized", detail: error.message }, 403);
    return json({ error: "rpc_error", detail: error.message }, 400);
  }

  // The RPC returns a one-row set: { storage_path, wrapped_blob_key_b64,
  // group_key_version_id, face_regions_ciphertext_b64, expires_at, ... }.
  const row = Array.isArray(data) ? data[0] : data;
  if (!row || !row.storage_path) {
    // Gate passed but produced no row — treat as not-deliverable (fail closed).
    return json({ error: "not_authorized" }, 403);
  }

  const { data: signed, error: signErr } = await asService.storage
    .from(BUCKET)
    .createSignedUrl(row.storage_path, SIGNED_URL_TTL_SECONDS);

  if (signErr || !signed?.signedUrl) {
    return json({ error: "sign_failed", detail: signErr?.message ?? "no_url" }, 500);
  }

  const out: Record<string, unknown> = {
    signed_url: signed.signedUrl,
    wrapped_blob_key_b64: row.wrapped_blob_key_b64,
    expires_at: row.expires_at,
  };
  // group_key_version_id lets the device pick the right group-key generation to unwrap the
  // per-blob key. fetch_stream_blob_ciphertext already returns it; pass it through on the
  // deliver path. (fetch_for_reblur does not return it; absent on reblur is expected.)
  if (row.group_key_version_id !== undefined && row.group_key_version_id !== null) {
    out.group_key_version_id = row.group_key_version_id;
  }
  // The group-key-sealed observation sidecar (face_regions_ciphertext_b64) is REQUIRED to OPEN a
  // stream-envelope-v1 publication on the DELIVER path — StreamEnvelopeCrypto.openPublication
  // authenticates and derives the media (still + video) from it — and the REBLUR path needs it to
  // re-blur against known boxes with no re-detection. Both RPCs return it now
  // (fetch_stream_blob_ciphertext + fetch_for_reblur), so pass it through whenever present. It stays
  // group-key-sealed opaque base64; the blind relay never opens it. Absent only on legacy pre-envelope
  // rows / metadata stubs (additive, backward-tolerant — the client falls to its legacy open path).
  // NOTE (X69, 2026-07-13): previously gated to `which === "reblur"`, which starved every envelope
  // deliver of the sidecar and made the client throw `malformedTransport`. Deliver needs it too.
  if (row.face_regions_ciphertext_b64 !== undefined && row.face_regions_ciphertext_b64 !== null) {
    out.face_regions_ciphertext_b64 = row.face_regions_ciphertext_b64;
  }
  return json(out, 200);
});
