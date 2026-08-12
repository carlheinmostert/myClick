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
--    THE FIRST ORGANISATION TO FUND A PERIOD OWNS IT, AND NOTHING MOVES IT
--    AFTERWARDS (founder decision 2026-08-09; ADR-0055 §2.3 as amended, corrected
--    2026-08-12). organisation_id is written when the row is created, and on a
--    later delivery ONLY while the row is still carrying NULL:
--
--        organisation_id = coalesce(flow_usage_period.organisation_id,
--                                   excluded.organisation_id)
--
--    A NON-NULL STAMP IS FROZEN FOREVER, and nothing in this statement can put one
--    back to NULL. Both faults ADR-0055 §2.3 names are closed by that half on its
--    own: a school's spent pack cannot refund itself, and a photographer whose seat
--    is revoked mid-period keeps a row the school's reconcile can still reach.
--
--    THE COALESCE IS THERE BECAUSE NULL IS NOT AN ANSWER. §2.3's write-once rule
--    was written to stop attribution moving AWAY from an organisation, and it gives
--    exactly two reasons, both of that shape. Nobody -> somebody moves it away from
--    nobody and re-attributes nothing, so the rule as literally worded was wider
--    than its own justification. That extra width cost this: a photographer who
--    published even once BEFORE their seat was assigned froze the row at "nobody"
--    for the rest of the month. _organisation_flow_reconcile_exhaustion fans out on
--    `where f.organisation_id = p_organisation_id` and is the ONLY writer of
--    exhausted_at (and of overflow_started_at), so such a row sat in no
--    organisation's fan-out and ADR-0042 §2.5's ladder could never run for it --
--    measured at 801 GB spent while the dashboard and the member row both read 0,
--    with no route to a pause however much they published. That is not the edge
--    §2.3 booked, which was a billing-timing one; it is a school that cannot pause
--    a photographer it is paying for, and it contradicts §2.3's own sentence that
--    exhaustion "runs against each photographer's own allowance plus whatever pack
--    remains, and pauses only that photographer".
--
--    WHAT BINDING LATE COSTS, stated rather than discovered. There is one row for
--    the whole month, so the bytes spent BEFORE the seat existed are on it too.
--    When the stamp binds, those bytes enter _organisation_flow_pack_available's
--    drawdown and can stamp exhausted_at -- so a school can be charged for spending
--    that predates its relationship with the person, and that person can be paused
--    for it with the 80% and 90% warnings never having run. It is bounded to one
--    calendar month and one account, and the monotonic rule below measures those
--    bytes against at least the seat's own 200 GB rather than against zero. It is
--    smaller than the fault it replaces, which is unbounded and has no route out at
--    all. Splitting the row at the moment of binding would need a
--    bytes_at_attribution column and a change to every reader that sums an
--    organisation's drawdown; that is a founder decision rather than a defect fix,
--    and it is deliberately not taken here.
--
--    A LATE-BOUND ROW CANNOT JUMP THE PACK QUEUE. The reconcile ranks by
--    `overflow_started_at asc nulls last, account_id`, and only the reconcile writes
--    that column, and never on a row it is not attributed to -- so a row binding now
--    carries NULL there and sorts BEHIND every colleague who has already crossed. It
--    is then stamped coalesce(existing, now()), taking its place at the back rather
--    than ahead of anybody. (Two accounts crossing for the first time in the SAME
--    fan-out share that now() and are separated by account_id, which is the existing
--    tie-break and is not changed here.) The property falls out of the existing
--    `nulls last` rather than being added for this, and is written down so it is not
--    rediscovered.
--
--    THE ALLOWANCE A PERIOD CARRIES MAY RISE AND MAY NEVER FALL (2026-08-12).
--    bundled_gb is greatest(what the row already carries, what the account's CURRENT
--    seats are worth), here and in the reconcile -- and those two are its only
--    writers: 0113 added the column at a default of 0 and never wrote a value into
--    it, and 0076's insert predates it entirely.
--
--        bundled_gb = greatest(flow_usage_period.bundled_gb, excluded.bundled_gb)
--
--    A seat granted mid-month still raises it; a seat handed back cannot lower it
--    for a month already funded. RECOMPUTING IT LIVE, which is what shipped
--    alongside the frozen stamp, made the row record a frozen payer and a moving
--    allowance, and the two disagreed the moment a seat changed: one byte delivered
--    after a seat went back re-billed the school for the whole month, because the
--    row kept the school's stamp while its bundle fell to whatever the person's
--    remaining licences carried. Measured: a 500 GB pack fell to 350 GB from a
--    single byte -- 150 GB the school had already bought as a seat, taken a second
--    time. FREEZING THE BUNDLE at the first debit is the opposite failure and is
--    worse: an account whose signup trial has lapsed delivering one byte on the 1st
--    would be fixed at zero for the month, and a seat granted on the 2nd could not
--    raise it. Of those three candidate rules, the monotonic one is the only one that
--    cannot violate ADR-0042 §2.5, because it moves the number only in the direction
--    that gives the photographer more room -- nobody is ever paused by an allowance
--    that moved beneath them.
--
--    WHAT THE MONOTONIC RULE COSTS. An allowance granted stays granted for the rest
--    of that calendar month: a seat assigned on the 2nd and revoked on the 3rd still
--    funds that person's 200 GB for that month, and the revocation bites from the
--    next period. That is the same shape as the attribution rule above, which is the
--    point -- the two now say the same thing instead of one quietly contradicting
--    the other. And bundled_gb stops being a live figure. It is now the MOST this
--    account was entitled to during this period, which is the number
--    list_organisation_member_rows prints as the denominator on the member row.
--
--    AND WHAT A LICENCE CAN RAISE IT BY IS THAT LICENCE'S OWN REMAINDER FOR THE
--    MONTH (founder decision 2026-08-12, the second correction of that day; ADR-0055
--    §2.3). The floor above is untouched and is still the rule; what was wrong was
--    its UNIT. Stated as it stood between the two corrections, the floor made the
--    200 GB a property of every PERSON who held a seat during a month: one seat
--    handed round three photographers, every signup trial lapsed, funded 200 GB on
--    each of the three -- 600 GB of allowance against a seat worth 200, with the
--    organisation's pack drawdown falling from 550 GB to 150 GB on that fixture
--    (measured 2026-08-12 on a from-zero database). It scaled with headcount rather
--    than with seats. Shown that number beside the 550 GB the re-charging bug it had
--    just replaced produced on the same fixture, the founder chose THE SEAT, NOT THE
--    HOLDER, as the unit that funds. So excluded.bundled_gb is now _flow_bundle_grant's
--    answer -- 200 GB less what THAT licence has already granted to OTHER accounts
--    this month -- and the period also records WHICH licence justified it.
--
--    THAT FIXTURE NOW DRAWS 550 GB AGAIN AND IT IS NOT THE OLD BUG RETURNING. Holder
--    one is granted the seat's 200 GB and keeps it permanently for the month; holders
--    two and three are granted nothing from that seat. 750 GB published against
--    200 GB of funding is 550 GB drawn from the pack. The figure matches the pre-fix
--    bug by ARITHMETIC and not by MECHANISM, and the distinction is the whole
--    property: the bug reached 550 by taking holder one's granted 200 GB BACK; this
--    takes nothing from anybody and merely declines to grant a second and third time.
--    Nobody's recorded allowance ever falls. The rejected alternative -- capping an
--    organisation at seats x 200 -- reintroduces the pooling ADR-0055 §2.3's
--    2026-08-09 amendment abolished, and is still not taken.
--
--    THE FUNDER IS WRITTEN ONCE AND FROZEN, ON THE SAME IDIOM AS organisation_id:
--
--        funding_licence_id = coalesce(flow_usage_period.funding_licence_id,
--                                      excluded.funding_licence_id)
--
--    A frozen label is what makes a licence's remainder a stable quantity rather than
--    one that can be re-derived away, which is the lesson 0120 recorded for the other
--    column. _flow_bundle_grant returns a NULL licence exactly when its value is 0,
--    so the coalesce is equivalent to "written at the moment the allowance first
--    became non-zero" and no grant can be made without a funder recorded against it.
--    ITS COST, ACCEPTED AND DOCUMENTED (ADR-0055 §2.3): a photographer who holds seat
--    S1, is granted its 200 GB, hands it back and is then given S2 inside the same
--    month does not raise their allowance (200 to 200), so S2 records no grant and
--    stays free to fund a later holder in full. Two seats hand out 400 GB, which is
--    what the school paid for; the DISTRIBUTION is odd rather than the total.
--    Re-deriving the funder whenever the allowance rises would make the stamp mutable,
--    which is the class of fault 0120 and 0121 exist to close, and reaches the same
--    400 GB anyway.
--
--    THAT 400 GB IS CONDITIONAL, AND THE CONDITION IS WORTH STATING (2026-08-12). It
--    holds only if SOMEBODY ELSE takes S1. A school with two seats and one photographer
--    to give them to, swapped from S1 to S2 mid-month, realises 200 GB and not 400:
--    measured on a from-zero database, seat one recorded 200.00 GB, seat two recorded
--    0.00 GB, and the organisation's total granted allowance was 200.00 GB against two
--    seats bought. Seat two is still worth its full 200 GB to a future holder and
--    nothing has over-funded, so this is the same accepted trade rather than a second
--    one -- but "two seats hand out 400 GB" read on its own describes a school that has
--    a second photographer, and a school that does not should not be told it is getting
--    400.
--
--    AND UNTIL 2026-08-12 THAT 400 GB WAS UNREACHABLE FROM THE CONSOLE ENTIRELY, which
--    is worth recording because this paragraph asserted it as settled while the only
--    path a school has could not produce it. Neither console control names a seat;
--    both resolve one through _take_spare_seat, which picked the oldest spare -- and a
--    subscription's seats are minted in one insert, so they share a created_at and the
--    order collapsed to the id, handing the seat just returned straight back out.
--    Measured: three seats, three photographers, 250 GB each, rotated through the
--    console realised 200.00 GB from ONE funder against 600.00 GB for the same school
--    holding the same seats concurrently. _take_spare_seat now prefers a seat that has
--    funded nothing this month; its header carries the argument, and 0113 case 23 is
--    this paragraph's claim asserted on the console's own path rather than on a seat
--    hand-picked by a test.
--
--    A SEAT THE HOLDER NEVER FUNDED FROM, SAME MECHANISM BY A DIFFERENT ROUTE. The
--    freeze binds to whichever licence justified the FIRST non-zero allowance, and in
--    the beta that is very often the account's own signup trial rather than the seat:
--    a photographer who publishes ANYTHING before their seat is assigned binds the row
--    to their trial at 200 GB, and the seat that arrives afterwards cannot raise 200 to
--    200, so it records a grant of 0 GB and stays free to fund a colleague in full.
--    Measured: one organisation seat, holder publishes one byte before it lands, and
--    the organisation's granted allowance for the month reaches 400.00 GB with the seat
--    itself recording 200.00 GB of that against its SECOND holder. The money is two
--    licences funding 400 GB, which is what two licences are worth, and no seat
--    over-funds -- it is the S1/S2 trade above with a trial standing in for S1. It is
--    recorded here because _flow_bundle_grant's own header calls that tie "the COMMON
--    case" in the beta, so this is the ordinary onboarding order rather than an exotic
--    one, and ADR-0055 §2.3 books only the two-seat spelling of it.
--
--    ONE RACE, NAMED RATHER THAN LEFT TO BE FOUND. _flow_bundle_grant reads the meter
--    table before this upsert writes it, so two deliveries landing at the same instant
--    -- a departing holder's FIRST debit of the month and the new holder's -- can each
--    read a snapshot in which the other's grant is not yet committed, and both be
--    granted 200 GB off one seat. Bounded to one seat, one month and 200 GB, and it
--    needs a genuine coincidence; the monotonic floor means no later reconcile can
--    repair it. Closing it needs a row lock on public.licence taken inside this
--    function -- a new lock on the hot path of every photo delivery, which this file's
--    header treats as the thing not to touch. Recorded as available and deliberately
--    not taken.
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
--    WHAT THE EDGE ACTUALLY IS, now that both rules are the same shape. There is
--    exactly one accumulator per account per period -- the alternative is the
--    per-delivery ledger ADR-0042 §4 refuses -- so a period is bound to its FIRST
--    FUNDER and carries the HIGHEST allowance it ever held. Gaining a seat mid-month
--    takes effect ON THE NEXT DELIVERY, not on the assignment: this upsert is the
--    only writer of either column and no seat writer calls it, so a seat handed out
--    after the month's last delivery moves neither one. Measured: 801 GB published
--    before the seat, the seat then assigned and nothing further delivered, leaves
--    the stamp NULL and the dashboard reading 0 GB -- the reported symptom, surviving
--    until the next byte, which binds it and reads 801 GB. And that delivery binds
--    the period ONLY IF IT IS STILL UNATTRIBUTED. A period already naming another
--    organisation keeps that name for the month: a photographer who leaves school A
--    for school B mid-month is metered against A throughout, so B funds bytes it
--    cannot see and cannot pause while A's pack pays for them (measured: 750 GB
--    delivered on B's seat, B's dashboard 0 GB, 800 GB taken from A's pack). That is
--    the same shape as the fault the coalesce closes, one organisation further out,
--    and closing it needs a second attribution per period, which is the per-delivery
--    ledger ADR-0042 §4 refuses. LOSING a seat takes effect from the next period, in
--    both directions at once: it moves neither the stamp nor the allowance. Nothing a
--    seat change does to a period in flight can ever reduce what that period already
--    recorded.
--
--    THE RECONCILE IS SKIPPED WHILE THE ACCOUNT IS INSIDE ITS OWN BUNDLE AND CARRIES
--    NO STAMP. The first half is the original reasoning and still holds: the fan-out
--    exists to re-divide the organisation's shared pack, and only an OVERFLOWING
--    account can move anybody else's share, so an account inside its 200 GB
--    contributes zero overflow to every prefix sum and running the statement would
--    rewrite every row to what it already holds. It is the overwhelmingly common
--    case, so the hot path stays a single upsert almost always.
--
--    THE SECOND HALF IS WHY THE SKIP NEEDED A GUARD, AND THE MONOTONIC RULE DOES NOT
--    REMOVE THE NEED. The upsert immediately above can still RAISE bundled_gb, and
--    nothing in the seat writers reconciles: set_organisation_member_licence delegates
--    to assign_licence, and _flow_debit and credit_organisation_flow_pack are the only
--    callers of the reconcile there have ever been. The next debit of any size then
--    took the skip and left exhausted_at standing, so the row said "N GB of their own
--    M GB" and "Publishing is paused for them" at the same time, off the same row —
--    and _flow_admits_publish keys the refusal on that same stamp, so the pause was
--    real while the screen said they had room.
--
--    THE WORKED EXAMPLE THAT USED TO BE HERE IS DEAD AND IS NOT REPLACED WITH A
--    FICTION. It read "a photographer exhausted at 250 GB against one seat's 200 is
--    put back INSIDE their bundle the moment they gain a second photographer licence
--    — 250 against 400". 400 GB is now UNREACHABLE: _flow_bundle_grant is a maximum
--    over its arms and takes `limit 1`, so no combination of licences can raise an
--    account above 200. Measured 2026-08-12 on a from-zero database — an account
--    holding an assigned organisation seat, an open signup trial AND five owner-held
--    unassigned paid photographer seats reads a bundle of 200. The RAISE the guard
--    exists for is real and is now the 0 -> 200 one: a photographer who published
--    before any licence applied to them carries a bundle of 0, is stamped exhausted
--    against it, and is put back inside their bundle by the seat that arrives
--    afterwards. Same guard, reachable arithmetic. A stale
--    overflow_started_at does quieter damage: it grants pack priority on a crossing
--    that has been undone, silently re-ordering every colleague's prefix share, which
--    is the hazard the reconcile's own header names at the point it clears that
--    column. What the monotonic rule removes is the DOWNWARD move, which was never
--    what this guard was for.
--
--    So a row that still CARRIES either stamp is always reconciled, whatever the new
--    bundle says. The reconcile clears both when they no longer apply, which is the
--    only thing that can put such a row right. Neither of those two columns is in the
--    DO UPDATE set, so RETURNING hands both back exactly as they already stood, which
--    is what the guard has to test. organisation_id and bundled_gb ARE in the set, so
--    RETURNING hands those back POST-write — which is also what the guard needs: it
--    must reconcile the organisation the row now names, against the allowance the row
--    now carries.
--
--    AND THE GUARD RECONCILES THE STAMPED ORGANISATION, NOT THE CURRENT SEAT. That
--    is why organisation_id is read back out of the upsert into v_org rather than
--    left as _flow_pool_for_publisher's answer. The two diverge in both directions:
--    after a revocation the current pool is NULL while the row is still attributed to
--    the school, and before a seat lands the current pool names a school the row has
--    not yet been bound to. The RETURNING settles both, because it hands back what
--    the coalesce above has just decided rather than what either input said.
--    _organisation_flow_reconcile_exhaustion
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
  -- WHICH photographer licence justifies v_bundle. Stored beside the number so a
  -- licence's remaining share for the month can be read back off the rows that
  -- already exist, rather than counted in a second ledger (ADR-0042 §4).
  v_funder       uuid;
  v_consumed     numeric;
  -- The stamps ALREADY on the row. Neither is in the do-update set, so these come
  -- back as the pre-existing values, which is what the guard below needs.
  -- organisation_id and bundled_gb ARE in the set, so those two come back POST-write:
  -- the organisation the row now names, and the highest allowance it has carried.
  v_exhausted_at timestamptz;
  v_overflow_at  timestamptz;
