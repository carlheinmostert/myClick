-- public.get_organisation_billing_terms
--
-- CANONICAL DEFINITION (ADR-0050). Edit in place; never via a migration.

-- ---------------------------------------------------------------------------
-- get_organisation_billing_terms(organisation) -> EXACTLY ONE ROW
--
-- A58. WHAT THE SCHOOL MAY SEE ABOUT ITS OWN PROOF-OF-CONCEPT DEADLINE, and it is
-- everything except the ability to move it.
--
-- ---------------------------------------------------------------------------
-- THE SCHOOL SEES ITS DEADLINE AND CANNOT SET IT (founder decision, 2026-08-19)
-- ---------------------------------------------------------------------------
-- This is the pattern get_organisation_billing already records for discount_percent, taken
-- unchanged: the administrator READS the negotiated term on their own page, and the
-- function that WRITES it (set_organisation_billing_terms) is granted to NOBODY. Seeing a
-- number and being able to write it are separate grants and this adds only the first.
--
-- The argument for showing it is the same argument, and it is stronger here. A discount the
-- customer cannot see is a secret rather than a discount; a DATE ON WHICH A SCHOOL STARTS
-- BEING CHARGED that the school cannot see is worse than a secret - it is a bill arriving
-- from nowhere, and the whole point of the thirty-day warning is that a bursar can raise a
-- purchase order in time. A bursar who can also just look is better served than one who
-- has to keep an email.
--
-- ---------------------------------------------------------------------------
-- A NEW FUNCTION RATHER THAN A WIDER get_organisation_billing
-- ---------------------------------------------------------------------------
-- Same reason get_organisation_billing itself is a new function rather than a wider
-- get_organisation_dashboard, and the scar is the same one. Adding columns to a granted
-- function's RETURNS TABLE is not a `create or replace`; it is a drop-and-recreate, which
-- scripts/sql_functions.py's lint refuses outright inside a canonical file, quoting 0018 -
-- where create_account sat ANON-EXECUTABLE for fourteen migrations after a recreate reset
-- its ACL to the PostgreSQL default. A new function has no ACL to lose, and its grants are
-- asserted by supabase/tests/0137_organisation_poc_deadline.test.sql.
--
-- ---------------------------------------------------------------------------
-- ALWAYS EXACTLY ONE ROW FOR AN ADMIN OF AN ACTIVE ORGANISATION, ZERO FOR ANYBODY ELSE
-- ---------------------------------------------------------------------------
-- Admin-gated INSIDE the query, exactly as get_organisation_billing,
-- get_organisation_dashboard and list_organisation_members are: a non-admin, and an admin
-- of a suspended Organisation, get an empty result rather than an error.
--
-- An Organisation on no proof of concept at all is the COMMON case and still returns a
-- row - billing_exempt false, billing_starts_on null, both warnings 'not-raised'. So an
-- absent row is a FAULT and never an empty state, and the console must treat it as one.
--
-- ---------------------------------------------------------------------------
-- EVERY STATE HAS A WORD, INCLUDING THE ABSENT ONE
-- ---------------------------------------------------------------------------
-- The two warning-state columns are NOT NULL text with 'not-raised' for "there is no such
-- warning", rather than a null the console would have to invent copy for. That is the same
-- instinct 0112 applied to contact_email_status and 0114 to member_status, and it exists
-- because escapeHtml(null) renders an EMPTY CELL - a screen that silently says nothing
-- where a state belongs.
--
-- 'sent' IS NOT 'delivered', AND BOTH ARE RETURNED. 'sent' means our send call returned;
-- 'delivered' means the provider confirmed a mailbox took it, and only 'delivered' lets
-- billing start. Collapsing them on the way out would hide from a school the exact
-- distinction that decides whether it gets charged.
--
-- ---------------------------------------------------------------------------
-- THE HOLD IS NOT HIDDEN FROM THE SCHOOL, AND THE WORDS ARE STILL THE CONSOLE'S
-- ---------------------------------------------------------------------------
-- billing_start_held is a boolean and the school reads it: if an Organisation's billing
-- address is bouncing, that Organisation needs to know more than we need to keep it
-- quiet. The address each warning actually went to is returned with it, because "we
-- could not reach you" is only actionable when it names WHERE we wrote, which is not
-- necessarily the billing address they can see today.
--
-- billing_start_hold_reason RIDES ALONG AND IS THE OPERATOR'S OWN PROSE. The console
-- deliberately does NOT print it: it composes its own sentence from the warning-state
-- vocabulary above, which is a CLOSED set the server owns, exactly as it does for
-- address_status and member_status. A renderer keying off free text would break the day
-- somebody improved a sentence. The column is returned because it is the operator's
-- answer to the same question, on the same row, and any surface that wants the reason
-- rather than a rendering of it should have it rather than re-derive it.
--
-- STABLE, security definer, empty search_path, admin-gated in the query - the same posture
-- as every other Organisation read.
-- ---------------------------------------------------------------------------
create or replace function public.get_organisation_billing_terms(p_organisation_id uuid)
returns table (
    organisation_id             uuid,
    billing_email               text,

    -- ARE WE BILLING THEM TODAY, and the date that ends it.
    billing_exempt              boolean,
    billing_starts_on           date,
    -- Negative once the deadline has passed, which happens while a hold is in force.
    -- NULL when there is no deadline, and that is the only null of the three.
    days_until_billing_starts   integer,

    thirty_day_warning_state    text,
    thirty_day_warning_sent_at  timestamptz,
    thirty_day_warning_sent_to  text,

    seven_day_warning_state     text,
    seven_day_warning_sent_at   timestamptz,
    seven_day_warning_sent_to   text,

    billing_start_held          boolean,
    billing_start_hold_reason   text
)
language sql
stable
security definer
set search_path = ''
as $$
    with org as (
        select o.*
          from public.organisation o
         where o.id = p_organisation_id
           and public.is_organisation_admin(p_organisation_id)
    ),
    -- The warnings FOR THE DEADLINE CURRENTLY SET. A warning about a date the operator has
    -- since moved is not this Organisation's current position and is deliberately not
    -- joined: it would read on screen as though the school had been warned about a
    -- deadline it no longer has.
    thirty as (
        select n.* from public.organisation_billing_notice n, org o
         where n.organisation_id   = o.id
           and n.notice_kind       = 'thirty-day'
           and n.billing_starts_on = o.billing_starts_on
    ),
    seven as (
        select n.* from public.organisation_billing_notice n, org o
         where n.organisation_id   = o.id
           and n.notice_kind       = 'seven-day'
           and n.billing_starts_on = o.billing_starts_on
    )
    select
        o.id,
        o.billing_email,

        o.billing_exempt,
        o.billing_starts_on,
        (o.billing_starts_on - current_date)::integer,

        -- bounced is tested before delivered although the CHECK makes them mutually
        -- exclusive: the order states which fact wins if that constraint is ever relaxed,
        -- rather than leaving it to the accident of CASE order.
        case
            when t.id is null              then 'not-raised'
            when t.bounced_at is not null  then 'bounced'
            when t.delivered_at is not null then 'delivered'
            when t.email_state = 'failed'  then 'failed'
            when t.email_state = 'sent'    then 'sent'
            when t.email_state = 'sending' then 'sending'
            else 'queued'
        end,
        t.email_sent_at,
        t.recipient_email,

        case
            when s.id is null              then 'not-raised'
            when s.bounced_at is not null  then 'bounced'
            when s.delivered_at is not null then 'delivered'
            when s.email_state = 'failed'  then 'failed'
            when s.email_state = 'sent'    then 'sent'
            when s.email_state = 'sending' then 'sending'
            else 'queued'
        end,
        s.email_sent_at,
        s.recipient_email,

        (o.billing_start_held_for is not null),
        o.billing_start_hold_reason
      from org o
      left join thirty t on true
      left join seven  s on true;
