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
--   9. THE FIRST ORGANISATION TO FUND A PERIOD OWNS IT (ADR-0055 §2.3 as amended
--      2026-08-09, corrected 2026-08-12), and the rule has two halves that need
--      three guards. A delivery after the seat was handed back must not move the
--      period away from the Organisation that funded it -- case 11. And a period
--      first debited before any seat existed must BIND to the first Organisation
--      that actually funds it, because a stamp frozen at NULL puts the row in no
--      reconcile's fan-out and leaves a school unable to pause a photographer it
--      pays for -- case 12. The freeze then needs pinning in BOTH directions it can
--      be pushed: away to NULL, and away to a DIFFERENT Organisation. Only the
--      second tells coalesce(existing, excluded) from coalesce(excluded, existing),
--      and with those arguments swapped this whole suite USED to pass -- so case 12
--      ends by seating the same photographer at a second Organisation.
--  10. THE ALLOWANCE A PERIOD CARRIES MAY RISE AND MAY NEVER FALL (2026-08-12).
--      A seat granted mid-month raises the allowance of the month in progress; a
--      seat handed back cannot reduce it, because a frozen payer beside a moving
--      allowance re-bills a month the Organisation had already bought. Case 13,
--      and case 14 for the reconcile, which is the column's second writer and can
--      undo the rule on its own.
--  11. AND WHAT A LICENCE CAN RAISE IT BY IS THAT LICENCE'S OWN REMAINDER FOR THE
--      MONTH (founder decision 2026-08-12, the SECOND correction of that day;
--      ADR-0055 §2.3). A PHOTOGRAPHER LICENCE FUNDS 200 GB PER CALENDAR MONTH, IN
--      TOTAL, HOWEVER MANY ACCOUNTS HOLD IT. Cases 15 to 19: one seat and three
--      holders funds 200 GB and not 600 (15); a round trip through the same person
--      does not re-fund it and does not put it back (16); a spent seat never leaves
--      somebody worse off than no seat, and a fresh seat beside an open trial is not
--      allowed to look unspent (17); the funder label is written by BOTH writers of
--      the allowance, or the billing path funds a month off a seat that can then
--      fund somebody else (18); and both stamps bind at the first debit and never
--      re-bind (19).
--  12. THE OWNER-HELD, STILL-UNASSIGNED ARM -- a PERSONAL subscription's inventory
--      before its seats are handed out. Cases 21 and 22, added 2026-08-12 after
--      mutation testing found the whole arm asserted by nothing: deleting it left
--      this suite 51/51 green, and so did restoring the pre-correction behaviour in
--      which such seats SUMMED. One unassigned seat still funds its buyer the full
--      200 GB (21) -- the promise that makes the 2026-08-12 narrowing safe -- and TWO
--      of them still fund 200 and not 400 (22), with the grant naming exactly one of
--      the two so the other stays free and one funding_licence_id column remains
--      sufficient.
--  13. AND THE SEAT THE CONSOLE ACTUALLY HANDS OUT (case 23). Case 19 pins the accepted
--      "two seats hand out 400 GB" consequence, but its fixture reaches for an unspent
--      seat with a predicate that lived in that test and nowhere else. Neither console
--      control names a seat -- both resolve one through _take_spare_seat, which picked
--      the oldest spare and, because a subscription's seats share a created_at to the
--      microsecond, deterministically handed the just-returned SPENT seat straight back
--      out. Measured: three seats, three photographers, 250 GB each, rotated through
--      the console realised 200.00 GB from ONE funder and drew a 500 GB pack to zero,
--      while the same school holding the same three seats concurrently realised
--      600.00 GB. Case 23 is case 19's assertion re-fixtured onto the path a school has.
--  14. TWO LINES OF _flow_bundle_grant's ARITHMETIC THAT NOTHING LOOKED AT (cases 24
--      and 25), both found by deleting them and watching this suite stay 51/51 green.
--      A licence's remainder is scoped to ONE calendar month, so a seat spent in a
--      CLOSED month still funds this month's holder in full (24) -- without the scope a
--      seat is spent for good and every later holder is metered against zero. And the
--      remainder never goes negative (25): _flow_debit's header names a race that can
--      leave one seat carrying 400 GB of grants, and 200 - 400 without the floor is a
--      NEGATIVE denominator arriving on the members table.
--
--      WHAT MOVED IN THE CASES ABOVE, so a reader does not go looking for a bug. A
--      bundle can no longer exceed 200 GB -- the owner-held-inventory arm that used
--      to SUM is capped -- so cases 8 and 9, which raised one photographer from 200
--      to 400, now raise a SECOND holder of a spent seat from 0 to 200. Same
--      contract, reachable numbers, and both are now on the production path rather
--      than through sync_subscription, which is granted to nobody. Cases 10, 14a and
--      14b now pin WHICH spare seat they take, because spare seats stopped being
--      interchangeable the moment a seat could be spent.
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
    -- Cases 12-14, one photographer each so no case depends on what another left
    -- standing. 14 needs two, one per route to the second writer of bundled_gb.
    v_j     uuid := gen_random_uuid();
    v_k     uuid := gen_random_uuid();
    v_l     uuid := gen_random_uuid();
    v_m     uuid := gen_random_uuid();
    -- Cases 8 and 9 re-fixtured 2026-08-12 (second correction): a bundle can no longer
    -- exceed 200 GB, so the licence that undoes a crossing is now a FRESH seat handed
    -- to somebody holding a SPENT one, and each of those cases needs its own
    -- photographer rather than raising an existing one past 200.
    v_n     uuid := gen_random_uuid();
    v_o     uuid := gen_random_uuid();
    -- Cases 15-19: the seat funds the month, not the holder.
    v_p     uuid := gen_random_uuid();
    v_q     uuid := gen_random_uuid();
    v_r     uuid := gen_random_uuid();
    v_s     uuid := gen_random_uuid();
    v_t     uuid := gen_random_uuid();
    v_u     uuid := gen_random_uuid();
    v_v     uuid := gen_random_uuid();
    v_w     uuid := gen_random_uuid();
    v_x     uuid := gen_random_uuid();
    v_y     uuid := gen_random_uuid();
    v_z     uuid := gen_random_uuid();
    v_aa    uuid := gen_random_uuid();
    v_ab    uuid := gen_random_uuid();
    v_ac    uuid := gen_random_uuid();
    -- Case 20: the console's own read of a bundle nobody has recorded yet.
    v_ad    uuid := gen_random_uuid();
    v_ae    uuid := gen_random_uuid();
    v_af    uuid := gen_random_uuid();
    -- Cases 21-22: the owner-held, still-unassigned arm -- a PERSONAL subscription's
    -- inventory, which is the only arm no other case in this file reaches.
    v_ag    uuid := gen_random_uuid();
    v_ah    uuid := gen_random_uuid();
    -- Case 23: the seat the CONSOLE hands out, which is the only seat-picking path a
    -- school can reach. Two photographers rotated through one Organisation's two seats.
    v_ai    uuid := gen_random_uuid();
    v_aj    uuid := gen_random_uuid();
    -- Case 24: a seat spent in a CLOSED month, and this month's holder of it.
    v_ak    uuid := gen_random_uuid();
    v_al    uuid := gen_random_uuid();
    -- Case 25: the two holders the named race can leave a seat carrying, and the third
    -- holder whose remainder would go NEGATIVE without the floor.
    v_am    uuid := gen_random_uuid();
    v_an    uuid := gen_random_uuid();
    v_ao    uuid := gen_random_uuid();
    v_org   uuid;
    v_org2  uuid;
    v_org3  uuid;
    v_org4  uuid;
    v_org5  uuid;
    v_org6  uuid;
    v_org7  uuid;
    v_org8  uuid;
    v_org9  uuid;
    v_org10 uuid;
    v_org11 uuid;
    v_org12 uuid;
    v_org13 uuid;
    v_org14 uuid;
    v_org15 uuid;
    v_org16 uuid;
    v_org17 uuid;
    -- Case 23 follows THREE seat identities: the one the console hands out first, the
    -- one it hands out second, and the fact that they differ.
    v_seat3 uuid;
    v_int   integer;
    -- The seats cases 15-19 follow by identity: which licence funded what.
    v_seat  uuid;
    v_seat2 uuid;
    v_fund  uuid;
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
        (v_i, 'ppf-i@test.local'),         (v_j, 'ppf-j@test.local'),
        (v_k, 'ppf-k@test.local'),         (v_l, 'ppf-l@test.local'),
        (v_m, 'ppf-m@test.local'),         (v_n, 'ppf-n@test.local'),
        (v_o, 'ppf-o@test.local'),         (v_p, 'ppf-p@test.local'),
        (v_q, 'ppf-q@test.local'),         (v_r, 'ppf-r@test.local'),
        (v_s, 'ppf-s@test.local'),         (v_t, 'ppf-t@test.local'),
        (v_u, 'ppf-u@test.local'),         (v_v, 'ppf-v@test.local'),
        (v_w, 'ppf-w@test.local'),         (v_x, 'ppf-x@test.local'),
        (v_y, 'ppf-y@test.local'),         (v_z, 'ppf-z@test.local'),
        (v_aa, 'ppf-aa@test.local'),       (v_ab, 'ppf-ab@test.local'),
        (v_ac, 'ppf-ac@test.local'),       (v_ad, 'ppf-ad@test.local'),
        (v_ae, 'ppf-ae@test.local'),       (v_af, 'ppf-af@test.local'),
        (v_ag, 'ppf-ag@test.local'),       (v_ah, 'ppf-ah@test.local'),
        (v_ai, 'ppf-ai@test.local'),       (v_aj, 'ppf-aj@test.local'),
        (v_ak, 'ppf-ak@test.local'),       (v_al, 'ppf-al@test.local'),
        (v_am, 'ppf-am@test.local'),       (v_an, 'ppf-an@test.local'),
        (v_ao, 'ppf-ao@test.local');
    perform pg_temp.become(v_admin); perform public.create_account('ppf-admin@test.local');
    perform pg_temp.become(v_a);     perform public.create_account('ppf-a@test.local');
    perform pg_temp.become(v_b);     perform public.create_account('ppf-b@test.local');
    perform pg_temp.become(v_c);     perform public.create_account('ppf-c@test.local');
    perform pg_temp.become(v_e);     perform public.create_account('ppf-e@test.local');
    perform pg_temp.become(v_f);     perform public.create_account('ppf-f@test.local');
    perform pg_temp.become(v_g);     perform public.create_account('ppf-g@test.local');
    perform pg_temp.become(v_h);     perform public.create_account('ppf-h@test.local');
    perform pg_temp.become(v_i);     perform public.create_account('ppf-i@test.local');
    perform pg_temp.become(v_j);     perform public.create_account('ppf-j@test.local');
    perform pg_temp.become(v_k);     perform public.create_account('ppf-k@test.local');
    perform pg_temp.become(v_l);     perform public.create_account('ppf-l@test.local');
    perform pg_temp.become(v_m);     perform public.create_account('ppf-m@test.local');
    perform pg_temp.become(v_n);     perform public.create_account('ppf-n@test.local');
    perform pg_temp.become(v_o);     perform public.create_account('ppf-o@test.local');
    perform pg_temp.become(v_p);     perform public.create_account('ppf-p@test.local');
    perform pg_temp.become(v_q);     perform public.create_account('ppf-q@test.local');
    perform pg_temp.become(v_r);     perform public.create_account('ppf-r@test.local');
    perform pg_temp.become(v_s);     perform public.create_account('ppf-s@test.local');
    perform pg_temp.become(v_t);     perform public.create_account('ppf-t@test.local');
    perform pg_temp.become(v_u);     perform public.create_account('ppf-u@test.local');
    perform pg_temp.become(v_v);     perform public.create_account('ppf-v@test.local');
    perform pg_temp.become(v_w);     perform public.create_account('ppf-w@test.local');
    perform pg_temp.become(v_x);     perform public.create_account('ppf-x@test.local');
    perform pg_temp.become(v_y);     perform public.create_account('ppf-y@test.local');
    perform pg_temp.become(v_z);     perform public.create_account('ppf-z@test.local');
    perform pg_temp.become(v_aa);    perform public.create_account('ppf-aa@test.local');
    perform pg_temp.become(v_ab);    perform public.create_account('ppf-ab@test.local');
    perform pg_temp.become(v_ac);    perform public.create_account('ppf-ac@test.local');
    perform pg_temp.become(v_ad);    perform public.create_account('ppf-ad@test.local');
    perform pg_temp.become(v_ae);    perform public.create_account('ppf-ae@test.local');
    perform pg_temp.become(v_af);    perform public.create_account('ppf-af@test.local');
    perform pg_temp.become(v_ag);    perform public.create_account('ppf-ag@test.local');
    perform pg_temp.become(v_ah);    perform public.create_account('ppf-ah@test.local');
    perform pg_temp.become(v_ai);    perform public.create_account('ppf-ai@test.local');
    perform pg_temp.become(v_aj);    perform public.create_account('ppf-aj@test.local');
    perform pg_temp.become(v_ak);    perform public.create_account('ppf-ak@test.local');
    perform pg_temp.become(v_al);    perform public.create_account('ppf-al@test.local');
    perform pg_temp.become(v_am);    perform public.create_account('ppf-am@test.local');
    perform pg_temp.become(v_an);    perform public.create_account('ppf-an@test.local');
    perform pg_temp.become(v_ao);    perform public.create_account('ppf-ao@test.local');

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

    --    ONE FRESH PAID PHOTOGRAPHER SEAT IS 200 GB. Since 2026-08-12 that figure is
    --    the seat's REMAINDER for this calendar month rather than a flat literal --
    --    a licence funds 200 GB per month in total however many accounts hold it --
    --    and nobody has drawn on this one, so the two readings coincide here. Cases
    --    15-19 are where they come apart.
    assert public._flow_bundled_gb(v_a, c_period) = 200,
        '1: precondition — one paid photographer seat is 200 GB, got ' || public._flow_bundled_gb(v_a, c_period);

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
    --    A photographer 150 GB in against a bundle of NOTHING is over it. Raise their
    --    bundle to 200 GB and they are no longer over it at all. A stale stamp would
    --    leave them holding pack priority on a crossing that no longer happened,
    --    quietly pushing every colleague down the queue.
    --
    --    THE CROSSING IS UNDONE BY A FRESH ORGANISATION SEAT, AND THAT IS FORCED
    --    RATHER THAN CHOSEN -- twice over, and the second reason is new.
    --
    --    Until 2026-08-09 this case handed one photographer a SECOND organisation
    --    photographer seat and raised them from 200 GB to 400. docs/data-model.md
    --    §7.8, enforced by 0119's index, made that impossible, so it was rewritten to
    --    use a self-funded subscription's owned-but-unassigned seat -- an arm that
    --    summed, and a path sync_subscription is granted to nobody on.
    --
    --    The second correction of 2026-08-12 closes that arm too: a bundle is now a
    --    MAXIMUM over the licences applicable to an account and can never exceed
    --    200 GB, so no fixture can raise anybody from 200 to 400. The rise this case
    --    needs is 0 -> 200, and the seat rule itself supplies it: a photographer given
    --    a seat whose 200 GB has ALREADY been granted to a departed colleague this
    --    month is metered against nothing, and giving them a seat nobody has drawn on
    --    raises them to the full 200. So the case is now entirely on the production
    --    path -- two organisation seats, no schema-only subscription -- and it is a
    --    better test of the same contract than either version it replaces.
    --
    --    The reconcile is called DIRECTLY rather than through _flow_debit, and that is
    --    not a shortcut: _flow_debit deliberately SKIPS the fan-out while an account is
    --    inside its own bundle, because nothing below that line can move a colleague's
    --    share. credit_organisation_flow_pack calls it unconditionally for the same
    --    reason this case does. Case 9 is the same shape through the delivery path.
    -- ==================================================================
    perform pg_temp.become(v_admin);
    v_tok := public.create_organisation_invitation(v_org2, 'member'::public.organisation_role, now() + interval '7 days', 1);
    perform pg_temp.become(v_n); perform public.accept_organisation_invitation(v_tok);
    perform pg_temp.become(v_admin);

    --    THE SIGNUP TRIAL IS LAPSED ON PURPOSE. With it open the bundle is 200 with or
    --    without a seat -- a spent seat must never leave somebody worse off than no
    --    seat, which is case 17 -- and nothing here could tell a spent seat from a
    --    fresh one.
    update public.licence set created_at = now() - interval '400 days'
     where owner_id = v_n and kind = 'free_personal' and product = 'photographer';

    --    F's seat, which F's own row has already recorded a 200 GB grant against.
    select l.id into v_lic from public.licence l
     where l.organisation_id = v_org2 and l.product = 'photographer' and l.assignee_id = v_f;
    assert v_lic is not null, '8: precondition -- F should still be holding their seat';
    assert exists (select 1 from public.flow_usage_period f
                    where f.account_id = v_f and f.period_start = c_period
                      and f.funding_licence_id = v_lic),
        '8: precondition -- F''s period should record their seat as the licence that funded it';
    perform public.revoke_licence(v_lic);
    perform public.assign_licence(v_lic, v_n);
    assert public._flow_bundled_gb(v_n, c_period) = 0,
        '8: precondition -- a seat whose 200 GB was already granted to a colleague this month '
        || 'still funded a second holder, got ' || public._flow_bundled_gb(v_n, c_period);

    --    150 GB against a bundle of nothing. The crossing is stamped by the fan-out
    --    _flow_debit runs for them, because consumption is past a bundle of zero.
    perform public._flow_debit(v_n, 150 * c_gb);
    select f.overflow_started_at, f.bundled_gb, f.organisation_id, f.funding_licence_id
      into v_ovF, v_gb, v_orgid, v_fund
      from public.flow_usage_period f
     where f.account_id = v_n and f.period_start = c_period;
    assert v_gb = 0,
        '8: precondition -- the second holder of a spent seat was funded ' || v_gb || ' GB';
    assert v_fund is null,
        '8: precondition -- a grant of nothing recorded a funding licence, which would freeze the '
        || 'row at the wrong licence and let a later rise land unattributed';
    assert v_orgid = v_org2,
        '8: precondition -- a photographer holding an Organisation seat was not attributed to it';
    assert v_ovF is not null,
        '8: precondition -- 150 GB against a bundle of nothing should have stamped the crossing';

    --    The licence that undoes it: the Organisation's still-spare third seat, which
    --    nobody has drawn on this month.
    select l.id into v_seat from public.licence l
     where l.organisation_id = v_org2 and l.product = 'photographer' and l.assignee_id is null
       and not exists (select 1 from public.flow_usage_period f
                        where f.funding_licence_id = l.id and f.period_start = c_period)
     order by l.created_at, l.id limit 1;
    assert v_seat is not null,
        '8: precondition -- Eastvale should still hold a seat nobody has drawn on this month';
    perform public.revoke_licence(v_lic);
    perform public.assign_licence(v_seat, v_n);
    assert public._flow_bundled_gb(v_n, c_period) = 200,
        '8: precondition -- a seat nobody has drawn on did not fund its holder, got '
        || public._flow_bundled_gb(v_n, c_period);

    perform public._organisation_flow_reconcile_exhaustion(v_org2, c_period);

    select f.overflow_started_at, f.bundled_gb, f.exhausted_at, f.funding_licence_id
      into v_ovF, v_gb, v_exB, v_fund
      from public.flow_usage_period f
     where f.account_id = v_n and f.period_start = c_period;
    assert v_gb = 200,
        '8: the reconcile did not raise the bundle to what a CURRENT licence can still grant, got ' || v_gb;
    assert v_fund = v_seat,
        '8: the reconcile raised the allowance without recording WHICH licence granted it, so that '
        || 'seat still looks unspent and can fund a second holder in the same month';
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

    --    AND THE DEPARTED HOLDER KEEPS WHAT THEY WERE GRANTED. F handed their seat over
    --    two statements ago and the seat has since funded nobody else, but F's month was
    --    funded at 200 GB and stays funded at 200 GB. That is the monotonic rule holding
    --    across a REASSIGNMENT rather than across a bare revocation, which is the shape
    --    the second correction of 2026-08-12 had to leave untouched.
    select f.bundled_gb into v_gb from public.flow_usage_period f
     where f.account_id = v_f and f.period_start = c_period;
    assert v_gb = 200,
        '8: handing a seat to somebody else took back the allowance it had already granted, to ' || v_gb;

    -- ==================================================================
    -- 9. THE SAME SHAPE AS CASE 8, THROUGH THE PATH PRODUCTION ACTUALLY TAKES.
    --
    --    Case 8 above proves the RECONCILE is right, and says so: it calls
    --    _organisation_flow_reconcile_exhaustion by hand because _flow_debit skips
    --    the fan-out while an account is inside its own bundle. That skip is what
    --    the production path hits, and nothing else re-reconciles -- a seat
    --    assignment does not: set_organisation_member_licence delegates to
    --    assign_licence, and _flow_debit and credit_organisation_flow_pack are the
    --    only callers of the reconcile there are.
    --
    --    So a photographer exhausted at 150 GB against a bundle of NOTHING, whose
    --    bundle then rose to 200, then debited, kept their exhausted_at while the
    --    upsert rewrote bundled_gb. The Members table then read "150 GB of their own
    --    200 GB" and "Publishing is paused for them" off ONE row -- and the pause was
    --    the real one, because _flow_admits_publish keys on the same stamp.
    --
    --    THE NUMBERS MOVED ON 2026-08-12 AND THE CONTRACT DID NOT. This case used to
    --    run 250 GB against a bundle rising 200 -> 400. A bundle can no longer exceed
    --    200 GB, so the rise is now 0 -> 200 and the consumption 150 GB; see case 8's
    --    header for why that is forced and why it is a better fixture than what it
    --    replaces. What is under test -- the upsert raising bundled_gb, and the guard
    --    that stops the fan-out being skipped while a stamp is still standing -- is
    --    untouched.
    --
    --    A THIRD Organisation and its own photographers, so every number below is in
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
    v_tok := public.create_organisation_invitation(v_org3, 'member'::public.organisation_role, now() + interval '7 days', 1);
    perform pg_temp.become(v_o); perform public.accept_organisation_invitation(v_tok);

    perform pg_temp.become(v_admin);
    update public.licence set created_at = now() - interval '400 days'
     where owner_id = v_o and kind = 'free_personal' and product = 'photographer';

    select l.id into v_lic from public.licence l
     where l.organisation_id = v_org3 and l.product = 'photographer' and l.assignee_id is null
     order by l.created_at, l.id limit 1;
    perform public.assign_licence(v_lic, v_g);

    --    G spends the seat's whole 200 GB for the month. 250 GB against it with no
    --    pack: exhausted, and aged past the grace window so the pause is real rather
    --    than pending.
    perform public._flow_debit(v_g, 250 * c_gb);
    select f.exhausted_at, f.funding_licence_id into v_exA, v_fund
      from public.flow_usage_period f
     where f.account_id = v_g and f.period_start = c_period;
    assert v_exA is not null,
        '9: precondition — 250 GB against a 200 GB bundle with no pack was not exhausted';
    assert v_fund = v_lic,
        '9: precondition -- G''s period did not record the seat that funded it';
    update public.flow_usage_period
       set exhausted_at = now() - interval '8 days'
     where account_id = v_g and period_start = c_period;
    assert not public._flow_admits_publish(v_g),
        '9: precondition — the photographer is not actually paused before the seat lands';

    --    THE SEAT PASSES TO SOMEBODY ELSE, and it has nothing left to give this month.
    perform public.revoke_licence(v_lic);
    perform public.assign_licence(v_lic, v_o);
    assert public._flow_bundled_gb(v_o, c_period) = 0,
        '9: precondition -- a spent seat funded its second holder ' 
        || public._flow_bundled_gb(v_o, c_period) || ' GB';

    --    150 GB against nothing: over their bundle from the first byte, and exhausted
    --    immediately because Eastgate has no pack behind them. Aged past the grace
    --    window so the pause is real.
    perform public._flow_debit(v_o, 150 * c_gb);
    select f.exhausted_at into v_exA from public.flow_usage_period f
     where f.account_id = v_o and f.period_start = c_period;
    assert v_exA is not null,
        '9: precondition — 150 GB against a bundle of nothing with no pack was not exhausted';
    update public.flow_usage_period
       set exhausted_at = now() - interval '8 days'
     where account_id = v_o and period_start = c_period;
    assert not public._flow_admits_publish(v_o),
        '9: precondition — the second holder is not actually paused before the fresh seat lands';

    --    The licence that undoes the crossing, then ANY debit. This is the whole
    --    case: no hand-called reconcile, exactly what a delivery does.
    perform public.revoke_licence(v_lic);
    select l.id into v_seat from public.licence l
     where l.organisation_id = v_org3 and l.product = 'photographer' and l.assignee_id is null
       and not exists (select 1 from public.flow_usage_period f
                        where f.funding_licence_id = l.id and f.period_start = c_period)
     order by l.created_at, l.id limit 1;
    assert v_seat is not null,
        '9: precondition -- Eastgate should hold a seat nobody has drawn on this month';
    perform public.assign_licence(v_seat, v_o);
    assert public._flow_bundled_gb(v_o, c_period) = 200,
        '9: a seat nobody has drawn on did not fund its holder, got '
        || public._flow_bundled_gb(v_o, c_period);

    perform public._flow_debit(v_o, 1);

    select f.bundled_gb, f.exhausted_at, f.overflow_started_at, f.funding_licence_id
      into v_gb, v_exA, v_ovF, v_fund
      from public.flow_usage_period f
     where f.account_id = v_o and f.period_start = c_period;
    assert v_gb = 200,
        '9: the debit did not raise the bundle to what a CURRENT licence can still grant, got ' || v_gb;
    assert v_fund = v_seat,
        '9: the delivery raised the allowance without recording WHICH licence granted it';
    assert v_exA is null,
        '9: a photographer 50 GB INSIDE their bundle is still stamped exhausted, so the row says '
        || 'they have room and the server refuses their publishes';
    assert v_ovF is null,
        '9: a crossing the fresh seat undid still holds pack priority over colleagues';
    assert public._flow_admits_publish(v_o),
        '9: publishing is still refused for a photographer well inside their own bundle';

    --    AND THE ROW THE ADMINISTRATOR READS IS COHERENT WITH ITSELF. This is the
    --    sentence the console renders: consumed, bundle, and the state word, all off
    --    one row. "150 GB of their own 200 GB" beside "Publishing is paused for them"
    --    is the defect, stated as the reader met it.
    perform pg_temp.become(v_admin);
    select r.flow_bundled_gb, r.flow_consumed_gb, r.flow_state
      into v_gb, v_avail, v_state
      from public.list_organisation_member_rows(v_org3) r where r.account_id = v_o;
    assert v_gb = 200, '9: the Members row lost the fresh seat''s bundle, got ' || v_gb;
    assert v_avail < v_gb,
        '9: precondition — this case only means something while consumption is inside the bundle';
    assert v_state = 'ok',
        '9: a photographer inside their own bundle is described as ' || v_state
        || ' on a row that also says they have room';

    --    AND G, WHO SPENT THE SEAT, IS STILL PAUSED AND STILL FUNDED AT 200. Nothing
    --    the seat did after leaving them moved either.
    select f.bundled_gb into v_gb from public.flow_usage_period f
     where f.account_id = v_g and f.period_start = c_period;
    assert v_gb = 200,
        '9: passing the seat on took back the 200 GB it had already granted G, leaving ' || v_gb;
    assert not public._flow_admits_publish(v_g),
        '9: passing the seat on un-paused the photographer who had genuinely run out';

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
    --     A SEAT NOBODY HAS DRAWN ON, chosen explicitly. Eastgate's spare seats are no
    --     longer interchangeable: since 2026-08-12 a licence funds 200 GB per calendar
    --     month in total, so the seat case 9 spent would fund this photographer NOTHING
    --     and every number below would move on which row the planner happened to hand
    --     back. This case is about the flow_state column and not about the seat rule, so
    --     the fixture pins the seat rather than letting it decide.
    select l.id into v_lic from public.licence l
     where l.organisation_id = v_org3 and l.product = 'photographer' and l.assignee_id is null
       and not exists (select 1 from public.flow_usage_period f
                        where f.funding_licence_id = l.id and f.period_start = c_period)
     order by l.created_at, l.id limit 1;
    assert v_lic is not null,
        '10: precondition — the Organisation should still hold a seat nobody has drawn on';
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

    --     THE SIGNUP TRIAL IS LAPSED ON PURPOSE, and the last assertion in this case
    --     is the reason. With the trial open _flow_bundled_gb answers 200 with or
    --     without a seat, so "the row keeps what the month was funded at" and "the
    --     bundle is recomputed live" predict the SAME number and no assertion here
    --     can tell them apart. Lapsed, the live figure falls to 0 the moment the seat
    --     goes back, and the two rules disagree.
    update public.licence set created_at = now() - interval '400 days'
     where owner_id = v_i and kind = 'free_personal' and product = 'photographer';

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

    --     AND THE ALLOWANCE HELD WITH IT. The seat is gone and the trial lapsed
    --     above, so _flow_bundled_gb now answers 0 for this account -- and the row
    --     keeps the 200 GB the month was actually funded at. This is the monotonic
    --     rule on the attribution case's own fixture: recompute the bundle live in
    --     either writer and this line reads 0.
    assert v_gb = 200,
        '11: the allowance fell when the seat went back, to ' || v_gb;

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

    -- ==================================================================
    -- 12. A PERIOD BINDS TO ITS FIRST FUNDER, AND NULL IS NOT A FUNDER
    --     (ADR-0055 §2.3 as amended 2026-08-09, corrected 2026-08-12).
    --
    --     THIS CASE IS THE GUARD ON THE COALESCE. Case 11 pins the half of the
    --     rule that FREEZES a stamp; nothing pinned the half that lets a NULL one
    --     bind, and case 11 passes with or without it, which is how the fault
    --     below shipped green.
    --
    --     THE ORDINARY ONBOARDING ORDER: a teacher publishes something before the
    --     admin gets round to giving them a seat. The first debit stamped NULL.
    --     Frozen there, the row was in no organisation's reconcile fan-out, and
    --     _organisation_flow_reconcile_exhaustion is the only writer of
    --     exhausted_at -- so ADR-0042 §2.5's ladder could never run for that
    --     person. Measured before the fix: 801 GB spent, 0 on the dashboard, 0 on
    --     the member row, and no route to a pause however much they published,
    --     while the school paid for the seat all month. That is not the
    --     billing-timing edge §2.3 booked; it is a school that cannot pause a
    --     photographer it funds, and it contradicts §2.3's own sentence that
    --     exhaustion pauses "only that photographer".
    --
    --     THE SECOND HALF OF THE CASE re-asserts case 11's property through this
    --     same row: once bound, a revocation must still not move it. A coalesce
    --     that bound late but also re-attributed would pass the first half.
    -- ==================================================================
    perform pg_temp.become(v_admin);
    v_org5 := public.create_organisation('Larkmead School', 'billing@larkmead.test');
    perform public.sync_organisation_subscription(v_org5, 'ppf-005', 1, 0, 'org', null);
    perform public.credit_organisation_flow_pack(v_org5, 100, now() + interval '365 days');
    v_tok := public.create_organisation_invitation(v_org5, 'member'::public.organisation_role, now() + interval '7 days', 1);
    perform pg_temp.become(v_j); perform public.accept_organisation_invitation(v_tok);
    perform pg_temp.become(v_admin);

    --     One delivery BEFORE the seat lands. The row is created unattributed, and
    --     that is correct: at this instant nobody is funding them.
    perform public._flow_debit(v_j, 1 * c_gb);
    select f.organisation_id into v_orgid from public.flow_usage_period f
     where f.account_id = v_j and f.period_start = c_period;
    assert v_orgid is null,
        '12: precondition -- a delivery with no seat should attribute to nobody, got ' || v_orgid;

    --     The seat arrives, then they shoot a gala.
    select l.id into v_lic from public.licence l
     where l.organisation_id = v_org5 and l.product = 'photographer' and l.assignee_id is null limit 1;
    assert v_lic is not null, '12: precondition -- the Organisation should hold its one seat spare';
    perform public.assign_licence(v_lic, v_j);
    perform public._flow_debit(v_j, 800 * c_gb);

    --     THE ROW IS NOW THE SCHOOL'S. Remove the coalesce from _flow_debit's
    --     do-update set and this is the line that fails.
    select f.organisation_id, f.exhausted_at into v_orgid, v_exA
      from public.flow_usage_period f
     where f.account_id = v_j and f.period_start = c_period;
    assert v_orgid = v_org5,
        '12: a period first debited before the seat arrived stayed attributed to nobody, so the '
        || 'school funds a seat whose spending it can neither see nor stop';

    --     AND THE SCHOOL CAN SEE IT. Both surfaces, because both read the stamp.
    select d.org_consumed_gb, d.photographers_over_bundle
      into v_avail, v_int
      from public.get_organisation_dashboard(v_org5) d;
    assert v_avail = 801,
        '12: the dashboard reports ' || v_avail || ' GB against 801 GB actually delivered';
    assert v_int = 1,
        '12: the dashboard counts ' || v_int || ' photographers over bundle, and one is';

    select r.flow_consumed_gb, r.flow_state into v_avail, v_state
      from public.list_organisation_member_rows(v_org5) r where r.account_id = v_j;
    assert v_avail = 801,
        '12: the member row reports ' || v_avail || ' GB against 801 GB actually delivered';
    assert v_state in ('grace', 'paused'),
        '12: a photographer 501 GB past bundle-plus-pack reads ' || coalesce(v_state, '<null>');

    --     AND THE SCHOOL CAN ACTUALLY STOP THEM. exhausted_at is written by the
    --     reconcile and by nothing else, so this assertion is the whole difference
    --     between metering somebody and only watching them.
    assert v_exA is not null,
        '12: nothing stamped exhaustion, so the ladder never ran and no publish can ever be refused';

    --     THE STAMP THE RECONCILE JUST WROTE, AGED PAST THE GRACE WINDOW, because the
    --     test cannot wait a day for it. It subtracts from the stamp rather than
    --     writing an absolute instant, and that is the whole difference between this
    --     assertion meaning something and meaning nothing: an absolute write
    --     MANUFACTURES the exhaustion the line below reads, so it passed even with the
    --     coalesce removed and the ladder never run at all -- measured, with case 12's
    --     earlier assertions neutralised, sailing past this line to die at the freeze
    --     assertion below. Aged this way, a row the reconcile never reached carries
    --     NULL, nothing is subtracted from it, and _flow_admits_publish admits.
    update public.flow_usage_period
       set exhausted_at = exhausted_at - public._organisation_flow_grace_window() - interval '1 day'
     where account_id = v_j and period_start = c_period;
    assert not public._flow_admits_publish(v_j),
        '12: the grace window has run out and publishing is still admitted, so the pause is not real';

    --     AND ONCE BOUND IT IS BOUND. Case 11's property, re-asserted on a row that
    --     arrived at its stamp the other way round.
    perform public.revoke_licence(v_lic);
    assert public._flow_pool_for_publisher(v_j) is null,
        '12: precondition -- the seat was not actually released';
    perform public._flow_debit(v_j, 1);
    select f.organisation_id into v_orgid from public.flow_usage_period f
     where f.account_id = v_j and f.period_start = c_period;
    assert v_orgid = v_org5,
        '12: a late-bound stamp was not frozen like any other, so a revocation moved it after all';

    --     AND NOT EVEN ANOTHER ORGANISATION CAN TAKE IT. Every fixture in this file
    --     moves the pool one way only -- NULL to an Organisation, or an Organisation
    --     to NULL -- and on that traffic coalesce(existing, excluded) and
    --     coalesce(excluded, existing) return the same answer. Swap those two
    --     arguments in _flow_debit's do-update set and "a non-null stamp is frozen
    --     forever" is inverted outright; until this fixture was written all 51 files
    --     in the suite passed with it inverted, which is how far the guard on the
    --     coalesce actually reached. The move that separates them is a photographer
    --     changing employers mid-month, and 0119's one-assigned-seat index makes
    --     revoke-then-assign the only way that can happen.
    --
    --     Larkmead handed the seat back one statement ago, so a second Organisation
    --     seating them now IS that move. Larkmead funded all 801 GB and Larkmead's
    --     pack is what paid for it, so the row must stay Larkmead's: otherwise the
    --     Organisation that paid has its drawdown refunded and the Organisation that
    --     funded nothing inherits the bill -- both faults of the write-once rule at
    --     once, in the one direction nothing else here looks at.
    perform pg_temp.become(v_admin);
    v_org8 := public.create_organisation('Wexley School', 'billing@wexley.test');
    perform public.sync_organisation_subscription(v_org8, 'ppf-008', 1, 0, 'org', null);
    v_tok := public.create_organisation_invitation(v_org8, 'member'::public.organisation_role, now() + interval '7 days', 1);
    perform pg_temp.become(v_j); perform public.accept_organisation_invitation(v_tok);
    perform pg_temp.become(v_admin);
    select l.id into v_lic from public.licence l
     where l.organisation_id = v_org8 and l.product = 'photographer' and l.assignee_id is null limit 1;
    assert v_lic is not null, '12: precondition -- the second Organisation should hold its one seat spare';
    perform public.assign_licence(v_lic, v_j);
    assert public._flow_pool_for_publisher(v_j) = v_org8,
        '12: precondition -- the second Organisation''s seat did not become the live pool';

    perform public._flow_debit(v_j, 1);
    select f.organisation_id into v_orgid from public.flow_usage_period f
     where f.account_id = v_j and f.period_start = c_period;
    --     One assertion and not two: _organisation_flow_pack_available scopes the
    --     drawdown by this same column, so a second assertion that the new
    --     Organisation was charged nothing could never be the first to fail while
    --     this one holds. The money is what this line is about. The 601 GB it names
    --     is the DRAWDOWN, consumed less bundle -- not the 501 GB past bundle-plus-
    --     pack that this case's grace assertions turn on.
    assert v_orgid = v_org5,
        '12: a delivery under a SECOND Organisation''s seat moved a period the first '
        || 'one funded, so the Organisation that paid has its drawdown refunded and the '
        || 'Organisation that funded nothing is billed for 601 GB of somebody else''s month';

    -- ==================================================================
    -- 13. THE ALLOWANCE A PERIOD CARRIES MAY RISE AND MAY NEVER FALL
    --     (2026-08-12). One fixture, both directions, because the rule is only
    --     meaningful as a pair.
    --
    --     WHY A RULE WAS NEEDED AT ALL. The amendment froze WHO FUNDS a month but
    --     left HOW MUCH ALLOWANCE it had recomputed live from current seats. A
    --     frozen payer beside a moving allowance disagree the instant a seat
    --     changes: one byte delivered after a seat went back re-billed the school
    --     for the whole month, because the row kept the school's stamp while its
    --     bundle fell to what the person's remaining licences carried. Measured
    --     before the fix: a 500 GB pack fell to 350 GB from a single byte -- 150 GB
    --     the school had already bought as a seat, taken a second time.
    --
    --     FREEZING THE ALLOWANCE TOO would be the opposite failure and a worse one:
    --     this photographer's trial has lapsed, so a bundle frozen at their first
    --     debit is frozen at ZERO and a seat granted afterwards could not raise it.
    --     Cases 8 and 9 already fail under that reading; the first half here says
    --     so in the shape the money bug arrives in.
    --
    --     THE PHOTOGRAPHER'S SIGNUP TRIAL IS LAPSED ON PURPOSE. With the trial open
    --     the live bundle is 200 with or without a seat, and every assertion below
    --     passes under every rule. That is exactly why case 11 does not catch this.
    -- ==================================================================
    perform pg_temp.become(v_admin);
    v_org6 := public.create_organisation('Marlow School', 'billing@marlow.test');
    perform public.sync_organisation_subscription(v_org6, 'ppf-006', 1, 0, 'org', null);
    perform public.credit_organisation_flow_pack(v_org6, 500, now() + interval '365 days');
    v_tok := public.create_organisation_invitation(v_org6, 'member'::public.organisation_role, now() + interval '7 days', 1);
    perform pg_temp.become(v_k); perform public.accept_organisation_invitation(v_tok);
    perform pg_temp.become(v_admin);

    update public.licence set created_at = now() - interval '400 days'
     where owner_id = v_k and kind = 'free_personal' and product = 'photographer';
    assert public._flow_bundled_gb(v_k, c_period) = 0,
        '13: precondition -- the signup trial was supposed to be lapsed, bundle is '
        || public._flow_bundled_gb(v_k, c_period);

    --     A row that exists BEFORE the seat, carrying an allowance of nothing.
    perform public._flow_debit(v_k, 10 * c_gb);
    select f.bundled_gb into v_gb from public.flow_usage_period f
     where f.account_id = v_k and f.period_start = c_period;
    assert v_gb = 0,
        '13: precondition -- an account with no licence at all should carry no bundle, got ' || v_gb;

    --     THE RISE. A seat granted part-way through the month raises the allowance
    --     of the month in progress. Freezing bundled_gb in EITHER writer alone is
    --     not observable HERE and this assertion will not catch it -- a delivery
    --     runs both writers in turn, so whichever one still raises re-delivers the
    --     rise before this line reads it. That is a limit of THIS assertion and not
    --     of the suite: freezing the reconcile-side writer alone turns case 8 red
    --     ("the reconcile did not recompute the bundle from CURRENT licences, got
    --     200.00"), because case 8 calls the reconcile DIRECTLY with no debit behind
    --     it and so has no second writer to cover for it (measured: 50 passed, 1
    --     failed). Freezing the _flow_debit-side writer alone turns nothing red
    --     anywhere. Freeze BOTH and this line reads 0 instead of 200 (measured),
    --     which is what a lapsed trial plus a mid-month seat comes to under the
    --     rejected "freeze at first debit" rule -- and case 8 turns red first.
    select l.id into v_lic from public.licence l
     where l.organisation_id = v_org6 and l.product = 'photographer' and l.assignee_id is null limit 1;
    perform public.assign_licence(v_lic, v_k);
    perform public._flow_debit(v_k, 140 * c_gb);
    select f.bundled_gb into v_gb from public.flow_usage_period f
     where f.account_id = v_k and f.period_start = c_period;
    assert v_gb = 200,
        '13: a seat granted mid-month did not raise the allowance of the month in progress, got '
        || v_gb || ' -- a photographer who legitimately gains a seat is metered against nothing';

    --     THE FALL, WHICH MUST NOT HAPPEN. The seat goes back and the account's
    --     live bundle really is zero again -- and the month it already funded keeps
    --     its 200 GB. Recompute the allowance live and this is the line that fails.
    perform public.revoke_licence(v_lic);
    assert public._flow_bundled_gb(v_k, c_period) = 0,
        '13: precondition -- handing the seat back should drop the LIVE bundle to zero, got '
        || public._flow_bundled_gb(v_k, c_period);
    perform public._flow_debit(v_k, 1);
    select f.bundled_gb, f.organisation_id into v_gb, v_orgid from public.flow_usage_period f
     where f.account_id = v_k and f.period_start = c_period;
    assert v_gb = 200,
        '13: one byte after the seat went back reduced the allowance of a month the Organisation '
        || 'had already funded, from 200 to ' || v_gb;
    assert v_orgid = v_org6,
        '13: precondition -- the period should still name the Organisation that funded it';

    --     AND THAT IS THE MONEY. 150 GB inside a seat's 200 GB draws no pack at
    --     all, before or after the revocation.
    select coalesce(sum(greatest(f.consumed_gb - f.bundled_gb, 0)), 0) into v_gb
      from public.flow_usage_period f
     where f.organisation_id = v_org6 and f.period_start = c_period;
    assert v_gb = 0,
        '13: the Organisation was charged ' || v_gb || ' GB of prepaid pack for spending it had '
        || 'already bought as a seat';
    v_avail := public._organisation_flow_pack_available(v_org6, (c_period + interval '1 month')::date);
    assert v_avail = 500,
        '13: the prepaid pack fell to ' || v_avail || ' GB from a single byte delivered after a revocation';
    select d.photographers_over_bundle into v_int
      from public.get_organisation_dashboard(v_org6) d;
    assert v_int = 0,
        '13: the dashboard reports ' || v_int || ' photographers over bundle, and none is';

    -- ==================================================================
    -- 14. THE FLOOR HOLDS ON BOTH WRITERS OF bundled_gb, NOT ONLY ON _flow_debit'S.
    --
    --     _organisation_flow_reconcile_exhaustion is the SECOND writer of the
    --     column -- its UPDATE sets bundled_gb = d.bundle outright -- so a floor
    --     applied only in _flow_debit is undone the moment the reconcile runs.
    --
    --     CASE 13 CANNOT CATCH THAT, and that is why this case exists. There, 150
    --     GB against a floor of 200 leaves the row inside its bundle with no
    --     stamps, so _flow_debit's guard SKIPS the reconcile and the second writer
    --     never runs. Both routes below reach it anyway:
    --
    --       14a  the row is already OVER its bundle when the seat goes back, so the
    --            guard's CONSUMPTION arm fires -- 250 GB against a floor of 200, and
    --            the floor is what keeps it firing after the seat is gone. An
    --            overflow stamp is standing too, but it is redundant here: strip both
    --            stamp arms out of the guard and 14a still holds (measured). This is
    --            the delivery path, not an exotic one;
    --       14b  credit_organisation_flow_pack, the other caller, which invokes the
    --            reconcile with no guard at all.
    --
    --     Measured with the floor removed from the reconcile alone: 14a charged the
    --     school 250 GB instead of 50, and 14b charged it 150 GB instead of nothing.
    -- ==================================================================
    perform pg_temp.become(v_admin);
    v_org7 := public.create_organisation('Denby School', 'billing@denby.test');
    perform public.sync_organisation_subscription(v_org7, 'ppf-007', 2, 0, 'org', null);
    perform public.credit_organisation_flow_pack(v_org7, 500, now() + interval '365 days');
    v_tok := public.create_organisation_invitation(v_org7, 'member'::public.organisation_role, now() + interval '7 days', 1);
    perform pg_temp.become(v_l); perform public.accept_organisation_invitation(v_tok);
    perform pg_temp.become(v_admin);
    v_tok := public.create_organisation_invitation(v_org7, 'member'::public.organisation_role, now() + interval '7 days', 1);
    perform pg_temp.become(v_m); perform public.accept_organisation_invitation(v_tok);
    perform pg_temp.become(v_admin);
    update public.licence set created_at = now() - interval '400 days'
     where owner_id in (v_l, v_m) and kind = 'free_personal' and product = 'photographer';

    --     14a -- the delivery path, with the guard fired by a standing overflow stamp.
    --     Denby's two seats are minted by one generate_series inside a transaction with
    --     a frozen now(), so their created_at values are IDENTICAL and `limit 1` alone
    --     returns whichever the planner hands back. Both are unspent at this point so it
    --     did not matter until 2026-08-12; under the seat rule 14b's answers turn on
    --     which seat 14a took, so both halves pin it.
    select l.id into v_lic from public.licence l
     where l.organisation_id = v_org7 and l.product = 'photographer' and l.assignee_id is null
     order by l.created_at, l.id limit 1;
    perform public.assign_licence(v_lic, v_l);
    perform public._flow_debit(v_l, 250 * c_gb);
    select f.overflow_started_at into v_ovE from public.flow_usage_period f
     where f.account_id = v_l and f.period_start = c_period;
    assert v_ovE is not null,
        '14a: precondition -- 250 GB against a 200 GB bundle should have stamped the crossing';
    perform public.revoke_licence(v_lic);
    perform public._flow_debit(v_l, 1);
    select f.bundled_gb into v_gb from public.flow_usage_period f
     where f.account_id = v_l and f.period_start = c_period;
    assert v_gb = 200,
        '14a: the reconcile lowered the allowance back to the departed seat''s worth, to ' || v_gb;
    select coalesce(sum(greatest(f.consumed_gb - f.bundled_gb, 0)), 0) into v_gb
      from public.flow_usage_period f
     where f.organisation_id = v_org7 and f.period_start = c_period and f.account_id = v_l;
    assert v_gb = 50,
        '14a: the Organisation''s drawdown for this photographer is ' || v_gb
        || ' GB, and only 50 GB of it was ever over their seat''s allowance';

    --     14b -- the billing path. A top-up must not quietly re-bill the month it
    --     is topping up.
    --     THE OTHER SEAT, chosen by the one property that distinguishes them: it has
    --     funded nobody this month. 14a's seat has already granted its 200 GB to v_l and
    --     under the seat rule would fund v_m NOTHING -- which is correct behaviour and
    --     the wrong fixture for a case about whether a TOP-UP re-bills a month.
    select l.id into v_lic from public.licence l
     where l.organisation_id = v_org7 and l.product = 'photographer' and l.assignee_id is null
       and not exists (select 1 from public.flow_usage_period f
                        where f.funding_licence_id = l.id and f.period_start = c_period)
     order by l.created_at, l.id limit 1;
    assert v_lic is not null,
        '14b: precondition -- Denby should hold a second seat nobody has drawn on this month';
    perform public.assign_licence(v_lic, v_m);
    perform public._flow_debit(v_m, 150 * c_gb);
    perform public.revoke_licence(v_lic);
    perform public.credit_organisation_flow_pack(v_org7, 100, now() + interval '365 days');
    select f.bundled_gb into v_gb from public.flow_usage_period f
     where f.account_id = v_m and f.period_start = c_period;
    assert v_gb = 200,
        '14b: buying a pack lowered an attributed photographer''s recorded allowance to ' || v_gb;
    select coalesce(sum(greatest(f.consumed_gb - f.bundled_gb, 0)), 0) into v_gb
      from public.flow_usage_period f
     where f.organisation_id = v_org7 and f.period_start = c_period and f.account_id = v_m;
    assert v_gb = 0,
        '14b: buying a pack charged ' || v_gb || ' GB of it against spending already covered by a seat';

    -- ==================================================================
    -- 15. A SEAT FUNDS 200 GB PER CALENDAR MONTH, IN TOTAL, HOWEVER MANY ACCOUNTS
    --     HOLD IT (founder decision 2026-08-12, the second correction of that day;
    --     ADR-0055 section 2.3).
    --
    --     THE MEASURED FIXTURE, ASSERTED. One organisation seat, passed to three
    --     photographers inside one calendar month, each of whom publishes 250 GB --
    --     750 GB delivered. Under the monotonic floor as it stood that morning the
    --     seat funded 200 GB against EACH of the three: 600 GB of allowance off a seat
    --     worth 200, leaving 150 GB of overflow and dropping the school's 500 GB pack
    --     to 350. Under this rule the seat funds 200 GB once, the drawdown is 550 GB,
    --     and a 500 GB pack cannot cover it.
    --
    --     550 IS NOT THE OLD BUG RETURNING, and the difference is the whole property.
    --     The re-charging bug the floor replaced also billed this fixture at 550 -- by
    --     TAKING HOLDER ONE'S GRANTED 200 GB BACK. Here holder one keeps their 200 GB
    --     permanently for the month and holders two and three are simply never granted
    --     anything to lose. Same figure, opposite mechanism, and the last assertions in
    --     this case are what tell them apart.
    --
    --     EVERY SIGNUP TRIAL IS LAPSED. With one open, its holder reads 200 GB from the
    --     trial whatever the seat has left (case 17), and nothing here would move.
    -- ==================================================================
    perform pg_temp.become(v_admin);
    v_org9 := public.create_organisation('Padstow School', 'billing@padstow.test');
    perform public.sync_organisation_subscription(v_org9, 'ppf-009', 1, 0, 'org', null);
    perform public.credit_organisation_flow_pack(v_org9, 500, now() + interval '365 days');
    v_tok := public.create_organisation_invitation(v_org9, 'member'::public.organisation_role, now() + interval '7 days', 1);
    perform pg_temp.become(v_p); perform public.accept_organisation_invitation(v_tok);
    perform pg_temp.become(v_admin);
    v_tok := public.create_organisation_invitation(v_org9, 'member'::public.organisation_role, now() + interval '7 days', 1);
    perform pg_temp.become(v_q); perform public.accept_organisation_invitation(v_tok);
    perform pg_temp.become(v_admin);
    v_tok := public.create_organisation_invitation(v_org9, 'member'::public.organisation_role, now() + interval '7 days', 1);
    perform pg_temp.become(v_r); perform public.accept_organisation_invitation(v_tok);
    perform pg_temp.become(v_admin);
    update public.licence set created_at = now() - interval '400 days'
     where owner_id in (v_p, v_q, v_r) and kind = 'free_personal' and product = 'photographer';

    select l.id into v_seat from public.licence l
     where l.organisation_id = v_org9 and l.product = 'photographer' and l.assignee_id is null
     order by l.created_at, l.id limit 1;
    assert v_seat is not null, '15: precondition -- the Organisation should hold its one seat spare';

    --     HOLDER ONE takes the whole of the seat's month.
    perform public.assign_licence(v_seat, v_p);
    perform public._flow_debit(v_p, 250 * c_gb);

    --     HOLDER TWO inherits the REMAINDER, which is nothing.
    perform public.revoke_licence(v_seat);
    perform public.assign_licence(v_seat, v_q);
    assert public._flow_bundled_gb(v_q, c_period) = 0,
        '15: the seat re-funded its second holder ' || public._flow_bundled_gb(v_q, c_period)
        || ' GB; a licence funds 200 GB per month in total, however many accounts hold it';
    perform public._flow_debit(v_q, 250 * c_gb);

    --     HOLDER THREE, the same.
    perform public.revoke_licence(v_seat);
    perform public.assign_licence(v_seat, v_r);
    assert public._flow_bundled_gb(v_r, c_period) = 0,
        '15: the seat re-funded its third holder ' || public._flow_bundled_gb(v_r, c_period) || ' GB';
    perform public._flow_debit(v_r, 250 * c_gb);

    --     THE THREE ROWS, AND THE ONE GRANT BEHIND THEM.
    select f.bundled_gb, f.funding_licence_id, f.organisation_id into v_gb, v_fund, v_orgid
      from public.flow_usage_period f where f.account_id = v_p and f.period_start = c_period;
    assert v_gb = 200, '15: the first holder was not funded by the seat, got ' || v_gb;
    assert v_fund = v_seat, '15: the first holder''s period did not record the seat that funded it';
    assert v_orgid = v_org9, '15: the first holder''s period was not attributed to the Organisation';

    select f.bundled_gb, f.funding_licence_id, f.organisation_id into v_gb, v_fund, v_orgid
      from public.flow_usage_period f where f.account_id = v_q and f.period_start = c_period;
    assert v_gb = 0, '15: the second holder was funded ' || v_gb || ' GB off a seat with nothing left';
    assert v_fund is null, '15: a grant of nothing recorded a funding licence';
    assert v_orgid = v_org9,
        '15: the second holder draws the Organisation''s pack from their first byte and must be '
        || 'attributed to it even though it funded them no bundle';

    select f.bundled_gb, f.funding_licence_id into v_gb, v_fund
      from public.flow_usage_period f where f.account_id = v_r and f.period_start = c_period;
    assert v_gb = 0, '15: the third holder was funded ' || v_gb || ' GB off a seat with nothing left';
    assert v_fund is null, '15: a grant of nothing recorded a funding licence';

    --     200 GB IN TOTAL. This is the sentence, as one number: everything that seat
    --     granted anybody this month, summed. It read 600 before the correction.
    select coalesce(sum(f.bundled_gb), 0) into v_gb
      from public.flow_usage_period f
     where f.funding_licence_id = v_seat and f.period_start = c_period;
    assert v_gb = 200,
        '15: one seat funded ' || v_gb || ' GB across the month; a seat funds 200 GB in total, '
        || 'however many accounts hold it';

    --     AND THAT IS THE MONEY. 750 GB published against 200 GB of funding is 550 GB
    --     drawn from the pack, which a 500 GB pack cannot cover.
    select coalesce(sum(greatest(f.consumed_gb - f.bundled_gb, 0)), 0) into v_gb
      from public.flow_usage_period f
     where f.organisation_id = v_org9 and f.period_start = c_period;
    assert v_gb = 550,
        '15: the Organisation''s drawdown is ' || v_gb || ' GB against 750 GB published on one seat '
        || 'worth 200; 150 is what a seat re-funding every holder produces';
    v_avail := public._organisation_flow_pack_available(v_org9, (c_period + interval '1 month')::date);
    assert v_avail = 0,
        '15: a 500 GB pack survived a 550 GB drawdown with ' || v_avail || ' GB left';
    select d.photographers_over_bundle into v_int
      from public.get_organisation_dashboard(v_org9) d;
    assert v_int = 3,
        '15: the dashboard counts ' || v_int || ' photographers over their bundle, and three are';

    --     AND NOBODY'S RECORDED ALLOWANCE EVER FELL. The seat has moved twice since it
    --     funded the first holder, and the second and third holders published 500 GB
    --     between them on it. The first holder's month is still funded at 200 GB and
    --     still names the Organisation. THIS is what separates the rule from the
    --     re-charging bug that produced the same 550: that bug reached it by taking
    --     this number back.
    select f.bundled_gb, f.organisation_id, f.funding_licence_id into v_gb, v_orgid, v_fund
      from public.flow_usage_period f where f.account_id = v_p and f.period_start = c_period;
    assert v_gb = 200,
        '15: a later holder''s publishing took back an allowance the first holder had already '
        || 'been granted, leaving ' || v_gb;
    assert v_orgid = v_org9,
        '15: the first holder''s attribution moved when the seat did';
    assert v_fund = v_seat,
        '15: the first holder''s funding licence was rewritten when the seat moved on';

    -- ==================================================================
    -- 16. A SEAT REVOKED AND RE-ASSIGNED TO THE SAME PERSON INSIDE ONE MONTH DOES NOT
    --     RE-FUND, AND NEEDS NO SPECIAL CASE TO SAY SO.
    --
    --     _flow_bundle_grant counts what a licence has granted to OTHER accounts, so
    --     coming back to a holder who already has that grant changes nothing: the same
    --     200 GB is offered to the same person, on the same row, and the monotonic floor
    --     makes it true a second time over. NO REVOCATION EVENT IS RECORDED ANYWHERE and
    --     nothing has to remember that this seat already funded this person; that
    --     ABSENCE is what keeps the rule inside one accumulator.
    --
    --     WHAT MAKES THIS CASE ABLE TO FAIL, stated rather than assumed. The first half
    --     -- the same person's own bundle after the round trip -- is protected TWICE, by
    --     the exclusion of their own row and by the monotonic floor, so on its own it
    --     cannot tell those two apart. The second half can: after the round trip the
    --     seat must still have NOTHING left for anybody else. Make the grant ignore
    --     prior grants and the last assertion reads 200 instead of 0.
    -- ==================================================================
    perform pg_temp.become(v_admin);
    v_org10 := public.create_organisation('Quarry Hill School', 'billing@quarryhill.test');
    perform public.sync_organisation_subscription(v_org10, 'ppf-010', 1, 0, 'org', null);
    v_tok := public.create_organisation_invitation(v_org10, 'member'::public.organisation_role, now() + interval '7 days', 1);
    perform pg_temp.become(v_s); perform public.accept_organisation_invitation(v_tok);
    perform pg_temp.become(v_admin);
    v_tok := public.create_organisation_invitation(v_org10, 'member'::public.organisation_role, now() + interval '7 days', 1);
    perform pg_temp.become(v_t); perform public.accept_organisation_invitation(v_tok);
    perform pg_temp.become(v_admin);
    update public.licence set created_at = now() - interval '400 days'
     where owner_id in (v_s, v_t) and kind = 'free_personal' and product = 'photographer';

    select l.id into v_seat from public.licence l
     where l.organisation_id = v_org10 and l.product = 'photographer' and l.assignee_id is null
     order by l.created_at, l.id limit 1;
    perform public.assign_licence(v_seat, v_s);
    perform public._flow_debit(v_s, 250 * c_gb);

    --     THE ROUND TRIP: out and straight back to the same person.
    perform public.revoke_licence(v_seat);
    perform public.assign_licence(v_seat, v_s);
    assert public._flow_bundled_gb(v_s, c_period) = 200,
        '16: coming back to the holder who already has this seat''s grant offered them '
        || public._flow_bundled_gb(v_s, c_period) || ' GB rather than the 200 they already hold';
    perform public._flow_debit(v_s, 1);

    select f.bundled_gb, f.funding_licence_id into v_gb, v_fund
      from public.flow_usage_period f where f.account_id = v_s and f.period_start = c_period;
    assert v_gb = 200,
        '16: a revoke-and-re-assign to the SAME person funded them a second time, to ' || v_gb;
    assert v_fund = v_seat,
        '16: the round trip rewrote which licence funded the month';
    select coalesce(sum(f.bundled_gb), 0) into v_gb
      from public.flow_usage_period f
     where f.funding_licence_id = v_seat and f.period_start = c_period;
    assert v_gb = 200,
        '16: the seat has granted ' || v_gb || ' GB this month after a round trip through one person';

    --     AND IT PUT NOTHING BACK. The seat is spent, and a genuinely new holder gets
    --     the same nothing they would have got without the round trip. This is the
    --     assertion that can fail.
    perform public.revoke_licence(v_seat);
    perform public.assign_licence(v_seat, v_t);
    assert public._flow_bundled_gb(v_t, c_period) = 0,
        '16: a round trip through the previous holder replenished the seat, funding a new holder '
        || public._flow_bundled_gb(v_t, c_period) || ' GB out of a month already spent';

    -- ==================================================================
    -- 17. A SPENT SEAT MUST NEVER LEAVE SOMEBODY WORSE OFF THAN NO SEAT AT ALL, AND A
    --     FRESH SEAT MUST NOT HIDE BEHIND AN OPEN TRIAL.
    --
    --     Both halves are the same line: the bundle is a MAXIMUM over the licences
    --     applicable to an account, not a strict "paid seat wins outright, else the
    --     trial" ladder, and its tie-break goes to the PAID licence.
    --
    --     FIRST HALF. A photographer whose signup trial is open has 200 GB with NO SEAT.
    --     Under a strict ladder, handing them a seat whose month is already spent drops
    --     them to nothing -- a seat that makes its holder poorer. Under a maximum they
    --     keep the trial's 200.
    --
    --     SECOND HALF, AND IT IS MONEY RATHER THAN TASTE. With a FRESH seat and an open
    --     trial both worth 200 the two arms tie, and in the beta -- where create_account
    --     mints every account a trial -- that tie is the COMMON case. Bind it to the
    --     trial and the seat is left looking unspent, free to fund a second holder a
    --     full 200 GB in the same month. The last assertion here is that leak, asserted
    --     as a quantity.
    -- ==================================================================
    perform pg_temp.become(v_admin);
    v_org11 := public.create_organisation('Ravensworth School', 'billing@ravensworth.test');
    perform public.sync_organisation_subscription(v_org11, 'ppf-011', 2, 0, 'org', null);
    v_tok := public.create_organisation_invitation(v_org11, 'member'::public.organisation_role, now() + interval '7 days', 1);
    perform pg_temp.become(v_u); perform public.accept_organisation_invitation(v_tok);
    perform pg_temp.become(v_admin);
    v_tok := public.create_organisation_invitation(v_org11, 'member'::public.organisation_role, now() + interval '7 days', 1);
    perform pg_temp.become(v_v); perform public.accept_organisation_invitation(v_tok);
    perform pg_temp.become(v_admin);
    v_tok := public.create_organisation_invitation(v_org11, 'member'::public.organisation_role, now() + interval '7 days', 1);
    perform pg_temp.become(v_w); perform public.accept_organisation_invitation(v_tok);
    perform pg_temp.become(v_admin);
    v_tok := public.create_organisation_invitation(v_org11, 'member'::public.organisation_role, now() + interval '7 days', 1);
    perform pg_temp.become(v_x); perform public.accept_organisation_invitation(v_tok);
    perform pg_temp.become(v_admin);

    --     u and x have lapsed trials; v and w keep theirs OPEN, which is the whole case.
    update public.licence set created_at = now() - interval '400 days'
     where owner_id in (v_u, v_x) and kind = 'free_personal' and product = 'photographer';

    select l.id into v_seat from public.licence l
     where l.organisation_id = v_org11 and l.product = 'photographer' and l.assignee_id is null
     order by l.created_at, l.id limit 1;
    perform public.assign_licence(v_seat, v_u);
    perform public._flow_debit(v_u, 250 * c_gb);

    --     FIRST HALF: the spent seat passes to somebody whose trial is still running.
    perform public.revoke_licence(v_seat);
    perform public.assign_licence(v_seat, v_v);
    assert public._flow_bundled_gb(v_v, c_period) = 200,
        '17: a seat with nothing left dropped its new holder to '
        || public._flow_bundled_gb(v_v, c_period) || ' GB, below the 200 their own open signup '
        || 'trial gives them with no seat at all';
    perform public._flow_debit(v_v, 50 * c_gb);
    select f.bundled_gb, f.funding_licence_id into v_gb, v_fund
      from public.flow_usage_period f where f.account_id = v_v and f.period_start = c_period;
    assert v_gb = 200, '17: the row recorded ' || v_gb || ' GB for a holder whose trial is open';
    assert v_fund is not null and v_fund <> v_seat,
        '17: the allowance was booked against the spent SEAT rather than the open trial that '
        || 'actually funded it, which would let the seat''s 200 GB be granted twice';
    assert exists (select 1 from public.licence l
                    where l.id = v_fund and l.kind = 'free_personal' and l.owner_id = v_v),
        '17: the funding licence is not this account''s own signup trial';

    --     SECOND HALF: a FRESH seat beside an open trial, both worth 200. The tie must
    --     go to the seat.
    select l.id into v_seat2 from public.licence l
     where l.organisation_id = v_org11 and l.product = 'photographer' and l.assignee_id is null
       and not exists (select 1 from public.flow_usage_period f
                        where f.funding_licence_id = l.id and f.period_start = c_period)
     order by l.created_at, l.id limit 1;
    assert v_seat2 is not null,
        '17: precondition -- the Organisation should hold a second seat nobody has drawn on';
    perform public.assign_licence(v_seat2, v_w);
    perform public._flow_debit(v_w, 10 * c_gb);
    select f.bundled_gb, f.funding_licence_id into v_gb, v_fund
      from public.flow_usage_period f where f.account_id = v_w and f.period_start = c_period;
    assert v_gb = 200, '17: a fresh seat funded its holder ' || v_gb || ' GB';
    assert v_fund = v_seat2,
        '17: with a fresh seat and an open trial both worth 200 the grant was booked against the '
        || 'TRIAL, leaving the seat looking unspent';

    --     AND THAT TIE-BREAK IS WORTH 200 GB. The seat has now funded somebody, so it
    --     has nothing for a second holder. Bind the tie to the trial instead and this
    --     reads 200.
    perform public.revoke_licence(v_seat2);
    perform public.assign_licence(v_seat2, v_x);
    assert public._flow_bundled_gb(v_x, c_period) = 0,
        '17: a seat that already funded a holder whose trial was open funded a second holder '
        || public._flow_bundled_gb(v_x, c_period) || ' GB';

    -- ==================================================================
    -- 18. THE FUNDING LICENCE IS RECORDED BY BOTH WRITERS OF bundled_gb, NOT ONLY BY
    --     _flow_debit'S.
    --
    --     This is case 14's lesson, one column across.
    --     _organisation_flow_reconcile_exhaustion is the SECOND writer of the allowance
    --     -- its UPDATE sets bundled_gb outright -- so a raise that lands THERE and does
    --     not carry the label leaves the licence that funded it looking unspent, free to
    --     grant a second full 200 GB in the same month. The route to that writer with no
    --     delivery behind it is credit_organisation_flow_pack, which calls the reconcile
    --     unconditionally.
    --
    --     Strip funding_licence_id = d.grant_licence_id out of the reconcile's UPDATE
    --     and the last assertion here reads 200.
    -- ==================================================================
    perform pg_temp.become(v_admin);
    v_org12 := public.create_organisation('Selbourne School', 'billing@selbourne.test');
    perform public.sync_organisation_subscription(v_org12, 'ppf-012', 2, 0, 'org', null);
    perform public.credit_organisation_flow_pack(v_org12, 100, now() + interval '365 days');
    v_tok := public.create_organisation_invitation(v_org12, 'member'::public.organisation_role, now() + interval '7 days', 1);
    perform pg_temp.become(v_y); perform public.accept_organisation_invitation(v_tok);
    perform pg_temp.become(v_admin);
    v_tok := public.create_organisation_invitation(v_org12, 'member'::public.organisation_role, now() + interval '7 days', 1);
    perform pg_temp.become(v_z); perform public.accept_organisation_invitation(v_tok);
    perform pg_temp.become(v_admin);
    v_tok := public.create_organisation_invitation(v_org12, 'member'::public.organisation_role, now() + interval '7 days', 1);
    perform pg_temp.become(v_aa); perform public.accept_organisation_invitation(v_tok);
    perform pg_temp.become(v_admin);
    update public.licence set created_at = now() - interval '400 days'
     where owner_id in (v_y, v_z, v_aa) and kind = 'free_personal' and product = 'photographer';

    --     The first seat is spent by y, then handed to z, who publishes against nothing.
    select l.id into v_seat from public.licence l
     where l.organisation_id = v_org12 and l.product = 'photographer' and l.assignee_id is null
     order by l.created_at, l.id limit 1;
    perform public.assign_licence(v_seat, v_y);
    perform public._flow_debit(v_y, 250 * c_gb);
    perform public.revoke_licence(v_seat);
    perform public.assign_licence(v_seat, v_z);
    perform public._flow_debit(v_z, 100 * c_gb);
    select f.bundled_gb, f.funding_licence_id into v_gb, v_fund
      from public.flow_usage_period f where f.account_id = v_z and f.period_start = c_period;
    assert v_gb = 0 and v_fund is null,
        '18: precondition -- the second holder of a spent seat should carry no allowance and no '
        || 'funder, got ' || v_gb || ' GB';

    --     Now a FRESH seat, and NO delivery afterwards -- so the only writer that can
    --     see it is the reconcile, reached through a pack top-up.
    perform public.revoke_licence(v_seat);
    select l.id into v_seat2 from public.licence l
     where l.organisation_id = v_org12 and l.product = 'photographer' and l.assignee_id is null
       and not exists (select 1 from public.flow_usage_period f
                        where f.funding_licence_id = l.id and f.period_start = c_period)
     order by l.created_at, l.id limit 1;
    assert v_seat2 is not null,
        '18: precondition -- Selbourne should hold a seat nobody has drawn on this month';
    perform public.assign_licence(v_seat2, v_z);
    perform public.credit_organisation_flow_pack(v_org12, 50, now() + interval '365 days');

    select f.bundled_gb, f.funding_licence_id into v_gb, v_fund
      from public.flow_usage_period f where f.account_id = v_z and f.period_start = c_period;
    assert v_gb = 200,
        '18: the reconcile did not raise the allowance to what the new seat can still grant, got ' || v_gb;
    assert v_fund = v_seat2,
        '18: the reconcile raised an allowance without recording WHICH licence granted it, so the '
        || 'billing path funds a month off a seat that still looks unspent';

    --     AND THAT IS THE LEAK, ASSERTED AS A QUANTITY. The fresh seat has now funded z,
    --     so it has nothing for a third holder.
    perform public.revoke_licence(v_seat2);
    perform public.assign_licence(v_seat2, v_aa);
    assert public._flow_bundled_gb(v_aa, c_period) = 0,
        '18: a seat whose 200 GB was granted by the RECONCILE rather than by a delivery funded a '
        || 'second holder ' || public._flow_bundled_gb(v_aa, c_period) || ' GB in the same month';

    -- ==================================================================
    -- 19. ATTRIBUTION BINDS AT THE FIRST DEBIT AND NEVER RE-BINDS -- IN BOTH COLUMNS.
    --
    --     Cases 11 and 12 pin organisation_id, in all three directions it can be
    --     pushed: away to NULL, from NULL to somebody, and away to a DIFFERENT
    --     Organisation. This case adds funding_licence_id, which is written on the same
    --     coalesce-freeze and is what makes a licence's remainder a stable quantity
    --     rather than one that can be re-derived away -- the lesson 0120 recorded for
    --     the other column.
    --
    --     AND IT PINS THE ACCEPTED CONSEQUENCE (ADR-0055 section 2.3). One person
    --     holding two seats IN SEQUENCE inside one month does not raise their own
    --     allowance (200 to 200), so the SECOND seat records no grant and stays free to
    --     fund a later holder in full. Two seats hand out 400 GB, which is what the
    --     school paid for, so no seat over-funds; the DISTRIBUTION is odd rather than the
    --     total. It is accepted, and it is asserted here so it cannot change silently:
    --     re-deriving the funder whenever the allowance rises would make the stamp
    --     mutable, which is the class of fault the two corrections of 2026-08-12 exist to
    --     close, and it reaches the same 400 GB anyway.
    --
    --     THIS CASE NAMES ITS SEATS AND THAT IS DELIBERATE, NOT A GAP. It drives
    --     assign_licence, which iOS calls with a licence id, so the seat has to be
    --     resolved here. Until 2026-08-12 the `not exists (...)` filter below was ALSO
    --     the only way anywhere to reach an unspent second seat, because the console's
    --     own picker handed the just-returned spent one straight back out -- so this
    --     case proved the 400 GB against a seat choice production could not make. That
    --     is now _take_spare_seat's documented behaviour, and CASE 23 asserts the same
    --     400 GB through set_organisation_member_licence with no filter at all. Keep
    --     both: 23 is the console's path, 19 is the freeze.
    --
    --     Put funding_licence_id = excluded.funding_licence_id into _flow_debit's
    --     do-update set and the freeze assertion below fails.
    -- ==================================================================
    perform pg_temp.become(v_admin);
    v_org13 := public.create_organisation('Thornleigh School', 'billing@thornleigh.test');
    perform public.sync_organisation_subscription(v_org13, 'ppf-013', 2, 0, 'org', null);
    v_tok := public.create_organisation_invitation(v_org13, 'member'::public.organisation_role, now() + interval '7 days', 1);
    perform pg_temp.become(v_ab); perform public.accept_organisation_invitation(v_tok);
    perform pg_temp.become(v_admin);
    v_tok := public.create_organisation_invitation(v_org13, 'member'::public.organisation_role, now() + interval '7 days', 1);
    perform pg_temp.become(v_ac); perform public.accept_organisation_invitation(v_tok);
    perform pg_temp.become(v_admin);
    update public.licence set created_at = now() - interval '400 days'
     where owner_id in (v_ab, v_ac) and kind = 'free_personal' and product = 'photographer';

    select l.id into v_seat from public.licence l
     where l.organisation_id = v_org13 and l.product = 'photographer' and l.assignee_id is null
     order by l.created_at, l.id limit 1;
    perform public.assign_licence(v_seat, v_ab);
    perform public._flow_debit(v_ab, 250 * c_gb);
    select f.funding_licence_id, f.organisation_id into v_fund, v_orgid
      from public.flow_usage_period f where f.account_id = v_ab and f.period_start = c_period;
    assert v_fund = v_seat,
        '19: precondition -- the first debit did not bind the period to the licence that funded it';
    assert v_orgid = v_org13,
        '19: precondition -- the first debit did not bind the period to the Organisation';

    --     The same person, a SECOND seat, inside the same month. 0119's index makes
    --     revoke-then-assign the only way that can happen.
    perform public.revoke_licence(v_seat);
    select l.id into v_seat2 from public.licence l
     where l.organisation_id = v_org13 and l.product = 'photographer' and l.assignee_id is null
       and not exists (select 1 from public.flow_usage_period f
                        where f.funding_licence_id = l.id and f.period_start = c_period)
     order by l.created_at, l.id limit 1;
    assert v_seat2 is not null, '19: precondition -- Thornleigh should hold a second, unspent seat';
    perform public.assign_licence(v_seat2, v_ab);
    perform public._flow_debit(v_ab, 1);

    select f.bundled_gb, f.funding_licence_id, f.organisation_id into v_gb, v_fund, v_orgid
      from public.flow_usage_period f where f.account_id = v_ab and f.period_start = c_period;
    assert v_gb = 200,
        '19: a second seat inside one month raised one person''s allowance to ' || v_gb
        || '; a maximum over the licences applicable to an account cannot exceed 200';
    assert v_fund = v_seat,
        '19: a later delivery re-bound the period to a DIFFERENT licence, so the first seat looks '
        || 'unspent and can grant its 200 GB a second time';
    assert v_orgid = v_org13,
        '19: a later delivery moved the Organisation stamp';

    --     THE ACCEPTED CONSEQUENCE, pinned. The second seat recorded no grant, so it can
    --     still fund a later holder in full. Two seats, 400 GB, and no seat over-funds.
    select coalesce(sum(f.bundled_gb), 0) into v_gb
      from public.flow_usage_period f
     where f.funding_licence_id = v_seat2 and f.period_start = c_period;
    assert v_gb = 0,
        '19: the second seat recorded ' || v_gb || ' GB of grant on a delivery that raised nobody''s '
        || 'allowance';
    perform public.revoke_licence(v_seat2);
    perform public.assign_licence(v_seat2, v_ac);
    assert public._flow_bundled_gb(v_ac, c_period) = 200,
        '19: a seat that has granted nothing this month funded its first holder '
        || public._flow_bundled_gb(v_ac, c_period) || ' GB';

    -- ==================================================================
    -- 20. THE CONSOLE RESOLVES AN UNRECORDED BUNDLE LIVE, AND IT RESOLVES IT FOR
    --     THIS MONTH.
    --
    --     list_organisation_member_rows falls back to _flow_bundled_gb for a
    --     photographer who has published NOTHING this month, because such a person has
    --     no flow_usage_period row to read a denominator off. Every other assertion in
    --     this file reaches that column through a row that already exists, so the
    --     coalesce short-circuits and the live arm is never exercised: the period
    --     argument passed there could name ANY month and this suite stayed green
    --     (measured 2026-08-12 by pointing it at date_trunc('month', now()) - 1 month,
    --     51 files passing).
    --
    --     It is the live arm that makes the seat rule visible in the console at all. A
    --     seat's remaining share is a per-CALENDAR-MONTH quantity, so the same call
    --     against last month answers 200 GB for somebody who has nothing this month --
    --     the console would tell an administrator that a photographer on a spent seat
    --     has a full allowance, which is the exact fault ADR-0055 section 2.3's
    --     correction of 2026-08-12 exists to make visible.
    --
    --     TWO MEMBERS, NEITHER OF WHOM HAS PUBLISHED, so the assertion cannot pass by
    --     printing a constant: one holding a seat this month's spending has already
    --     taken (0 GB) and one holding a seat nobody has drawn on (200 GB).
    -- ==================================================================
    perform pg_temp.become(v_admin);
    v_org14 := public.create_organisation('Wexford School', 'billing@wexford.test');
    perform public.sync_organisation_subscription(v_org14, 'ppf-014', 2, 0, 'org', null);
    v_tok := public.create_organisation_invitation(v_org14, 'member'::public.organisation_role, now() + interval '7 days', 1);
    perform pg_temp.become(v_ad); perform public.accept_organisation_invitation(v_tok);
    perform pg_temp.become(v_admin);
    v_tok := public.create_organisation_invitation(v_org14, 'member'::public.organisation_role, now() + interval '7 days', 1);
    perform pg_temp.become(v_ae); perform public.accept_organisation_invitation(v_tok);
    perform pg_temp.become(v_admin);
    v_tok := public.create_organisation_invitation(v_org14, 'member'::public.organisation_role, now() + interval '7 days', 1);
    perform pg_temp.become(v_af); perform public.accept_organisation_invitation(v_tok);
    perform pg_temp.become(v_admin);
    --     Every signup trial lapsed, so the seat is the only thing that can fund
    --     anybody and the numbers below are the seat's alone.
    update public.licence set created_at = now() - interval '400 days'
     where owner_id in (v_ad, v_ae, v_af) and kind = 'free_personal' and product = 'photographer';

    select l.id into v_seat from public.licence l
     where l.organisation_id = v_org14 and l.product = 'photographer' and l.assignee_id is null
     order by l.created_at, l.id limit 1;
    perform public.assign_licence(v_seat, v_ad);
    perform public._flow_debit(v_ad, 250 * c_gb);
    --     The seat moves to somebody who has published nothing at all.
    perform public.revoke_licence(v_seat);
    perform public.assign_licence(v_seat, v_ae);
    --     And a second, untouched seat goes to a third member, also silent.
    select l.id into v_seat2 from public.licence l
     where l.organisation_id = v_org14 and l.product = 'photographer' and l.assignee_id is null
       and not exists (select 1 from public.flow_usage_period f
                        where f.funding_licence_id = l.id and f.period_start = c_period)
     order by l.created_at, l.id limit 1;
    assert v_seat2 is not null, '20: precondition -- Wexford should hold a second, unspent seat';
    perform public.assign_licence(v_seat2, v_af);

    assert not exists (select 1 from public.flow_usage_period f
                        where f.account_id in (v_ae, v_af)),
        '20: precondition -- neither member may have a usage period, or the console reads the '
        || 'stored bundle and the live arm this case exists for is never reached';

    select m.flow_bundled_gb into v_gb
      from public.list_organisation_member_rows(v_org14) m
     where m.row_kind = 'member' and m.account_id = v_ae;
    assert v_gb = 0,
        '20: the console printed ' || coalesce(v_gb::text, 'null') || ' GB for the second holder of '
        || 'a seat this month''s spending has already taken; the live answer is ZERO and 200 means '
        || 'the bundle was resolved against some other calendar month';

    select m.flow_bundled_gb into v_gb
      from public.list_organisation_member_rows(v_org14) m
     where m.row_kind = 'member' and m.account_id = v_af;
    assert v_gb = 200,
        '20: the console printed ' || coalesce(v_gb::text, 'null') || ' GB for the holder of a seat '
        || 'nobody has drawn on; the live arm must still answer 200 for an unspent seat, or the '
        || 'assertion above passes by printing a constant';

    -- ==================================================================
    -- 21. AN ORDINARY PERSONAL SUBSCRIBER'S ONE OWNER-HELD, UNASSIGNED SEAT
    --     STILL FUNDS THEM THE FULL 200 GB.
    --
    --     _flow_bundle_grant has three arms. Every other case in this file reaches
    --     the ASSIGNED paid arm or the signup-trial arm; nothing reached the
    --     OWNER-HELD, STILL-UNASSIGNED arm -- a personal subscription's inventory
    --     before its seats are handed out. Verified 2026-08-12 by deleting that arm
    --     outright and re-running this suite: 51 files, 51 passed, 0 failed. A
    --     whole arm of the money ladder was asserted by nothing, and it is the arm
    --     the correction of 2026-08-12 narrowed, so the case that proves it still
    --     pays out is the minimum that change owes.
    --
    --     _flow_bundle_grant's own header makes this exact promise -- "an ordinary
    --     personal subscriber's single owner-held unassigned seat still funds them
    --     the full 200" -- as the reason the narrowing is safe. That sentence is
    --     what this case turns into an assertion.
    --
    --     IT GOES THROUGH sync_subscription, WHICH IS GRANTED TO NOBODY, and that is
    --     not a shortcut here the way it was in cases 8 and 9. Those two were moved
    --     OFF it because an organisation seat has a real client-reachable path.
    --     A PERSONAL subscription's owner-held inventory has no other writer at all:
    --     sync_subscription is the only thing in the schema that mints one, and the
    --     state under test is unreachable without it.
    -- ==================================================================
    --     The signup trial is lapsed, so the owner-held arm is the ONLY thing that
    --     can answer and a 200 cannot come from the trial by accident.
    update public.licence set created_at = now() - interval '400 days'
     where owner_id = v_ag and kind = 'free_personal' and product = 'photographer';
    assert public._flow_bundled_gb(v_ag, c_period) = 0,
        '21: precondition -- with the trial lapsed and no seat, the allowance must be zero, got '
        || public._flow_bundled_gb(v_ag, c_period);

    perform pg_temp.become(v_ag);
    perform public.sync_subscription('apple_iap'::public.subscription_provider,
                                     'ppf-personal-one', 1, 'pro', now() + interval '30 days', null);
    --     A FIXTURE PRECONDITION, NOT A GUARD. No mutation of the money rule can
    --     falsify it -- it asserts that sync_subscription produced the state this case
    --     needs, and it fails loudly if that ever stops being true. Recorded as such so
    --     nobody counts it as coverage.
    select count(*) into v_int from public.licence l
     where l.owner_id = v_ag and l.kind = 'paid' and l.product = 'photographer'
       and l.assignee_id is null;
    assert v_int = 1,
        '21: precondition -- one owner-held unassigned photographer seat should exist, got ' || v_int;

    assert public._flow_bundled_gb(v_ag, c_period) = 200,
        '21: an ordinary personal subscriber''s single owner-held unassigned seat did not fund '
        || 'them 200 GB, got ' || public._flow_bundled_gb(v_ag, c_period)
        || ' -- the owner-held arm is what makes the 2026-08-12 narrowing safe, and without it a '
        || 'paying subscriber is metered against nothing';

    -- ==================================================================
    -- 22. AND TWO OF THEM STILL FUND 200 GB, NOT 400.
    --
    --     THE CAP IS THE CHANGE OF 2026-08-12 AND IT WAS ASSERTED BY NOTHING.
    --     _flow_bundle_grant's owner arm used to SUM over owned-and-unassigned paid
    --     photographer licences, so buying five seats and keeping them unassigned
    --     collected 1000 GB of the buyer's own allowance. Under "a licence funds
    --     200 GB per calendar month in total" that sum is contradictory in both
    --     directions at once: hand the seats out and either each new holder gets a
    --     fresh 200 (the seats fund 2000 GB) or each gets nothing (the owner
    --     personally consumed five seats' funding as inventory).
    --
    --     Verified 2026-08-12 by restoring the summing behaviour exactly and
    --     re-running this suite: 51 files, 51 passed, 0 failed, while a direct read
    --     of _flow_bundle_grant on this fixture answered 400 GB against the capped
    --     rule's 200. No fixture anywhere held two owner-held unassigned
    --     photographer seats, so the cap could be deleted in silence.
    --
    --     THE CAP IS ALSO WHY ONE funding_licence_id COLUMN IS ENOUGH. An account
    --     whose allowance came from two licences at once would need an array or a
    --     child table to record its funders, and a child table is where "second
    --     ledger" (ADR-0042 §4) stops being a slur and becomes accurate. So this
    --     case guards the data model as well as the money.
    -- ==================================================================
    update public.licence set created_at = now() - interval '400 days'
     where owner_id = v_ah and kind = 'free_personal' and product = 'photographer';

    perform pg_temp.become(v_ah);
    perform public.sync_subscription('apple_iap'::public.subscription_provider,
                                     'ppf-personal-two', 2, 'pro', now() + interval '30 days', null);
    --     Fixture precondition, same category as case 21's.
    select count(*) into v_int from public.licence l
     where l.owner_id = v_ah and l.kind = 'paid' and l.product = 'photographer'
       and l.assignee_id is null;
    assert v_int = 2,
        '22: precondition -- two owner-held unassigned photographer seats should exist, got ' || v_int;

    assert public._flow_bundled_gb(v_ah, c_period) = 200,
        '22: owner-held inventory collected an allowance PER SEAT, got '
        || public._flow_bundled_gb(v_ah, c_period)
        || ' GB from two unassigned seats -- a licence funds 200 GB per calendar month in total, '
        || 'and a buyer who hoards seats must not bank their funding as personal allowance';

    --     And the grant names exactly ONE of the two seats, so the other is still
    --     wholly free to fund a future holder. This is the property that makes a
    --     single funding_licence_id column sufficient.
    perform public._flow_debit(v_ah, 10 * c_gb);
    select f.bundled_gb, f.funding_licence_id into v_gb, v_fund
      from public.flow_usage_period f
     where f.account_id = v_ah and f.period_start = c_period;
    assert v_gb = 200,
        '22: the period recorded ' || v_gb || ' GB against two owner-held seats';
    assert v_fund is not null,
        '22: a non-zero allowance was granted with no funding licence recorded against it';
    select count(*) into v_int from public.licence l
     where l.owner_id = v_ah and l.kind = 'paid' and l.product = 'photographer'
       and l.assignee_id is null and l.id <> v_fund;
    assert v_int = 1,
        '22: the second owner-held seat should be untouched and free to fund somebody else, '
        || 'found ' || v_int || ' such seats';

    -- ==================================================================
    -- 23. THE CONSOLE HANDS OUT AN UNSPENT SEAT, SO A SCHOOL THAT BUYS TWO SEATS GETS
    --     TWO SEATS' FUNDING.
    --
    --     CASE 19 PINS THE ACCEPTED 400 GB CONSEQUENCE, BUT ON A SEAT NOBODY IN
    --     PRODUCTION COULD PICK. Its fixture reaches for the second seat with
    --
    --         and not exists (select 1 from public.flow_usage_period f
    --                          where f.funding_licence_id = l.id
    --                            and f.period_start = c_period)
    --
    --     -- a predicate that existed in that test and nowhere else. The web console
    --     has exactly two seat controls, set_organisation_member_licence and
    --     set_organisation_invitation_licence; NEITHER names a seat (web/console/
    --     actions.js sends the person and the product), and both resolve one through
    --     _take_spare_seat. So the total case 19 calls "what the school paid for" was
    --     unreachable by the only path a school has.
    --
    --     WHY: sync_organisation_subscription mints a subscription's seats in ONE
    --     insert, so they share a created_at to the microsecond and `order by
    --     created_at, id` collapses to the id. The seat handed out first is the lowest
    --     id, and the moment it is handed back it is the lowest id among the spares
    --     again -- so the same spent seat was handed straight out again, every time.
    --     Measured on a from-zero database before this was fixed: three seats, three
    --     photographers, 250 GB each, rotated through the console -- 200.00 GB granted
    --     from ONE funder and a 500 GB pack drawn to zero, against 600.00 GB and three
    --     funders for the same school holding the same three seats at the same time.
    --
    --     This case is case 19's assertion re-fixtured onto the path the console
    --     actually takes. It goes RED on the pre-fix picker: strip the `exists (...)`
    --     preference out of _take_spare_seat's order by and the seat below is handed
    --     back to the same licence, so the total reads 200 and the second holder's
    --     bundle reads 0.
    -- ==================================================================
    perform pg_temp.become(v_admin);
    v_org15 := public.create_organisation('Ravensmoor School', 'billing@ravensmoor.test');
    perform public.sync_organisation_subscription(v_org15, 'ppf-015', 2, 0, 'org', null);
    v_tok := public.create_organisation_invitation(v_org15, 'member'::public.organisation_role, now() + interval '7 days', 1);
    perform pg_temp.become(v_ai); perform public.accept_organisation_invitation(v_tok);
    perform pg_temp.become(v_admin);
    v_tok := public.create_organisation_invitation(v_org15, 'member'::public.organisation_role, now() + interval '7 days', 1);
    perform pg_temp.become(v_aj); perform public.accept_organisation_invitation(v_tok);
    perform pg_temp.become(v_admin);
    --     Both signup trials lapsed, so the SEATS are the only thing funding anybody
    --     and the totals below are seat money rather than trial money.
    update public.licence set created_at = now() - interval '400 days'
     where owner_id in (v_ai, v_aj) and kind = 'free_personal' and product = 'photographer';

    --     Photographer one, through the console's own control. It names no seat.
    perform public.set_organisation_member_licence(v_org15, v_ai, 'photographer'::public.licence_product);
    select l.id into v_seat from public.licence l
     where l.organisation_id = v_org15 and l.assignee_id = v_ai and l.product = 'photographer';
    perform public._flow_debit(v_ai, 250 * c_gb);
    assert (select coalesce(sum(f.bundled_gb), 0) from public.flow_usage_period f
             where f.funding_licence_id = v_seat and f.period_start = c_period) = 200,
        '23: precondition -- the first seat did not record its 200 GB against its first holder';

    --     Seat taken back; photographer two given one. The pool now holds the seat
    --     just handed back AND one nobody has ever drawn on.
    perform public.set_organisation_member_licence(v_org15, v_ai, null);
    perform public.set_organisation_member_licence(v_org15, v_aj, 'photographer'::public.licence_product);
    select l.id into v_seat3 from public.licence l
     where l.organisation_id = v_org15 and l.assignee_id = v_aj and l.product = 'photographer';

    assert v_seat3 is distinct from v_seat,
        '23: the console handed the SAME seat back out -- the one whose 200 GB is already spent -- '
        || 'so the school''s second seat funds nobody this month';
    assert public._flow_bundled_gb(v_aj, c_period) = 200,
        '23: the second photographer was metered against '
        || public._flow_bundled_gb(v_aj, c_period) || ' GB while the school held a seat that had '
        || 'granted nobody anything';

    perform public._flow_debit(v_aj, 250 * c_gb);
    select coalesce(sum(f.bundled_gb), 0) into v_gb from public.flow_usage_period f
     where f.organisation_id = v_org15 and f.period_start = c_period;
    assert v_gb = 400,
        '23: two seats and two photographers realised ' || v_gb || ' GB of allowance in one month; '
        || 'ADR-0055 section 2.3 decides that two photographers publishing in one month cost two '
        || 'seats, so two seats must hand out 400';
    select count(distinct f.funding_licence_id) into v_int from public.flow_usage_period f
     where f.organisation_id = v_org15 and f.period_start = c_period
       and f.funding_licence_id is not null;
    assert v_int = 2,
        '23: the school''s allowance came from ' || v_int || ' funding licence(s) against two seats '
        || 'bought and two photographers publishing';

    -- ==================================================================
    -- 24. A LICENCE'S REMAINDER IS SCOPED TO ONE CALENDAR MONTH, AND THE SCOPE WAS
    --     ASSERTED BY NOTHING.
    --
    --     _flow_bundle_grant subtracts what a licence has granted to OTHER accounts
    --     `and f.period_start = p_period_start`. Delete that line and this suite stayed
    --     51/51 green -- measured 2026-08-12 -- because the only fixture with a
    --     prior-period row carrying a funding licence (0107 case L) belongs to the same
    --     account the query is about, so the own-row exclusion hides it either way.
    --
    --     Without the scope a seat is spent FOREVER after its first month, and the
    --     failure is silent: every new holder of it is metered against zero from their
    --     first byte, in a month the seat has granted nobody anything.
    --
    --     The prior-period row is hand-written for the same reason 0107's are -- there
    --     is no way to make now() a previous month inside one transaction -- and it
    --     belongs to a DIFFERENT account from the one asked about, which is what the
    --     own-row exclusion cannot hide.
    -- ==================================================================
    perform pg_temp.become(v_admin);
    v_org16 := public.create_organisation('Halloway School', 'billing@halloway.test');
    perform public.sync_organisation_subscription(v_org16, 'ppf-016', 1, 0, 'org', null);
    v_tok := public.create_organisation_invitation(v_org16, 'member'::public.organisation_role, now() + interval '7 days', 1);
    perform pg_temp.become(v_ak); perform public.accept_organisation_invitation(v_tok);
    perform pg_temp.become(v_admin);
    v_tok := public.create_organisation_invitation(v_org16, 'member'::public.organisation_role, now() + interval '7 days', 1);
    perform pg_temp.become(v_al); perform public.accept_organisation_invitation(v_tok);
    perform pg_temp.become(v_admin);
    update public.licence set created_at = now() - interval '400 days'
     where owner_id in (v_ak, v_al) and kind = 'free_personal' and product = 'photographer';

    perform public.set_organisation_member_licence(v_org16, v_ak, 'photographer'::public.licence_product);
    select l.id into v_seat from public.licence l
     where l.organisation_id = v_org16 and l.assignee_id = v_ak and l.product = 'photographer';

    --     LAST month, that seat granted its whole 200 GB to ak. Nothing about THIS
    --     month has been spent.
    insert into public.flow_usage_period
        (account_id, period_start, period_end, bytes_used, organisation_id, bundled_gb, funding_licence_id)
    values (v_ak,
            (c_period - interval '1 month')::date,
            c_period,
            10 * c_gb,
            v_org16,
            200,
            v_seat);

    perform public.set_organisation_member_licence(v_org16, v_ak, null);
    perform public.set_organisation_member_licence(v_org16, v_al, 'photographer'::public.licence_product);
    assert public._flow_bundled_gb(v_al, c_period) = 200,
        '24: a seat that spent its 200 GB in a CLOSED month funded this month''s holder only '
        || public._flow_bundled_gb(v_al, c_period) || ' GB -- a licence''s remainder is a '
        || 'per-calendar-month quantity, and without the period scope a seat is spent for good';

    -- ==================================================================
    -- 25. THE REMAINDER NEVER GOES NEGATIVE, AND THE STATE THAT WOULD MAKE IT NEGATIVE
    --     IS ONE THE DESIGN ALREADY NAMES.
    --
    --     greatest(200 - sum(...), 0) in _flow_bundle_grant reads as defensive: a grant
    --     is all-or-nothing of what is left, so no ORDINARY sequence can make one
    --     licence carry more than 200 GB of grants. Deleting the floor left this suite
    --     51/51 green -- measured.
    --
    --     But _flow_debit's header names a race in which it binds: the grant reads the
    --     meter table before the upsert writes it, so a departing holder's first debit
    --     and the new holder's, landing at the same instant, can each be granted the
    --     seat's full 200 GB. That leaves ONE licence carrying 400 GB of grants across
    --     TWO accounts, and the next holder's remainder is 200 - 400. Without the floor
    --     that is -200 GB, and a negative allowance is not a smaller allowance: it flows
    --     into list_organisation_member_rows as the denominator, and the console's own
    --     floor is then the only thing between an administrator and "10 GB of their own
    --     -200 GB". Nothing on the server may hand a negative allowance out.
    --
    --     The post-race state is written directly rather than raced for, because a race
    --     is not reproducible inside one transaction. The row for an is exactly what a
    --     lost race leaves behind: a second account granted the same seat's 200 GB in
    --     the same month.
    -- ==================================================================
    perform pg_temp.become(v_admin);
    v_org17 := public.create_organisation('Windermere School', 'billing@windermere.test');
    perform public.sync_organisation_subscription(v_org17, 'ppf-017', 1, 0, 'org', null);
    v_tok := public.create_organisation_invitation(v_org17, 'member'::public.organisation_role, now() + interval '7 days', 1);
    perform pg_temp.become(v_am); perform public.accept_organisation_invitation(v_tok);
    perform pg_temp.become(v_admin);
    v_tok := public.create_organisation_invitation(v_org17, 'member'::public.organisation_role, now() + interval '7 days', 1);
    perform pg_temp.become(v_an); perform public.accept_organisation_invitation(v_tok);
    perform pg_temp.become(v_admin);
    v_tok := public.create_organisation_invitation(v_org17, 'member'::public.organisation_role, now() + interval '7 days', 1);
    perform pg_temp.become(v_ao); perform public.accept_organisation_invitation(v_tok);
    perform pg_temp.become(v_admin);
    update public.licence set created_at = now() - interval '400 days'
     where owner_id in (v_am, v_an, v_ao) and kind = 'free_personal' and product = 'photographer';

    perform public.set_organisation_member_licence(v_org17, v_am, 'photographer'::public.licence_product);
    select l.id into v_seat from public.licence l
     where l.organisation_id = v_org17 and l.assignee_id = v_am and l.product = 'photographer';
    perform public._flow_debit(v_am, 10 * c_gb);

    --     The second grant the race can produce off the SAME seat in the SAME month.
    insert into public.flow_usage_period
        (account_id, period_start, period_end, bytes_used, organisation_id, bundled_gb, funding_licence_id)
    values (v_an, c_period, (c_period + interval '1 month')::date, 10 * c_gb, v_org17, 200, v_seat);

    select coalesce(sum(f.bundled_gb), 0) into v_gb from public.flow_usage_period f
     where f.funding_licence_id = v_seat and f.period_start = c_period;
    assert v_gb = 400,
        '25: precondition -- the fixture should leave one seat carrying 400 GB of grants, got ' || v_gb;

    perform public.set_organisation_member_licence(v_org17, v_am, null);
    perform public.set_organisation_member_licence(v_org17, v_ao, 'photographer'::public.licence_product);
    assert public._flow_bundled_gb(v_ao, c_period) = 0,
        '25: an over-granted seat handed its next holder '
        || public._flow_bundled_gb(v_ao, c_period) || ' GB -- a remainder below zero is not a '
        || 'smaller allowance, it is a negative denominator on the members table';

    raise notice '0113 per-photographer flow arithmetic: all assertions passed';
end $$;

rollback;
