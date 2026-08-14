-- 0104_organisation_foundation.test.sql
--
-- Contract under test:
--   A. create_organisation mints the organisation AND the caller's admin membership.
--   B. is_organisation_admin is true for the creator, false for a stranger.
--   C. The tables are deny-all: authenticated has no direct select.
--   D. create_organisation is self-scoped: an unauthenticated caller raises.
--   E. A SUSPENDED ORGANISATION HAS NO ADMINS (founder decision D7). The state
--      guard lives in is_organisation_admin, which gates every organisation-scoped
--      write, so suspending an organisation removes its whole write surface in one
--      predicate. Closing it does the same. The guard is scoped to the
--      ORGANISATION, not to the account, and it changes no membership row: the
--      same admin still passes for a DIFFERENT organisation, and the suspended
--      organisation's own membership row is still active/admin throughout. That is
--      what "one line, no sweep, no second code path" means, and it is the half
--      Task 1 can reach. The other half — that every function gated on the
--      predicate therefore refuses — needs the whole surface and is asserted in
--      case O of 0108_organisation_sponsored_receive.test.sql.

begin;

create or replace function pg_temp.become(p uuid) returns void
language sql as $$
    select set_config('request.jwt.claim.sub', p::text, true);
    select set_config('request.jwt.claims', json_build_object('sub', p::text)::text, true);
$$;

do $$
declare
    v_a       uuid := gen_random_uuid();
    v_b       uuid := gen_random_uuid();
    v_org     uuid;
    v_org2    uuid;
    v_role    public.organisation_role;
    v_state   public.organisation_member_state;
    v_raised  boolean := false;
begin
    insert into auth.users (id, email) values
        (v_a, 'org-a@test.local'), (v_b, 'org-b@test.local');
    perform pg_temp.become(v_a); perform public.create_account('org-a@test.local');
    perform pg_temp.become(v_b); perform public.create_account('org-b@test.local');

    -- A. Creation mints the org and the creator's admin membership.
    perform pg_temp.become(v_a);
    v_org := public.create_organisation('Greenfield School', 'billing@greenfield.test');
    assert v_org is not null, 'A: create_organisation returned null';

    select m.role, m.state into v_role, v_state
      from public.organisation_membership m
     where m.organisation_id = v_org and m.account_id = v_a;
    assert v_role = 'admin', 'A: creator is not admin';
    assert v_state = 'active', 'A: creator membership is not active';

    -- B. Admin predicate.
    perform pg_temp.become(v_a);
    assert public.is_organisation_admin(v_org), 'B: creator not seen as admin';
    perform pg_temp.become(v_b);
    assert not public.is_organisation_admin(v_org), 'B: stranger seen as admin';

    -- C. Deny-all.
    assert not has_table_privilege('authenticated', 'public.organisation', 'SELECT'),
        'C: authenticated can select organisation directly';
    assert not has_table_privilege('authenticated', 'public.organisation_membership', 'SELECT'),
        'C: authenticated can select organisation_membership directly';

    -- D. No principal -> raise.
    perform set_config('request.jwt.claim.sub', '', true);
    perform set_config('request.jwt.claims', '', true);
    begin
        perform public.create_organisation('Nobody', 'n@test.local');
    exception when others then
        v_raised := true;
    end;
    assert v_raised, 'D: create_organisation did not raise without a principal';

    -- E. A SUSPENDED ORGANISATION HAS NO ADMINS (founder decision D7). There is no
    --    suspend_organisation RPC in slice 1 — suspension is a billing act and
    --    belongs to the payments slice — so the column is stamped directly here.
    --    That is the same device the plan uses everywhere a state cannot be reached
    --    through an RPC that does not exist yet, and it writes exactly the column
    --    the guard reads.
    perform pg_temp.become(v_a);
    assert public.is_organisation_admin(v_org), 'E: precondition — the creator should still be admin';
    update public.organisation set state = 'suspended' where id = v_org;
    assert not public.is_organisation_admin(v_org),
        'E: an admin of a SUSPENDED organisation still passes the gate';

    --    The guard is on the ORGANISATION, not on the account. The same admin
    --    opening a second organisation still passes for that one, so suspending a
    --    school does not disable the human — which is what makes one predicate a
    --    safe place to put a billing state.
    v_org2 := public.create_organisation('Riverside School', 'billing@riverside.test');
    assert public.is_organisation_admin(v_org2),
        'E: suspending one organisation took the admin''s rights over another';
    assert not public.is_organisation_admin(v_org),
        'E: opening a second organisation restored the suspended one';

    --    And it changes NO membership row. The suspended organisation's admin is
    --    still an active admin of it; only the organisation's own state moved. That
    --    is the whole of D7's "one line, no sweep, no second code path to keep in
    --    step" — if this ever needed a membership sweep, un-suspending a school
    --    would need one too, and neither exists. (Said as "reinstating a school"
    --    before A29; the word now names a retired member-level verb and nothing
    --    else, so it is spelled out here to stop the two being read as one thing.)
    select m.role, m.state into v_role, v_state
      from public.organisation_membership m
     where m.organisation_id = v_org and m.account_id = v_a;
    assert v_role = 'admin' and v_state = 'active',
        'E: suspension rewrote the membership row instead of gating on organisation.state';

    update public.organisation set state = 'closed' where id = v_org;
    assert not public.is_organisation_admin(v_org),
        'E: an admin of a CLOSED organisation still passes the gate';
    update public.organisation set state = 'active' where id = v_org;
    assert public.is_organisation_admin(v_org),
        'E: reactivating the organisation did not restore its admin';

    raise notice '0104 organisation foundation: all assertions passed';
end $$;

rollback;
