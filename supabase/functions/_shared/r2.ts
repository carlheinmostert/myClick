// _shared/r2.ts — the SINGLE Cloudflare R2 SigV4 signer for the myClick byte plane (ADR-0041).
//
// Every edge function that hands a device a URL to fetch stream-blob ciphertext MUST sign against R2,
// never against the (post-cutover dead) Supabase `stream-blobs` bucket. Two call sites share this one
// helper so a future signing change lands in exactly one place and the deliver path can never drift
// from the poke path:
//   - stream-blob-url         (the device deliver/reblur GET + the publish PUT)
//   - send-stream-notifications (the APNs poke-dispatcher GET the NSE prefetches — SB4)
//
// The R2 object DELETE for crypto-shred (stream-blob-shred) targets the same account/bucket but is a
// DELETE, not a pre-sign, so it keeps its own AwsClient; it could adopt this module's client later.
//
// Credentials are edge-function secrets, NEVER in git. The S3 endpoint is the account-level
// `https://<account-id>.r2.cloudflarestorage.com`; the bucket is appended per key. These env vars are
// already provisioned project-wide (stream-blob-url + stream-blob-shred rely on them); any function
// importing this module inherits that same dependency.

import { AwsClient } from "npm:aws4fetch";

const R2_ACCOUNT_ID = Deno.env.get("R2_ACCOUNT_ID")!;
const R2_BUCKET = Deno.env.get("R2_BUCKET")!;
const R2_BASE = `https://${R2_ACCOUNT_ID}.r2.cloudflarestorage.com/${R2_BUCKET}`;

const R2 = new AwsClient({
  accessKeyId: Deno.env.get("R2_ACCESS_KEY_ID")!,
  secretAccessKey: Deno.env.get("R2_SECRET_ACCESS_KEY")!,
  service: "s3",
  region: "auto",
});

// Sign a short-lived S3 pre-signed R2 URL for one opaque object key. `signQuery` puts the SigV4 auth
// in the query string (SignedHeaders=host, UNSIGNED-PAYLOAD), so the device transfers with a plain
// PUT/GET and no extra signed headers. The function never touches the object body. `ttlSeconds` is the
// caller's freshness bound: the deliver path pins ~60s (PROTOCOL.md §11.3 withdrawal-freshness); the
// poke path keeps its longer window because the URL rides an APNs push that may sit before the NSE
// prefetches it.
export async function presignR2(
  objectKey: string,
  method: "GET" | "PUT",
  ttlSeconds: number,
): Promise<string> {
  const u = new URL(`${R2_BASE}/${objectKey}`);
  u.searchParams.set("X-Amz-Expires", String(ttlSeconds));
  const signed = await R2.sign(new Request(u, { method }), { aws: { signQuery: true } });
  return signed.url;
}
