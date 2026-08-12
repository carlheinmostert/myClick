-- 0107_organisation_flow_pool.test.sql
--
-- REWRITTEN 2026-08-09 for ADR-0055 §2.3 as amended (commit d0fa80d1 on main).
-- The contract this file used to assert is now the OPPOSITE of the contract, and
-- the header is rewritten wholesale rather than patched, because the old one led
-- with "two organisation photographers share one pool (the whole point)". That was
-- the point; it is now the defect. Under the amendment:
--
--   * Each assigned photographer seat carries 200 GB metered to THE ACCOUNT
--     HOLDING IT. No colleague can spend it.
--   * The organisation pools EXACTLY ONE thing — the prepaid Flow Expansion Pack —
--     as a SINGLE GLOBAL balance with no per-photographer carve-outs. Whoever
--     overflows first draws first. There is deliberately no cap.
--   * Exhaustion, the ~80%/~90% warnings, the grace window and the publishing
--     pause are PER PHOTOGRAPHER. One teacher running out must NOT stop colleagues
--     publishing.
--
-- Contract under test:
--   A. A publisher with NO organisation seat debits their own period row and it is
--      attributed to NO organisation.
--   B. A publisher holding an ACCEPTED organisation photographer seat ALSO debits
--      their own period row — the same table — stamped with the organisation that
--      funds their overflow. The superseded organisation_flow_period is never
--      written by anything.
--   C. TWO ORGANISATION PHOTOGRAPHERS DO NOT SHARE A METER. Two rows, two
--      allowances, and neither can spend the other's. This is the headline
--      reversal of what this file used to assert.
--   D. A streaming-only organisation seat attaches no organisation and confers no
--      bundle — receiving is not publishing.
--   E. _flow_debit and the Flow helpers are internal, the pack credit and the
--      request settlement are operator-only, and every table behind them is
--      deny-all to authenticated.
--   F. THE DENOMINATOR BELONGS TO A PERSON. bundled_gb is 200 GB per PAID
--      photographer seat THAT ACCOUNT holds — not 200 x seats for the whole
--      organisation — recomputed on every debit, and consumed_gb tracks bytes_used
--      exactly.
--   G. get_organisation_dashboard returns EXACTLY ONE row for an admin, including
--      before anything has been bought or published, and ZERO for a stranger. It
--      deliberately returns NO summed allowance: there is no such quantity any
--      more, and a sum rendered as a denominator would recreate the pooled reading
--      in the browser.
--   H. The 80% and 90% warnings have a PER-PHOTOGRAPHER denominator, and each
--      photographer's own state moves ok -> warning -> critical as THEIR OWN
--      allowance fills.
--   I. OVERFLOW, AND THE ASSERTION THIS WHOLE AMENDMENT EXISTS FOR. Past their own
--      allowance one photographer goes grace, then paused, and a NEW publish by
--      THEM is refused — WHILE A COLLEAGUE PUBLISHES SUCCESSFULLY IN THE SAME
--      ORGANISATION AT THE SAME MOMENT. Under the pooled model that colleague was
--      stopped too. Nothing in the repository asserted this before today.
--   J. A prepaid pack extends the allowance of whoever overflowed, is drawn down
--      only AFTER their own bundle, and an EXPIRED pack extends nothing.
--   J2. Crediting a pack AFTER the previous one expired REPLACES the dead balance
--      rather than summing into it.
--   K. A personal publisher is never affected by any of this — INCLUDING one who
--      runs past 200 GB. exhausted_at is stamped only on organisation-attributed
--      rows, which is the settled scope decision that makes _flow_admits_publish
--      need no special case.
--   L. THE PACK SURVIVES THE CALENDAR-MONTH BOUNDARY, net of what earlier periods
--      drew on it, and the drawdown is now summed over every ATTRIBUTED ACCOUNT in
--      those periods rather than over one organisation row.
--   L3. AND THE PACK IS NOT CHARGED FOR OVERFLOW IT NEVER FUNDED. A month can
--      overflow FURTHER than the pack behind it. A top-up bought while the runway
--      is live must hand the school the whole of what it paid for.
--   L4. AND THE OTHER HALF OF THAT RULE: when the over-draw is in the month the
--      credit lands in, the top-up settles it first. Founder decision, 2026-07-28.
--
-- The multi-photographer prefix-share arithmetic — whose 200 GB is whose, and who
-- draws the shared pack first — is proved in 0113_per_photographer_flow.test.sql,
-- which exists for exactly that. This file proves the model change at the seams
-- the old one covered.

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
    v_ph2    uuid := gen_random_uuid();
    v_ph3    uuid := gen_random_uuid();
    v_org    uuid;
    v_org2   uuid;
    v_org3   uuid;
    v_tok1   text;
    v_tok2   text;
    v_tok    text;
    v_lic    uuid;
    v_click  uuid;
    v_click2 uuid;
    v_gkv    uuid;
    v_gkv2   uuid;
    v_blob   uuid;
    v_bytes  bigint;
    v_gb     numeric;
    v_gb2    numeric;
    v_pack   numeric;
    v_avail  numeric;
    -- The money ON the pack, as distinct from the headroom this period may draw on.
    -- They are different numbers and the difference is the whole of 0116.
    v_settled numeric;
    v_util   numeric;
    v_pend   date;
    v_pexp   timestamptz;
    v_anchor date;
    v_state  text;
    v_state2 text;
    v_n      int;
    v_members  int;
    v_invited  int;
    v_powned   int;
    v_passign  int;
    v_sowned   int;
    v_sassign  int;
    v_over   int;
    v_paused int;
    v_raised boolean;
    v_flag   boolean;
    v_orgid  uuid;
    -- One gigabyte, so the arithmetic below is readable rather than clever.
    c_gb     constant bigint := 1073741824;
    c_period constant date   := date_trunc('month', now())::date;
    c_prev   constant date   := (date_trunc('month', now()) - interval '1 month')::date;
