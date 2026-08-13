// stream-blob-url — the BYTE-PLANE for the myClick streaming relay (upload + delivery).
//
// v8 (2026-07-13, ADR-0041): the object store is Cloudflare R2, not Supabase Storage. The GATE
// logic is UNCHANGED — run the gating RPC as the caller, fail-closed — only the signing step moves:
// instead of a Supabase Storage signed URL we mint a short-lived S3 pre-signed R2 URL (aws4fetch
// SigV4). The device transfers ciphertext DIRECTLY to/from R2 and is NEVER proxied through this
// function — proxying re-bills the very egress R2 exists to escape (ADR-0041 §2.2, a standing
// landmine). This function only (a) runs the gating RPC as the caller and (b) signs an R2 URL; it
// never reads or forwards a blob body, never holds a key, never decrypts.
//
// Crypto-shred's R2 object DELETE is NOT here — it lives in the separate machine-authenticated
// `stream-blob-shred` function (verify_jwt=false + x-shred-secret), because THIS function is
// verify_jwt=true (it forwards the caller's JWT to the gate) and the shred drain sends no user JWT.
//
// Contract (PROTOCOL.md §11.2 publish / §11.4 delivery gate / §11.7 re-blur; data-model §7.10):
//   POST { path: "deliver" | "reblur" | "upload" }   (path defaults to "deliver")
//   Authorization: Bearer <the CALLER's Supabase JWT>   (required; verify_jwt = true)
//
//   deliver  body { path?: "deliver", blob_id: uuid }
//     -> 200 { signed_url, wrapped_blob_key_b64, group_key_version_id, face_regions_ciphertext_b64?, expires_at }
//   reblur   body { path: "reblur", blob_id: uuid }
//     -> 200 { signed_url, wrapped_blob_key_b64, group_key_version_id, expires_at, face_regions_ciphertext_b64? }
//   upload   body { path: "upload", click_id: uuid }
//     -> 200 { storage_path, upload_url }   // device PUTs ciphertext DIRECTLY to upload_url (R2 pre-signed PUT)
//
//   ->  401 if no/invalid JWT
//   ->  403 if the gating RPC denies the caller (membership / entitlement / scope /
//          liveness / standing-withdrawal — for deliver; member ∧ guardian-of-subject ∧
//          live — for reblur; member ∧ can_capture ∧ streaming_enabled ∧ licence — for upload).
//          A 403 carries `detail` whenever the gate RAISED 42501 rather than answering false —
//          that is how the upload gate's stable `licence_lapsed` token reaches the device.
//   ->  400 on a malformed request; 404 if the blob row is gone; 500 on a signing failure.
//
// The relay stays BLIND. R2 holds ONLY AES-256-GCM ciphertext under an opaque object key; the
// per-blob content key stays wrapped under the Click's current GroupKeyVersion in Postgres
// (stream_blob.wrapped_blob_key); Cloudflare never holds a key or plaintext. The group-key-wrapped
// per-blob key is returned as opaque base64 for the device to unwrap locally.
//
// deliver  -> fetch_stream_blob_ciphertext(p_blob_id)   (READ-ONLY on entitlement: it asks the gate
//             and never writes it. Its one write is the ADR-0042 once-per-recipient Flow delivery
//             meter — server-side, in that RPC. It used to also stamp a 30-day streaming trial open
//             on a first delivery; that second clock is gone, and the trial is now the signup
//             licence create_account mints, measured from licence.created_at)
// reblur   -> fetch_for_reblur(p_blob_id)                (entitlement-exempt, withdrawal-denial-
//             exempt; never meters — a privacy op debits nobody)
// upload   -> authorize_stream_upload(p_click_id)        (member ∧ can_capture ∧ streaming ∧ licence;
//             boolean false for every eligibility refusal, but a 42501 RAISE for a lapsed licence)

import { createClient } from "jsr:@supabase/supabase-js@2";
import { presignR2 } from "../_shared/r2.ts";

const SUPABASE_URL = Deno.env.get("SUPABASE_URL")!;
const ANON_KEY = Deno.env.get("SUPABASE_ANON_KEY")!;

// R2 signing lives in the shared `_shared/r2.ts` helper so this deliver path and the poke dispatcher
// (send-stream-notifications, SB4) can never sign against different stores. R2 credentials are
// edge-function secrets, NEVER in git — see that module.

