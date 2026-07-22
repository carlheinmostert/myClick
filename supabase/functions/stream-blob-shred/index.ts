// stream-blob-shred — the machine-authenticated R2 object DELETE for crypto-shred's BYTE half (ADR-0041
// §2.4). Separate from `stream-blob-url` on purpose: this endpoint is called only by the Postgres drain
// (private.drain_stream_blob_r2_deletions_from_cron -> pg_net), never by a device, so it uses the
// dispatch-secret convention (verify_jwt=false + `x-shred-secret`) exactly like send-stream-notifications /
// send-approval-notifications — whereas stream-blob-url is verify_jwt=true because it forwards the caller's
// JWT to the gating RPCs.
//
// DEPLOY: verify_jwt=false (pinned in supabase/config.toml). Requires the edge-fn secret
// STREAM_SHRED_SECRET (also in Vault for the drain) plus the R2 secrets. Deployed with the v8
// stream-blob-url R2 cutover (ADR-0041; 0075 reroute applied).
//
// Contract:
//   POST { storage_path: string }
//   Header: x-shred-secret: <STREAM_SHRED_SECRET>
//     -> 200 { ok: true, storage_path, r2_status }   (R2 DELETE issued; 204 or 404 both mean "gone")
//     -> 401 bad/missing secret; 400 malformed; 502 R2 refused with an unexpected status.
//
// The crypto-shred guarantee already holds before this runs (the wrap was discarded synchronously in
// _shred_blob_object); deleting the R2 object removes the now-undecryptable bytes. R2 DELETE is idempotent,
// so re-dispatch of a not-yet-confirmed key is safe.

import { AwsClient } from "npm:aws4fetch";

const R2_ACCOUNT_ID = Deno.env.get("R2_ACCOUNT_ID")!;
const R2_BUCKET = Deno.env.get("R2_BUCKET")!;
const R2_BASE = `https://${R2_ACCOUNT_ID}.r2.cloudflarestorage.com/${R2_BUCKET}`;
const SHRED_SECRET = Deno.env.get("STREAM_SHRED_SECRET") ?? "";
const R2 = new AwsClient({
  accessKeyId: Deno.env.get("R2_ACCESS_KEY_ID")!,
  secretAccessKey: Deno.env.get("R2_SECRET_ACCESS_KEY")!,
  service: "s3",
  region: "auto",
});

const json = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), {
    status,
    headers: { "Content-Type": "application/json", "Connection": "keep-alive" },
  });

Deno.serve(async (req: Request) => {
  if (req.method !== "POST") {
    return json({ error: "method_not_allowed" }, 405);
  }

  // Machine auth: constant-ish shared secret. Fail closed if the env secret is unset or mismatched.
  const provided = req.headers.get("x-shred-secret") ?? "";
  if (SHRED_SECRET.length === 0 || provided !== SHRED_SECRET) {
    return json({ error: "unauthorized" }, 401);
  }

  let body: { storage_path?: string };
  try {
    body = await req.json();
  } catch {
    return json({ error: "invalid_json" }, 400);
  }
  const storagePath = body.storage_path;
  if (typeof storagePath !== "string" || storagePath.length === 0) {
    return json({ error: "storage_path_required" }, 400);
  }

  // R2 DELETE of the opaque object key. aws4fetch SigV4-signs the request; the function never reads a body.
  let res: Response;
  try {
    res = await R2.fetch(new URL(`${R2_BASE}/${storagePath}`).toString(), { method: "DELETE" });
  } catch (e) {
    return json({ error: "r2_delete_threw", detail: String(e) }, 502);
  }
  // 204 = deleted; 404 = already gone. Both are success for an idempotent shred. Anything else is a real
  // failure — return non-2xx so the drain leaves the row pending (deleted_at stays null) and retries.
  if (res.status !== 204 && res.status !== 200 && res.status !== 404) {
    return json({ error: "r2_delete_failed", r2_status: res.status }, 502);
  }
  return json({ ok: true, storage_path: storagePath, r2_status: res.status }, 200);
});
