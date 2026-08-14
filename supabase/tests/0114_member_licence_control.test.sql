-- 0114_member_licence_control.test.sql
--
-- The Members table's three-state licence control — None / Streaming /
-- Photographer — as ONE transaction (set_organisation_member_licence).
--
-- Contract under test:
--   A. Setting a product hands out a seat of that product and everything that
--      rides on it: the Flow bundle for a photographer, the receive entitlement
--      for a streaming seat.
--   B. Setting the product a member ALREADY holds writes nothing and raises
--      nothing, and does not churn the seat underneath them.
--   C. THE TWO TYPES RUN OUT SEPARATELY, IN BOTH DIRECTIONS. Photographer can be
--      exhausted while streaming is still assignable, and streaming can be
--      exhausted while photographer is still assignable. This is what the console
--      renders by disabling one option and not the other, so an unavailable option
--      is impossible to choose rather than refused after the press — and the
--      server has to agree with the screen or the disabled option is decoration.
--   D. No spare seat is a PLAIN raise, not a serialisation failure. The loser of a
--      race must not retry: a machine that auto-retries this is a machine handing
--      out a seat the Organisation does not have.
--   E. Changing product RELEASES the old seat through the function that owns that
--      product's release path, so the seat returns to the pool, the entitlement
--      follows it, and the audit row still fires.
--   F. None hands everything back.
--   G. THIS FUNCTION TAKES AN ACCOUNT, SO IT STILL REFUSES SOMEBODY WHO IS NOT AN
--      ACTIVE MEMBER — BUT THAT IS NO LONGER THE WHOLE STORY, AND THE DIFFERENCE
--      MATTERS. Holding a seat for somebody who has not arrived IS built now
--      (founder decision 2026-08-09, migration 0117): the seat is reserved against
--      the INVITATION, because an invited person has no membership row to point a
--      seat at, and the control that does it is
--      set_organisation_invitation_licence — proved in full by
--      0117_reservable_seat.test.sql.
--
--      What this case asserts is the boundary between the two controls. THIS
--      function is the MEMBERS table's control; it is keyed on an account_id and an
--      active membership, and handing it somebody who has only been invited must
--      still raise a sentence about the PERSON rather than silently doing nothing.
--      An earlier version of this case asserted that the refusal was the whole of
--      the shipped behaviour and that holding "was not built"; that framing is dead,
--      and the assertions below survive it because refusing an account that is not a
--      member is still exactly right for a function that only ever takes accounts.
--   H. A REMOVED member cannot be given a seat either. A29 deletes the membership
--      row on removal, so this is now the SAME refusal as case F's non-member — and
--      that is the point of keeping it: the console's "None - this person is no
--      longer a member" has to be backed by a server refusal whichever of the two
--      states the row is in.
--   I. A non-admin cannot move anybody's licence.

begin;

create or replace function pg_temp.become(p uuid) returns void
language sql as $$
    select set_config('request.jwt.claim.sub', p::text, true);
    select set_config('request.jwt.claims', json_build_object('sub', p::text)::text, true);
$$;

create or replace function pg_temp.admit_org_member(p_org uuid, p_account uuid)
returns void
language plpgsql as $$
begin
    insert into public.organisation_membership (organisation_id, account_id, role, state)
    values (p_org, p_account, 'member', 'active');
end;
$$;

do $$
declare
    v_admin uuid := gen_random_uuid();
    v_m1    uuid := gen_random_uuid();
    v_m2    uuid := gen_random_uuid();
    v_m3    uuid := gen_random_uuid();
    v_m4    uuid := gen_random_uuid();
    v_gone  uuid := gen_random_uuid();
    v_org   uuid;
    v_tok   text;
    v_inv   uuid;
    v_lic1  uuid;
    v_seen  uuid;
    v_prod  public.licence_product;
    v_bundle numeric;
    v_status text;
    v_source text;
    v_state  text;
    v_msg      text;
    v_sqlstate text;
    v_raised   boolean;
    v_n        int;
    v_audit    int;