// PROTOCOL.md §11.3 pins the pre-signed URL TTL at roughly 30-60s — long enough to fetch, too short
// to hoard. Authorization is checked at MINT time, so the window is also the withdrawal-freshness
// bound (acceptable: the payload is E2EE ciphertext, forward-only per ADR-0016). v7 used 120s against
// Supabase Storage; R2 tightens to 60s.
const URL_TTL_SECONDS = 60;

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

  // The caller's JWT must be present (verify_jwt = true already enforces a valid JWT, but we read it
  // explicitly to forward it to the gating RPC as the caller's identity).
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

  // A client bound to the caller's JWT, so every gating SECURITY DEFINER RPC sees auth.uid() = the
  // caller and runs its full gate under the caller's identity. (No service-role client: R2 signing
  // needs no Supabase privilege — the whole point of the direct-fetch move.)
  const asCaller = createClient(SUPABASE_URL, ANON_KEY, {
    global: { headers: { Authorization: authHeader } },
    auth: { persistSession: false, autoRefreshToken: false },
  });

  // =====================================================================
  // UPLOAD — authorize the caller to publish under this Click, then hand back a pre-signed R2 PUT
  // URL for a fresh opaque object key. The device PUTs the AES-256-GCM ciphertext DIRECTLY to R2;
  // the relay never sees cleartext, a key, or the body.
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
      // The upload gate answers ELIGIBILITY with a bare boolean, but it RAISES 42501 for the one
      // refusal a bare boolean cannot say honestly: a lapsed licence (ADR-0012 §3 / ADR-0042). Map
      // that exactly as the deliver arm below already maps its gate's 42501 — a 403 carrying the
      // raised message — so the 'licence_lapsed' token in that message reaches the device. Mapping
      // every RPC error to 400 rpc_error, as this arm used to, dropped the honest sentence on the
      // floor and the app rendered its generic "not allowed to publish" instead. Anything else is
      // still a 400: an unexpected RPC failure is not an authorization answer.
      const authzCode = (authzErr as { code?: string }).code;
      if (authzCode === "42501") {
        return json({ error: "not_authorized", detail: authzErr.message }, 403);
      }
      return json({ error: "rpc_error", detail: authzErr.message }, 400);
    }
    if (authorized !== true) {
      return json({ error: "not authorized to upload to this click" }, 403);
    }

    // Opaque object key: <click_id>/<random>.enc. Click-scoped prefix only — no identity, no ordering
    // signal. The bucket is private; this key is never listable. (Unchanged from v7 — ADR-0041 §3.1.)
    const objectKey = `${clickId}/${crypto.randomUUID()}.enc`;

    let uploadUrl: string;
    try {
      uploadUrl = await presignR2(objectKey, "PUT", URL_TTL_SECONDS);
    } catch (e) {
      return json({ error: "sign_failed", detail: String(e) }, 500);
    }

    // The device PUTs the ciphertext body directly to `upload_url` (a plain URLSession PUT).
    return json({ storage_path: objectKey, upload_url: uploadUrl }, 200);
  }

  // =====================================================================
  // DELIVER / REBLUR — the byte-DOWNLOAD plane. Authorize via the gating RPC as the caller, then mint
  // a short-lived pre-signed R2 GET URL for the authorized blob's object key.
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
    // PostgREST puts the SQLSTATE in error.code — `no_data_found` arrives as `P0002`, not the
    // condition name. Comparing the name left the 404 branch dead and a missing blob returned
    // 400 ("Couldn't decrypt" on the client). `42501` is already the literal SQLSTATE.
    const code = (error as { code?: string }).code;
    if (code === "P0002") return json({ error: "blob_not_found" }, 404);
    if (code === "42501") return json({ error: "not_authorized", detail: error.message }, 403);
    return json({ error: "rpc_error", detail: error.message }, 400);
  }

  // The RPC returns a one-row set: { storage_path, wrapped_blob_key_b64, group_key_version_id,
  // face_regions_ciphertext_b64, expires_at, ... }.
  const row = Array.isArray(data) ? data[0] : data;
  if (!row || !row.storage_path) {
    // Gate passed but produced no row — treat as not-deliverable (fail closed).
    return json({ error: "not_authorized" }, 403);
  }

  let signedUrl: string;
  try {
    signedUrl = await presignR2(row.storage_path, "GET", URL_TTL_SECONDS);
  } catch (e) {
    return json({ error: "sign_failed", detail: String(e) }, 500);
  }

  const out: Record<string, unknown> = {
    signed_url: signedUrl,
    wrapped_blob_key_b64: row.wrapped_blob_key_b64,
    expires_at: row.expires_at,
  };
  // group_key_version_id lets the device pick the right group-key generation to unwrap the
  // per-blob key. Both RPCs return it (fetch_stream_blob_ciphertext and fetch_for_reblur);
  // pass it through whenever present.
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
