-- 0074_stream_blob_r2_deletion_queue.sql
-- Phase 2 of the R2 blob-storage migration (ADR-0041 §2.4). The durable queue of R2 object keys whose
-- BYTES must be deleted after crypto-shred. `_shred_blob_object` discards the per-blob wrap SYNCHRONOUSLY
-- (the ciphertext is unrecoverable the instant the wrap is gone — that IS the crypto-shred guarantee),
-- then enqueues the object key here; a pg_cron drain (0075) calls the `stream-blob-shred` edge function to
-- issue the actual R2 DELETE. Byte removal is belt-and-braces; the crypto-shred guarantee NEVER depends on
-- this async drain, and R2 object-lifecycle rules are the further backstop if the drain ever falls behind.
--
-- Additive + non-destructive: a brand-new table touched ONLY by SECURITY DEFINER functions. Applied to
-- staging via apply_migration AND committed to git in the same session (ADR-0043). Pure-integer version.

create table if not exists public.stream_blob_r2_deletion (
  storage_path    text primary key,
  enqueued_at     timestamptz not null default now(),
  deleted_at      timestamptz,                -- set once the async R2 DELETE confirmed 2xx (drain reconcile)
  attempts        int not null default 0,     -- dispatch attempts; capped in the drain to bound retries
  last_request_id bigint                       -- pg_net request id of the last dispatch (reconciled vs net._http_response)
);

-- The drain scans pending (undeleted) keys oldest-first; a partial index keeps that scan cheap as the
-- table fills and drains.
create index if not exists stream_blob_r2_deletion_pending_idx
  on public.stream_blob_r2_deletion (enqueued_at)
  where deleted_at is null;

-- Internal queue: NO direct client access. Only SECURITY DEFINER functions (running as owner, RLS-exempt)
-- read or write it. Enable RLS with no policies and revoke the client roles as belt-and-braces.
alter table public.stream_blob_r2_deletion enable row level security;
revoke all on public.stream_blob_r2_deletion from anon, authenticated;

comment on table public.stream_blob_r2_deletion is
  'R2 object-delete queue for crypto-shred byte removal (ADR-0041 §2.4). The wrap-discard is synchronous in _shred_blob_object; this drives the async R2 DELETE via the pg_cron drain (0075) -> stream-blob-shred edge fn. Belt-and-braces: the crypto-shred guarantee does not depend on it.';
