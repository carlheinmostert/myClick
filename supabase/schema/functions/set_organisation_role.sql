-- public.set_organisation_role
--
-- CANONICAL DEFINITION (ADR-0050). Edit in place; never via a migration.

-- ---------------------------------------------------------------------------
-- set_organisation_role(organisation_id, account_id, role)
-- Admin-gated. Refuses to remove the LAST active admin — an organisation with
-- no admin is unmanageable and has a live subscription attached to it.
--
-- THE ORGANISATION ROW IS LOCKED BEFORE THE COUNT. The last-admin guard counts
-- rows it does not write, which is textbook write skew: under READ COMMITTED (and
-- under REPEATABLE READ — Postgres detects write skew only at SERIALIZABLE) two
-- concurrent calls demoting or removing DIFFERENT admins each see one survivor,
-- both pass, and the organisation lands on zero active admins. Since
-- is_organisation_admin gates invite, role-set and every seat write, that state
-- cannot be recovered through any RPC. Locking the organisation row makes
-- set_organisation_role and remove_organisation_member mutually exclusive per
-- organisation; both take the SAME lock FIRST, so they cannot deadlock against one
-- another. (A29 retired reinstate_organisation_member, which was the third.)
--
-- IT ONLY TOUCHES AN ACTIVE MEMBER, AND IT SAYS SO WHEN IT TOUCHES NOBODY. The
-- state filter and the row-count check are one fix seen from two sides. Without
-- the filter, granting 'admin' to an account carrying a vestigial 'removed' row
-- writes role = 'admin' onto it, and list_organisation_members hands that straight
-- to the portal. A29 makes such a row unreachable rather than merely unwanted --
-- removal deletes the membership -- so the filter now guards residue instead of a
-- live state, and it stays for exactly that reason. Without the row-count
-- check, a mistyped account id or a grant to somebody who has not yet redeemed
-- their invitation matches zero rows, returns void, and writes an audit entry
-- corroborating a change that never happened. The audit append moves inside the
-- success branch for the same reason.
-- ---------------------------------------------------------------------------
create or replace function public.set_organisation_role(
    p_organisation_id uuid,
    p_account_id      uuid,
    p_role            public.organisation_role
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_admins  int;
    v_changed boolean := false;
begin
    if not public.is_organisation_admin(p_organisation_id) then
        raise exception 'set_organisation_role: caller is not an admin of %', p_organisation_id
            using errcode = 'insufficient_privilege';
    end if;

    perform 1 from public.organisation o
      where o.id = p_organisation_id
        for update;

    if p_role = 'member' then
        select count(*) into v_admins
          from public.organisation_membership m
         where m.organisation_id = p_organisation_id
           and m.role = 'admin' and m.state = 'active'
           and m.account_id <> p_account_id;
        if v_admins = 0 then
            raise exception 'set_organisation_role: refusing to demote the last active admin';
        end if;
    end if;

    update public.organisation_membership
       set role = p_role
     where organisation_id = p_organisation_id
       and account_id = p_account_id
       and state = 'active';

    get diagnostics v_changed = row_count;
    if not v_changed then
        raise exception 'set_organisation_role: % has no ACTIVE membership row in %; invite them instead',
            p_account_id, p_organisation_id;
    end if;

    -- A41: ONE audit row. This used to write the identical detail to both logs under the
    -- identical action string; there is one log now, and the audience is what makes it
    -- reachable by this Organisation's Seat-Admins as well as by the operator.
    perform public._audit_append(
        null, 'organisation.role_set', 'organisation', p_organisation_id,
        jsonb_build_object('account_id', p_account_id, 'role', p_role),
        p_audience => 'organisation', p_organisation_id => p_organisation_id
    );
end;
$$;

comment on function public.set_organisation_role(uuid, uuid, public.organisation_role) is
    'ADR-0055 — admin grants or revokes organisation governance. Refuses to demote the last active admin, under a lock on the organisation row so two concurrent demotions cannot leave zero admins. Only ever touches an ACTIVE membership row, and raises rather than reporting success when it changed nothing.';

revoke execute on function public.set_organisation_role(uuid, uuid, public.organisation_role) from public, anon;
grant execute on function public.set_organisation_role(uuid, uuid, public.organisation_role)  to authenticated;
