-- public._flow_debit
--
-- CANONICAL DEFINITION. This file is the single source of truth for this function: edit it IN
-- PLACE and git will diff it like any other source file, so a dropped line shows up red in
-- review instead of vanishing inside the database at apply time (ADR-0050).
--
-- Do NOT add a new migration to change this function. Migrations own tables, columns, types,
-- indexes, policies and data backfills; functions live here.
--
-- Resolved from migration history: defined 1 time(s) across 0076_flow_delivery_meter.sql.
-- True-latest definition taken from 0076_flow_delivery_meter.sql.

-- 4. _flow_debit(account, bytes): roll delivered bytes into the publisher's current-period usage.
--    STABLE INTERFACE (account, bytes) — unchanged since 0076, so the delivery hot
--    path (fetch_stream_blob_ciphertext) is NOT touched by this change either. That
--    interface is the whole reason ADR-0055 §2.3's amendment is a re-route rather
--    than a rebuild.
--
--    ONE DESTINATION NOW, ALWAYS: public.flow_usage_period, the per-account meter
--    that has existed since 0076. ADR-0055 §2.3 as amended 2026-08-09 makes each
--    photographer's 200 GB THEIR OWN, so there is nothing left for the old
--    organisation branch to be. The organisation_flow_period upsert is deleted, and
--    that table becomes a closed historical record (see 0113). There is still
--    exactly ONE accumulator in this design.
--
--    WHAT THE ORGANISATION IS STILL FOR. _flow_pool_for_publisher still answers
--    "which organisation, if any" — but the answer is now stamped onto the row
--    rather than used to redirect the write, because the organisation funds the
--    OVERFLOW (its prepaid pack) and nothing else. That attribution has to be
--    stored: a closed period's organisation cannot be recovered later, since
--    remove_organisation_member nulls assignee_id, transfer_licence moves seats and
--    public.licence keeps no history. 0113's column comment sets this out in full.
--
--    MID-PERIOD SEAT CHANGE IS LAST-RESOLVED-WINS, matching the shipped bundled_gb
--    convention. organisation_id is written from `excluded` on conflict, exactly as
--    bundled_gb is, and for the same reason: the reconcile already recomputes the
--    bundle from CURRENT seats, so a seat handed out mid-period already
--    retroactively raises the whole month's allowance. Consistency with that
--    convention is the argument; the exposure is bounded by one month, and 0107's
--    header already books this class of staleness as an accepted cost.
--
--    THE RECONCILE IS SKIPPED WHILE THE ACCOUNT IS INSIDE ITS OWN BUNDLE AND CARRIES
--    NO STAMP. The first half is the original reasoning and still holds: the fan-out
--    exists to re-divide the organisation's shared pack, and only an OVERFLOWING
--    account can move anybody else's share, so an account inside its 200 GB
--    contributes zero overflow to every prefix sum and running the statement would
--    rewrite every row to what it already holds. It is the overwhelmingly common
--    case, so the hot path stays a single upsert almost always.
--
--    THE SECOND HALF IS WHY THE SKIP NEEDED A GUARD. The upsert immediately above
--    rewrites bundled_gb from CURRENT seats on every debit, so a photographer
--    exhausted at 250 GB against one seat's 200 is put back INSIDE their bundle the
--    moment an admin assigns them a second seat — 250 against 400 — and nothing in
--    the seat writers reconciles: set_organisation_member_licence delegates to
--    assign_licence, and _flow_debit and credit_organisation_flow_pack are the only
--    callers of the reconcile there have ever been. The next debit of any size then
--    took the skip and left exhausted_at standing. The row said "250 GB of their own
--    400 GB" and "Publishing is paused for them" at the same time, off the same row,
--    and _flow_admits_publish keys the refusal on that same stamp — so the pause was
--    real while the screen said they had 150 GB spare. A stale overflow_started_at
--    does quieter damage: it grants pack priority on a crossing that has been undone,
--    silently re-ordering every colleague's prefix share, which is the hazard the
--    reconcile's own header names at the point it clears that column.
--
--    So a row that still CARRIES either stamp is always reconciled, whatever the new
--    bundle says. The reconcile clears both when they no longer apply, which is the
--    only thing that can put such a row right. Neither column is in the DO UPDATE
--    set, so RETURNING hands back the values that were already there — which is
--    exactly what the guard has to test.
--
--    It is a SECOND STATEMENT rather than part of the upsert because consumed_gb is
--    a stored generated column: it only carries the post-debit value once the upsert
--    has completed.
--
--    period_end is written on INSERT only. A period row's window never changes, and
--    rewriting it on every conflict would be a write with no meaning.
--
--    THE INSERT CARRIES NO PACK COLUMNS AND THAT IS CORRECT, NOT AN OMISSION. The
--    prepaid Flow Expansion Pack lives on its own per-organisation row
--    (public.organisation_flow_pack), because its runway is roughly twelve months
--    and a pack kept on a monthly row was destroyed every time a new month was
--    minted. This function therefore neither reads nor writes the pack: the
--    reconcile resolves the live headroom through
--    _organisation_flow_pack_available, and duplicating that read here would be the
--    second ledger the design refuses to build.
--
--    set search_path to 'public', 'pg_temp' IS PRESERVED VERBATIM from what shipped.
--    Every other function in this surface uses `set search_path = ''`, and this one
--    should too — but changing it is a behaviour-neutral risk on the delivery hot
--    path that this wave does not need to take. It is recorded as a follow-up rather
--    than fixed in passing.
--    Internal: no client EXECUTE (revoked from PUBLIC); only the SECURITY DEFINER meter calls it.
create or replace function public._flow_debit(p_account uuid, p_bytes bigint)
 returns void
 language plpgsql
 security definer
 set search_path to 'public', 'pg_temp'
