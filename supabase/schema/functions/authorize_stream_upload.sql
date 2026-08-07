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
--   the Click AND has can_capture=true for it AND click.streaming_enabled=true AND
--   a licence covers capture in that Click (ADR-0012 §3 / ADR-0042 — a paid
--   PHOTOGRAPHER seat, or the signup trial while its window is open).
--
--   TWO REFUSAL SHAPES, and the split is deliberate.
--     * BOOLEAN FALSE for every ELIGIBILITY refusal — no auth, no membership row,
--       can_capture false, streaming off, missing Click. The edge function maps
--       false to a 403 and the client resolves the honest cause per Click from its
--       own list_my_clicks rows. Fail-closed: any ambiguity is FALSE.
--     * A RAISE, 42501 + detail 'licence_lapsed', for the LICENCE refusal alone.
--       A bare false there was a lie by omission: it collapsed "your trial ended"
--       into the same generic 403 as "you were removed", and the app rendered
--       "You're not allowed to publish to X right now" to a photographer who is
--       still very much a photographer and whose camera still works. The honest
--       sentence already existed in publish_stream_blob — but this gate fires
--       FIRST on the real byte path, so no user ever reached it. The return type
--       stays boolean and the signature is untouched (widening either would mint a
--       second overload, and drop-and-create resets the ACL — migration 0032 left
--       create_account executable by anon for fourteen migrations that way).
--
--   ORDER MATTERS AND IT MATCHES publish_stream_blob: membership -> can_capture ->
--   streaming_enabled -> licence. This gate used to test the licence BEFORE
--   streaming_enabled while publish tested it after, so one photo got two different
--   reasons depending on which gate happened to fire — a lapsed photographer in a
--   streaming-OFF Click was told the trial had ended by one gate and that streaming
--   was off by the other. Same facts, same answer, whichever gate speaks first.
--
--   SECURITY DEFINER, search_path pinned. EXECUTE -> authenticated only.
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

  -- The Click must itself be streaming. Missing Click row leaves v_streaming
  -- NULL -> false. CHECKED BEFORE THE LICENCE, matching publish_stream_blob's order:
  -- streaming-off is a fact about the Click and it beats a fact about the wallet, so
  -- the two gates hand the same photo the same reason.
  select c.streaming_enabled into v_streaming
  from public.click c
  where c.id = p_click_id;

  if v_streaming is null or v_streaming = false then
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
  -- THIS ONE RAISES rather than returning false, and it is the ONLY branch here that does.
  -- Because it fires BEFORE publish_stream_blob on the real byte path, publish's honest
  -- sentence was unreachable: the app showed the generic "not allowed to publish" 403 to
  -- someone whose only problem is an ended trial. Same token, same sentence, both gates.
  --
  -- HOW A CLIENT IDENTIFIES THIS REFUSAL, and why the token is in the MESSAGE and not only
  -- in DETAIL. 'licence_lapsed' is the stable machine key and it is raised BOTH ways: as the
  -- DETAIL field, and as a literal token inside the message text. DETAIL alone would be
  -- unreadable by the shipping iOS client -- PostgREST serialises the Postgres DETAIL field
  -- under the JSON key "details" (verified against staging: every error envelope it returns,
  -- PostgREST-internal and Postgres-sourced alike, is {code, details, hint, message}), while
  -- supabase-swift's PostgrestError declares `detail` with no CodingKeys and decodes with a
  -- plain JSONDecoder, so the property silently stays nil for every error the app ever sees.
  -- Rather than key the client on a SENTENCE -- the sentence is copy, it will be rewritten as
  -- the product's wording changes (accept_capture's already has been once), and a client keyed
  -- on it breaks when it does -- the invariant token travels in the message where the client
  -- can actually reach it. Keep 'licence_lapsed' in both places; rewrite the prose around it
  -- freely. On this arm the token additionally survives a second hop: the edge function copies
  -- the raised MESSAGE into its 403 body, and the client reads it off there.
  if not public._licence_applies_to_click(v_account, p_click_id) then
    raise exception 'authorize_stream_upload: licence_lapsed — no licence covers publishing in click % — the free trial you got at signup has ended, and sending photos needs a paid photographer seat. A streaming seat only lets you receive. Your camera and its blurring keep working, and nothing you have already sent is affected.', p_click_id
      using errcode = '42501', detail = 'licence_lapsed';
  end if;

  return true;
end;
$$;

comment on function public.authorize_stream_upload(uuid) is
    'PROTOCOL.md §11.2 / ADR-0012 §3 / ADR-0042 — the pre-upload gate the stream-blob-url edge function calls before signing an R2 PUT slot. TRUE iff the caller is an active member with can_capture, the Click is streaming_enabled, and a licence covers capture there. Eligibility refusals return FALSE (the edge fn maps false to a generic 403); the LICENCE refusal raises 42501 with detail ''licence_lapsed'' and the token repeated in the message, because a lapsed photographer must be told their trial ended rather than that they are not allowed. Checks in the same order as publish_stream_blob (membership, can_capture, streaming_enabled, licence) so the two gates never give one photo two different reasons.';

-- EXECUTE posture, replayed in migration order. Never widen these.
-- CLIENT-FACING -> authenticated only. Revoke from public/anon defensively.
revoke all on function public.authorize_stream_upload(uuid) from public, anon;
grant execute on function public.authorize_stream_upload(uuid) to authenticated;
