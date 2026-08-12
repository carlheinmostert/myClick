-- public.list_organisation_seats
--
-- CANONICAL DEFINITION (ADR-0050). Edit in place; never via a migration.

-- ---------------------------------------------------------------------------
-- list_organisation_seats(organisation_id)
-- Admin-gated inside the query: a non-admin gets an empty result.
--
-- IT CARRIES THE RESERVATION SINCE 0117, because otherwise this inventory says a
-- held seat is SPARE — the one screen whose whole job is answering "where did my
-- seats go" would be the one surface that could not see where one of them went.
-- held_for_invitation_id is returned raw rather than as a boolean: a caller that
-- needs to know WHO it is held for can join it to the invitation, and a caller that
-- only needs "is it out of the pool" tests it for null alongside assignee_id.
--
-- A LAPSED RESERVATION STILL SHOWS ITS POINTER. The column is the raw stored value,
-- not _seat_is_spare's answer, so a seat whose invitation was cancelled or expired
-- reads as held here while being genuinely spare everywhere that counts. That is
-- deliberate — this is an inventory of what is written on the row — but it is the
-- one thing a reader of this function must not mistake for the pool arithmetic. The
-- dashboard's *_seats_held columns are the numbers that answer that question, and
-- they apply the liveness predicate.
-- ---------------------------------------------------------------------------
create or replace function public.list_organisation_seats(p_organisation_id uuid)
returns table (
    licence_id             uuid,
    product                public.licence_product,
    assignee_id            uuid,
    held_for_invitation_id uuid
)
language sql
stable
security definer
set search_path = ''
as $$
    select l.id, l.product, l.assignee_id, l.held_for_invitation_id
      from public.licence l
     where l.organisation_id = p_organisation_id
       and public.is_organisation_admin(p_organisation_id)
     order by l.product, l.created_at;
$$;

comment on function public.list_organisation_seats(uuid) is
    'ADR-0055 — the admin seat inventory. Non-admins get an empty result, not an error. Carries held_for_invitation_id since 0117, so a seat reserved for somebody who has been invited and has not arrived is not reported as spare by the one surface whose job is saying where the seats went. The column is the RAW stored pointer, not the liveness answer: a lapsed reservation still shows here while being genuinely spare everywhere that counts, and the dashboard''s *_seats_held columns are the ones that apply the predicate.';

revoke execute on function public.list_organisation_seats(uuid) from public, anon;
grant execute on function public.list_organisation_seats(uuid)  to authenticated;