as $function$
declare
  v_org          uuid;
  v_period       date := date_trunc('month', now())::date;
  v_bundle       numeric;
  v_consumed     numeric;
  -- The stamps ALREADY on the row. Neither is in the do-update set, so these are the
  -- pre-existing values, which is what the guard below needs.
  v_exhausted_at timestamptz;
  v_overflow_at  timestamptz;
begin
  if p_account is null or p_bytes is null or p_bytes <= 0 then
    return;
  end if;

  v_org    := public._flow_pool_for_publisher(p_account);
  v_bundle := public._flow_bundled_gb(p_account);

  insert into public.flow_usage_period
      (account_id, period_start, period_end, bytes_used, organisation_id, bundled_gb, updated_at)
  values
      (p_account,
       v_period,
       (date_trunc('month', now()) + interval '1 month')::date,
       p_bytes,
       v_org,
       v_bundle,
       now())
  on conflict (account_id, period_start)
  do update set bytes_used      = public.flow_usage_period.bytes_used + excluded.bytes_used,
                organisation_id = excluded.organisation_id,
                bundled_gb      = excluded.bundled_gb,
                updated_at      = now()
  returning consumed_gb, exhausted_at, overflow_started_at
       into v_consumed, v_exhausted_at, v_overflow_at;

  -- Only an account that has crossed its OWN bundle can move a colleague's share of
  -- the organisation's pack -- BUT a row still carrying a stamp must be reconciled
  -- whatever the new bundle says, because the upsert above has just rewritten
  -- bundled_gb from CURRENT seats and a seat handed out since the stamp can put the
  -- row back inside its bundle. See the header: both halves of this condition are
  -- correctness, not a shortcut.
  if v_org is not null
     and (v_consumed >= v_bundle
          or v_exhausted_at is not null
          or v_overflow_at is not null) then
    perform public._organisation_flow_reconcile_exhaustion(v_org, v_period);
  end if;
end;
$function$;

comment on function public._flow_debit(uuid, bigint) is
    'ADR-0042 / ADR-0055 §2.3 (amended 2026-08-09) — rolls delivered bytes into the PUBLISHER''S OWN current-period meter, always on public.flow_usage_period. Stamps which organisation (if any) funds their overflow, and their own 200 GB bundle, then reconciles that organisation''s shared pack across every attributed photographer — but only once this account has crossed its own bundle, because nothing below that line can move a colleague''s share, OR while the row still carries an overflow or exhaustion stamp, because the upsert rewrites bundled_gb from current seats and a seat handed out since the stamp would otherwise leave a photographer whose publishing is genuinely refused sitting on a row that says they have room. The (account, bytes) interface is unchanged since 0076, so the delivery hot path is untouched. One accumulator, no second ledger. Internal: granted to nobody.';

-- EXECUTE posture, replayed in migration order. Never widen these.
revoke all on function public._flow_debit(uuid, bigint) from public, anon, authenticated;
