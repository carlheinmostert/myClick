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
--    WHO FUNDS A DELIVERY IS STAMPED WHEN THE BYTES ARE SPENT, AND IS NEVER
--    RECOMPUTED (founder decision 2026-08-09; ADR-0055 §2.3 as amended). This
--    paragraph replaces the last-resolved-wins convention that shipped, and the
--    replacement is the whole of the change: organisation_id is in the INSERT list
--    ONLY, never in the DO UPDATE set. Once a period row exists, no later delivery,
--    seat change, revocation or transfer rewrites it.
--
--    bundled_gb IS DELIBERATELY LEFT IN THE DO UPDATE SET and is not covered by
--    this rule. The bundle is a live figure the reconcile already recomputes from
--    CURRENT seats every time it runs, so freezing it here would put the two
--    writers of that one column into direct disagreement. The amendment constrains
--    attribution and nothing else.
--
--    WHAT THE ONE LINE COST, both observed. Deriving attribution from the seat as
--    it stands NOW re-stamped the whole period row from _flow_pool_for_publisher on
--    every delivery. Revoke a photographer's seat and let them publish once more,
--    and the period's attribution flipped away from the school: the pack drawdown
--    sum in _organisation_flow_pack_available, which sums overflow over ATTRIBUTED
--    rows, silently stopped counting spending the school genuinely funded (one
--    measurement put 101 GB back into a pack that had been spent). And the
--    photographer was stranded — a NULL-attributed row matches no reconcile's
--    fan-out, and the reconcile is the only writer of exhausted_at, so the stamp
--    _flow_admits_publish refuses on could no longer be cleared by anything at all.
--    ADR-0055 §2.3 records the shape: a whole month's consumption against an
--    allowance of zero, with no route back but buying a personal subscription.
--
--    THE ACCEPTED EDGE, stated rather than discovered. There is exactly one
--    accumulator per account per period, so attribution settles at the FIRST debit
--    of a period and a mid-month seat change takes effect from the next period. The
--    ADR books that deliberately: the alternative is a per-delivery attribution
--    ledger, which is the second ledger ADR-0042 §4 refuses.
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
--    set — and since the amendment organisation_id sits outside it with them — so
--    RETURNING hands all three back as they already stood, which is exactly what
--    the guard has to test.
--
--    AND THE GUARD RECONCILES THE STAMPED ORGANISATION, NOT THE CURRENT SEAT. That
--    is why organisation_id is read back out of the upsert into v_org rather than
--    left as _flow_pool_for_publisher's answer. The two diverge for exactly the case
--    the amendment exists for: after a revocation the current pool is NULL while the
--    row is still attributed to the school. _organisation_flow_reconcile_exhaustion
--    fans out on the STAMP (`where f.organisation_id = p_organisation_id`), and
--    _organisation_flow_pack_available sums the drawdown on the STAMP too — so those
--    bytes do still draw that school's pack, and the statement that re-divides every
--    colleague's prefix share has to be the one for that school. Driving the guard
--    off the current seat instead would skip it altogether and leave the pack drawn
--    but the shares unrecomputed, which is half the fix doing damage the whole fix
--    does not. On INSERT this returns the value just written, so nothing changes on
--    the first debit of a period.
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
  -- pre-existing values, which is what the guard below needs. organisation_id is now
  -- the third such column and is read back into v_org for the same reason.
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
                bundled_gb      = excluded.bundled_gb,
                updated_at      = now()
  returning consumed_gb, exhausted_at, overflow_started_at, organisation_id
       into v_consumed, v_exhausted_at, v_overflow_at, v_org;

  -- v_org IS NOW THE ROW'S OWN STAMP, not _flow_pool_for_publisher's current answer:
  -- the RETURNING above overwrote it. That is the organisation whose pack these bytes
  -- actually draw, so it is the one whose prefix shares have to be re-divided.
  --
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
    'ADR-0042 / ADR-0055 §2.3 (amended 2026-08-09) — rolls delivered bytes into the PUBLISHER''S OWN current-period meter, always on public.flow_usage_period. Stamps which organisation (if any) funds their overflow ON INSERT ONLY — attribution is settled at the FIRST debit of a period and no later delivery, seat change, revocation or transfer rewrites it. So a school''s spent pack cannot refund itself when a seat is handed back, and a photographer whose seat is revoked mid-period keeps a row the school''s reconcile can still reach — their bundle still falls to whatever their own licences carry, but the school''s pack still covers them and their exhaustion stamp can still be cleared, where before the row left every reconcile''s reach and nothing could clear it. The accepted price of one accumulator per account per period is that a mid-month seat change takes effect from the NEXT period. bundled_gb is deliberately still rewritten from current seats, because the reconcile recomputes it from current seats too. Reconciles the STAMPED organisation rather than the current seat, since that is the pack these bytes draw. Also stamps their own 200 GB bundle, then reconciles that organisation''s shared pack across every attributed photographer — but only once this account has crossed its own bundle, because nothing below that line can move a colleague''s share, OR while the row still carries an overflow or exhaustion stamp, because the upsert rewrites bundled_gb from current seats and a seat handed out since the stamp would otherwise leave a photographer whose publishing is genuinely refused sitting on a row that says they have room. The (account, bytes) interface is unchanged since 0076, so the delivery hot path is untouched. One accumulator, no second ledger. Internal: granted to nobody.';

-- EXECUTE posture, replayed in migration order. Never widen these.
revoke all on function public._flow_debit(uuid, bigint) from public, anon, authenticated;
