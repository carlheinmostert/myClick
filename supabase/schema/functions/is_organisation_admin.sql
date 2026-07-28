-- public.is_organisation_admin
--
-- CANONICAL DEFINITION. This file is the single source of truth for this function: edit it IN
-- PLACE (ADR-0050). Do NOT add a migration to change it.

-- ---------------------------------------------------------------------------
-- is_organisation_admin(organisation_id) — is the caller an ACTIVE admin of an
-- ACTIVE organisation?
--
-- Gates every organisation-scoped write. A 'removed' membership never admits,
-- whatever its role, and a non-member has no row at all.
--
-- THE ORGANISATION'S OWN STATE IS PART OF THE GATE (founder decision D7,
-- 2026-07-28). organisation.state is active / suspended / closed. Because this one
-- predicate stands in front of seat minting, sponsoring, withdrawal, governance,
-- the subscription reconcile and the seat inventory read, putting the check here
-- means a suspended or closed organisation loses its entire write surface the
-- instant the column changes — one line, no sweep, no second code path to keep in
-- step. Slice 1 deliberately ships no suspend_organisation RPC and does NOT sweep
-- a suspended organisation's live sponsorships; suspension is a billing act and
-- both belong to the payments slice that wires the processor. The accepted
-- consequence in the meantime is written down in the plan and in design section
-- 4.5: a suspended school's already-sponsored parents keep receiving until that
-- slice ships, because the entitlement follows the SEAT and nothing here frees a
-- seat on a state change.
-- ---------------------------------------------------------------------------
create or replace function public.is_organisation_admin(p_organisation_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
    select exists (
        select 1
        from public.organisation_membership m
        join public.organisation o
          on o.id = m.organisation_id
        where m.organisation_id = p_organisation_id
          and m.account_id = auth.uid()
          and m.role = 'admin'
          and m.state = 'active'
          and o.state = 'active'
    );
$$;

comment on function public.is_organisation_admin(uuid) is
    'ADR-0055 — true when the caller is an active admin of an ACTIVE organisation. The gate for every organisation-scoped write, so a suspended or closed organisation loses that whole surface in one predicate (founder decision D7). It does NOT lapse live sponsorships: that sweep belongs to the payments slice.';

revoke execute on function public.is_organisation_admin(uuid) from public, anon;
grant execute on function public.is_organisation_admin(uuid)  to authenticated;