begin
  if p_account is null or p_bytes is null or p_bytes <= 0 then
    return;
  end if;

  v_org := public._flow_pool_for_publisher(p_account);
  -- The allowance AND the licence that justifies it, resolved for THIS period in one
  -- read so the two cannot describe different licences.
  select g.bundled_gb, g.funding_licence_id
    into v_bundle, v_funder
    from public._flow_bundle_grant(p_account, v_period) g;

  insert into public.flow_usage_period
      (account_id, period_start, period_end, bytes_used, organisation_id, bundled_gb,
       funding_licence_id, updated_at)
  values
      (p_account,
       v_period,
       (date_trunc('month', now()) + interval '1 month')::date,
       p_bytes,
       v_org,
       v_bundle,
       v_funder,
       now())
  on conflict (account_id, period_start)
  do update set bytes_used         = public.flow_usage_period.bytes_used + excluded.bytes_used,
                organisation_id    = coalesce(public.flow_usage_period.organisation_id,
                                              excluded.organisation_id),
                bundled_gb         = greatest(public.flow_usage_period.bundled_gb,
                                              excluded.bundled_gb),
                funding_licence_id = coalesce(public.flow_usage_period.funding_licence_id,
                                              excluded.funding_licence_id),
                updated_at         = now()
  returning consumed_gb, exhausted_at, overflow_started_at, organisation_id, bundled_gb
       into v_consumed, v_exhausted_at, v_overflow_at, v_org, v_bundle;

  -- v_org AND v_bundle ARE NOW THE ROW'S OWN VALUES, not _flow_pool_for_publisher's
  -- and _flow_bundle_grant's current answers: the RETURNING above overwrote both. v_org
  -- is the organisation whose pack these bytes actually draw, so it is the one whose
  -- prefix shares have to be re-divided; v_bundle is the same number the reconcile
  -- will measure against, so the guard and the statement it guards cannot disagree
  -- about what "inside their bundle" means.
  --
  -- READING v_bundle BACK IS NOT A MONEY FIX AND IS NOT CLAIMED AS ONE. It changes
  -- only WHICH NUMBER the first arm of the guard tests: the allowance this row
  -- carries, or what the account's licences are worth at this instant. The greatest()
  -- above means the row is never BELOW the live figure, so the two differ in ONE
  -- direction only -- the row is higher, just after a seat has been handed back -- and
  -- in that band the row has not crossed the allowance it recorded, so the reconcile
  -- would compute an overflow of zero for it and move no colleague's prefix share. NO
  -- TEST IN THE SUITE GOES RED IF THIS REVERTS to _flow_bundle_grant's answer; that was
  -- checked by reverting it, and is stated rather than papered over. It is here
  -- because v_bundle meaning the same thing as the reconcile's d.bundle is one fewer
  -- way for the guard and the statement it guards to drift apart.
  --
  -- v_funder IS DELIBERATELY NOT READ BACK. Nothing below this line uses it, and the
  -- coalesce above has already decided what the row carries; reading it back would
  -- suggest the guard depended on it.
  --
  -- ON THE DELIVERY THAT BINDS A PREVIOUSLY UNATTRIBUTED PERIOD, v_org is non-null for
  -- the first time, so the row is eligible for the fan-out of the organisation that has
  -- just taken it on from THIS delivery rather than from some later one. Whether the
  -- fan-out runs on this delivery is the guard below, on the same three arms as any
  -- other row.
  --
  -- Only an account that has crossed its OWN bundle can move a colleague's share of
  -- the organisation's pack -- BUT a row still carrying a stamp must be reconciled
  -- whatever the new bundle says, because the upsert above can still RAISE bundled_gb
  -- and a licence gained since the stamp can put the row back inside its bundle. See
  -- the header: both halves of this condition are correctness, not a shortcut.
  if v_org is not null
     and (v_consumed >= v_bundle
          or v_exhausted_at is not null
          or v_overflow_at is not null) then
    perform public._organisation_flow_reconcile_exhaustion(v_org, v_period);
  end if;
