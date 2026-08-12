-- 0113_per_photographer_flow.test.sql
--
-- ADR-0055 §2.3 as amended 2026-08-09 (commit d0fa80d1 on main), and ADR-0042 §2.2.
--
-- 0107 proves the MODEL CHANGE at the seams the pooled test used to cover. This
-- file proves the ARITHMETIC, which is the part that ships green and is wrong:
-- whose 200 GB is whose, who draws the shared pack first, and what each stamp
-- means. Every case here is unreachable from a single-photographer fixture, which
-- is precisely why the pooled model survived as long as it did.
--
-- Contract under test:
--   1. A PHOTOGRAPHER CANNOT SPEND A COLLEAGUE'S 200 GB. An idle colleague's whole
--      unused bundle sitting in the same Organisation does not raise anybody
--      else's allowance by a byte. Under the pooled model the same fixture
--      exhausted nobody.
--   2. ONE PHOTOGRAPHER'S EXHAUSTION DOES NOT PAUSE A COLLEAGUE. The pause is a
--      predicate over that person's own row.
--   3. THE PACK IS GLOBAL AND UNCAPPED. One photographer may draw the WHOLE of the
--      Organisation's prepaid pack. There is deliberately no per-photographer
--      carve-out, so a 1/N share would be a defect and not a safety rail.
--   4. THE PACK IS NEVER NEGATIVE, stored or derived, even when a photographer
--      overflows further than the pack behind them.
--   5. THE DISJOINT PREFIX DECOMPOSITION, which is what makes "whoever overflows
--      first draws first" well-defined rather than a slogan. The ADR's own worked
--      case: a 20 GB pack, two photographers each 15 GB over their own 200, the
--      first crosser draws first. Exactly 20 GB is spent, and it is spent ONCE.
--   6. THE GRACE CLOCK RUNS FROM THE FIRST CROSSING. A later debit must not reset
--      exhausted_at, or a photographer could never actually reach the pause.
--   7. A PACK CREDIT CLEARS exhausted_at WITHOUT RE-SHUFFLING overflow_started_at.
--      They are two different clocks and a credit moves only one of them.
--   8. overflow_started_at IS CLEARED WHEN A LATER LICENCE UNDOES THE CROSSING.
--      A stale stamp would grant pack priority on a crossing that no longer
--      happened, silently re-ordering everybody else's share.
--   9. FLOW ATTRIBUTION IS STAMPED AT THE FIRST DEBIT OF A PERIOD AND NEVER
--      RECOMPUTED (ADR-0055 §2.3 as amended 2026-08-09). A delivery after the
--      seat was handed back must not move the period away from the Organisation
--      that funded it. Case 11.
--
-- A personal publisher never carrying an exhaustion stamp is asserted in 0107
-- case K, at the point where the rest of the personal-publisher contract lives.

begin;

create or replace function pg_temp.become(p uuid) returns void
language sql as $$
    select set_config('request.jwt.claim.sub', p::text, true);
    select set_config('request.jwt.claims', json_build_object('sub', p::text)::text, true);
$$;

do $$
declare
    v_admin uuid := gen_random_uuid();
    v_a     uuid := gen_random_uuid();
    v_b     uuid := gen_random_uuid();
    v_c     uuid := gen_random_uuid();
    v_e     uuid := gen_random_uuid();
    v_f     uuid := gen_random_uuid();
    -- Organisation three, for the two cases that go through the PRODUCTION path
    -- rather than calling the reconcile by hand.
    v_g     uuid := gen_random_uuid();
    v_h     uuid := gen_random_uuid();
    -- Case 11's photographer: seated, debited, then unseated.
    v_i     uuid := gen_random_uuid();
    v_org   uuid;
    v_org2  uuid;
    v_org3  uuid;
    v_org4  uuid;
    v_tok   text;
    v_lic   uuid;
    v_drawA numeric;
    v_drawB numeric;
    v_gb    numeric;
    v_pack  numeric;
    v_avail numeric;
    v_exA   timestamptz;
    v_exB   timestamptz;
    v_ovE   timestamptz;
    v_ovF   timestamptz;
    v_was   timestamptz;
    v_state text;
    v_orgid uuid;
    v_bytes bigint;
    c_gb     constant bigint := 1073741824;
    c_period constant date   := date_trunc('month', now())::date;