begin
    insert into auth.users (id, email) values
        (v_admin, 'f-admin@test.local'), (v_p1, 'f-p1@test.local'),
        (v_p2, 'f-p2@test.local'),       (v_solo, 'f-solo@test.local'),
        (v_ph2, 'f-ph2@test.local'),     (v_ph3, 'f-ph3@test.local');
    perform pg_temp.become(v_admin); perform public.create_account('f-admin@test.local');
    perform pg_temp.become(v_p1);    perform public.create_account('f-p1@test.local');
    perform pg_temp.become(v_p2);    perform public.create_account('f-p2@test.local');
    perform pg_temp.become(v_solo);  perform public.create_account('f-solo@test.local');
    perform pg_temp.become(v_ph2);   perform public.create_account('f-ph2@test.local');
    perform pg_temp.become(v_ph3);   perform public.create_account('f-ph3@test.local');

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

    -- G.1 The dashboard answers before anything has been published. A school that
    --     has just bought seats must see honest zeros, not an empty screen.
    select d.member_count, d.invited_count,
           d.photographer_seats_owned, d.photographer_seats_assigned,
           d.streaming_seats_owned, d.streaming_seats_assigned,
           d.org_consumed_gb, d.pack_period_opening_gb,
           d.photographers_over_bundle, d.photographers_paused,
           d.period_start, d.period_end
      into v_members, v_invited, v_powned, v_passign, v_sowned, v_sassign,
           v_avail, v_pack, v_over, v_paused, v_anchor, v_pend
      from public.get_organisation_dashboard(v_org) d;
    assert v_members = 3, 'G.1: the dashboard miscounted active members, got ' || v_members;
    assert v_invited = 0, 'G.1: an Organisation with no addressed invitation reported one, got ' || v_invited;
    assert v_powned = 2, 'G.1: photographer_seats_owned is wrong, got ' || v_powned;
    assert v_passign = 0, 'G.1: seats were reported as handed out before any were, got ' || v_passign;
    assert v_sowned = 1, 'G.1: streaming_seats_owned is wrong, got ' || v_sowned;
    assert v_sassign = 0, 'G.1: streaming seats were reported as handed out before any were, got ' || v_sassign;
    assert v_avail = 0, 'G.1: an organisation that has published nothing reports consumption, got ' || v_avail;
    assert v_pack = 0, 'G.1: an organisation with no pack reports a balance, got ' || v_pack;
    assert v_over = 0, 'G.1: photographers were reported over their bundle before any published, got ' || v_over;
    assert v_paused = 0, 'G.1: photographers were reported paused before any published, got ' || v_paused;
    assert v_anchor = c_period, 'G.1: the dashboard named the wrong period, got ' || v_anchor;
    assert v_pend = (date_trunc('month', now()) + interval '1 month')::date,
        'G.1: period_end is not the start of the next month, got ' || v_pend;

    select count(*) into v_n from public.get_organisation_dashboard(v_org);
    assert v_n = 1, 'G.1: the dashboard did not return EXACTLY ONE row, got ' || v_n;

    --     AND IT RETURNS NO SUMMED ALLOWANCE. This is structural on purpose: the
    --     obvious missing column is "the organisation's Flow allowance", and there
    --     is no such quantity under the amendment. Sum(bundled_gb) across
    --     photographers is not an allowance, because no photographer may spend
    --     another's share of it, and shipping it under that name would recreate the
    --     pooled reading in the browser.
    assert pg_get_function_result('public.get_organisation_dashboard(uuid)'::regprocedure)
           not like '%allowance%',
        'G.1: the dashboard grew an organisation-wide allowance column, which is the pooled model coming back';

    -- A. Solo publisher -> their OWN period row, attributed to no organisation.
    perform public._flow_debit(v_solo, 1000);
    select f.bytes_used, f.organisation_id into v_bytes, v_orgid
      from public.flow_usage_period f
     where f.account_id = v_solo and f.period_start = c_period;
    assert v_bytes = 1000, 'A: solo publisher did not debit their own period row';
    assert v_orgid is null, 'A: a publisher with no organisation seat was attributed to one';

    -- Assign photographer seats to p1 and p2.
    perform pg_temp.become(v_admin);
    select l.id into v_lic from public.licence l
      where l.organisation_id = v_org and l.product = 'photographer' and l.assignee_id is null limit 1;
    perform public.assign_licence(v_lic, v_p1);
    select l.id into v_lic from public.licence l
      where l.organisation_id = v_org and l.product = 'photographer' and l.assignee_id is null limit 1;
    perform public.assign_licence(v_lic, v_p2);

    -- B. An organisation photographer debits THE SAME per-account meter, stamped
    --    with the organisation that funds their overflow. The write is no longer
    --    redirected; only the attribution is recorded.
    perform public._flow_debit(v_p1, 5000);
    select f.bytes_used, f.organisation_id into v_bytes, v_orgid
      from public.flow_usage_period f
     where f.account_id = v_p1 and f.period_start = c_period;
    assert v_bytes = 5000, 'B: an organisation photographer did not debit their own period row';
    assert v_orgid = v_org, 'B: the organisation that funds this photographer''s overflow was not stamped on the row';

    --    And the superseded table is a closed historical record: nothing writes it.
    assert not exists (select 1 from public.organisation_flow_period p
                        where p.organisation_id = v_org),
        'B: the superseded organisation-pooled row was still written';

    -- C. THE HEADLINE REVERSAL. Two organisation photographers do NOT share a
    --    meter. This file used to assert 7500 bytes on one organisation row and
    --    call it "the whole point"; the point is now that there is no such row.
    perform public._flow_debit(v_p2, 2500);
    select f.bytes_used into v_bytes from public.flow_usage_period f
     where f.account_id = v_p1 and f.period_start = c_period;
    assert v_bytes = 5000,
        'C: a colleague''s delivery moved this photographer''s meter, got ' || v_bytes;
    select f.bytes_used into v_bytes from public.flow_usage_period f
     where f.account_id = v_p2 and f.period_start = c_period;
    assert v_bytes = 2500,
        'C: the second photographer''s meter is not their own, got ' || v_bytes;
    select count(*) into v_n from public.flow_usage_period f
     where f.organisation_id = v_org and f.period_start = c_period;
    assert v_n = 2,
        'C: two organisation photographers did not produce two rows, got ' || v_n;

    -- D. A streaming seat attaches no organisation and confers no bundle.
    --
    --    The seat is assigned by a direct column write for the same reason the
    --    original case did it: sponsor_stream_seat is the only RPC that may assign
    --    an organisation streaming seat and it enforces founder decision D8, and
    --    v_solo deliberately holds no organisation membership. Stamping the column
    --    writes exactly what _flow_pool_for_publisher reads, which is all this case
    --    is about.
    perform pg_temp.become(v_admin);
    select l.id into v_lic from public.licence l
      where l.organisation_id = v_org and l.product = 'streaming' and l.assignee_id is null limit 1;
    update public.licence set assignee_id = v_solo where id = v_lic;
    perform public._flow_debit(v_solo, 40);
    select f.bytes_used, f.organisation_id into v_bytes, v_orgid
      from public.flow_usage_period f
     where f.account_id = v_solo and f.period_start = c_period;
    assert v_bytes = 1040, 'D: a streaming seat wrongly redirected the meter';
    assert v_orgid is null, 'D: a streaming seat attached an organisation to a publisher';
    assert public._flow_pool_for_publisher(v_solo) is null,
        'D: a streaming-only seat holder resolved onto an organisation';

    -- F. THE DENOMINATOR BELONGS TO A PERSON. Two assigned photographer seats used
    --    to make ONE 400 GB organisation bundle. They now make TWO 200 GB bundles,
    --    and 400 must appear nowhere.
    select f.bundled_gb, f.consumed_gb, f.period_end
      into v_gb, v_util, v_pend
      from public.flow_usage_period f
     where f.account_id = v_p1 and f.period_start = c_period;
    assert v_gb = 200,
        'F: bundled_gb is not this photographer''s OWN 200 GB, got ' || v_gb;
    assert v_util = round(5000::numeric / 1073741824, 6),
        'F: consumed_gb does not track bytes_used, got ' || v_util;
    assert v_pend = (date_trunc('month', now()) + interval '1 month')::date,
        'F: period_end is not the start of the next month, got ' || v_pend;
    select f.bundled_gb into v_gb2 from public.flow_usage_period f
     where f.account_id = v_p2 and f.period_start = c_period;
    assert v_gb2 = 200,
        'F: the second photographer''s bundle is not their own 200 GB, got ' || v_gb2;
    assert v_gb + v_gb2 = 400,
        'F: precondition — the two bundles should still sum to 400; what changed is that the sum is not an allowance';
    assert public._flow_bundled_gb(v_p1, c_period) = 200,
        'F: _flow_bundled_gb double-counted the signup trial alongside the paid seat, got '
        || public._flow_bundled_gb(v_p1, c_period);

    -- G.2 The dashboard's counts and its gate.
    perform pg_temp.become(v_admin);
    select d.photographer_seats_assigned, d.streaming_seats_assigned, d.org_consumed_gb
      into v_over, v_paused, v_avail
      from public.get_organisation_dashboard(v_org) d;
    assert v_over = 2, 'G.2: the dashboard miscounted handed-out photographer seats, got ' || v_over;
    assert v_paused = 1, 'G.2: the dashboard miscounted handed-out streaming seats, got ' || v_paused;
    assert v_avail = round(5000::numeric / 1073741824, 6) + round(2500::numeric / 1073741824, 6),
        'G.2: org_consumed_gb is not the sum of its photographers'' own meters, got ' || v_avail;
    perform pg_temp.become(v_solo);
    select count(*) into v_n from public.get_organisation_dashboard(v_org);
    assert v_n = 0, 'G.2: a stranger read the Organisation dashboard';
    select count(*) into v_n from public.list_organisation_member_rows(v_org);
    assert v_n = 0, 'G.2: a stranger read the Organisation members table';

    -- H. The warnings have a PER-PHOTOGRAPHER denominator. Push p1 to 85% of THEIR
    --    OWN 200 GB — which under the old model was 42.5% of a 400 GB pool and
    --    would not have warned at all.
    perform public._flow_debit(v_p1, 170 * c_gb - 5000);
    perform pg_temp.become(v_admin);
    select r.flow_state, r.flow_bundled_gb, r.flow_consumed_gb
      into v_state, v_gb, v_util
      from public.list_organisation_member_rows(v_org) r
     where r.account_id = v_p1;
    assert v_gb = 200, 'H: the members table reports the wrong bundle, got ' || v_gb;
    assert v_util = 170, 'H: the members table reports the wrong consumption, got ' || v_util;
    assert v_state = 'warning', 'H: 85% of a photographer''s own bundle is not a warning, got ' || v_state;

    --    And the colleague is untouched by it.
    select r.flow_state into v_state2 from public.list_organisation_member_rows(v_org) r
     where r.account_id = v_p2;
    assert v_state2 = 'ok',
        'H: a colleague''s state moved because somebody else filled their own bundle, got ' || v_state2;

    perform public._flow_debit(v_p1, 20 * c_gb);          -- 190 GB = 95% of 200
    select r.flow_state into v_state from public.list_organisation_member_rows(v_org) r
     where r.account_id = v_p1;
    assert v_state = 'critical', 'H: 95% of a photographer''s own bundle is not critical, got ' || v_state;

    -- I. OVERFLOW, GRACE, PAUSE — AND THE COLLEAGUE WHO KEEPS WORKING.
    perform public._flow_debit(v_p1, 20 * c_gb);          -- 210 GB, past their own 200
    select f.exhausted_at is not null, f.overflow_started_at is not null
      into v_raised, v_flag
      from public.flow_usage_period f
     where f.account_id = v_p1 and f.period_start = c_period;
    assert v_raised, 'I: crossing their own allowance did not stamp exhausted_at';
    assert v_flag, 'I: crossing their own bundle did not stamp overflow_started_at, which is the pack-priority key';
    perform pg_temp.become(v_admin);
    select r.flow_state into v_state from public.list_organisation_member_rows(v_org) r
     where r.account_id = v_p1;
    assert v_state = 'grace', 'I: an exhausted photographer inside the grace window is not grace, got ' || v_state;
    assert public._flow_admits_publish(v_p1),
        'I: publishing was paused inside the grace window';

    --    Age the exhaustion past the seven-day grace window. now() is frozen for
    --    this transaction, so the only way to express elapsed time is to move the
    --    stamp. THE UPDATE IS SCOPED TO ONE ACCOUNT, and that scoping is the whole
    --    case: under the pooled model there was one stamp and moving it paused
    --    everybody.
    update public.flow_usage_period
       set exhausted_at = now() - interval '8 days'
     where account_id = v_p1 and period_start = c_period;

    select r.flow_state into v_state from public.list_organisation_member_rows(v_org) r
     where r.account_id = v_p1;
    assert v_state = 'paused', 'I: an expired grace window is not paused, got ' || v_state;
    assert not public._flow_admits_publish(v_p1),
        'I: publishing was still admitted after this photographer''s grace window expired';

    --    THE COLLEAGUE IS NOT PAUSED. Same organisation, same period, same shared
    --    pack — and no stamp, because the stamp belongs to a person now.
    select f.exhausted_at into v_pexp from public.flow_usage_period f
     where f.account_id = v_p2 and f.period_start = c_period;
    assert v_pexp is null,
        'I: pausing one photographer stamped a colleague''s row too';
    assert public._flow_admits_publish(v_p2),
        'I: a colleague was paused because somebody else in the Organisation ran out';

    select d.photographers_over_bundle, d.photographers_paused
      into v_over, v_paused
      from public.get_organisation_dashboard(v_org) d;
    assert v_over = 1, 'I: the dashboard miscounted photographers over their bundle, got ' || v_over;
    assert v_paused = 1, 'I: the dashboard miscounted paused photographers, got ' || v_paused;

    --    And the wiring, for BOTH of them. The setup is the recipe 0097's gate test
    --    uses: a PEER Click (a family Click cannot enable streaming), can_capture
    --    stamped directly, and streaming turned on through its own RPC.
    perform pg_temp.become(v_p1);
    v_click := public.create_click(encode('greenfield-flow'::bytea, 'base64'), 'peer');
    select gkv.id into v_gkv from public.group_key_version gkv
     where gkv.click_id = v_click and gkv.version = 1;
    update public.membership
       set can_capture = true, capture_request_state = 'approved'
     where click_id = v_click and account_id = v_p1;
    perform public.set_streaming_enabled(v_click, true);

    perform pg_temp.become(v_p2);
    v_click2 := public.create_click(encode('greenfield-flow-2'::bytea, 'base64'), 'peer');
    select gkv.id into v_gkv2 from public.group_key_version gkv
     where gkv.click_id = v_click2 and gkv.version = 1;
    update public.membership
       set can_capture = true, capture_request_state = 'approved'
     where click_id = v_click2 and account_id = v_p2;
    perform public.set_streaming_enabled(v_click2, true);

    perform pg_temp.become(v_p1);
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

    --    THE ASSERTION THIS AMENDMENT EXISTS FOR, AND NOTHING IN THIS REPOSITORY
    --    MADE IT BEFORE TODAY. The colleague publishes, in the same Organisation,
    --    at the same moment, while their exhausted co-worker is refused. Under the
    --    pooled model this call raised.
    perform pg_temp.become(v_p2);
    v_blob := public.publish_stream_blob(
        v_click2, v_gkv2, 'stream-blobs/test/colleague-unaffected.bin',
        encode('wrap-key'::bytea, 'base64'),
        encode('face-regions'::bytea, 'base64'),
        array[]::uuid[], gen_random_uuid(), 1024);
    assert v_blob is not null,
        'I: a colleague could not publish while another photographer in the same Organisation was paused';

    -- J. A prepaid pack extends the allowance OF WHOEVER OVERFLOWED, and is drawn
    --    down only after their own bundle. p1 is 10 GB past their own 200; a 20 GB
    --    pack lifts THEIR allowance to 220, so 10 GB of pack is spent and 10 remain.
    perform public.credit_organisation_flow_pack(v_org, 20, now() + interval '365 days');
    perform pg_temp.become(v_admin);
    select d.pack_period_opening_gb, d.pack_available_gb
      into v_pack, v_avail
      from public.get_organisation_dashboard(v_org) d;
    assert v_pack = 20, 'J: the pack balance for this period is wrong, got ' || v_pack;
    assert v_avail = 10,
        'J: the pack was not drawn down after the photographer''s own bundle, got ' || v_avail;

    select r.flow_state, r.flow_pack_drawn_gb into v_state, v_gb
      from public.list_organisation_member_rows(v_org) r
     where r.account_id = v_p1;
    assert v_gb = 10,
        'J: the members table reports the wrong draw on the shared pack, got ' || v_gb;
    assert v_state = 'critical',
        'J: crediting a pack did not lift this photographer out of pause, got ' || v_state;
    assert public._flow_admits_publish(v_p1),
        'J: publishing is still paused after the pack restored headroom';

    --    And publishing works again, which is the half that matters to a school.
    perform pg_temp.become(v_p1);
    v_blob := public.publish_stream_blob(
        v_click, v_gkv, 'stream-blobs/test/flow-resumed.bin',
        encode('wrap-key'::bytea, 'base64'),
        encode('face-regions'::bytea, 'base64'),
        array[]::uuid[], gen_random_uuid(), 1024);
    assert v_blob is not null, 'J: publishing did not resume once the pack restored headroom';

    --    An EXPIRED pack extends nothing. Age it out and the photographer returns
    --    to exhausted.
    update public.organisation_flow_pack
       set expires_at = now() - interval '1 day'
     where organisation_id = v_org;
    perform public._flow_debit(v_p1, 1);   -- any debit re-reconciles the exhaustion
    perform pg_temp.become(v_admin);
    select d.pack_period_opening_gb, d.pack_settled_balance_gb
      into v_pack, v_settled
      from public.get_organisation_dashboard(v_org) d;
    assert v_pack = 0, 'J: an expired pack still reported spendable headroom, got ' || v_pack;

    --    J1. AND THE MONEY IS STILL REPORTED. This is the defect 0116 exists for.
    --        Until then the ONLY pack column this function returned was the headroom
    --        above, and the console printed it under the words "GB bought" -- so a
    --        school whose pack had lapsed was told it had bought nothing, directly
    --        above a headline saying its pack had run out. The balance it paid for
    --        was on organisation_flow_pack.balance_gb the whole time and no column
    --        exposed it. An expired pack still names its money.
    assert v_settled = 20,
        'J1: an expired pack stopped reporting the balance the school paid for, got ' || v_settled;
    select k.balance_gb into v_gb from public.organisation_flow_pack k
     where k.organisation_id = v_org;
    assert v_settled = v_gb,
        'J1: pack_settled_balance_gb is not organisation_flow_pack.balance_gb, got '
        || v_settled || ' against ' || v_gb;
    select r.flow_state into v_state from public.list_organisation_member_rows(v_org) r
     where r.account_id = v_p1;
    assert v_state = 'grace',
        'J: an expired pack did not put the photographer back into overflow, got ' || v_state;

    -- J2. AN EXPIRED PACK IS NOT RESURRECTED BY A LATER CREDIT. The 20 GB above is
    --     dead. Crediting a fresh 10 GB must leave 10 on the row, not 30: a school
    --     that buys 10 GB has bought 10 GB, and summing would clear an exhaustion
    --     against headroom nobody owns.
    perform public.credit_organisation_flow_pack(v_org, 10, now() + interval '365 days');
    select k.balance_gb into v_gb from public.organisation_flow_pack k
     where k.organisation_id = v_org;
    assert v_gb = 10,
        'J2: the stored pack balance summed into an expired one, got ' || v_gb;
    select d.pack_period_opening_gb into v_pack from public.get_organisation_dashboard(v_org) d;
    assert v_pack = 10,
        'J2: the replacement pack is not the balance it was bought at, got ' || v_pack;

    -- K. NONE OF THIS TOUCHED THE PERSONAL PUBLISHER, INCLUDING PAST 200 GB. This
    --    is the settled scope decision: bundled_gb is computed honestly for
    --    everybody, but exhausted_at is stamped only on ORGANISATION-attributed
    --    rows, so _flow_admits_publish needs no special case and the existing beta
    --    is not paused the moment somebody crosses their trial bundle.
    perform public._flow_debit(v_solo, 250 * c_gb);
    select f.bytes_used, f.bundled_gb, f.exhausted_at, f.organisation_id
      into v_bytes, v_gb, v_pexp, v_orgid
      from public.flow_usage_period f
     where f.account_id = v_solo and f.period_start = c_period;
    assert v_bytes = 250 * c_gb + 1040, 'K: the personal meter stopped tracking, got ' || v_bytes;
    assert v_gb = 200,
        'K: a personal publisher''s signup-trial bundle is not 200 GB, got ' || v_gb;
    assert v_orgid is null, 'K: the personal publisher acquired an organisation';
    assert v_pexp is null,
        'K: a personal publisher 50 GB past their bundle was stamped exhausted';
    assert public._flow_admits_publish(v_solo),
        'K: a personal publisher was paused, which the amendment''s scope excludes';

    -- L. THE PACK SURVIVES THE CALENDAR-MONTH BOUNDARY, and the drawdown is now
    --    summed over every ATTRIBUTED ACCOUNT rather than one organisation row. A
    --    SECOND organisation and a DEDICATED photographer are used: v_admin must
    --    not end up holding photographer seats in two organisations, because under
    --    the amendment that would genuinely give them a 400 GB bundle and put every
    --    number below out of reach of anyone reading them.
    perform pg_temp.become(v_admin);
    v_org2 := public.create_organisation('Riverside School', 'billing@riverside.test');
    perform public.sync_organisation_subscription(v_org2, 'web-flow-002', 1, 0, 'org', null);
    v_tok := public.create_organisation_invitation(
        v_org2, 'member'::public.organisation_role, now() + interval '7 days', 1);
    perform pg_temp.become(v_ph2); perform public.accept_organisation_invitation(v_tok);
    perform pg_temp.become(v_admin);
    select l.id into v_lic from public.licence l
      where l.organisation_id = v_org2 and l.product = 'photographer' and l.assignee_id is null limit 1;
    perform public.assign_licence(v_lic, v_ph2);
    perform public.credit_organisation_flow_pack(v_org2, 20, now() + interval '365 days');

    --    Now express "bought last month". now() is frozen, so elapsed time is
    --    produced by moving the stamps — the same direct-write device cases I and J
    --    already use, writing exactly the columns the helper reads. charged_from
    --    moves back one month, and LAST month's row for THIS PHOTOGRAPHER is
    --    stamped with 205 GB against their own 200 GB bundle, so 5 GB of that
    --    month's overflow was charged to the pack before this month began.
    update public.organisation_flow_pack
       set charged_from = c_prev
     where organisation_id = v_org2;
    --    THE SEAT IS NAMED ON THE ROW. Since 2026-08-12 an allowance carries WHICH
    --    photographer licence granted it (ADR-0055 section 2.3), and this is the only
    --    place in the suite that writes an allowance by hand. A fixture that left it
    --    null would be the one shape a reader could mistake for the real thing while
    --    it modelled a state _flow_debit cannot produce. The period is a CLOSED one,
    --    so it is outside every current-month remainder either way.
    insert into public.flow_usage_period
        (account_id, period_start, period_end, bytes_used, organisation_id, bundled_gb,
         funding_licence_id, updated_at)
    values
        (v_ph2, c_prev, c_period, 205 * c_gb, v_org2, 200, v_lic, now());

    perform public._flow_debit(v_ph2, 1 * c_gb);
    select d.pack_period_opening_gb, d.pack_expires_at into v_pack, v_pexp
      from public.get_organisation_dashboard(v_org2) d;
    assert v_pack = 15,
        'L: the pack did not carry across the month boundary net of what last month drew, got ' || v_pack;
    assert v_pexp > now() + interval '300 days',
        'L: the pack runway did not survive the month boundary';
    select r.flow_bundled_gb, r.flow_state into v_gb, v_state
      from public.list_organisation_member_rows(v_org2) r
     where r.account_id = v_ph2;
    assert v_gb = 200, 'L: the new period lost the seat bundle, got ' || v_gb;
    assert v_state = 'ok', 'L: one gigabyte into a 215 GB allowance is not ok, got ' || v_state;

    --    THE ALLOWANCE THE SURVIVING PACK BUYS, ASSERTED BEHAVIOURALLY rather than
    --    read off a column: 214 GB is inside 200 + 15 and 216 GB is not.
    perform public._flow_debit(v_ph2, 213 * c_gb);
    select f.exhausted_at into v_pexp from public.flow_usage_period f
     where f.account_id = v_ph2 and f.period_start = c_period;
    assert v_pexp is null,
        'L: 214 GB against a 200 GB bundle plus 15 GB of surviving pack was wrongly exhausted';
    perform public._flow_debit(v_ph2, 2 * c_gb);
    select f.exhausted_at into v_pexp from public.flow_usage_period f
     where f.account_id = v_ph2 and f.period_start = c_period;
    assert v_pexp is not null,
        'L: 216 GB against a 215 GB allowance was not exhausted, so the surviving pack was over-counted';

    --    AN EXPIRED PACK FUNDS NOTHING ACROSS THE BOUNDARY EITHER.
    update public.organisation_flow_pack
       set expires_at = now() - interval '1 day'
     where organisation_id = v_org2;
    perform public._flow_debit(v_ph2, 1);
    select d.pack_period_opening_gb into v_pack from public.get_organisation_dashboard(v_org2) d;
    assert v_pack = 0, 'L: an expired pack still funded a later period, got ' || v_pack;

    --    AND A CREDIT AFTER THAT EXPIRY REPLACES THE DEAD BALANCE AND RE-ANCHORS
    --    IT. Without the re-anchor, last month's 5 GB of overflow would be charged
    --    against a pack bought this month and the school would get less than it
    --    just paid for.
    perform public.credit_organisation_flow_pack(v_org2, 10, now() + interval '365 days');
    select k.balance_gb, k.charged_from into v_gb, v_anchor
      from public.organisation_flow_pack k where k.organisation_id = v_org2;
    assert v_gb = 10,
        'L: the expired balance was summed into rather than replaced, got ' || v_gb;
    assert v_anchor = c_period,
        'L: replacing an expired pack did not re-anchor charged_from to the current period';
    select d.pack_period_opening_gb into v_pack from public.get_organisation_dashboard(v_org2) d;
    assert v_pack = 10,
        'L: last month''s overflow was charged against a pack bought this month, got ' || v_pack;

    -- L3. THE OVER-DRAW, AND IT IS THE ONE SHAPE EVERY CASE ABOVE MISSES. In all of
    --     them the earlier month's overflow is SMALLER than the pack funding it, so
    --     overflow incurred and overflow funded are the same number. They come
    --     apart the moment a month runs past its pack, which is routine: the pause
    --     refuses only NEW publishes and only seven days after exhaustion, while
    --     _flow_debit keeps rolling in delivery bytes for photos already published.
    --     Reset this organisation to exactly that shape — a 20 GB pack anchored
    --     last month, and 230 GB drawn last month against a 200 GB bundle. Thirty
    --     gigabytes of overflow, of which the pack funded 20 and nothing funded the
    --     other 10. The current month's row is cleared so the closed-period
    --     arithmetic is the only thing under test.
    update public.organisation_flow_pack
       set balance_gb   = 20,
           charged_from = c_prev,
           expires_at   = now() + interval '365 days'
     where organisation_id = v_org2;
    update public.flow_usage_period
       set bytes_used = 230 * c_gb
     where account_id = v_ph2 and period_start = c_prev;
    delete from public.flow_usage_period
     where account_id = v_ph2 and period_start = c_period;

    --     The setup is right when this month may draw nothing. Asserting that
    --     BEFORE the top-up is what proves the block below reaches the over-draw
    --     branch rather than passing for an unrelated reason.
    select d.pack_period_opening_gb into v_pack from public.get_organisation_dashboard(v_org2) d;
    assert v_pack = 0, 'L3: a spent pack still reported a spendable balance, got ' || v_pack;

    --     THE ASSERTION THIS BLOCK EXISTS FOR. The school buys another 20 GB while
    --     the runway is STILL LIVE. It must receive 20 GB of headroom. Adding the
    --     purchase to the old balance while holding charged_from would subtract
    --     last month's 30 GB of INCURRED overflow from the combined 40 and leave 10.
    perform public.credit_organisation_flow_pack(v_org2, 20, now() + interval '365 days');
    select k.balance_gb, k.charged_from into v_gb, v_anchor
      from public.organisation_flow_pack k where k.organisation_id = v_org2;
    assert v_gb = 20,
        'L3: the credit did not settle the over-drawn balance before adding to it, got ' || v_gb;
    assert v_anchor = c_period,
        'L3: a credit on a LIVE runway did not re-anchor charged_from to the current period';
    select d.pack_period_opening_gb into v_pack from public.get_organisation_dashboard(v_org2) d;
    assert v_pack = 20,
        'L3: the school did not receive the headroom it just paid for, got ' || v_pack;

    -- L4. THE INTRA-MONTH TOP-UP, WHICH IS THE OTHER HALF OF THE SAME RULE. L3
    --     settles over-draw that happened in a CLOSED month. Here the over-draw is
    --     in the month the credit lands in, and the answer is deliberately the
    --     opposite: the top-up settles the debt first. Founder decision, 2026-07-28.
    --     A THIRD organisation and a THIRD photographer are used so this shape is
    --     reachable from a clean start, and so nothing above is rewritten out of
    --     reach of anyone reading it.
    perform pg_temp.become(v_admin);
    v_org3 := public.create_organisation('Hillcrest School', 'billing@hillcrest.test');
    perform public.sync_organisation_subscription(v_org3, 'web-flow-003', 1, 0, 'org', null);
    v_tok := public.create_organisation_invitation(
        v_org3, 'member'::public.organisation_role, now() + interval '7 days', 1);
    perform pg_temp.become(v_ph3); perform public.accept_organisation_invitation(v_tok);
    perform pg_temp.become(v_admin);
    select l.id into v_lic from public.licence l
      where l.organisation_id = v_org3 and l.product = 'photographer' and l.assignee_id is null limit 1;
    perform public.assign_licence(v_lic, v_ph3);

    --     A 20 GB pack bought THIS month: the credit anchors charged_from to the
    --     current period, which is exactly the state that makes the settlement
    --     window empty on the next credit.
    perform public.credit_organisation_flow_pack(v_org3, 20, now() + interval '365 days');

    --     Then 230 GB spent against the 200 GB bundle: 30 GB of overflow, 20 of it
    --     funded by the pack and 10 funded by nothing. The bytes are stamped rather
    --     than published for the same frozen-clock reason as every case above.
    --     The seat is named on the row, as in case L. Here the period IS the current
    --     one, so leaving it null would leave this seat's 200 GB looking unspent for
    --     the month it has plainly just funded.
    insert into public.flow_usage_period
        (account_id, period_start, period_end, bytes_used, organisation_id, bundled_gb,
         funding_licence_id, updated_at)
    values
        (v_ph3, c_period, (date_trunc('month', now()) + interval '1 month')::date,
         230 * c_gb, v_org3, 200, v_lic, now());
    perform public._organisation_flow_reconcile_exhaustion(v_org3, c_period);

    --     Age the exhaustion past the grace window so the photographer is genuinely
    --     paused before the top-up, which is what makes "readmitted" mean something.
    update public.flow_usage_period
       set exhausted_at = now() - interval '8 days'
     where account_id = v_ph3 and period_start = c_period;

    select d.pack_period_opening_gb, d.pack_available_gb into v_pack, v_avail
      from public.get_organisation_dashboard(v_org3) d;
    assert v_pack = 20, 'L4: the pre-top-up pack balance is wrong, got ' || v_pack;
    assert v_avail = 0, 'L4: an over-drawn pack still reported spendable headroom, got ' || v_avail;
    select r.flow_state into v_state from public.list_organisation_member_rows(v_org3) r
     where r.account_id = v_ph3;
    assert v_state = 'paused', 'L4: the photographer is not paused before the top-up, got ' || v_state;
    assert not public._flow_admits_publish(v_ph3),
        'L4: publishing was still admitted past the grace window';

    --     THE ASSERTION THIS BLOCK EXISTS FOR. Another 20 GB, bought while the
    --     runway is live and while THIS month is already 10 GB past what anything
    --     funded. The settlement window is empty, so the balance becomes 40 and the
    --     readers subtract this month's 30 GB of overflow from that: allowance 240
    --     against 230 consumed, 10 GB of runway for a 20 GB purchase, and the pause
    --     lifted. Ten of the twenty went on photos the school had already sent.
    perform public.credit_organisation_flow_pack(v_org3, 20, now() + interval '365 days');
    select k.balance_gb, k.charged_from into v_gb, v_anchor
      from public.organisation_flow_pack k where k.organisation_id = v_org3;
    assert v_gb = 40,
        'L4: the intra-month credit did not carry the live balance forward, got ' || v_gb;
    assert v_anchor = c_period,
        'L4: an intra-month credit moved charged_from off the current period';

    select d.pack_period_opening_gb, d.pack_available_gb into v_pack, v_avail
      from public.get_organisation_dashboard(v_org3) d;
    assert v_pack = 40,
        'L4: an intra-month top-up did not raise the pack by what was bought, got ' || v_pack;
    assert v_avail = 10,
        'L4: the intra-month top-up did not settle this month''s over-draw first, got ' || v_avail;
    select r.flow_state, r.flow_pack_drawn_gb into v_state, v_gb
      from public.list_organisation_member_rows(v_org3) r
     where r.account_id = v_ph3;
    assert v_gb = 30,
        'L4: the photographer''s draw on the shared pack is wrong, got ' || v_gb;
    assert v_state = 'critical',
        'L4: the top-up did not lift the photographer out of pause, got ' || v_state;
    assert public._flow_admits_publish(v_ph3),
        'L4: publishing was not readmitted once the top-up restored headroom';

    -- E. Internal and operator-only postures.
    assert not has_function_privilege('authenticated', 'public._flow_debit(uuid, bigint)', 'EXECUTE'),
        'E: authenticated can call _flow_debit';
    assert not has_function_privilege('authenticated', 'public._flow_pool_for_publisher(uuid)', 'EXECUTE'),
        'E: authenticated can call _flow_pool_for_publisher';
    --    THE SIGNATURE IS (uuid, date) SINCE 2026-08-12. has_function_privilege
    --    RESOLVES the signature it is handed, so naming the retired one-argument form
    --    here would raise "function does not exist" rather than fail an assertion --
    --    a test that errors out reads as a broken file, not as a posture regression.
    assert not has_function_privilege('authenticated', 'public._flow_bundled_gb(uuid, date)', 'EXECUTE'),
        'E: authenticated can call _flow_bundled_gb';
    --    And the helper it now wraps, which is where the whole ladder lives and which
    --    reads public.licence for any account it is handed.
    assert not has_function_privilege('authenticated', 'public._flow_bundle_grant(uuid, date)', 'EXECUTE'),
        'E: authenticated can call _flow_bundle_grant';
    assert not has_function_privilege('authenticated', 'public._flow_admits_publish(uuid)', 'EXECUTE'),
        'E: authenticated can call _flow_admits_publish';
    assert not has_function_privilege('authenticated', 'public._organisation_flow_pack_available(uuid, date)', 'EXECUTE'),
        'E: authenticated can call _organisation_flow_pack_available';
    assert not has_function_privilege('authenticated', 'public._organisation_flow_grace_window()', 'EXECUTE'),
        'E: authenticated can call _organisation_flow_grace_window';
    assert not has_function_privilege('authenticated', 'public._organisation_flow_reconcile_exhaustion(uuid, date)', 'EXECUTE'),
        'E: authenticated can call _organisation_flow_reconcile_exhaustion';
    assert not has_function_privilege('authenticated', 'public._organisation_account_for_address(text)', 'EXECUTE'),
        'E: authenticated can enumerate accounts by address';
    assert not has_function_privilege('authenticated', 'public.credit_organisation_flow_pack(uuid, numeric, timestamptz)', 'EXECUTE'),
        'E: authenticated can credit a Flow Expansion Pack';
    assert not has_function_privilege('authenticated', 'public.settle_organisation_seat_change_request(uuid, text)', 'EXECUTE'),
        'E: authenticated can settle their own seat-change request';

    --    THE THREE RETIRED FUNCTIONS ARE GENUINELY GONE, not merely unused. Each
    --    one returned an ORGANISATION-wide allowance or an ORGANISATION-wide
    --    exhaustion, which are the quantities the amendment abolishes. Leaving a
    --    half-true function granted is the same live lie as leaving a stale comment.
    assert to_regprocedure('public.get_organisation_flow_pool(uuid)') is null,
        'E: get_organisation_flow_pool still exists; it reports an organisation allowance that no longer exists';
    assert to_regprocedure('public._organisation_flow_bundled_gb(uuid)') is null,
        'E: _organisation_flow_bundled_gb still exists; assigned seats x 200 as ONE allowance is the abolished quantity';
    --    AND THE ONE-ARGUMENT _flow_bundled_gb IS GONE TOO (0122). Its body answered
    --    "200 GB per applicable photographer licence they hold" -- the per-PERSON
    --    reading the founder decision of 2026-08-12 replaced with a per-LICENCE one.
    --    create or replace cannot change an argument list, so leaving it standing
    --    beside the two-argument form would leave a live function returning the
    --    superseded number to anything that still called it.
    assert to_regprocedure('public._flow_bundled_gb(uuid)') is null,
        'E: the one-argument _flow_bundled_gb still exists; it answers the per-holder allowance the seat rule replaced';
    assert to_regprocedure('public._organisation_flow_admits_publish(uuid)') is null,
        'E: _organisation_flow_admits_publish still exists; the pause is per photographer now';

    --    THE PER-ACCOUNT METER IS DENY-ALL, and it is about to hold every account's
    --    billing position. It was asserted nowhere before this wave.
    assert not has_table_privilege('authenticated', 'public.flow_usage_period', 'SELECT'),
        'E: authenticated can select flow_usage_period directly';
    assert not has_table_privilege('anon', 'public.flow_usage_period', 'SELECT'),
        'E: anon can select flow_usage_period directly';
    assert not has_table_privilege('authenticated', 'public.organisation_flow_period', 'SELECT'),
        'E: authenticated can select organisation_flow_period directly';
    assert not has_table_privilege('authenticated', 'public.organisation_flow_pack', 'SELECT'),
        'E: authenticated can select organisation_flow_pack directly';
    assert not has_table_privilege('authenticated', 'public.organisation_seat_change_request', 'SELECT'),
        'E: authenticated can select organisation_seat_change_request directly';

    --    And the client surface the console actually calls IS granted, so this
    --    block cannot pass by everything simply being absent.
    assert has_function_privilege('authenticated', 'public.get_organisation_dashboard(uuid)', 'EXECUTE'),
        'E: authenticated cannot call get_organisation_dashboard';
    assert has_function_privilege('authenticated', 'public.list_organisation_member_rows(uuid)', 'EXECUTE'),
        'E: authenticated cannot call list_organisation_member_rows';
    assert not has_function_privilege('anon', 'public.get_organisation_dashboard(uuid)', 'EXECUTE'),
        'E: anon can call get_organisation_dashboard';
    assert not has_function_privilege('anon', 'public.list_organisation_member_rows(uuid)', 'EXECUTE'),
        'E: anon can call list_organisation_member_rows';

    raise notice '0107 per-photographer flow: all assertions passed';
end $$;

rollback;
