-- public.forget_my_organisation_email
--
-- CANONICAL DEFINITION (ADR-0050). Edit in place; never via a migration.

-- ---------------------------------------------------------------------------
-- forget_my_organisation_email(organisation default null) -> organisations changed
--
-- THE MEMBER'S OWN ERASURE RIGHT, AND WHY THERE IS NO CONSENT CEREMONY.
--
-- Carl has ruled out an in-app approval prompt, and that is right: using an
-- address for email and account purposes does not need a ceremony. But the
-- strength a consent gate would have provided has to come from somewhere, and it
-- comes from here — an objection that BINDS. Any member erases what an
-- Organisation holds, and while their stamp stands no Organisation-side writer
-- may record an address. Only the member puts one back
-- (record_my_organisation_email).
--
-- So the ceremony is not up front and blocking; it is available, self-service, and
-- one-way against the party that would otherwise decide alone. That is the
-- rectification/erasure hook (POPIA s.24 / GDPR Art 16-17, 21) a DPIA reader looks
-- for, and it is reachable today: the console signs in ordinary members, and the
-- control sits OUTSIDE the admin region.
--
-- p_organisation_id null means EVERY Organisation the caller belongs to. Somebody
-- exercising this right should not have to enumerate who holds their address.
--
-- ROWS WITH NOTHING RECORDED ARE STILL VISITED, deliberately: the stamp is what
-- forecloses a FUTURE snapshot, and a member objecting before anyone records
-- anything is the case most worth honouring.
--
-- The cursor takes rows FOR UPDATE in a stable organisation_id order, so the same
-- member in two tabs serialises rather than deadlocks.
-- ---------------------------------------------------------------------------
create or replace function public.forget_my_organisation_email(p_organisation_id uuid default null)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_caller uuid := auth.uid();
    v_org    uuid;
    v_count  integer := 0;
begin
    if v_caller is null then
        raise exception 'forget_my_organisation_email: no authenticated principal'
            using errcode = 'insufficient_privilege';
    end if;

    for v_org in
        select m.organisation_id
          from public.organisation_membership m
         where m.account_id = v_caller
           and (p_organisation_id is null or m.organisation_id = p_organisation_id)
           -- Idempotent: a row already erased AND already stamped is skipped, so a
           -- second call returns 0 rather than re-auditing.
           and (m.contact_email is not null or m.contact_email_forgotten_at is null)
         order by m.organisation_id
           for update
    loop
        update public.organisation_membership
           set contact_email              = null,
               contact_email_provenance   = null,
               contact_email_recorded_at  = null,
               -- coalesce: the FIRST objection is the one on record. A later call
               -- does not move the date.
               contact_email_forgotten_at = coalesce(contact_email_forgotten_at, now())
         where organisation_id = v_org
           and account_id      = v_caller;

        perform public._audit_append(
            null, 'organisation.member_email_forgotten', 'organisation', v_org,
            jsonb_build_object('account_id', v_caller, 'at_request_of', 'member'));
        v_count := v_count + 1;
    end loop;

    return v_count;
end;
$$;

comment on function public.forget_my_organisation_email(uuid) is
    'ADR-0057 — the member''s own erasure right over the address an Organisation holds for them, in one Organisation or in all of them. Erases the value and stamps the objection; while that stamp stands no Organisation-side writer may record an address, and only the member''s own record_my_organisation_email clears it. This is where the strength a consent ceremony would have provided lives instead. Returns the number of Organisations changed.';

revoke execute on function public.forget_my_organisation_email(uuid) from public, anon;
grant  execute on function public.forget_my_organisation_email(uuid)  to authenticated;
