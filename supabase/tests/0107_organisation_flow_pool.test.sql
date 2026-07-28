-- 0107_organisation_flow_pool.test.sql
--
-- Contract under test:
--   A. A publisher with NO organisation seat debits the personal period, as before.
--   B. A publisher holding an ACCEPTED organisation photographer seat debits the
--      ORGANISATION pool, and not the personal period.
--   C. Two organisation photographers share one pool (the whole point).
--   D. A streaming-only organisation seat does NOT redirect the pool — receiving
--      is not publishing.
--   E. _flow_debit and the pool helpers are internal: authenticated has no
--      EXECUTE, and the pack credit is operator-only.
--   F. THE BUNDLE HAS A DENOMINATOR. bundled_gb is 200 GB per ASSIGNED
--      photographer seat, recomputed on every debit, and consumed_gb tracks
--      bytes_used exactly.
--   G. get_organisation_flow_pool returns what the gauge needs — allowance,
--      consumption, remaining, utilisation and a state — and it is admin-gated:
--      a stranger gets zero rows, not an error. It also returns a row for an
--      organisation that has never published.
--   H. The 80% and 90% warnings have a denominator to be computed against, and
--      the state moves ok -> warning -> critical as the pool fills.
--   I. OVERFLOW. Past the allowance the state becomes 'grace' and publishing
--      still works; past the grace window it becomes 'paused' and a NEW publish
--      is refused, while capture and already-published photos are untouched.
--   J. A prepaid pack extends the allowance, is drawn down only AFTER the bundle,
--      and an EXPIRED pack extends nothing.
--   J2. Crediting a pack AFTER the previous one expired REPLACES the dead balance
--      rather than summing into it, so the school gets the allowance it bought and
--      not the allowance it bought plus the one that lapsed.
--   K. A personal publisher is never affected by any of this.
--   L. THE PACK SURVIVES THE CALENDAR-MONTH BOUNDARY, because it lives on its own
--      per-organisation row and not on the monthly period row. A pack bought last
--      month still funds this month, net of what last month drew on it; its runway
--      is still the one it was bought with; an EXPIRED pack funds nothing across
--      the boundary either; and a credit after that expiry REPLACES the dead
--      balance and re-anchors it, so last month's overflow cannot eat the new pack.
--      Every other case in this file lives inside one period, which is precisely
--      why this defect shipped green once already.
--   L3. AND THE PACK IS NOT CHARGED FOR OVERFLOW IT NEVER FUNDED. A month can
--      overflow FURTHER than the pack behind it, because the pause refuses only new
--      publishes and only after the grace window while deliveries of already-
--      published photos keep debiting. A top-up bought while the runway is still
--      live must therefore hand the school the whole of what it paid for, and not
--      what is left after the unfunded excess has been subtracted a second time.
--   L4. AND THE OTHER HALF OF THAT RULE, WHICH IS THE HALF NOTHING ELSE REACHES.
--      Over-draw is written off only for months that CLOSED before the credit. When
--      the over-draw is in the month the credit lands in, the top-up settles it
--      first: the current period sits outside the settlement window and is
--      subtracted at read time from the combined balance. A 200 GB bundle 230 GB
--      spent against a 20 GB pack, topped up by 20 more, therefore reports an
--      allowance of 240, 10 GB of runway and publishing readmitted — the same
--      arithmetic case J asserts within one month. Founder decision, 2026-07-28.

begin;

create or replace function pg_temp.become(p uuid) returns void
language sql as $$
    select set_config('request.jwt.claim.sub', p::text, true);
    select set_config('request.jwt.claims', json_build_object('sub', p::text)::text, true);
$$;

do $$
declare
    v_admin  uuid := gen_random_uuid();
    v_p1     uuid := gen_random_uuid();
    v_p2     uuid := gen_random_uuid();
    v_solo   uuid := gen_random_uuid();
    v_org    uuid;
    v_org2   uuid;
    v_org3   uuid;
    v_tok1   text;
    v_tok2   text;
    v_lic    uuid;
    v_click  uuid;
    v_gkv    uuid;
    v_blob   uuid;
    v_bytes  bigint;
    v_gb     numeric;
    v_alw    numeric;
    v_rem    numeric;
    v_pack   numeric;
    v_util   numeric;
    v_pend   date;
    v_pexp   timestamptz;
    v_anchor date;
    v_state  text;
    v_n      int;
    v_raised boolean;
    -- One gigabyte, so the arithmetic below is readable rather than clever.
    c_gb     constant bigint := 1073741824;
