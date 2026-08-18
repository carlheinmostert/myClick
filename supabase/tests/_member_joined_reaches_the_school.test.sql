-- _member_joined_reaches_the_school.test.sql
--
-- A41 follow-through. NO MIGRATION, so no ordinal: this pins a change to one canonical
-- function file (accept_organisation_invitation), and function bodies are not migration
-- work (ADR-0050). It is named like _credit_organisation_flow_pack_audit.test.sql for the
-- same reason.
--
-- WHAT THIS FILE IS FOR. 0133 merged the two audit logs and promoted the Organisation's
-- pre-A24 history into the Seat-Admin's view. accept_organisation_invitation was outside
-- that merge's scope -- correctly, because it never paired with the retired table -- so it
-- kept writing at audience 'operator', and 0133's own header flagged the result: a school
-- could see the four joins that had already happened and none of the joins after.
--
-- An audit log that shows you your history and then silently stops recording the same
-- event is worse than one that never showed it, because the reader cannot tell "nobody
-- joined" from "nothing was written down". This file pins the repair, and pins the two
-- ways the repair itself could go wrong: writing a SECOND row instead of promoting the
-- one (the dual write A41 exists to abolish), and letting the promoted row leak sideways
-- into a Click admin's feed.
--
-- Contract under test:
--   A. A fresh acceptance is visible to the Seat-Admin AT ALL. This is the hole.
--   B. It is visible EXACTLY ONCE. One event, one row -- not the operator/organisation
--      pair that made list_organisation_flow_topups report every top-up twice.
--   C. The operator's view is not narrowed by the promotion. Audience is a ladder of
--      reach: the operator reads audit_log directly and still sees the event, now with
--      organisation_id filled in rather than null.
--   D. History and future agree, and neither duplicates the other. A promoted historical
--      row and a fresh join stand side by side in one list, once each.
--   E. The row does not leak to a Click admin.
--   F. It still carries no address. Widening WHO may read a row is not licence to widen
--      WHAT it says, and the audit environment is retained indefinitely (A42 owed).

begin;

create or replace function pg_temp.become(p uuid) returns void
language sql as $$
    select set_config('request.jwt.claim.sub', p::text, true);
    select set_config('request.jwt.claims', json_build_object('sub', p::text)::text, true);
$$;

create or replace function pg_temp.become_operator() returns void
language sql as $$
    select set_config('request.jwt.claim.sub', '', true);
    select set_config('request.jwt.claims', '', true);
$$;

create or replace function pg_temp.mint_addressed(p_org uuid, p_email text)
returns text
language plpgsql as $$
declare v_id text;
begin
    select i.invitation_id::text into v_id
      from public.invite_organisation_members_by_email(
          p_org, array[p_email], 'member'::public.organisation_role,
          now() + interval '7 days') i
     where i.outcome = 'invited';
    if v_id is null then
        raise exception 'mint_addressed: invite of % failed', p_email;
    end if;
    return v_id;
end;
$$;

do $$
declare
    v_admin    uuid := gen_random_uuid();
    v_joiner   uuid := gen_random_uuid();
    v_clicker  uuid := gen_random_uuid();
    v_org      uuid;
    v_click    uuid;
    v_token    text;
    v_back     uuid;
    v_n        int;
    v_aud      public.audit_audience;
    v_orgid    uuid;
    v_detail   jsonb;
    v_hist     timestamptz := now() - interval '90 days';