begin
    insert into auth.users (id, email, email_confirmed_at) values
        (v_admin, 'lic-admin@test.local', now()), (v_m1, 'lic-m1@test.local', now()),
        (v_m2,    'lic-m2@test.local',    now()), (v_m3, 'lic-m3@test.local', now()),
        (v_m4,    'lic-m4@test.local',    now()), (v_gone, 'lic-gone@test.local', now());
    perform pg_temp.become(v_admin); perform public.create_account('lic-admin@test.local');
    perform pg_temp.become(v_m1);    perform public.create_account('lic-m1@test.local');
    perform pg_temp.become(v_m2);    perform public.create_account('lic-m2@test.local');
    perform pg_temp.become(v_m3);    perform public.create_account('lic-m3@test.local');
    perform pg_temp.become(v_m4);    perform public.create_account('lic-m4@test.local');
    perform pg_temp.become(v_gone);  perform public.create_account('lic-gone@test.local');

    perform pg_temp.become(v_admin);
    v_org := public.create_organisation('Cranleigh School', 'billing@cranleigh.test');

    -- TWO photographer seats and ONE streaming seat, deliberately asymmetric: the
    -- whole point of case C is that the two inventories are counted, exhausted and
    -- refused independently, and equal counts would let a single shared counter
    -- pass every assertion below.
    perform public.sync_organisation_subscription(v_org, 'lic-001', 2, 1, 'org', null);

    -- A22: cohort mint retired — admit members directly for seat-control setup.
    perform pg_temp.admit_org_member(v_org, v_m1);
    perform pg_temp.admit_org_member(v_org, v_m2);
    perform pg_temp.admit_org_member(v_org, v_m3);
    perform pg_temp.admit_org_member(v_org, v_gone);
    perform pg_temp.become(v_admin);
    perform public.remove_organisation_member(v_org, v_gone);

    -- ==================================================================
    -- A. Setting Photographer hands out a photographer seat and everything that
    --    rides on it.
    -- ==================================================================
    perform public.set_organisation_member_licence(v_org, v_m1, 'photographer');
    select r.licence_product, r.licence_id, r.flow_bundled_gb
      into v_prod, v_lic1, v_bundle
      from public.list_organisation_member_rows(v_org) r where r.account_id = v_m1;
    assert v_prod = 'photographer', 'A: the member did not end up on a photographer seat, got ' || coalesce(v_prod::text, '<null>');
    assert v_lic1 is not null, 'A: the members table did not name the seat that was handed out';
    assert v_bundle = 200,
        'A: a photographer seat did not confer its own 200 GB Flow bundle, got ' || coalesce(v_bundle::text, '<null>');
    assert public._flow_pool_for_publisher(v_m1) = v_org,
        'A: the photographer''s overflow is not funded by the Organisation that seated them';

    -- ==================================================================
    -- B. Re-selecting the SAME product is a no-op: the three-state control is a
    --    select, and re-choosing the current value must not churn the seat. If it
    --    revoked and re-assigned, the seat id would move and the audit log would
    --    fill with pairs of writes that describe nothing.
    -- ==================================================================
    select count(*) into v_n from public.audit_log a where a.target_id = v_org;
    perform public.set_organisation_member_licence(v_org, v_m1, 'photographer');
    select r.licence_id into v_seen
      from public.list_organisation_member_rows(v_org) r where r.account_id = v_m1;
    assert v_seen = v_lic1, 'B: re-selecting the current product moved the member onto a different seat';
    select count(*) into v_audit from public.audit_log a where a.target_id = v_org;
    assert v_audit = v_n,
        'B: a no-op wrote ' || (v_audit - v_n) || ' audit row(s); a revoke-and-reassign pair describes nothing that happened';

    -- ==================================================================
    -- C/D. THE TWO TYPES RUN OUT SEPARATELY. Photographer first.
    -- ==================================================================
    perform public.set_organisation_member_licence(v_org, v_m2, 'photographer');
    select count(*) into v_n from public.licence l
     where l.organisation_id = v_org and l.product = 'photographer' and l.assignee_id is null;
    assert v_n = 0, 'C: precondition — both photographer seats should now be handed out, spare = ' || v_n;
    select count(*) into v_n from public.licence l
     where l.organisation_id = v_org and l.product = 'streaming' and l.assignee_id is null;
    assert v_n = 1, 'C: precondition — the streaming seat should still be spare, spare = ' || v_n;

    --    Photographer is exhausted, so it is refused...
    v_raised := false; v_msg := ''; v_sqlstate := '';
    begin perform public.set_organisation_member_licence(v_org, v_m3, 'photographer');
    exception when others then v_raised := true; v_msg := sqlerrm; v_sqlstate := sqlstate; end;
    assert v_raised, 'C: a photographer seat was handed out when none was spare';
    assert v_msg like '%spare%' and v_msg like '%photographer%',
        'D: the no-spare refusal does not say which product ran out: ' || v_msg;
    --    NOT a serialisation failure. republish_stream_blob raises 40001 precisely
    --    because its caller is meant to re-read and retry; the opposite is wanted
    --    here. A client that auto-retried this would be trying to hand out a seat
    --    the Organisation does not own.
    assert v_sqlstate <> '40001',
        'D: running out of seats raised a serialisation failure, which invites an automatic retry';

    --    ...and nothing was half-done by the refusal.
    select r.licence_product into v_prod
      from public.list_organisation_member_rows(v_org) r where r.account_id = v_m3;
    assert v_prod is null, 'C: the refused assignment still left a licence on the row';

    --    ...WHILE STREAMING, WHICH HAS NOT RUN OUT, IS STILL ASSIGNABLE TO THE
    --    VERY SAME PERSON IN THE VERY SAME BREATH. This is the assertion the
    --    console's independently-disabled options rest on.
    perform public.set_organisation_member_licence(v_org, v_m3, 'streaming');
    select r.licence_product, r.flow_bundled_gb
      into v_prod, v_bundle
      from public.list_organisation_member_rows(v_org) r where r.account_id = v_m3;
    assert v_prod = 'streaming',
        'C: streaming was refused although a streaming seat was spare — the two inventories are not independent';
    assert v_bundle is null,
        'C: a streaming seat conferred a Flow bundle; a streaming seat only receives';
    select e.status, e.source into v_status, v_source
      from public.stream_entitlement e where e.account_id = v_m3;
    assert v_status = 'active' and v_source = 'school_sponsored',
        'A: the streaming seat did not light the sponsored receive entitlement, got ' || v_status || '/' || coalesce(v_source, '<null>');

    --    B, ON THE PRODUCT WHERE A CHURN IS ACTUALLY VISIBLE. assign_licence and
    --    revoke_licence write no audit row, so a photographer no-op that secretly
    --    revoked and re-assigned would leave no trace and the seat id could even
    --    come back the same. sponsor_stream_seat and withdraw_stream_sponsorship
    --    DO write one each, so re-selecting Streaming is where "writes nothing"
    --    can be observed rather than merely hoped for.
    select count(*) into v_n from public.audit_log a where a.target_id = v_org;
    perform public.set_organisation_member_licence(v_org, v_m3, 'streaming');
    select count(*) into v_audit from public.audit_log a where a.target_id = v_org;
    assert v_audit = v_n,
        'B: re-selecting Streaming wrote ' || (v_audit - v_n) ||
        ' audit row(s); the seat was withdrawn and re-sponsored for no reason';
    select e.status, e.source into v_status, v_source
      from public.stream_entitlement e where e.account_id = v_m3;
    assert v_status = 'active' and v_source = 'school_sponsored',
        'B: the re-selected streaming seat dropped the entitlement on the way through, got ' || v_status;

    -- ==================================================================
    -- C, THE OTHER DIRECTION. Now streaming is exhausted (1 of 1 held by m3) and
    --    photographer has a spare again once m2 hands theirs back. The same member
    --    must be refused streaming and granted photographer, which no single
    --    shared seat counter could produce.
    -- ==================================================================
    perform public.set_organisation_member_licence(v_org, v_m2, null);
    select r.licence_product into v_prod
      from public.list_organisation_member_rows(v_org) r where r.account_id = v_m2;
    assert v_prod is null, 'F: None did not hand the seat back, got ' || v_prod;
    select count(*) into v_n from public.licence l
     where l.organisation_id = v_org and l.product = 'photographer' and l.assignee_id is null;
    assert v_n = 1, 'F: the released photographer seat did not return to the pool, spare = ' || v_n;

    v_raised := false; v_msg := '';
    begin perform public.set_organisation_member_licence(v_org, v_m2, 'streaming');
    exception when others then v_raised := true; v_msg := sqlerrm; end;
    assert v_raised, 'C: a streaming seat was handed out when none was spare';
    assert v_msg like '%streaming%',
        'D: the no-spare refusal does not name the streaming product: ' || v_msg;

    perform public.set_organisation_member_licence(v_org, v_m2, 'photographer');
    select r.licence_product into v_prod
      from public.list_organisation_member_rows(v_org) r where r.account_id = v_m2;
    assert v_prod = 'photographer',
        'C: photographer was refused although a photographer seat was spare, while streaming was the exhausted product';

    -- ==================================================================
    -- E. CHANGING PRODUCT RELEASES THE OLD SEAT THROUGH ITS OWN RELEASE PATH.
    --    m3 goes streaming -> None, which must free the seat AND lapse the
    --    entitlement; then m1 goes photographer -> streaming, which must free the
    --    photographer seat, take the streaming one, and move the Flow bundle away.
    -- ==================================================================
    perform public.set_organisation_member_licence(v_org, v_m3, null);
    select e.status, e.source, e.sponsoring_organisation_id
      into v_status, v_source, v_seen
      from public.stream_entitlement e where e.account_id = v_m3;
    assert v_status = 'none',
        'E: releasing a streaming seat left the receive entitlement active, got ' || v_status;
    assert v_source is distinct from 'school_sponsored',
        'E: the sponsorship kept riding on a seat that was handed back';
    assert v_seen is null, 'E: the sponsoring organisation was left on a released entitlement';

    perform public.set_organisation_member_licence(v_org, v_m1, 'streaming');
    select r.licence_product, r.flow_bundled_gb
      into v_prod, v_bundle
      from public.list_organisation_member_rows(v_org) r where r.account_id = v_m1;
    assert v_prod = 'streaming', 'E: the member did not move onto the streaming seat, got ' || coalesce(v_prod::text, '<null>');
    assert v_bundle is null,
        'E: moving from photographer to streaming left a Flow bundle behind';
    assert not exists (select 1 from public.licence l where l.id = v_lic1 and l.assignee_id = v_m1),
        'E: the old photographer seat was not released';
    assert public._flow_pool_for_publisher(v_m1) is null,
        'E: a member with no photographer seat still resolves onto the Organisation for Flow';
    select e.status, e.source into v_status, v_source
      from public.stream_entitlement e where e.account_id = v_m1;
    assert v_status = 'active' and v_source = 'school_sponsored',
        'E: the move to streaming did not light the receive entitlement, got ' || v_status;

    -- ==================================================================
    -- G. THE BOUNDARY BETWEEN THE TWO LICENCE CONTROLS. See the header: seats CAN
    --    now be held for somebody who has not arrived (0117), but that is
    --    set_organisation_invitation_licence's job, keyed on the INVITATION. THIS
    --    function is keyed on an ACCOUNT and an active membership, so an invited
    --    person is still refused here, with a sentence about the person.
    -- ==================================================================
    select i.invitation_id into v_inv
      from public.invite_organisation_members_by_email(v_org, array['lic-m4@test.local']) i;
    assert v_inv is not null, 'G: precondition — the invitation should have been minted';

    select r.member_status, r.licence_product into v_state, v_prod
      from public.list_organisation_member_rows(v_org) r where r.invitation_id = v_inv;
    assert v_state = 'awaiting_email_verification',
        'G: the invited person is not shown as awaiting email verification, got ' || v_state;
    --    NOTHING HAS BEEN RESERVED FOR THEM YET, so the row carries no product. This
    --    is no longer "an invitation row cannot hold a licence" — it can, through
    --    set_organisation_invitation_licence — it is simply that nobody has given
    --    this one a seat. 0117_reservable_seat.test.sql asserts the other side.
    assert v_prod is null, 'G: an invitation row reported a licence nobody reserved for it';

    v_raised := false; v_msg := '';
    begin perform public.set_organisation_member_licence(v_org, v_m4, 'photographer');
    exception when others then v_raised := true; v_msg := sqlerrm; end;
    assert v_raised, 'G: a seat was handed to somebody who has not joined yet';
    --    THE SENTENCE MUST BE THIS FUNCTION'S OWN. assign_licence's D8 guard also
    --    says "is not an active member of organisation", so matching only on that
    --    phrase would pass even with this function's guard deleted — the delegate
    --    would refuse instead, with a message about a seat. The tail of the
    --    sentence is what distinguishes them, and it is the half an administrator
    --    whose members table has gone stale actually needs.
    assert v_msg like '%so a seat cannot be given to them%',
        'G: the refusal is the delegate''s seat-shaped message rather than this function''s person-shaped one: ' || v_msg;

    --    AND IT CONSUMED NOTHING. A refusal that quietly took the seat out of the
    --    pool would leave the Organisation paying for an empty chair. Counted with
    --    _seat_is_spare rather than `assignee_id is null` (0117): after this change
    --    those two differ, and it is the POOL this assertion is about, so it must
    --    ask the question the pool asks.
    select count(*) into v_n from public.licence l
     where l.organisation_id = v_org and l.product = 'photographer'
       and public._seat_is_spare(l.assignee_id, l.held_for_invitation_id);
    assert v_n = 1, 'G: the refused assignment consumed a spare seat anyway, spare = ' || v_n;

    --    The moment they are Active, the same call works and the seat is live
    --    IMMEDIATELY — no second step, no pending state, no reconciliation job.
    perform pg_temp.become(v_m4);
    perform public.accept_organisation_invitation(v_inv::text);
    perform pg_temp.become(v_admin);
    select r.member_status into v_state
      from public.list_organisation_member_rows(v_org) r where r.account_id = v_m4;
    assert v_state = 'active', 'G: accepting the invitation did not make the member active, got ' || v_state;

    perform public.set_organisation_member_licence(v_org, v_m4, 'photographer');
    select r.licence_product, r.flow_bundled_gb into v_prod, v_bundle
      from public.list_organisation_member_rows(v_org) r where r.account_id = v_m4;
    assert v_prod = 'photographer',
        'G: the licence did not go live the moment the member became active, got ' || coalesce(v_prod::text, '<null>');
    assert v_bundle = 200,
        'G: the newly seated photographer did not get their own 200 GB straight away, got ' || coalesce(v_bundle::text, '<null>');
    assert public._flow_admits_publish(v_m4),
        'G: a freshly seated photographer was not admitted to publish';

    --    AND A SEAT HANDED ROUND PEOPLE WHO NEVER PUBLISH STAYS WHOLE. Since
    --    2026-08-12 a photographer licence funds 200 GB per calendar month IN TOTAL,
    --    however many accounts hold it (ADR-0055 §2.3), so 200 GB above is no longer
    --    a constant -- it is this seat's REMAINDER, and a seat that had already
    --    funded somebody this month would read 0. What keeps it at 200 here is that a
    --    seat is spent by a DELIVERY and not by an assignment: nothing in this file
    --    calls _flow_debit, so no grant has ever been recorded against it. Case E
    --    released this very seat from m1 moments ago and it arrives at m4 intact.
    --    That is now a PROPERTY rather than an accident, so it is asserted rather
    --    than left to be inferred from a number that happens to match.
    assert not exists (
        select 1 from public.flow_usage_period f
          join public.licence l on l.id = f.funding_licence_id
         where l.organisation_id = v_org
           and f.period_start    = date_trunc('month', now())::date),
        'G: an assignment recorded a Flow grant against one of this Organisation''s seats; a seat '
        || 'is spent by a delivery, never by being handed to somebody';

    -- ==================================================================
    -- H. A REMOVED member cannot be given a seat. The console renders
    --    "None - this person is no longer a member" on that row, and this is what
    --    backs it.
    --
    --    A29 MADE THIS THE SAME STATE AS CASE F. Removal deletes the membership row,
    --    so v_gone is now indistinguishable from somebody who was never here, and
    --    both fail the same `state = 'active'` test on a row that must exist. The
    --    case is kept rather than folded into F because it asserts the reachable
    --    JOURNEY -- admitted, then removed -- rather than the never-a-member shape,
    --    and it is the journey the console control is drawn for.
    -- ==================================================================
    select count(*) into v_n from public.organisation_membership m
     where m.organisation_id = v_org and m.account_id = v_gone;
    assert v_n = 0, 'H: precondition -- the removal should have DELETED the membership row (A29)';

    v_raised := false; v_msg := '';
    begin perform public.set_organisation_member_licence(v_org, v_gone, 'streaming');
    exception when others then v_raised := true; v_msg := sqlerrm; end;
    assert v_raised, 'H: a removed member was handed a seat';
    assert v_msg like '%so a seat cannot be given to them%',
        'H: the removed-member refusal is not this function''s person-shaped sentence: ' || v_msg;

    -- ==================================================================
    -- I. A non-admin cannot move anybody's licence, including their own.
    -- ==================================================================
    perform pg_temp.become(v_m2);
    v_raised := false;
    begin perform public.set_organisation_member_licence(v_org, v_m2, null);
    exception when others then v_raised := true; end;
    assert v_raised, 'I: an ordinary member took their own seat away';
    v_raised := false;
    begin perform public.set_organisation_member_licence(v_org, v_m4, null);
    exception when others then v_raised := true; end;
    assert v_raised, 'I: an ordinary member took a colleague''s seat away';

    perform pg_temp.become(v_admin);
    select r.licence_product into v_prod
      from public.list_organisation_member_rows(v_org) r where r.account_id = v_m4;
    assert v_prod = 'photographer', 'I: the refused non-admin call still changed the seat';

    raise notice '0114 member licence control: all assertions passed';
end $$;

rollback;
