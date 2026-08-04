-- public.authorize_stream_upload
--
-- CANONICAL DEFINITION. This file is the single source of truth for this function: edit it IN
-- PLACE and git will diff it like any other source file, so a dropped line shows up red in
-- review instead of vanishing inside the database at apply time (ADR-0050).
--
-- Do NOT add a new migration to change this function. Migrations own tables, columns, types,
-- indexes, policies and data backfills; functions live here.
--
-- Resolved from migration history: defined 1 time(s) across 0051_authorize_stream_upload.sql.
-- True-latest definition taken from 0051_authorize_stream_upload.sql.

-- 0051_authorize_stream_upload.sql
--
-- Homed into git's migration replay sequence from the deployed staging control-plane
-- (supabase_migrations.schema_migrations version 20260625115945 on gjwsgizrruxhviuffhqj),
-- captured verbatim. Applied out-of-band before it existed in git; homed so a fresh
-- `supabase db reset` reproduces the deployed streaming backend. Pure-integer version
-- in the reserved 0039-0051 gap (the CLI derives the version from the leading digits;
-- letter-suffixed versions would be skipped). Non-destructive: nothing re-applied,
-- schema_migrations untouched. See ADR-0043.
--

-- ---------------------------------------------------------------------
-- authorize_stream_upload  (myClick Streaming — device crypto pipeline, upload arm)
--   PROTOCOL.md §11.2 (publish authz). The pre-upload authorization the
--   stream-blob-url edge function's "upload" path calls (as the caller) before
--   handing back a service-role signed UPLOAD url for the private stream-blobs
--   bucket. A boolean sibling of publish_stream_blob's gate 1: it reuses the
--   IDENTICAL membership + can_capture predicate (direct read of
--   membership.can_capture where state='active' — the same "no helper exists"
--   read publish_stream_blob does) and additionally requires the Click itself to
--   be streaming_enabled (you cannot be handed an upload slot for a Click that
--   does not stream).
--
--   Returns TRUE iff: the calling account is a current (state='active') member of
--   the Click AND has can_capture=true for it AND a licence covers capture in that
--   Click (ADR-0012 §3 / ADR-0042 — a paid PHOTOGRAPHER seat, or the signup trial
--   while its window is open) AND click.streaming_enabled=true.
--   Fail-closed: any ambiguity (no auth, no membership row, NULL/false flag,
--   missing Click) -> FALSE, never an exception (the edge function maps false to
--   a 403). SECURITY DEFINER, search_path pinned. EXECUTE -> authenticated only.
-- ---------------------------------------------------------------------
create or replace function public.authorize_stream_upload(p_click_id uuid)
returns boolean
language plpgsql
stable
security definer
set search_path = public, pg_temp
as $$
declare
  v_account     uuid := auth.uid();
  v_can_capture boolean;
  v_streaming   boolean;
begin
  -- Fail-closed on no authenticated account.
  if v_account is null then
    return false;
  end if;

  -- Same membership + can_capture predicate publish_stream_blob's gate 1 uses:
  -- direct read of membership.can_capture for an active member. A missing row
  -- leaves v_can_capture NULL -> false below.
  select m.can_capture into v_can_capture
  from public.membership m
  where m.click_id = p_click_id
    and m.account_id = v_account
    and m.state = 'active';

  if v_can_capture is null or v_can_capture = false then
    return false;
  end if;

  -- ADR-0012 §3 / ADR-0042 — the billing overlay, byte-plane arm. The SAME predicate
  -- publish_stream_blob's shutter gate uses, one step earlier, for a reason that is not
  -- tidiness: without it a lapsed account is handed a signed R2 PUT slot, uploads the
  -- ciphertext, and is only refused at publish -- leaving an object in the bucket that no
  -- stream_blob row references and that no shred path will ever reach, because every shred
  -- path is driven from stream_blob. Undeleted orphan ciphertext is a hygiene problem this
  -- product does not get to have.
  --
  -- BOOLEAN, like every other refusal here (the edge fn maps false to a 403). The HUMAN
  -- sentence lives in publish_stream_blob, which is a function that can raise one; this
  -- function's contract is a single bool and widening it would change the edge fn's shape.
  if not public._licence_applies_to_click(v_account, p_click_id) then
    return false;
  end if;

  -- The Click must itself be streaming. Missing Click row leaves v_streaming
  -- NULL -> false.
  select c.streaming_enabled into v_streaming
  from public.click c
  where c.id = p_click_id;

  if v_streaming is null or v_streaming = false then
    return false;
  end if;

  return true;
end;
$$;

-- EXECUTE posture, replayed in migration order. Never widen these.
-- CLIENT-FACING -> authenticated only. Revoke from public/anon defensively.
revoke all on function public.authorize_stream_upload(uuid) from public, anon;
grant execute on function public.authorize_stream_upload(uuid) to authenticated;