begin
    insert into auth.users (id, email) values
        (v_admin, 'f-admin@test.local'), (v_p1, 'f-p1@test.local'),
        (v_p2, 'f-p2@test.local'),       (v_solo, 'f-solo@test.local');
    perform pg_temp.become(v_admin); perform public.create_account('f-admin@test.local');
    perform pg_temp.become(v_p1);    perform public.create_account('f-p1@test.local');
    perform pg_temp.become(v_p2);    perform public.create_account('f-p2@test.local');
    perform pg_temp.become(v_solo);  perform public.create_account('f-solo@test.local');

    perform pg_temp.become(v_admin);
    v_org := public.create_organisation('Greenfield School', 'billing@greenfield.test');
    v_tok1 := public.create_organisation_invitation(
        v_org, 'member'::public.organisation_role, now() + interval '7 days', 1);
    v_tok2 := public.create_organisation_invitation(
        v_org, 'member'::public.organisation_role, now() + interval '7 days', 1);
    perform pg_temp.become(v_p1); perform public.accept_organisation_invitation(v_tok1);
    perform pg_temp.become(v_p2); perform public.accept_organisation_invitation(v_tok2);

    perform pg_temp.become(v_admin);
    perform public.sync_organisation_subscription(v_org, 'web-flow-001', 2, 1, 'org', null);

    -- G.1 The gauge answers before anything has been published. A school that has
    --     just bought seats must see "0 of N", not an empty screen.
    select g.bundled_gb, g.consumed_gb, g.state into v_gb, v_util, v_state
      from public.get_organisation_flow_pool(v_org) g;
    assert v_gb = 0, 'G.1: an organisation with no ASSIGNED photographer seat has no bundle, got ' || v_gb;
    assert v_util = 0, 'G.1: an unused pool reports consumption, got ' || v_util;
    assert v_state = 'ok', 'G.1: a pool with no usage is not ok, got ' || v_state;

    -- A. Solo publisher -> personal period.
    perform public._flow_debit(v_solo, 1000);
    select f.bytes_used into v_bytes from public.flow_usage_period f
      where f.account_id = v_solo and f.period_start = date_trunc('month', now())::date;
    assert v_bytes = 1000, 'A: solo publisher did not debit the personal period';

    -- Assign photographer seats to p1 and p2.
    perform pg_temp.become(v_admin);
    select l.id into v_lic from public.licence l
      where l.organisation_id = v_org and l.product = 'photographer' and l.assignee_id is null limit 1;
    perform public.assign_licence(v_lic, v_p1);
    select l.id into v_lic from public.licence l
      where l.organisation_id = v_org and l.product = 'photographer' and l.assignee_id is null limit 1;
    perform public.assign_licence(v_lic, v_p2);

    -- B. Organisation photographer -> organisation pool.
    perform public._flow_debit(v_p1, 5000);
    select p.bytes_used into v_bytes from public.organisation_flow_period p
      where p.organisation_id = v_org and p.period_start = date_trunc('month', now())::date;
    assert v_bytes = 5000, 'B: organisation photographer did not debit the org pool';
    assert not exists (select 1 from public.flow_usage_period f where f.account_id = v_p1),
        'B: organisation photographer also debited a personal period';

    -- C. Two photographers, one pool.
    perform public._flow_debit(v_p2, 2500);
    select p.bytes_used into v_bytes from public.organisation_flow_period p
      where p.organisation_id = v_org and p.period_start = date_trunc('month', now())::date;
    assert v_bytes = 7500, 'C: pool is not shared, got ' || v_bytes;

    -- D. A streaming seat does not redirect publishing.
    --
    --    The seat is assigned by a direct column write for the same reason Task 3's
    --    case E3 does it: Task 5 makes assign_licence and transfer_licence REFUSE an
    --    organisation streaming seat, so the only RPC that may assign one is
    --    sponsor_stream_seat, and that does not exist until Task 5. Stamping the
    --    column writes exactly what _flow_pool_for_publisher reads, which is all
    --    this case is about — and v_solo deliberately holds no organisation
    --    membership either, so nothing here depends on the D8 guard.
    perform pg_temp.become(v_admin);
    select l.id into v_lic from public.licence l
      where l.organisation_id = v_org and l.product = 'streaming' and l.assignee_id is null limit 1;
    update public.licence set assignee_id = v_solo where id = v_lic;
    perform public._flow_debit(v_solo, 40);
    select f.bytes_used into v_bytes from public.flow_usage_period f
      where f.account_id = v_solo and f.period_start = date_trunc('month', now())::date;
    assert v_bytes = 1040, 'D: a streaming seat wrongly redirected the pool';

    -- F. THE DENOMINATOR. Two assigned photographer seats at 200 GB each.
    select p.bundled_gb, p.consumed_gb, p.period_end
      into v_gb, v_util, v_pend
      from public.organisation_flow_period p
     where p.organisation_id = v_org and p.period_start = date_trunc('month', now())::date;
    assert v_gb = 400, 'F: bundled_gb is not 200 GB per assigned photographer seat, got ' || v_gb;
    assert v_util = round(7500::numeric / 1073741824, 6),
        'F: consumed_gb does not track bytes_used, got ' || v_util;
    assert v_pend = (date_trunc('month', now()) + interval '1 month')::date,
        'F: period_end is not the start of the next month, got ' || v_pend;

    -- G.2 The gauge, and its gate.
    perform pg_temp.become(v_admin);
    select g.bundled_gb, g.allowance_gb, g.remaining_gb, g.state
      into v_gb, v_alw, v_rem, v_state
      from public.get_organisation_flow_pool(v_org) g;
    assert v_gb = 400, 'G.2: the gauge reports the wrong bundle, got ' || v_gb;
    assert v_alw = 400, 'G.2: allowance is not bundle plus pack, got ' || v_alw;
    assert v_rem > 399, 'G.2: remaining_gb is wrong on a nearly empty pool, got ' || v_rem;
    assert v_state = 'ok', 'G.2: a nearly empty pool is not ok, got ' || v_state;
    perform pg_temp.become(v_solo);
    select count(*) into v_n from public.get_organisation_flow_pool(v_org);
    assert v_n = 0, 'G.2: a stranger read the organisation Flow pool';

    -- H. The warnings have a denominator. Push consumption to 85% of 400 GB.
    perform public._flow_debit(v_p1, 340 * c_gb - 7500);
    perform pg_temp.become(v_admin);
    select g.state, g.utilisation_percent into v_state, v_util
      from public.get_organisation_flow_pool(v_org) g;
    assert v_state = 'warning', 'H: 85% of the pool is not a warning, got ' || v_state;
    assert v_util >= 84 and v_util <= 86, 'H: utilisation_percent is wrong, got ' || v_util;

    perform public._flow_debit(v_p1, 40 * c_gb);          -- 380 GB = 95%
    select g.state into v_state from public.get_organisation_flow_pool(v_org) g;
    assert v_state = 'critical', 'H: 95% of the pool is not critical, got ' || v_state;

    -- I. OVERFLOW. Cross the allowance: grace starts, publishing still works.
    perform public._flow_debit(v_p1, 30 * c_gb);          -- 410 GB, past 400
    select p.exhausted_at is not null into v_raised from public.organisation_flow_period p
     where p.organisation_id = v_org and p.period_start = date_trunc('month', now())::date;
    assert v_raised, 'I: crossing the allowance did not stamp exhausted_at';
    select g.state into v_state from public.get_organisation_flow_pool(v_org) g;
    assert v_state = 'grace', 'I: an exhausted pool inside the grace window is not grace, got ' || v_state;
    assert public._organisation_flow_admits_publish(v_org),
        'I: publishing was paused inside the grace window';

    --    Now age the exhaustion past the seven-day grace window. now() is frozen
    --    for this transaction, so the only way to express elapsed time is to move
    --    the stamp. That is a direct table write and it is deliberate: the
    --    alternative is a test that cannot reach the branch it exists to check.
    update public.organisation_flow_period
       set exhausted_at = now() - interval '8 days'
     where organisation_id = v_org and period_start = date_trunc('month', now())::date;
    select g.state into v_state from public.get_organisation_flow_pool(v_org) g;
    assert v_state = 'paused', 'I: an expired grace window is not paused, got ' || v_state;
    assert not public._organisation_flow_admits_publish(v_org),
        'I: publishing was still admitted after the grace window expired';

    --    And the wiring: a NEW publish by an organisation photographer is refused,
    --    with the Click, the membership, the capture right and streaming all in
    --    order — so the only thing that can be refusing it is the pool. The setup
    --    is the recipe 0097's gate test already uses: a PEER Click (a family Click
    --    cannot enable streaming), can_capture stamped directly, and streaming
    --    turned on through its own RPC.
    perform pg_temp.become(v_p1);
    v_click := public.create_click(encode('greenfield-flow'::bytea, 'base64'), 'peer');
    select gkv.id into v_gkv from public.group_key_version gkv
     where gkv.click_id = v_click and gkv.version = 1;
    update public.membership
       set can_capture = true, capture_request_state = 'approved'
     where click_id = v_click and account_id = v_p1;
    perform public.set_streaming_enabled(v_click, true);

    v_raised := false;
    begin
        v_blob := public.publish_stream_blob(
            v_click, v_gkv, 'stream-blobs/test/flow-paused.bin',
            encode('wrap-key'::bytea, 'base64'),
            encode('face-regions'::bytea, 'base64'),
            array[]::uuid[], gen_random_uuid(), 1024);
    exception when others then v_raised := true;
    end;
    assert v_raised, 'I: a new publish was allowed after the grace window expired';
    select count(*) into v_n from public.stream_blob sb where sb.click_id = v_click;
    assert v_n = 0, 'I: the refused publish still wrote a blob row';

    -- J. A prepaid pack extends the allowance, and it is drawn down only after
    --    the bundle. 410 GB consumed against a 400 GB bundle: a 20 GB pack lifts
    --    the allowance to 420, so 10 GB of pack is already spent and 10 remain.
    perform public.credit_organisation_flow_pack(v_org, 20, now() + interval '365 days');
    perform pg_temp.become(v_admin);
    select g.allowance_gb, g.pack_balance_gb, g.state
      into v_alw, v_pack, v_state
      from public.get_organisation_flow_pool(v_org) g;
    assert v_alw = 420, 'J: the pack did not extend the allowance, got ' || v_alw;
    assert v_pack = 10, 'J: the pack was not drawn down after the bundle, got ' || v_pack;
    assert v_state = 'critical',
        'J: crediting a pack did not lift the pool out of pause, got ' || v_state;
    assert public._organisation_flow_admits_publish(v_org),
        'J: publishing is still paused after the pack restored headroom';

    --    And publishing works again, which is the half that matters to a school.
    perform pg_temp.become(v_p1);
    v_blob := public.publish_stream_blob(
        v_click, v_gkv, 'stream-blobs/test/flow-resumed.bin',
        encode('wrap-key'::bytea, 'base64'),
        encode('face-regions'::bytea, 'base64'),
        array[]::uuid[], gen_random_uuid(), 1024);
    assert v_blob is not null, 'J: publishing did not resume once the pack restored headroom';

    --    An EXPIRED pack extends nothing. Age it out and the pool returns to
    --    exhausted. The runway lives on the per-organisation pack row, so that is
    --    the row this write moves.
    update public.organisation_flow_pack
       set expires_at = now() - interval '1 day'
     where organisation_id = v_org;
    perform public._flow_debit(v_p1, 1);   -- any debit re-reconciles the exhaustion
    perform pg_temp.become(v_admin);
    select g.allowance_gb, g.pack_balance_gb, g.state into v_alw, v_pack, v_state
      from public.get_organisation_flow_pool(v_org) g;
    assert v_alw = 400, 'J: an expired pack still counted towards the allowance, got ' || v_alw;
    assert v_pack = 0, 'J: an expired pack still reported a spendable balance, got ' || v_pack;
    assert v_state = 'grace',
        'J: an expired pack did not put the pool back into overflow, got ' || v_state;

    --    J2. AN EXPIRED PACK IS NOT RESURRECTED BY A LATER CREDIT. The 20 GB above
    --    is dead and contributes nothing. Crediting a fresh 10 GB pack must leave
    --    the allowance at 410, not 430: the conflict path REPLACES a lapsed balance
    --    rather than summing into it, because a school that buys 10 GB has bought
    --    10 GB. Summing would hand it 20 GB it never paid for and, worse, clear
    --    exhausted_at against headroom it does not own — un-pausing publishing on
    --    an allowance that is a fiction. This is deterministic on ANY second credit
    --    after an expiry, not a race.
    perform public.credit_organisation_flow_pack(v_org, 10, now() + interval '365 days');
    select g.allowance_gb, g.pack_balance_gb into v_alw, v_pack
      from public.get_organisation_flow_pool(v_org) g;
    assert v_alw = 410,
        'J2: an expired pack balance was resurrected by a later credit, allowance is ' || v_alw;
    assert v_pack = 0,
        'J2: the resurrected balance was reported as spendable, got ' || v_pack;
    select k.balance_gb into v_gb from public.organisation_flow_pack k
     where k.organisation_id = v_org;
    assert v_gb = 10,
        'J2: the stored pack balance summed into an expired one, got ' || v_gb;

    -- K. None of this touched the personal publisher. v_solo holds a STREAMING
    --    organisation seat and nothing else, so they resolve to no pool at all
    --    and the publish guard is never even consulted for them.
    assert public._flow_pool_for_publisher(v_solo) is null,
        'K: a streaming-only seat holder was resolved onto an organisation pool';
    perform public._flow_debit(v_solo, 60);
    select f.bytes_used into v_bytes from public.flow_usage_period f
      where f.account_id = v_solo and f.period_start = date_trunc('month', now())::date;
    assert v_bytes = 1100, 'K: the personal period stopped tracking, got ' || v_bytes;

    -- L. THE PACK SURVIVES THE CALENDAR-MONTH BOUNDARY. Every case above lives
    --    inside a single period, which is exactly how a pack that died at the
    --    boundary shipped green once already. A SECOND organisation is used so none
    --    of the arithmetic above is disturbed, and v_admin holds its photographer
    --    seat: the creator of an organisation is already an active admin member of
    --    it, so D8's membership guard on assign_licence is satisfied by
    --    construction and nothing here depends on an invitation.
    perform pg_temp.become(v_admin);
    v_org2 := public.create_organisation('Riverside School', 'billing@riverside.test');
    perform public.sync_organisation_subscription(v_org2, 'web-flow-002', 1, 0, 'org', null);
    select l.id into v_lic from public.licence l
      where l.organisation_id = v_org2 and l.product = 'photographer' and l.assignee_id is null limit 1;
    perform public.assign_licence(v_lic, v_admin);
    perform public.credit_organisation_flow_pack(v_org2, 20, now() + interval '365 days');

    --    Now express "bought last month". now() is transaction_timestamp() and is
    --    frozen, so elapsed time is produced by moving the stamps — the same
    --    direct-write device cases I and J already use, writing exactly the columns
    --    the helper reads. charged_from moves back one month, and LAST month's period
    --    row is stamped with 205 GB drawn against a 200 GB bundle, so 5 GB of that
    --    month's overflow was charged to the pack before this month began.
    update public.organisation_flow_pack
       set charged_from = (date_trunc('month', now()) - interval '1 month')::date
     where organisation_id = v_org2;
    insert into public.organisation_flow_period
        (organisation_id, period_start, period_end, bytes_used, bundled_gb, updated_at)
    values
        (v_org2,
         (date_trunc('month', now()) - interval '1 month')::date,
         date_trunc('month', now())::date,
         205 * c_gb,
         200,
         now());

    --    THE ASSERTION THIS CASE EXISTS FOR. A debit in the CURRENT month must see
    --    what is left on the pack — 20 bought, 5 drawn last month, 15 live — and the
    --    runway it was bought with. With the pack columns on the period row, this
    --    month's row was minted with a zero balance and a null expiry, the allowance
    --    was 200 rather than 215, and the school silently lost 15 GB it had paid for
    --    on the first of the month.
    perform public._flow_debit(v_admin, 1 * c_gb);
    select g.bundled_gb, g.allowance_gb, g.pack_balance_gb, g.pack_expires_at, g.state
      into v_gb, v_alw, v_pack, v_pexp, v_state
      from public.get_organisation_flow_pool(v_org2) g;
    assert v_gb = 200, 'L: the new period lost the seat bundle, got ' || v_gb;
    assert v_pack = 15,
        'L: the pack did not carry across the month boundary net of what last month drew, got ' || v_pack;
    assert v_alw = 215, 'L: the allowance did not include the surviving pack, got ' || v_alw;
    assert v_pexp > now() + interval '300 days',
        'L: the pack runway did not survive the month boundary';
    assert v_state = 'ok',
        'L: one gigabyte into a 215 GB allowance is not ok, got ' || v_state;

    --    AN EXPIRED PACK FUNDS NOTHING ACROSS THE BOUNDARY EITHER. Age the runway
    --    out and the surviving 15 GB stops counting in this period too.
    update public.organisation_flow_pack
       set expires_at = now() - interval '1 day'
     where organisation_id = v_org2;
    perform public._flow_debit(v_admin, 1);   -- any debit re-reconciles the exhaustion
    select g.allowance_gb, g.pack_balance_gb into v_alw, v_pack
      from public.get_organisation_flow_pool(v_org2) g;
    assert v_alw = 200, 'L: an expired pack still funded a later period, got ' || v_alw;
    assert v_pack = 0, 'L: an expired pack still reported a spendable balance, got ' || v_pack;

    --    AND A CREDIT AFTER THAT EXPIRY REPLACES THE DEAD BALANCE AND RE-ANCHORS IT.
    --    Replacing is J2's rule. Re-anchoring is what the per-organisation row adds,
    --    and it can only be checked here: without moving charged_from, last month's
    --    5 GB of overflow would be charged against a pack bought this month and the
    --    school would get 5 GB less than it just paid for.
    perform public.credit_organisation_flow_pack(v_org2, 10, now() + interval '365 days');
    select k.balance_gb, k.charged_from into v_gb, v_anchor
      from public.organisation_flow_pack k where k.organisation_id = v_org2;
    assert v_gb = 10,
        'L: the expired balance was summed into rather than replaced, got ' || v_gb;
    assert v_anchor = date_trunc('month', now())::date,
        'L: replacing an expired pack did not re-anchor charged_from to the current period';
    select g.allowance_gb, g.pack_balance_gb into v_alw, v_pack
      from public.get_organisation_flow_pool(v_org2) g;
    assert v_alw = 210, 'L: the replacement pack did not restore the allowance, got ' || v_alw;
    assert v_pack = 10,
        'L: last month''s overflow was charged against a pack bought this month, got ' || v_pack;

    --    L3. THE OVER-DRAW, AND IT IS THE ONE SHAPE EVERY CASE ABOVE MISSES. In all
    --    of them the earlier month's overflow is SMALLER than the pack funding it,
    --    so overflow incurred and overflow funded are the same number and the
    --    drawdown cannot be got wrong. They come apart the moment a month runs past
    --    its pack, which is routine rather than exotic: the pause refuses only NEW
    --    publishes and only seven days after exhaustion, while _flow_debit keeps
    --    rolling in delivery bytes for photos that are already published, with no
    --    allowance check at all. Reset this organisation to exactly that shape — a
    --    20 GB pack anchored last month, and 230 GB drawn last month against a
    --    200 GB bundle. Thirty gigabytes of overflow, of which the pack funded 20
    --    and nothing at all funded the other 10.
    update public.organisation_flow_pack
       set balance_gb   = 20,
           charged_from = (date_trunc('month', now()) - interval '1 month')::date,
           expires_at   = now() + interval '365 days'
     where organisation_id = v_org2;
    update public.organisation_flow_period
       set bytes_used = 230 * c_gb
     where organisation_id = v_org2
       and period_start = (date_trunc('month', now()) - interval '1 month')::date;

    --    The setup is right when this month may draw nothing, because the pack is
    --    spent. Asserting that BEFORE the top-up is what proves the block below
    --    reaches the over-draw branch rather than passing for an unrelated reason.
    select g.allowance_gb, g.pack_balance_gb into v_alw, v_pack
      from public.get_organisation_flow_pool(v_org2) g;
    assert v_alw = 200, 'L3: a spent pack still funded this month, got ' || v_alw;
    assert v_pack = 0, 'L3: a spent pack still reported a spendable balance, got ' || v_pack;

    --    THE ASSERTION THIS BLOCK EXISTS FOR. The school buys another 20 GB while
    --    the runway is STILL LIVE, so this takes the live path and not the
    --    replace-an-expired-balance path that J2 and the block above already cover.
    --    It must receive 20 GB of headroom. Adding the purchase to the old balance
    --    while holding charged_from subtracts last month's 30 GB of INCURRED
    --    overflow from the combined 40 and leaves 10: the school pays for 20 GB and
    --    receives 10, and the gauge reports the understated figure consistently,
    --    because the pause and the screen both read the same helper.
    perform public.credit_organisation_flow_pack(v_org2, 20, now() + interval '365 days');
    select g.allowance_gb, g.pack_balance_gb into v_alw, v_pack
      from public.get_organisation_flow_pool(v_org2) g;
    assert v_alw = 220,
        'L3: last month''s unfunded over-consumption was charged against a pack bought this month, allowance is ' || v_alw;
    assert v_pack = 20,
        'L3: the school did not receive the headroom it just paid for, got ' || v_pack;

    --    And the row says the same thing. The credit settled to the live remainder
    --    — nothing, because the pack was spent — plus the purchase, and re-anchored,
    --    exactly as it does after an expiry. One statement, no branch on expiry,
    --    both cases right.
    select k.balance_gb, k.charged_from into v_gb, v_anchor
      from public.organisation_flow_pack k where k.organisation_id = v_org2;
    assert v_gb = 20,
        'L3: the credit did not settle the over-drawn balance before adding to it, got ' || v_gb;
    assert v_anchor = date_trunc('month', now())::date,
        'L3: a credit on a LIVE runway did not re-anchor charged_from to the current period';

    --    L4. THE INTRA-MONTH TOP-UP, WHICH IS THE OTHER HALF OF THE SAME RULE AND
    --    the branch no case above can see. L3 settles over-draw that happened in a
    --    CLOSED month. Here the over-draw is in the month the credit lands in, and
    --    the answer is deliberately the opposite: the top-up settles the debt first.
    --    Founder decision, 2026-07-28. The helper's window is [charged_from, P) and
    --    excludes P, so the current month's overflow is never settled by the credit;
    --    every reader subtracts it from the COMBINED balance instead. A THIRD
    --    organisation is used rather than v_org2 because this shape is reachable
    --    from a clean start — the over-draw is in the current period, so no closed
    --    period has to be forged — and because rewriting v_org2 again would put the
    --    assertions above out of reach of anyone reading them.
    perform pg_temp.become(v_admin);
    v_org3 := public.create_organisation('Hillcrest School', 'billing@hillcrest.test');
    perform public.sync_organisation_subscription(v_org3, 'web-flow-003', 1, 0, 'org', null);
    select l.id into v_lic from public.licence l
      where l.organisation_id = v_org3 and l.product = 'photographer' and l.assignee_id is null limit 1;
    perform public.assign_licence(v_lic, v_admin);

    --    A 20 GB pack bought THIS month: the credit anchors charged_from to the
    --    current period, which is exactly the state that makes the settlement window
    --    empty on the next credit.
    perform public.credit_organisation_flow_pack(v_org3, 20, now() + interval '365 days');

    --    Then 230 GB spent against the 200 GB bundle: 30 GB of overflow, 20 of it
    --    funded by the pack and 10 funded by nothing. The bytes are stamped rather
    --    than published for the same frozen-clock reason as every case above, and
    --    the reconcile is called DIRECTLY rather than through _flow_debit, which is
    --    the one thing here that is not just convenience. v_admin now holds an
    --    organisation photographer seat in BOTH v_org2 and v_org3;
    --    _flow_pool_for_publisher breaks that tie on licence.created_at, and
    --    created_at defaults to now(), which is transaction_timestamp() and frozen —
    --    so both rows carry the identical stamp and which pool a debit by this
    --    account lands in is not determined. Calling the reconcile is what makes the
    --    case name its organisation explicitly instead of relying on an ordering the
    --    schema does not guarantee, and it is the only half of _flow_debit this
    --    block needs: the bytes are already in the row above it.
    update public.organisation_flow_period
       set bytes_used = 230 * c_gb
     where organisation_id = v_org3
       and period_start = date_trunc('month', now())::date;
    perform public._organisation_flow_reconcile_exhaustion(v_org3, date_trunc('month', now())::date);

    --    Age the exhaustion past the grace window so the pool is genuinely paused
    --    before the top-up, which is what makes "readmitted" below mean something.
    update public.organisation_flow_period
       set exhausted_at = now() - interval '8 days'
     where organisation_id = v_org3
       and period_start = date_trunc('month', now())::date;

    --    The setup is right when the pack is spent and publishing is refused.
    --    Asserting it BEFORE the top-up is what proves the block below reaches the
    --    over-draw branch rather than passing for an unrelated reason.
    select g.allowance_gb, g.pack_balance_gb, g.state into v_alw, v_pack, v_state
      from public.get_organisation_flow_pool(v_org3) g;
    assert v_alw = 220, 'L4: the pre-top-up allowance is not bundle plus pack, got ' || v_alw;
    assert v_pack = 0, 'L4: an over-drawn pack still reported a spendable balance, got ' || v_pack;
    assert v_state = 'paused', 'L4: the pool is not paused before the top-up, got ' || v_state;
    assert not public._organisation_flow_admits_publish(v_org3),
        'L4: publishing was still admitted on an exhausted pool past its grace window';

    --    THE ASSERTION THIS BLOCK EXISTS FOR. Another 20 GB, bought while the runway
    --    is live and while THIS month is already 10 GB past what anything funded.
    --    The settlement window is empty (charged_from is already this period), so the
    --    balance becomes 20 + 20 = 40 and the readers subtract this month's 30 GB of
    --    overflow from that: allowance 240 against 230 consumed, 10 GB of runway for
    --    a 20 GB purchase, and the pause lifted. Ten of the twenty went on photos the
    --    school had already sent. That is the decided rule, not a leak: forgiving it
    --    would make the same consumption free or charged according to nothing but a
    --    calendar boundary, and it would contradict case J, which asserts precisely
    --    this arithmetic for a first pack bought mid-month.
    perform public.credit_organisation_flow_pack(v_org3, 20, now() + interval '365 days');
    select g.allowance_gb, g.pack_balance_gb, g.remaining_gb, g.state
      into v_alw, v_pack, v_rem, v_state
      from public.get_organisation_flow_pool(v_org3) g;
    assert v_alw = 240,
        'L4: an intra-month top-up did not raise the allowance by what was bought, got ' || v_alw;
    assert v_pack = 10,
        'L4: the intra-month top-up did not settle this month''s over-draw first, got ' || v_pack;
    assert v_rem = 10, 'L4: remaining is not the allowance less consumption, got ' || v_rem;
    assert v_state = 'critical',
        'L4: the top-up did not lift the pool out of pause, got ' || v_state;
    assert public._organisation_flow_admits_publish(v_org3),
        'L4: publishing was not readmitted once the top-up restored headroom';

    --    And the row says the same thing: the credit ADDED to the live remainder,
    --    because there was no closed period to settle, and the anchor stayed on this
    --    period because it was already here.
    select k.balance_gb, k.charged_from into v_gb, v_anchor
      from public.organisation_flow_pack k where k.organisation_id = v_org3;
    assert v_gb = 40,
        'L4: the intra-month credit did not carry the live balance forward, got ' || v_gb;
    assert v_anchor = date_trunc('month', now())::date,
        'L4: an intra-month credit moved charged_from off the current period';

    -- E. Internal and operator-only postures.
    assert not has_function_privilege('authenticated', 'public._flow_debit(uuid, bigint)', 'EXECUTE'),
        'E: authenticated can call _flow_debit';
    assert not has_function_privilege('authenticated', 'public._flow_pool_for_publisher(uuid)', 'EXECUTE'),
        'E: authenticated can call _flow_pool_for_publisher';
    assert not has_function_privilege('authenticated', 'public._organisation_flow_bundled_gb(uuid)', 'EXECUTE'),
        'E: authenticated can call _organisation_flow_bundled_gb';
    assert not has_function_privilege('authenticated', 'public._organisation_flow_pack_available(uuid, date)', 'EXECUTE'),
        'E: authenticated can call _organisation_flow_pack_available';
    assert not has_function_privilege('authenticated', 'public._organisation_flow_grace_window()', 'EXECUTE'),
        'E: authenticated can call _organisation_flow_grace_window';
    assert not has_function_privilege('authenticated', 'public._organisation_flow_admits_publish(uuid)', 'EXECUTE'),
        'E: authenticated can call _organisation_flow_admits_publish';
    assert not has_function_privilege('authenticated', 'public._organisation_flow_reconcile_exhaustion(uuid, date)', 'EXECUTE'),
        'E: authenticated can call _organisation_flow_reconcile_exhaustion';
    assert not has_function_privilege('authenticated', 'public.credit_organisation_flow_pack(uuid, numeric, timestamptz)', 'EXECUTE'),
        'E: authenticated can credit a Flow Expansion Pack';
    assert not has_table_privilege('authenticated', 'public.organisation_flow_period', 'SELECT'),
        'E: authenticated can select organisation_flow_period directly';
    assert not has_table_privilege('authenticated', 'public.organisation_flow_pack', 'SELECT'),
        'E: authenticated can select organisation_flow_pack directly';

    raise notice '0107 organisation flow pool: all assertions passed';
end $$;

rollback;
