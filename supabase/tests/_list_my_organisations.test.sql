-- _list_my_organisations.test.sql
--
-- No ordinal: this change adds a read over existing tables and therefore needs
-- no migration (ADR-0050), so there is no ordinal to match. Follows the existing
-- precedent of _stream_blob_deliverable_to_recipient_principal.test.sql.
--
-- Contract under test:
--   A. An active member sees their Organisation, with its name and their role.
--   B. Counts are correct: member_count counts ACTIVE members only; seat_count
--      counts every seat the Organisation owns; assigned_seat_count counts only
--      the handed-out ones.
--   C. A REMOVED member sees nothing. Enumeration is a disclosure, and unlike
--      list_organisation_members (which applies no state filter and leaves
--      filtering to the caller) filtering is NOT the caller's job here.
--      A29 MADE THIS A RESIDUE GUARD RATHER THAN A LIVE PATH: removal now DELETES
--      the membership row, so an expelled account matches nothing here whether the
--      filter is present or not. The row below is inserted BY HAND for that
--      reason -- no RPC can produce one any more -- and the case is kept because a
--      guard that only matters for residue is exactly the guard somebody deletes
--      and then needs.
--   D. A stranger who was never a member sees nothing.
--   E. An account in two Organisations sees both.
--   F. An ordinary member -- not an admin -- still enumerates. The per-Organisation
--      reads keep their own admin gates; this one deliberately has none.

begin;

create or replace function pg_temp.become(p uuid) returns void
language sql as $$
    select set_config('request.jwt.claim.sub', p::text, true);
    select set_config('request.jwt.claims', json_build_object('sub', p::text)::text, true);
$$;

do $$
declare
    v_admin      uuid := gen_random_uuid();
    v_member     uuid := gen_random_uuid();
    v_removed    uuid := gen_random_uuid();
    v_stranger   uuid := gen_random_uuid();
    v_org        uuid;
    v_org2       uuid;
    v_licence    uuid;
    v_rows       integer;
    v_name       text;
    v_role       public.organisation_role;
    v_state      public.organisation_state;
    v_members    integer;
    v_seats      integer;
    v_assigned   integer;
begin
    insert into auth.users (id, email) values
        (v_admin,    'lmo-admin@test.local'),
        (v_member,   'lmo-member@test.local'),
        (v_removed,  'lmo-removed@test.local'),
        (v_stranger, 'lmo-stranger@test.local');

    perform pg_temp.become(v_admin);
    perform public.create_account('lmo-admin@test.local');
    perform pg_temp.become(v_member);
    perform public.create_account('lmo-member@test.local');
    perform pg_temp.become(v_removed);
    perform public.create_account('lmo-removed@test.local');
    perform pg_temp.become(v_stranger);
    perform public.create_account('lmo-stranger@test.local');

    perform pg_temp.become(v_admin);
    v_org  := public.create_organisation('Greenfield Preparatory', 'billing@greenfield.test');
    v_org2 := public.create_organisation('Rondebosch Junior', 'billing@rondebosch.test');

    -- The 'removed' row is written BY HAND, and since A29 that is the only way it
    -- can exist at all: remove_organisation_member deletes the row rather than
    -- flagging it, and migration 0128 purged the last rows that carried the flag.
    -- The enum value survives as vestigial, so this is still a legal row, and the
    -- filter under test must still refuse it.
    insert into public.organisation_membership (organisation_id, account_id, role, state)
    values (v_org, v_member,  'member', 'active'),
           (v_org, v_removed, 'member', 'removed');

    -- Seats are minted through the real reconcile rather than inserted by hand:
    -- a paid licence must carry a subscription (licence_paid_has_subscription)
    -- and must have owner_id NULL with organisation_id set
    -- (licence_exactly_one_owner). Going through the RPC satisfies both by
    -- construction and keeps the fixture honest about how seats really appear.
    perform public.sync_organisation_subscription(v_org, 'lmo-test-ref', 2, 1);

    select id into v_licence
      from public.licence
     where organisation_id = v_org and product = 'photographer'
     order by created_at
     limit 1;

    perform public.assign_licence(v_licence, v_member);

    -- CASE A + B: the admin sees the Organisation with correct counts.
    perform pg_temp.become(v_admin);
    select count(*)::integer into v_rows
      from public.list_my_organisations() where organisation_id = v_org;
    assert v_rows = 1,
        'A: the admin does not see their own Organisation exactly once, got ' || v_rows;

    select name, role, state, member_count, seat_count, assigned_seat_count
      into v_name, v_role, v_state, v_members, v_seats, v_assigned
      from public.list_my_organisations() where organisation_id = v_org;

    assert v_name = 'Greenfield Preparatory',
        'A: wrong name, got: ' || coalesce(v_name, '<null>');
    assert v_role = 'admin',
        'A: the creator is not reported as admin, got: ' || v_role::text;
    assert v_state = 'active',
        'A: a new Organisation should be active, got: ' || v_state::text;
    assert v_members = 2,
        'B: member_count must count ACTIVE members only (admin + member = 2), got ' || v_members;
    assert v_seats = 3,
        'B: seat_count must count every seat the Organisation owns, got ' || v_seats;
    assert v_assigned = 1,
        'B: assigned_seat_count must count handed-out seats only, got ' || v_assigned;

    -- CASE C: a removed member enumerates nothing. Residue since A29 -- the row
    -- above cannot arise from any RPC -- and refused all the same.
    perform pg_temp.become(v_removed);
    select count(*)::integer into v_rows from public.list_my_organisations();
    assert v_rows = 0,
        'C: a REMOVED member can still enumerate the Organisation -- this is a disclosure. Rows: ' || v_rows;

    -- CASE D: a stranger enumerates nothing.
    perform pg_temp.become(v_stranger);
    select count(*)::integer into v_rows from public.list_my_organisations();
    assert v_rows = 0,
        'D: a non-member sees rows, got ' || v_rows;

    -- CASE E: two Organisations, both returned, ordered by name.
    perform pg_temp.become(v_admin);
    select count(*)::integer into v_rows from public.list_my_organisations();
    assert v_rows = 2,
        'E: the admin belongs to two Organisations but sees ' || v_rows;

    -- CASE F: an ordinary member enumerates their one Organisation.
    perform pg_temp.become(v_member);
    select count(*)::integer into v_rows from public.list_my_organisations();
    assert v_rows = 1,
        'F: an ordinary member must still enumerate their Organisation, got ' || v_rows;

    select role into v_role from public.list_my_organisations() where organisation_id = v_org;
    assert v_role = 'member',
        'F: the ordinary member is reported with the wrong role, got: ' || v_role::text;

    raise notice '_list_my_organisations: all assertions passed';
end $$;

rollback;