end;
$function$;

comment on function public._flow_debit(uuid, bigint) is
    'ADR-0042 / ADR-0055 §2.3 (amended 2026-08-09, corrected 2026-08-12) — rolls delivered bytes into the PUBLISHER''S OWN current-period meter, always on public.flow_usage_period. THE FIRST ORGANISATION TO FUND A PERIOD OWNS IT: organisation_id is written on insert, and on a later delivery only while the row still carries NULL (coalesce), so a non-null stamp is frozen forever and no delivery, seat change, revocation or transfer can move it or return it to NULL. That closes both faults ADR-0055 §2.3 names — a school''s spent pack cannot refund itself when a seat is handed back, and a photographer whose seat is revoked mid-period keeps a row the school''s reconcile can still reach. Binding a NULL stamp later is permitted because NULL is the absence of an answer rather than an answer: freezing it left a photographer who published once before their seat arrived outside every reconcile''s fan-out for the month, and the reconcile is the only writer of exhausted_at, so the school funded a seat it could not meter and could not pause. The price of that is on the same one row: bytes spent before the seat existed are charged to the school when the stamp binds. AND THE ALLOWANCE A PERIOD CARRIES MAY RISE AND MAY NEVER FALL: bundled_gb is greatest(what the row holds, what a photographer licence can still grant this account this month), here and in the reconcile, which are its only two writers. A seat granted mid-month raises it; a seat handed back cannot lower it for a month already funded, which is what stopped one byte after a revocation re-billing the whole month against the school''s prepaid pack. AND WHAT A LICENCE CAN RAISE IT BY IS THAT LICENCE''S OWN REMAINDER FOR THE MONTH (corrected again 2026-08-12, later the same day): A PHOTOGRAPHER LICENCE FUNDS 200 GB PER CALENDAR MONTH IN TOTAL, however many accounts hold it, so a seat reassigned mid-month hands the new holder the REMAINDER — in practice nothing, because a grant is all-or-nothing of what is left — rather than a fresh 200. Between the two corrections of that day the floor was per ACCOUNT, and one seat handed round three photographers funded 200 GB on each of the three: 600 GB off a seat worth 200 (measured). The founder chose THE SEAT, NOT THE HOLDER, as the unit that funds. Nothing already granted is taken back — that property is the point of the floor and does not regress. The period also records WHICH licence justified its allowance, in funding_licence_id, written once and frozen on the same coalesce idiom as organisation_id, so a licence''s remaining share is read back off the rows that already exist and no second ledger is built. A mid-month GAIN takes effect ON THE NEXT DELIVERY rather than on the assignment, because this upsert is the only writer of either column and no seat writer calls it; and it binds the period only while that period is still unattributed, since one already naming another organisation keeps that name for the month. A mid-month LOSS takes effect from the NEXT period in both. Reconciles the STAMPED organisation against the row''s OWN allowance rather than the current seat, since that is the pack these bytes draw — but only once this account has crossed that allowance, because nothing below that line can move a colleague''s share, OR while the row still carries an overflow or exhaustion stamp, because the upsert can still RAISE bundled_gb and a licence gained since the stamp would otherwise leave a photographer whose publishing is genuinely refused sitting on a row that says they have room. The (account, bytes) interface is unchanged since 0076, so the delivery hot path is untouched. One accumulator, no second ledger. Internal: granted to nobody.';

-- EXECUTE posture, replayed in migration order. Never widen these.
revoke all on function public._flow_debit(uuid, bigint) from public, anon, authenticated;