begin
    insert into auth.users (id, email, email_confirmed_at) values
        (v_admin,   'mj-admin@test.local',   now()),
        (v_joiner,  'mj-joiner@test.local',  now()),
        (v_clicker, 'mj-clicker@test.local', now());
    perform pg_temp.become(v_admin);   perform public.create_account('mj-admin@test.local');
    perform pg_temp.become(v_joiner);  perform public.create_account('mj-joiner@test.local');
    perform pg_temp.become(v_clicker); perform public.create_account('mj-clicker@test.local');

    perform pg_temp.become(v_admin);
    v_org := public.create_organisation('Member Joined School', 'billing@mj.test');

    -- A HISTORICAL JOIN, in the shape 0133's step 3c leaves behind: audience
    -- 'organisation', organisation_id set, no partner row anywhere. Planted directly
    -- because the backfill runs inside the migration and the migration has already run by
    -- the time this file executes -- the backfill's own arms are proven against a seeded
    -- pre-A41 world at apply time, not from here. What this row is here to do is stand
    -- next to a fresh join in case D and show the two do not multiply.
    insert into public.audit_log
        (click_id, organisation_id, actor_id, action, target_kind, target_id,
         detail, audience, created_at)
    values
        (null, v_org, v_admin, 'organisation.member_joined', 'organisation', v_org,
         jsonb_build_object('account_id', v_admin, 'role', 'member'),
         'organisation'::public.audit_audience, v_hist);

    v_token := pg_temp.mint_addressed(v_org, 'mj-joiner@test.local');

    perform pg_temp.become(v_joiner);
    v_back := public.accept_organisation_invitation(v_token);
    assert v_back = v_org, 'setup: the accept did not return the Organisation';

    -- =====================================================================
    -- A. THE HOLE ITSELF. A join that happened after A41 reaches the school.
    --
    --    Before this change the row was written at audience 'operator' with a null
    --    organisation_id, so it failed BOTH halves of list_organisation_audit_log's
    --    predicate. A Seat-Admin watching a member join saw nothing appear.
    -- =====================================================================
    perform pg_temp.become(v_admin);

    select count(*) into v_n
      from public.list_organisation_audit_log(v_org) r
     where r.action = 'organisation.member_joined'
       and r.created_at > v_hist;
    assert v_n = 1,
        'A: a Seat-Admin sees ' || v_n || ' rows for a join that just happened; the audit log '
        || 'records history and then stops';

    -- =====================================================================
    -- B. EXACTLY ONCE, AND THAT IS THE POINT OF DOING IT THIS WAY.
    --
    --    The alternative repair -- keep the operator row and append a second row at
    --    audience 'organisation' -- would satisfy A and be wrong: two rows, one event, one
    --    action string. That is the shape that made list_organisation_flow_topups report
    --    every top-up twice until it gained an audience filter. Asserted at the TABLE, so
    --    it fails here rather than in whatever reader is written next.
    -- =====================================================================
    select count(*) into v_n
      from public.audit_log a
     where a.action = 'organisation.member_joined'
       and a.target_id = v_org
       and a.created_at > v_hist;
    assert v_n = 1,
        'B: one join wrote ' || v_n || ' audit rows; the promotion became a dual write';

    select a.audience, a.organisation_id into v_aud, v_orgid
      from public.audit_log a
     where a.action = 'organisation.member_joined'
       and a.target_id = v_org
       and a.created_at > v_hist;
    assert v_aud = 'organisation',
        'B: the surviving join row is audience ' || v_aud || ', so no Seat-Admin can read it';
    assert v_orgid = v_org,
        'B: the join row names no Organisation, so list_organisation_audit_log cannot find it '
        || 'even at the right audience';

    -- =====================================================================
    -- C. THE OPERATOR LOSES NOTHING.
    --
    --    Audience is a ladder of REACH, not a label of ownership: the operator reads
    --    audit_log directly and sees every row at every audience. Promoting this row
    --    widens the school's reach and takes nothing from the operator -- who in fact
    --    gains organisation_id, which the old operator-audience row left null.
    -- =====================================================================
    perform pg_temp.become_operator();

    select count(*) into v_n
      from public.audit_log a
     where a.action = 'organisation.member_joined'
       and a.target_id = v_org;
    assert v_n = 2,
        'C: the operator sees ' || v_n || ' join rows for this Organisation, expected the '
        || 'historical one and the fresh one';

    -- And it still names the person who actually acted. accept_organisation_invitation
    -- runs as the INVITEE, so the actor on a join is the person who joined -- not the
    -- admin who sent the link. That is the fact the room is being asked for.
    select count(*) into v_n
      from public.audit_log a
     where a.action = 'organisation.member_joined'
       and a.target_id = v_org
       and a.created_at > v_hist
       and a.actor_id = v_joiner;
    assert v_n = 1,
        'C: the fresh join row does not name the joiner as its actor';

    -- =====================================================================
    -- D. HISTORY AND FUTURE IN ONE LIST, ONCE EACH.
    --
    --    The whole point of the change: the two eras agree. Neither the promotion of the
    --    historical row nor the repair of the writer makes the other appear twice.
    -- =====================================================================
    perform pg_temp.become(v_admin);

    select count(*) into v_n
      from public.list_organisation_audit_log(v_org) r
     where r.action = 'organisation.member_joined';
    assert v_n = 2,
        'D: the Seat-Admin sees ' || v_n || ' joins where one is history and one is fresh';

    select count(distinct r.id) into v_n
      from public.list_organisation_audit_log(v_org) r
     where r.action = 'organisation.member_joined';
    assert v_n = 2,
        'D: the two join rows are not two distinct rows; something is being listed twice';

    -- =====================================================================
    -- E. IT DOES NOT LEAK SIDEWAYS.
    --
    --    fetch_audit_log requires audience 'click' AND organisation_id IS NULL. The row
    --    this change creates carries an organisation_id for the first time, so it is
    --    excluded by construction rather than by the null comparison that used to do it
    --    accidentally. Asserted because the accident is exactly what A41 removed.
    -- =====================================================================
    perform pg_temp.become(v_clicker);
    v_click := public.create_click(encode('sealed-mj'::bytea, 'base64'), 'peer');

    select count(*) into v_n
      from public.fetch_audit_log(v_click) f
     where f.action = 'organisation.member_joined';
    assert v_n = 0,
        'E: a Click admin can read ' || v_n || ' of the Organisation''s join rows';

    -- =====================================================================
    -- F. WIDER READERSHIP IS NOT WIDER CONTENT.
    --
    --    The row now reaches the school, and it still says only who and in what role. The
    --    address stays out: audit is retained indefinitely until A42 sets a period, and
    --    remove_organisation_member remains the ONE writer permitted to store an address,
    --    because removal deletes the row its subject could otherwise be resolved from.
    --    Joining deletes nothing.
    -- =====================================================================
    perform pg_temp.become_operator();
    select a.detail into v_detail
      from public.audit_log a
     where a.action = 'organisation.member_joined'
       and a.target_id = v_org
       and a.created_at > v_hist;

    assert v_detail ? 'account_id', 'F: the join row does not say who joined';
    assert v_detail ? 'role',       'F: the join row does not say in what role';
    assert v_detail::text not like '%mj-joiner@test.local%',
        'F: the join row carries the joiner''s address into the retained audit environment';
    assert v_detail::text not like '%@%',
        'F: the join row carries something address-shaped: ' || v_detail::text;
end;
$$;

rollback;
