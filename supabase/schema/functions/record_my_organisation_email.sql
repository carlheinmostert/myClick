-- public.record_my_organisation_email
--
-- CANONICAL DEFINITION (ADR-0050). Edit in place; never via a migration.

-- ---------------------------------------------------------------------------
-- record_my_organisation_email(organisation default null) -> organisations changed
--
-- THE WAY BACK. Without it, "forget my address" is a one-way door with no handle:
-- an addressed invitation is the only other thing that clears the objection, and
-- accept_organisation_invitation's active-member short-circuit means an existing
-- member can never reach that path. A design where the undo is unreachable and the
-- copy implies otherwise is worse than no undo at all.
--
-- It is also how a member VOLUNTEERS an address — pressing it before any admin
-- records anything is a legitimate and useful act.
--
-- THIS IS THE ONLY FUNCTION IN THE REPO THAT MAY CONTAIN
-- `contact_email_forgotten_at = null`, and that is the enforcement: the column's
-- mutual-exclusion CHECK means recording over a standing objection REQUIRES
-- clearing it in the same statement, so a reviewer greps for that assignment and
-- finds exactly one caller — the member's own. Do not add a second.
--
-- Always 'snapshot', never 'confirmed'. The member re-consenting is not the member
-- proving control of a mailbox to this Organisation; only redeeming an addressed
-- invitation is that.
--
-- Silent where an address cannot be resolved (unconfirmed, or a closed account):
-- the objection is still cleared, so the Organisation may record one later. That
-- is what "I withdraw my objection" means, independently of whether there is an
-- address to write today.
-- ---------------------------------------------------------------------------
create or replace function public.record_my_organisation_email(p_organisation_id uuid default null)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_caller  uuid := auth.uid();
    v_address text;
    v_org     uuid;
    v_count   integer := 0;
begin
    if v_caller is null then
        raise exception 'record_my_organisation_email: no authenticated principal'
            using errcode = 'insufficient_privilege';
    end if;

    v_address := public._organisation_contact_email(v_caller);

    for v_org in
        select m.organisation_id
          from public.organisation_membership m
         where m.account_id = v_caller
           and m.state = 'active'
           and (p_organisation_id is null or m.organisation_id = p_organisation_id)
           -- Nothing to do only when there is already an address AND no objection.
           and (m.contact_email is null or m.contact_email_forgotten_at is not null)
         order by m.organisation_id
           for update
    loop
        update public.organisation_membership
           set contact_email              = v_address,
               contact_email_provenance   = case when v_address is null then null
                                                 else 'snapshot'::public.organisation_contact_provenance end,
               contact_email_recorded_at  = case when v_address is null then null else now() end,
               contact_email_forgotten_at = null
         where organisation_id = v_org
           and account_id      = v_caller;

        perform public._audit_append(
            null, 'organisation.member_email_recorded', 'organisation', v_org,
            jsonb_build_object('account_id', v_caller, 'source', 'snapshot',
                               'at_request_of', 'member'));
        v_count := v_count + 1;
    end loop;

    return v_count;
end;
$$;

comment on function public.record_my_organisation_email(uuid) is
    'ADR-0057 — the member withdraws their objection and lets an Organisation hold their address again, in one Organisation or in all of them. The ONLY thing that clears contact_email_forgotten_at, and therefore the only function in the repo that may assign it null. Always records ''snapshot'', never ''confirmed'': re-consenting is not proving control of a mailbox. Returns the number of Organisations changed.';

revoke execute on function public.record_my_organisation_email(uuid) from public, anon;
grant  execute on function public.record_my_organisation_email(uuid)  to authenticated;