$$;

comment on function public.get_organisation_billing_terms(uuid) is
    'A58 - what a Seat-Admin may see about their own proof-of-concept deadline: whether they are being billed today, the date that ends, how many days that is, the state of both warnings and the address each went to, and any hold on the billing start. THE SCHOOL SEES ITS DEADLINE AND CANNOT MOVE IT - the same split get_organisation_billing records for discount_percent, where the admin reads the negotiated term and set_organisation_billing_terms is granted to nobody. A NEW FUNCTION rather than a widened get_organisation_billing, because widening a granted RETURNS TABLE is a drop-and-recreate, which the canonical lint refuses quoting the 0018 ACL scar. EXACTLY ONE ROW for an admin of an ACTIVE Organisation including one on no proof of concept at all (exempt false, no date, both warnings ''not-raised''), and ZERO for everybody else, admin-gated inside the query rather than by raising - so an absent row is a FAULT and never an empty state. The warning-state columns are NOT NULL text so every state has a word and none renders as an empty cell, and ''sent'' is deliberately not collapsed into ''delivered'': only delivery lets billing start, and that is the distinction which decides whether the school is charged. The HOLD is shown to the school on purpose - an Organisation whose billing address is bouncing needs to know that more than we need to keep it quiet - with the address each warning actually went to beside it, because "we could not reach you" is only actionable when it names where we wrote; billing_start_hold_reason rides along as the OPERATOR''s own prose and the console composes its own sentence from the closed warning-state vocabulary instead, because a renderer keying off free text breaks the day somebody improves a sentence. Only the warnings for the CURRENTLY SET deadline are joined; a warning about a date an operator has since moved is not this Organisation''s position and would read as though they had been warned about a deadline they no longer have.';

revoke execute on function public.get_organisation_billing_terms(uuid) from public, anon;
grant  execute on function public.get_organisation_billing_terms(uuid)  to authenticated;