begin
    insert into auth.users (id, email) values
        (v_admin, 'ppf-admin@test.local'), (v_a, 'ppf-a@test.local'),
        (v_b, 'ppf-b@test.local'),         (v_c, 'ppf-c@test.local'),
        (v_e, 'ppf-e@test.local'),         (v_f, 'ppf-f@test.local'),
        (v_g, 'ppf-g@test.local'),         (v_h, 'ppf-h@test.local'),
        (v_i, 'ppf-i@test.local');
    perform pg_temp.become(v_admin); perform public.create_account('ppf-admin@test.local');
    perform pg_temp.become(v_a);     perform public.create_account('ppf-a@test.local');
    perform pg_temp.become(v_b);     perform public.create_account('ppf-b@test.local');
    perform pg_temp.become(v_c);     perform public.create_account('ppf-c@test.local');
    perform pg_temp.become(v_e);     perform public.create_account('ppf-e@test.local');
    perform pg_temp.become(v_f);     perform public.create_account('ppf-f@test.local');
    perform pg_temp.become(v_g);     perform public.create_account('ppf-g@test.local');
    perform pg_temp.become(v_h);     perform public.create_account('ppf-h@test.local');
    perform pg_temp.become(v_i);     perform public.create_account('ppf-i@test.local');

    -- ------------------------------------------------------------------
    -- Organisation one: three photographers, NO pack.
    -- ------------------------------------------------------------------
    perform pg_temp.become(v_admin);
    v_org := public.create_organisation('Northwood School', 'billing@northwood.test');
    perform public.sync_organisation_subscription(v_org, 'ppf-001', 3, 0, 'org', null);

    v_tok := public.create_organisation_invitation(v_org, 'member'::public.organisation_role, now() + interval '7 days', 1);
    perform pg_temp.become(v_a); perform public.accept_organisation_invitation(v_tok);
    perform pg_temp.become(v_admin);
    v_tok := public.create_organisation_invitation(v_org, 'member'::public.organisation_role, now() + interval '7 days', 1);
    perform pg_temp.become(v_b); perform public.accept_organisation_invitation(v_tok);
    perform pg_temp.become(v_admin);
    v_tok := public.create_organisation_invitation(v_org, 'member'::public.organisation_role, now() + interval '7 days', 1);
    perform pg_temp.become(v_c); perform public.accept_organisation_invitation(v_tok);

    perform pg_temp.become(v_admin);
    select l.id into v_lic from public.licence l
     where l.organisation_id = v_org and l.product = 'photographer' and l.assignee_id is null limit 1;
    perform public.assign_licence(v_lic, v_a);
    select l.id into v_lic from public.licence l
     where l.organisation_id = v_org and l.product = 'photographer' and l.assignee_id is null limit 1;
    perform public.assign_licence(v_lic, v_b);
    select l.id into v_lic from public.licence l
     where l.organisation_id = v_org and l.product = 'photographer' and l.assignee_id is null limit 1;
    perform public.assign_licence(v_lic, v_c);

    assert public._flow_bundled_gb(v_a) = 200,
        '1: precondition — one paid photographer seat is 200 GB, got ' || public._flow_bundled_gb(v_a);

    -- ==================================================================
    -- 1. A PHOTOGRAPHER CANNOT SPEND A COLLEAGUE'S 200 GB.
    --
    --    A goes 15 GB past their own bundle while B and C have published
    --    NOTHING — 400 GB of unused allowance sitting in the same Organisation,
    --    and none of it reachable. Under the pooled model this exact fixture read
    --    as 215 GB against a 600 GB organisation allowance and exhausted nobody,
    --    which is the cross-subsidy the amendment exists to remove.
    -- ==================================================================
    perform public._flow_debit(v_a, 215 * c_gb);

    select f.exhausted_at, f.bundled_gb into v_exA, v_gb
      from public.flow_usage_period f
     where f.account_id = v_a and f.period_start = c_period;
    assert v_gb = 200,
        '1: the photographer''s bundle is not their own 200 GB, got ' || v_gb;
    assert v_exA is not null,
        '1: a photographer 15 GB past their OWN 200 GB was not exhausted, so a colleague''s idle bundle was still spendable';

    --    And nothing was drawn from a pack, because there is no pack. This is the
    --    assertion that separates "exhausted correctly" from "exhausted for the
    --    wrong reason".
    perform pg_temp.become(v_admin);
    select r.flow_pack_drawn_gb into v_drawA
      from public.list_organisation_member_rows(v_org) r where r.account_id = v_a;
    assert v_drawA = 0,
        '1: a draw on a pack that does not exist was reported, got ' || v_drawA;

    --    The colleagues are untouched: no row, no bundle spent, no stamp.
    assert not exists (select 1 from public.flow_usage_period f
                        where f.account_id = v_b and f.period_start = c_period),
        '1: a colleague who published nothing acquired a usage row';
    select r.flow_bundled_gb, r.flow_consumed_gb, r.flow_state into v_gb, v_avail, v_state
      from public.list_organisation_member_rows(v_org) r where r.account_id = v_b;
    assert v_gb = 200,
        '1: a photographer who has published nothing lost their bundle, got ' || v_gb;
    assert v_avail = 0, '1: a photographer who has published nothing reports consumption, got ' || v_avail;
    assert v_state = 'ok', '1: a photographer who has published nothing is not ok, got ' || v_state;

    -- ==================================================================
    -- 2. ONE PHOTOGRAPHER'S EXHAUSTION DOES NOT PAUSE A COLLEAGUE.
    --    now() is frozen for this transaction, so the grace window is crossed by
    --    moving A's stamp. THE UPDATE IS SCOPED TO ONE ACCOUNT, and that scoping
    --    is the case: under the pooled model there was ONE stamp for the whole
    --    school and moving it paused everybody in it.
    -- ==================================================================
    update public.flow_usage_period
       set exhausted_at = now() - interval '8 days'
     where account_id = v_a and period_start = c_period;

    assert not public._flow_admits_publish(v_a),
        '2: the exhausted photographer was not paused past their grace window';
    assert public._flow_admits_publish(v_b),
        '2: a colleague was paused because somebody else in the Organisation ran out';
    assert public._flow_admits_publish(v_c),
        '2: a second colleague was paused because somebody else in the Organisation ran out';

    select d.photographers_over_bundle, d.photographers_paused into v_gb, v_avail
      from public.get_organisation_dashboard(v_org) d;
    assert v_gb = 1, '2: the dashboard miscounted photographers over their bundle, got ' || v_gb;
    assert v_avail = 1, '2: the dashboard miscounted paused photographers, got ' || v_avail;

    -- ==================================================================
    -- 3. THE PACK IS GLOBAL AND UNCAPPED. ONE photographer may draw ALL of it.
    --    The Organisation has THREE photographer seats, so a per-photographer
    --    carve-out — the obvious "fair" implementation, and the one this case
    --    exists to forbid — would give A 20 GB of a 60 GB pack and leave them
    --    exhausted at 215. There is deliberately no cap: whoever overflows first
    --    draws first, and A is the only one overflowing.
    -- ==================================================================
    perform public.credit_organisation_flow_pack(v_org, 60, now() + interval '365 days');

    select f.exhausted_at into v_exA from public.flow_usage_period f
     where f.account_id = v_a and f.period_start = c_period;
    assert v_exA is null,
        '3: a 60 GB pack did not lift a photographer 15 GB over their bundle out of exhaustion';

    --    Push A to 55 GB of overflow — still inside the whole pack, and nearly
    --    three times any 1/3 carve-out.
    perform public._flow_debit(v_a, 40 * c_gb);      -- 255 GB total
    select f.exhausted_at into v_exA from public.flow_usage_period f
     where f.account_id = v_a and f.period_start = c_period;
    assert v_exA is null,
        '3: one photographer was capped at a share of the pack instead of drawing it globally';
    perform pg_temp.become(v_admin);
    select r.flow_pack_drawn_gb into v_drawA
      from public.list_organisation_member_rows(v_org) r where r.account_id = v_a;
    assert v_drawA = 55,
        '3: the photographer''s draw on the shared pack is wrong, got ' || v_drawA;

    --    And past the WHOLE pack they are exhausted, which is what makes the two
    --    assertions above mean "uncapped" rather than "never exhausted".
    perform public._flow_debit(v_a, 6 * c_gb);       -- 261 GB, past 200 + 60
    select f.exhausted_at into v_exA from public.flow_usage_period f
     where f.account_id = v_a and f.period_start = c_period;
    assert v_exA is not null,
        '3: a photographer past their bundle AND the whole pack was not exhausted';
    select r.flow_pack_drawn_gb into v_drawA
      from public.list_organisation_member_rows(v_org) r where r.account_id = v_a;
    assert v_drawA = 60,
        '3: the draw on the pack exceeded or fell short of the pack itself, got ' || v_drawA;

    -- ==================================================================
    -- 4. THE PACK IS NEVER NEGATIVE, STORED OR DERIVED. A is now 61 GB over
    --    against a 60 GB pack: one gigabyte of overflow that nothing funded. It is
    --    never materialised as a negative number — no delivery decrements the
    --    balance, and every derived read is floored.
    -- ==================================================================
    select k.balance_gb into v_gb from public.organisation_flow_pack k
     where k.organisation_id = v_org;
    assert v_gb = 60,
        '4: a delivery decremented the stored pack balance, got ' || v_gb;
    select d.pack_period_opening_gb, d.pack_available_gb into v_pack, v_avail
      from public.get_organisation_dashboard(v_org) d;
    assert v_pack = 60, '4: the pack balance for this period is wrong, got ' || v_pack;
    assert v_avail = 0,
        '4: an over-drawn pack reported a negative or spendable remainder, got ' || v_avail;

    -- ==================================================================
    -- 5. THE DISJOINT PREFIX DECOMPOSITION — the ADR's own worked case, on a
    --    clean Organisation. A 20 GB pack, TWO photographers, each 15 GB past
    --    their own 200 GB, E having crossed first. Thirty gigabytes of overflow
    --    against twenty gigabytes of pack.
    --
    --      naive, each sees the whole 20  -> neither is exhausted. The pack was
    --                                        handed out TWICE and nobody is paused
    --                                        against 30 GB of overflow.
    --      order-free symmetric shares    -> both get 10, BOTH are paused, and the
    --                                        pack is left partly unspendable.
    --                                        Strictly harsher than the ADR and it
    --                                        contradicts "whoever overflows first
    --                                        draws first" verbatim. REJECTED.
    --      prefix order (shipped)         -> E's share is 20 and E is fine; F's is
    --                                        greatest(20-15,0) = 5, so F's
    --                                        allowance is 205 against 215 and only
    --                                        F is paused. Exactly 20 GB spent.
    -- ==================================================================
    perform pg_temp.become(v_admin);
    v_org2 := public.create_organisation('Eastvale School', 'billing@eastvale.test');
    perform public.sync_organisation_subscription(v_org2, 'ppf-002', 3, 0, 'org', null);
    v_tok := public.create_organisation_invitation(v_org2, 'member'::public.organisation_role, now() + interval '7 days', 1);
    perform pg_temp.become(v_e); perform public.accept_organisation_invitation(v_tok);
    perform pg_temp.become(v_admin);
    v_tok := public.create_organisation_invitation(v_org2, 'member'::public.organisation_role, now() + interval '7 days', 1);
    perform pg_temp.become(v_f); perform public.accept_organisation_invitation(v_tok);

    perform pg_temp.become(v_admin);
    select l.id into v_lic from public.licence l
     where l.organisation_id = v_org2 and l.product = 'photographer' and l.assignee_id is null limit 1;
    perform public.assign_licence(v_lic, v_e);
    select l.id into v_lic from public.licence l
     where l.organisation_id = v_org2 and l.product = 'photographer' and l.assignee_id is null limit 1;
    perform public.assign_licence(v_lic, v_f);
    perform public.credit_organisation_flow_pack(v_org2, 20, now() + interval '365 days');

    --    E crosses first, then their crossing is AGED. now() is frozen, so two
    --    crossings inside one transaction would tie on overflow_started_at and the
    --    order would fall to account_id — arbitrary, but identically arbitrary in
    --    the reconcile and in the read, so they cannot disagree. Ageing the first
    --    crossing is what models production, where the two are minutes apart.
    perform public._flow_debit(v_e, 215 * c_gb);
    update public.flow_usage_period
       set overflow_started_at = now() - interval '1 hour'
     where account_id = v_e and period_start = c_period;
    select f.overflow_started_at into v_was from public.flow_usage_period f
     where f.account_id = v_e and f.period_start = c_period;

    perform public._flow_debit(v_f, 215 * c_gb);

    select f.exhausted_at into v_exA from public.flow_usage_period f
     where f.account_id = v_e and f.period_start = c_period;
    select f.exhausted_at into v_exB from public.flow_usage_period f
     where f.account_id = v_f and f.period_start = c_period;
    assert v_exA is null,
        '5: the FIRST crosser was exhausted; the pack was not handed out in overflow order';
    assert v_exB is not null,
        '5: the SECOND crosser was not exhausted, so the same 20 GB of pack was handed to both';

    --    The shares PARTITION the pack: 15 + 5, spent exactly once. This is the
    --    assertion that catches the naive reading, which spends 30.
    perform pg_temp.become(v_admin);
    select r.flow_pack_drawn_gb into v_drawA
      from public.list_organisation_member_rows(v_org2) r where r.account_id = v_e;
    select r.flow_pack_drawn_gb into v_drawB
      from public.list_organisation_member_rows(v_org2) r where r.account_id = v_f;
    assert v_drawA = 15,
        '5: the first crosser''s draw is wrong, got ' || v_drawA;
    assert v_drawB = 5,
        '5: the second crosser''s draw is wrong, got ' || v_drawB;
    assert v_drawA + v_drawB = 20,
        '5: the shares do not partition the pack — ' || (v_drawA + v_drawB) || ' GB was handed out of a 20 GB pack';

    --    And the first crosser's stamp survived the fan-out. coalesce() preserving
    --    the ORIGINAL instant is what keeps the ordering stable while later debits
    --    land; recomputing it would let the last person to publish jump the queue.
    select f.overflow_started_at into v_ovE from public.flow_usage_period f
     where f.account_id = v_e and f.period_start = c_period;
    assert v_ovE = v_was,
        '5: the first crosser''s overflow stamp was rewritten by a colleague''s debit';

    --    Only the second crosser is paused, once their grace runs out.
    update public.flow_usage_period
       set exhausted_at = now() - interval '8 days'
     where account_id = v_f and period_start = c_period;
    assert public._flow_admits_publish(v_e),
        '5: the photographer whose share covered them was paused anyway';
    assert not public._flow_admits_publish(v_f),
        '5: the photographer whose share ran out was not paused';

    -- ==================================================================
    -- 6. THE GRACE CLOCK RUNS FROM THE FIRST CROSSING. A further debit must NOT
    --    reset exhausted_at — if it did, a photographer who keeps delivering could
    --    never actually reach the pause, because every delivery would restart the
    --    seven days.
    -- ==================================================================
    select f.exhausted_at into v_exB from public.flow_usage_period f
     where f.account_id = v_f and f.period_start = c_period;
    perform public._flow_debit(v_f, 1 * c_gb);
    select f.exhausted_at into v_exA from public.flow_usage_period f
     where f.account_id = v_f and f.period_start = c_period;
    assert v_exA = v_exB,
        '6: a later delivery restarted the grace clock, so the pause could never be reached';
    assert not public._flow_admits_publish(v_f),
        '6: a later delivery un-paused an already-paused photographer';

    -- ==================================================================
    -- 7. A PACK CREDIT CLEARS exhausted_at WITHOUT RE-SHUFFLING
    --    overflow_started_at. They are two different clocks: one decides WHETHER
    --    somebody is paused, the other decides WHO DRAWS FIRST. A credit that
    --    reset the second would silently re-order every share in the Organisation.
    -- ==================================================================
    select f.overflow_started_at into v_ovF from public.flow_usage_period f
     where f.account_id = v_f and f.period_start = c_period;
    select f.overflow_started_at into v_ovE from public.flow_usage_period f
     where f.account_id = v_e and f.period_start = c_period;

    perform public.credit_organisation_flow_pack(v_org2, 40, now() + interval '365 days');

    select f.exhausted_at, f.overflow_started_at into v_exB, v_was
      from public.flow_usage_period f
     where f.account_id = v_f and f.period_start = c_period;
    assert v_exB is null,
        '7: a pack credit did not lift the exhausted photographer out of pause';
    assert v_was = v_ovF,
        '7: a pack credit rewrote the overflow stamp and re-ordered who draws first';
    select f.overflow_started_at into v_was from public.flow_usage_period f
     where f.account_id = v_e and f.period_start = c_period;
    assert v_was = v_ovE,
        '7: a pack credit rewrote a bystander''s overflow stamp';
    assert public._flow_admits_publish(v_f),
        '7: publishing was not readmitted once the credit restored headroom';

    -- ==================================================================
    -- 8. overflow_started_at IS CLEARED WHEN A LATER LICENCE UNDOES THE CROSSING.
    --    F is 216 GB in with one seat. Raise their bundle to 400 GB and they are
    --    no longer over it at all. A stale stamp would leave them holding pack
    --    priority on a crossing that no longer happened, quietly pushing every
    --    colleague down the queue.
    --
    --    THE BUNDLE IS RAISED BY A SELF-FUNDED SUBSCRIPTION, NOT BY A SECOND
    --    ORGANISATION SEAT, and that is forced rather than chosen. This case used
    --    to hand F a second organisation photographer seat; since the 2026-08-09
    --    founder decision (docs/data-model.md §7.8, enforced by 0119's index) one
    --    account cannot be assigned two paid photographer seats and assign_licence
    --    refuses it. _flow_bundled_gb's other arm is untouched by that invariant —
    --    it counts a paid photographer licence the account OWNS while it is still
    --    unassigned — so an account holding its school's seat and its own
    --    subscription's unassigned seat reads 400 GB, and that is the arm this case
    --    now uses. Stated exactly: sync_subscription is currently granted to NOBODY,
    --    so this is a schema path rather than one a client can reach today. What is
    --    under test is unchanged either way — the upsert rewriting bundled_gb from
    --    current licences, and the stamps the reconcile then clears.
    --
    --    The reconcile is called DIRECTLY rather than through _flow_debit, and
    --    that is not a shortcut: _flow_debit deliberately SKIPS the fan-out while
    --    an account is inside its own bundle, because nothing below that line can
    --    move a colleague's share. credit_organisation_flow_pack calls it
    --    unconditionally for the same reason this case does.
    -- ==================================================================
    perform pg_temp.become(v_f);
    perform public.sync_subscription(
        'web'::public.subscription_provider, 'ppf-f-personal', 1, 'pro',
        now() + interval '30 days', null);
    perform pg_temp.become(v_admin);
    assert public._flow_bundled_gb(v_f) = 400,
        '8: a self-funded paid photographer licence did not add a second bundle, got ' || public._flow_bundled_gb(v_f);

    perform public._organisation_flow_reconcile_exhaustion(v_org2, c_period);

    select f.overflow_started_at, f.bundled_gb, f.exhausted_at
      into v_ovF, v_gb, v_exB
      from public.flow_usage_period f
     where f.account_id = v_f and f.period_start = c_period;
    assert v_gb = 400,
        '8: the reconcile did not recompute the bundle from CURRENT licences, got ' || v_gb;
    assert v_ovF is null,
        '8: a crossing that a later licence undid still held pack priority';
    assert v_exB is null,
        '8: a photographer well inside their bundle was still marked exhausted';

    --    And the colleague who genuinely is over their bundle keeps their stamp,
    --    so this case cannot pass by the reconcile simply clearing everything.
    select f.overflow_started_at into v_was from public.flow_usage_period f
     where f.account_id = v_e and f.period_start = c_period;
    assert v_was is not null,
        '8: the reconcile cleared the overflow stamp of a photographer who is still over their bundle';

    -- ==================================================================
    -- 9. THE SAME SHAPE AS CASE 8, THROUGH THE PATH PRODUCTION ACTUALLY TAKES.
    --
    --    Case 8 above proves the RECONCILE is right, and says so: it calls
    --    _organisation_flow_reconcile_exhaustion by hand because _flow_debit skipped
    --    the fan-out while an account was inside its own bundle. That skip is what
    --    the production path hits, and nothing else re-reconciles -- a seat
    --    assignment does not: set_organisation_member_licence delegates to
    --    assign_licence, and _flow_debit and credit_organisation_flow_pack are the
    --    only callers of the reconcile there are.
    --
    --    So a photographer exhausted at 250 GB against one seat's 200, whose bundle
    --    then rose to 400, then debited, kept their exhausted_at while the upsert
    --    rewrote bundled_gb to 400. The Members table then read "250 GB of their own
    --    400 GB" and "Publishing is paused for them" off ONE row -- and the pause was
    --    the real one, because _flow_admits_publish keys on the same stamp.
    --
    --    A THIRD Organisation and a fresh photographer, so every number below is in
    --    reach of somebody reading it. No pack anywhere, so the allowance is exactly
    --    the bundle.
    -- ==================================================================
    perform pg_temp.become(v_admin);
    v_org3 := public.create_organisation('Eastgate School', 'billing@eastgate.test');
    perform public.sync_organisation_subscription(v_org3, 'ppf-003', 3, 0, 'org', null);
    v_tok := public.create_organisation_invitation(v_org3, 'member'::public.organisation_role, now() + interval '7 days', 1);
    perform pg_temp.become(v_g); perform public.accept_organisation_invitation(v_tok);
    perform pg_temp.become(v_admin);
    v_tok := public.create_organisation_invitation(v_org3, 'member'::public.organisation_role, now() + interval '7 days', 1);
    perform pg_temp.become(v_h); perform public.accept_organisation_invitation(v_tok);

    perform pg_temp.become(v_admin);
    select l.id into v_lic from public.licence l
     where l.organisation_id = v_org3 and l.product = 'photographer' and l.assignee_id is null limit 1;
    perform public.assign_licence(v_lic, v_g);

    --    250 GB against one seat's 200, with no pack: exhausted, and aged past the
    --    grace window so the pause is real rather than pending.
    perform public._flow_debit(v_g, 250 * c_gb);
    select f.exhausted_at into v_exA from public.flow_usage_period f
     where f.account_id = v_g and f.period_start = c_period;
    assert v_exA is not null,
        '9: precondition — 250 GB against a 200 GB bundle with no pack was not exhausted';
    update public.flow_usage_period
       set exhausted_at = now() - interval '8 days'
     where account_id = v_g and period_start = c_period;
    assert not public._flow_admits_publish(v_g),
        '9: precondition — the photographer is not actually paused before the seat lands';

    --    The licence that undoes the crossing, then ANY debit. This is the whole
    --    case: no hand-called reconcile, exactly what a delivery does. As in case 8
    --    the bundle is raised by G's own unassigned paid licence rather than a second
    --    organisation seat, because §7.8 no longer allows one account two ASSIGNED
    --    paid photographer seats — see case 8 on what that path is and is not. The
    --    thing under test — the upsert rewriting bundled_gb from current licences,
    --    and the guard that stops the fan-out being skipped while a stamp is still
    --    standing — is the same either way.
    perform pg_temp.become(v_g);
    perform public.sync_subscription(
        'web'::public.subscription_provider, 'ppf-g-personal', 1, 'pro',
        now() + interval '30 days', null);
    perform pg_temp.become(v_admin);
    assert public._flow_bundled_gb(v_g) = 400,
        '9: a self-funded paid photographer licence did not add a second bundle, got ' || public._flow_bundled_gb(v_g);

    perform public._flow_debit(v_g, 1);

    select f.bundled_gb, f.exhausted_at, f.overflow_started_at
      into v_gb, v_exA, v_ovF
      from public.flow_usage_period f
     where f.account_id = v_g and f.period_start = c_period;
    assert v_gb = 400,
        '9: the debit did not rewrite the bundle from CURRENT licences, got ' || v_gb;
    assert v_exA is null,
        '9: a photographer 150 GB INSIDE their bundle is still stamped exhausted, so the row says '
        || 'they have room and the server refuses their publishes';
    assert v_ovF is null,
        '9: a crossing the second seat undid still holds pack priority over colleagues';
    assert public._flow_admits_publish(v_g),
        '9: publishing is still refused for a photographer well inside their own bundle';

    --    AND THE ROW THE ADMINISTRATOR READS IS COHERENT WITH ITSELF. This is the
    --    sentence the console renders: consumed, bundle, and the state word, all off
    --    one row. "250 GB of their own 400 GB" beside "Publishing is paused for them"
    --    is the defect, stated as the reader met it.
    perform pg_temp.become(v_admin);
    select r.flow_bundled_gb, r.flow_consumed_gb, r.flow_state
      into v_gb, v_avail, v_state
      from public.list_organisation_member_rows(v_org3) r where r.account_id = v_g;
    assert v_gb = 400, '9: the Members row lost the second seat''s bundle, got ' || v_gb;
    assert v_avail < v_gb,
        '9: precondition — this case only means something while consumption is inside the bundle';
    assert v_state = 'ok',
        '9: a photographer inside their own bundle is described as ' || v_state
        || ' on a row that also says they have room';

    -- ==================================================================
    -- 10. NO SEAT, NO FLOW STATE. flow_state was the ONE Flow column written as a
    --     negation -- `case when s.product <> 'photographer' then null` -- and s is a
    --     LEFT JOIN, so a member holding no seat has a null product and
    --     `null <> 'photographer'` is NULL, which a CASE WHEN treats as not-taken.
    --     The branch fell through to the exhaustion tests, which read the flow row
    --     joined on account alone with no seat predicate.
    --
    --     The path is ordinary: a photographer overflows this month, then an admin
    --     takes the seat back. revoke_licence nulls assignee_id and never touches
    --     flow_usage_period, so the stamp outlives the seat -- by design -- and the
    --     row came back 'grace' for somebody holding no photographer seat. Nothing
    --     prints it today, because the console draws no bar at all once
    --     flow_bundled_gb is null. The next surface to read the word would.
    -- ==================================================================
    select l.id into v_lic from public.licence l
     where l.organisation_id = v_org3 and l.product = 'photographer' and l.assignee_id is null limit 1;
    assert v_lic is not null, '10: precondition — the Organisation should still hold a spare seat';
    perform public.assign_licence(v_lic, v_h);
    perform public._flow_debit(v_h, 250 * c_gb);

    select r.flow_state, r.flow_exhausted_at
      into v_state, v_exA
      from public.list_organisation_member_rows(v_org3) r where r.account_id = v_h;
    assert v_exA is not null,
        '10: precondition — the photographer was not exhausted before the seat was taken back';
    assert v_state in ('grace', 'paused'),
        '10: precondition — an exhausted photographer should read grace or paused, got ' || v_state;

    perform public.revoke_licence(v_lic);
    select f.exhausted_at into v_exA from public.flow_usage_period f
     where f.account_id = v_h and f.period_start = c_period;
    assert v_exA is not null,
        '10: precondition — revoking the seat was expected to leave the period stamp alone';

    select r.flow_bundled_gb, r.flow_state
      into v_gb, v_state
      from public.list_organisation_member_rows(v_org3) r where r.account_id = v_h;
    assert v_gb is null,
        '10: a member holding no photographer seat reported a bundle, got ' || v_gb;
    assert v_state is null,
        '10: a member holding no photographer seat came back with the Flow state '
        || coalesce(v_state, '<null>');

    -- ==================================================================
    -- 11. ATTRIBUTION IS STAMPED AT THE FIRST DEBIT AND NEVER RECOMPUTED
    --     (ADR-0055 §2.3, amended 2026-08-09 by founder decision).
    --
    --     THIS CASE IS THE GUARD ON ONE LINE. Put `organisation_id =
    --     excluded.organisation_id` back into _flow_debit's do-update set and the
    --     final assertion fails. It asserts the BEHAVIOUR and not the text of the
    --     function, because a comment asking future readers to remember is not a
    --     test -- and because every other case in this file and in 0107 passes
    --     either way, which is exactly how the line survived to ship.
    --
    --     WHAT THE LINE COST, both observed and both from this one shape. The
    --     school's spent pack refunded itself: _organisation_flow_pack_available
    --     sums the drawdown over ATTRIBUTED rows, so flipping the attribution
    --     silently stopped counting spending the school genuinely funded (one
    --     measurement put 101 GB back into a pack that had been spent). And the
    --     photographer was stranded: the row fell out of the Organisation's
    --     reconcile fan-out, which keys on the same column, so the exhaustion stamp
    --     _flow_admits_publish refuses on could no longer be cleared by anything.
    --
    --     ITS OWN ORGANISATION AND ITS OWN PHOTOGRAPHER, so every number below is
    --     in reach of a reader and nothing depends on what cases 9 and 10 left
    --     standing in Eastgate.
    -- ==================================================================
    perform pg_temp.become(v_admin);
    v_org4 := public.create_organisation('Foxdale School', 'billing@foxdale.test');
    perform public.sync_organisation_subscription(v_org4, 'ppf-004', 1, 0, 'org', null);
    v_tok := public.create_organisation_invitation(v_org4, 'member'::public.organisation_role, now() + interval '7 days', 1);
    perform pg_temp.become(v_i); perform public.accept_organisation_invitation(v_tok);
    perform pg_temp.become(v_admin);
    select l.id into v_lic from public.licence l
     where l.organisation_id = v_org4 and l.product = 'photographer' and l.assignee_id is null limit 1;
    assert v_lic is not null, '11: precondition -- the Organisation should hold its one seat spare';
    perform public.assign_licence(v_lic, v_i);

    --     A 60 GB pack, and 250 GB spent against a 200 GB bundle. Over their own
    --     bundle, so Foxdale is genuinely funding 50 GB of overflow -- but inside
    --     bundle + pack, so they are NOT yet exhausted. That gap is what makes the
    --     second half of this case discriminate.
    perform public.credit_organisation_flow_pack(v_org4, 60, now() + interval '365 days');
    perform public._flow_debit(v_i, 250 * c_gb);
    select f.organisation_id, f.exhausted_at, f.overflow_started_at
      into v_orgid, v_exA, v_ovF
      from public.flow_usage_period f
     where f.account_id = v_i and f.period_start = c_period;
    assert v_orgid = v_org4,
        '11: precondition -- the first debit under an Organisation seat did not stamp that Organisation';
    assert v_ovF is not null,
        '11: precondition -- 250 GB against a 200 GB bundle should have stamped the crossing';
    assert v_exA is null,
        '11: precondition -- 250 GB against 200 GB of bundle plus 60 GB of pack is not exhausted yet';

    --     The seat goes back. _flow_pool_for_publisher now answers NULL for this
    --     account, which is precisely the input that used to rewrite the stamp.
    perform public.revoke_licence(v_lic);
    assert public._flow_pool_for_publisher(v_i) is null,
        '11: precondition -- the seat was not actually released';

    --     One more delivery, 11 GB, taking them to 261 against an allowance of 260.
    perform public._flow_debit(v_i, 11 * c_gb);
    select f.organisation_id, f.bytes_used, f.bundled_gb, f.exhausted_at
      into v_orgid, v_bytes, v_gb, v_exA
      from public.flow_usage_period f
     where f.account_id = v_i and f.period_start = c_period;
    assert v_bytes = 261 * c_gb,
        '11: precondition -- the delivery after the revocation did not debit at all, got ' || v_bytes;

    --     THE ATTRIBUTION HELD. Put `organisation_id = excluded.organisation_id`
    --     back into _flow_debit's do-update set and this is the line that fails.
    assert v_orgid = v_org4,
        '11: a delivery after the seat was revoked re-stamped the period away from the Organisation '
        || 'that funded it, so the pack drawdown stops counting spending the school made and the '
        || 'photographer''s row leaves the reconcile that could clear their pause';

    --     THE BUNDLE, BY CONTRAST, IS STILL RECOMPUTED FROM CURRENT LICENCES, and
    --     that is deliberate: only attribution was frozen. With the seat gone the
    --     account falls back to its own signup trial's 200 GB.
    assert v_gb = 200,
        '11: the bundle was frozen along with the attribution, got ' || v_gb;

    --     AND THE RECONCILE STILL RAN, FOR THE ORGANISATION THE ROW NAMES. 261 GB is
    --     past 200 GB of bundle plus 60 GB of pack, so the exhaustion stamp is owed
    --     -- and only _organisation_flow_reconcile_exhaustion writes it. Drive
    --     _flow_debit's guard off _flow_pool_for_publisher's CURRENT answer instead
    --     of the stamp the upsert returns, and this is the line that fails: the
    --     pack is drawn down by bytes nothing re-divides, and a photographer past
    --     the school's pack is never actually paused.
    assert v_exA is not null,
        '11: the delivery drew on the Organisation''s pack without reconciling that Organisation, so '
        || 'a photographer past bundle-plus-pack was left unpaused and every colleague''s prefix '
        || 'share went unrecomputed';

    --     AND THE ORGANISATION'S DRAWDOWN STILL COUNTS THAT SPENDING. This is the
    --     101 GB, asserted as a quantity. The sum is scoped exactly as
    --     _organisation_flow_pack_available scopes it -- over rows ATTRIBUTED to the
    --     Organisation -- so if the stamp had moved this row would not be in it and
    --     the answer would be zero rather than the 61 GB the school really funded.
    select coalesce(sum(greatest(f.consumed_gb - f.bundled_gb, 0)), 0)
      into v_gb
      from public.flow_usage_period f
     where f.organisation_id = v_org4 and f.period_start = c_period;
    assert v_gb = 61,
        '11: the Organisation''s drawdown no longer counts the departed photographer''s overflow, got ' || v_gb;

    raise notice '0113 per-photographer flow arithmetic: all assertions passed';
end $$;

rollback;
