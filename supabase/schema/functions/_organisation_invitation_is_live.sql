-- public._organisation_invitation_is_live
--
-- CANONICAL DEFINITION (ADR-0050). Edit in place; never via a migration.

-- ---------------------------------------------------------------------------
-- _organisation_invitation_is_live(invitation) -> boolean
--
-- ONE DEFINITION OF "STILL WAITING FOR SOMEBODY". Before this, the same three
-- clauses were written out four times -- peek_organisation_invitation,
-- get_organisation_dashboard's invited_count, invite_organisation_members_by_email's
-- already_invited probe, and list_organisation_member_rows' status CASE. A reserved
-- seat is released by exactly this predicate going false (0117), so a fifth hand-
-- written copy is how the seat and the invited count would come to disagree about
-- what "live" means -- one showing a person as Invited while the other has already
-- handed their seat to somebody else.
--
-- THIS IS THE ADDRESSED FORM. `used_count = 0` is right because an addressed
-- invitation is forced to max_uses = 1 by organisation_invitation_addressed_single_
-- use (0114), so "used at all" and "fully used" are the same question for it. It is
-- deliberately NOT the general cohort-link form, which asks
-- `max_uses is null or used_count < max_uses` -- a reusable bearer link is still
-- live after its first redemption, and a seat must never be held against one anyway
-- (a cohort link names nobody, so the seat would have no arrival to wait for and
-- could be redeemed by any link-holder). set_organisation_invitation_licence
-- refuses an unaddressed invitation for that reason.
--
-- peek_organisation_invitation is therefore NOT converted onto this helper: it reads
-- cohort links, whose liveness is the other predicate. list_organisation_member_rows
-- is not converted either -- it must distinguish CANCELLED from EXPIRED, which a
-- boolean cannot carry. The two that ARE converted, here and in
-- get_organisation_dashboard / invite_organisation_members_by_email, are the two that
-- ask this exact addressed question.
--
-- STABLE, not IMMUTABLE: it reads a table and calls now(). That also means it can
-- never be used in a CHECK constraint or an index predicate, which is why 0117's
-- constraints are structural (assignee xor reservation) and the release is derived
-- at read time instead.
--
-- A MISSING INVITATION IS NOT LIVE. `not found` yields no row and the aggregate
-- below returns false rather than null, so a dangling pointer frees the seat instead
-- of wedging it. The foreign key makes that unreachable today; this is what it does
-- if it ever becomes reachable.
-- ---------------------------------------------------------------------------
create or replace function public._organisation_invitation_is_live(p_invitation_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
    select coalesce((
        select i.revoked_at is null
           and i.expiry >= now()
           and i.used_count = 0
          from public.organisation_invitation i
         where i.id = p_invitation_id
    ), false);
$$;

comment on function public._organisation_invitation_is_live(uuid) is
    'The ONE definition of a live ADDRESSED invitation - not revoked, not expired, not yet redeemed. A seat held for an invitation (0117) is released by this predicate going false, which is what makes cancel and expiry both free and simultaneous with nothing running: no cron, no trigger, no stamp. Deliberately the addressed form (used_count = 0), because an addressed invitation is forced to max_uses = 1; the reusable cohort link asks the other question and peek_organisation_invitation keeps it. Returns false for an invitation that does not exist, so a dangling pointer frees the seat rather than wedging it. Internal: granted to nobody.';

revoke all on function public._organisation_invitation_is_live(uuid) from public, anon, authenticated;
