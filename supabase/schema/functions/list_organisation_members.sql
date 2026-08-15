-- public.list_organisation_members
--
-- CANONICAL DEFINITION (ADR-0050). Edit in place; never via a migration.

-- ---------------------------------------------------------------------------
-- list_organisation_members(organisation_id)
-- Admin-gated INSIDE the query: a non-admin gets an empty result rather than an
-- error, matching list_pending_capture_requests.
--
-- The return type changed in 0112 (four contact columns). CREATE OR REPLACE cannot
-- do that, so 0112 carries the drop + create; this file carries the end state.
-- Post-0112 a replay here is an ACL-preserving no-op; against a database that has
-- not had 0112 it fails loudly on the return type, which is correct.
--
-- THE READ DOES NOT TOUCH auth.users AND MUST NEVER START. The address comes off
-- the membership row, written by create_organisation and by
-- accept_organisation_invitation, and by nothing else. Anyone adding a join here
-- to "freshen" the value is undoing the founder decision the column exists to
-- implement — the snapshot is a historical fact about ONE relationship and
-- deliberately does not follow a later change to the account.
-- supabase/tests/0112_organisation_member_contact_email.test.sql case N asserts
-- this structurally, against pg_get_functiondef.
--
-- It DOES join public.account, for closed_at only, and LEFT so the roster cannot
-- lose a row to a join even though the FK makes that unreachable.
--
-- ROW SEMANTICS ARE UNCHANGED from 0104. No closed_at filter, no state filter: a
-- closed account still lists, because an admin must see who holds a seat in order
-- to take it back. A closed account's ADDRESS is absent because close_account
-- erased it; the CASE below is defence in depth for a row closed before 0112
-- shipped.
--
-- SINCE A29 THERE ARE NO REMOVED ROWS TO LIST (ADR-0059). Removal deletes the
-- membership row, so the absent state filter now describes residue rather than a
-- reachable state. It is deliberately still absent: filtering here would hide a
-- vestigial row from the only admin who could tell us it exists. This header used
-- to explain that a removed member kept showing their address (ADR-0057 §6) so the
-- row an admin reads to work out who they ejected stayed legible — that reading now
-- lives on the Organisation audit row, which carries the subject's recorded address
-- captured at removal.
--
-- contact_email_status IS RETURNED FROM THE SERVER rather than inferred in the
-- browser, because escapeHtml(null) renders "" — a silently blank PII cell, which
-- is both a no-silent-fallback violation and exactly the "a made-up label would be
-- worse" failure the shipped copy warns against. A closed vocabulary makes every
-- empty cell explain itself.
-- ---------------------------------------------------------------------------
create or replace function public.list_organisation_members(p_organisation_id uuid)
returns table (
    account_id                uuid,
    role                      public.organisation_role,
    state                     public.organisation_member_state,
    joined_at                 timestamptz,
    removed_at                timestamptz,
    contact_email             text,
    contact_email_provenance  public.organisation_contact_provenance,
    contact_email_recorded_at timestamptz,
    contact_email_status      text
)
language sql
stable
security definer
set search_path = ''
as $$
    select m.account_id,
           m.role,
           m.state,
           m.joined_at,
           m.removed_at,
           case when a.closed_at is null then m.contact_email             end as contact_email,
           case when a.closed_at is null then m.contact_email_provenance  end as contact_email_provenance,
           case when a.closed_at is null then m.contact_email_recorded_at end as contact_email_recorded_at,
           case
               when a.closed_at is not null     then 'account_closed'
               when m.contact_email is not null then 'on_record'
               else 'none_recorded'
           end as contact_email_status
      from public.organisation_membership m
      left join public.account a on a.id = m.account_id
     where m.organisation_id = p_organisation_id
       and public.is_organisation_admin(p_organisation_id)
     order by m.joined_at;
$$;

comment on function public.list_organisation_members(uuid) is
    'ADR-0055 / ADR-0057 — the admin roster read. Non-admins get an empty result, not an error. Returns the address this Organisation RECORDED (never a live resolution of auth.users), its provenance and its date, plus contact_email_status — on_record / none_recorded / account_closed — so an empty cell explains itself. Row semantics are unchanged from 0104: closed members still list, and no state filter is applied — though since A29 removal DELETES the membership row, so there are no removed rows left to return.';

revoke execute on function public.list_organisation_members(uuid) from public, anon;
grant execute on function public.list_organisation_members(uuid)  to authenticated;
