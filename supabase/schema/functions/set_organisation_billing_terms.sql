-- public.set_organisation_billing_terms
--
-- CANONICAL DEFINITION (ADR-0050). Edit in place; never via a migration.

-- ---------------------------------------------------------------------------
-- set_organisation_billing_terms(organisation, billing_exempt, billing_starts_on)
--
-- A58. THE OPERATOR SETS A PROOF-OF-CONCEPT DEADLINE. OPERATOR ONLY - GRANTED TO NOBODY.
--
-- ---------------------------------------------------------------------------
-- THE SCHOOL SEES ITS DEADLINE AND CANNOT MOVE IT
-- ---------------------------------------------------------------------------
-- This is not a new access model. It is exactly the one discount_percent has had since
-- 0104 and get_organisation_billing documented on 2026-08-14: the administrator READS the
-- number on their own page, and the function that WRITES it is granted to nobody, so the
-- only caller is the service role - a human operator with a direct connection.
--
-- Seeing a number and being able to change it are separate grants, and this lane adds only
-- the first (get_organisation_billing_terms). No role was invented for this, deliberately:
-- inventing an operator role for one field is how a second, weaker authorisation model
-- gets into a schema that already has a working one.
--
-- ---------------------------------------------------------------------------
-- IT NEVER REPORTS SUCCESS FOR A WRITE THAT DID NOT HAPPEN
-- ---------------------------------------------------------------------------
-- The same reasoning set_organisation_discount states, and here the failure is louder
-- rather than quieter. billing_exempt is NOT NULL DEFAULT false, so a zero-row update
-- against a mistyped id leaves the Organisation billable, an operator believes a school
-- has been put on a proof of concept, and the school is invoiced during a period both
-- sides agreed was free. So a missing Organisation RAISES, and the row is locked FOR
-- UPDATE first so the before-values written into the audit row are the ones this statement
-- actually replaced.
--
-- ---------------------------------------------------------------------------
-- THE TWO REFUSALS
-- ---------------------------------------------------------------------------
-- 1. NOT EXEMPT WITH A FUTURE DEADLINE says two things at once - "we are billing them" and
--    "billing starts later". Nothing can act on that pair: the sweep only looks at exempt
--    Organisations, so the date would sit there meaning nothing and reading, on the
--    school's own page, as a promise that they are not being charged yet while they are.
--
--    This is a REFUSAL AND NOT A CHECK CONSTRAINT because the predicate needs
--    current_date and a CHECK must be IMMUTABLE. Migration 0137's header states the gap
--    that leaves: a writer going round this RPC can store the pair, and this RPC is the
--    only door anything has.
--
-- 2. AN EXEMPT ORGANISATION'S DEADLINE MUST BE IN THE FUTURE. A deadline of today or
--    earlier is one nobody can be warned about, and the sweep would meet it on its next
--    tick with no seven-day warning delivered and hold it forever. Refusing here turns a
--    silent permanent hold into a sentence the operator reads while they are still typing.
--
-- WHAT IS DELIBERATELY NOT REFUSED IS A SHORT DEADLINE. Ten days is legal here, and the
-- sweep will raise the thirty-day warning on its next tick and the seven-day the tick
-- after. Whether the school is charged then is decided by whether the seven-day warning is
-- PROVED DELIVERED, which is the gate that actually protects them; a minimum-notice rule
-- invented here would be a second, weaker guard in front of a working one.
--
-- ---------------------------------------------------------------------------
-- IT CLEARS THE HOLD, BECAUSE A HOLD IS ABOUT A DATE
-- ---------------------------------------------------------------------------
-- billing_start_held_for / _hold_reason / _held_at record a deadline the sweep refused to
-- act on. An operator setting terms has answered that refusal - by moving the date, by
-- fixing the address and re-arming, or by converting the Organisation outright - so the
-- hold is cleared here rather than left to shout about a decision that has been taken.
-- The sweep re-raises it, with a fresh reason, if the new deadline is refused too.
--
-- MOVING THE DEADLINE RE-ARMS BOTH WARNINGS, and no code here does that: the outbox's
-- unique key is (organisation, kind, billing_starts_on), so a new date simply has no
-- warnings against it yet and the sweep composes them. The warnings for the old date stay
-- exactly as they were, as the record of what the school was told about a date that no
-- longer applies.
--
-- ---------------------------------------------------------------------------
-- AN OPERATOR AUDIENCE, WHICH THE SCHOOL CANNOT READ (founder decision, 2026-08-19)
-- ---------------------------------------------------------------------------
-- The audit row is audience 'operator'. _audit_append refuses to GUESS an audience for a
-- row naming an Organisation, precisely so this is typed out rather than defaulted, and
-- what is typed out here is that a Seat-Admin does not see this row in
-- list_organisation_audit_log.
--
-- THE CONSEQUENCE IS REAL AND IS NOT HIDDEN: the school's own page shows the deadline, so
-- a moved deadline changes what that page says with nothing in the school's audit room to
-- mark it. That was the decision. If it is ever revisited, the change is one word here and
-- a label in the console's AUDIT_ACTION_LABELS.
-- ---------------------------------------------------------------------------
create or replace function public.set_organisation_billing_terms(
    p_organisation_id   uuid,
    p_billing_exempt    boolean,
    p_billing_starts_on date default null
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_exempt_before   boolean;
    v_starts_before   date;
begin
    -- NULL is not "leave it alone". This function sets both fields, always, so a null
    -- exemption is a caller who has not decided - and guessing false would start billing a
    -- school on a typo.
    if p_billing_exempt is null then
        raise exception
            'set_organisation_billing_terms: billing_exempt must be true or false; null is not "leave it as it was"';
    end if;

    select o.billing_exempt, o.billing_starts_on
      into v_exempt_before, v_starts_before
      from public.organisation o
     where o.id = p_organisation_id
       for update;

    if not found then
        raise exception 'set_organisation_billing_terms: organisation % does not exist', p_organisation_id;
    end if;

    if not p_billing_exempt
       and p_billing_starts_on is not null
       and p_billing_starts_on > current_date then
        raise exception
            'set_organisation_billing_terms: organisation % would be billable AND have billing start on %, which says two things at once. Set the exemption, or clear the date.',
            p_organisation_id, p_billing_starts_on;
    end if;

    if p_billing_exempt
       and p_billing_starts_on is not null
       and p_billing_starts_on <= current_date then
        raise exception
            'set_organisation_billing_terms: a deadline of % is not in the future, so nobody can be warned about it and the sweep would hold it forever. Today is %.',
            p_billing_starts_on, current_date;
    end if;

    update public.organisation
       set billing_exempt            = p_billing_exempt,
           billing_starts_on         = p_billing_starts_on,
           -- The hold is about a date, and the operator has just answered it.
           billing_start_held_for    = null,
           billing_start_hold_reason = null,
           billing_start_held_at     = null
     where id = p_organisation_id;

    -- OPERATOR AUDIENCE, typed out rather than defaulted; see the header.
    perform public._audit_append(
        null, 'organisation.billing_terms_set', 'organisation', p_organisation_id,
        jsonb_build_object(
            'billing_exempt_before',    v_exempt_before,
            'billing_exempt_after',     p_billing_exempt,
            'billing_starts_on_before', v_starts_before,
            'billing_starts_on_after',  p_billing_starts_on),
        p_audience => 'operator', p_organisation_id => p_organisation_id
    );
end;
$$;

comment on function public.set_organisation_billing_terms(uuid, boolean, date) is
    'A58 - the operator sets an Organisation''s proof-of-concept deadline: billing_exempt (are we billing them today) and billing_starts_on (the date that ends). OPERATOR ONLY, GRANTED TO NOBODY, which is the mechanism set_organisation_discount already uses and not a new role - the school READS these through get_organisation_billing_terms and cannot write them. RAISES for an unknown Organisation rather than reporting a zero-row update as success: billing_exempt is NOT NULL DEFAULT false, so a mistyped id would leave a school billable while an operator believed it was on a free proof of concept, and the school would then be invoiced for a period both sides agreed was free. TWO REFUSALS: not-exempt with a FUTURE start date says two things at once and nothing can act on it; an exempt Organisation''s deadline must be in the FUTURE, because a deadline nobody can be warned about is one the sweep would hold forever. A short deadline is deliberately allowed - the delivered-warning gate is what protects the school, and a minimum-notice rule here would be a second weaker guard in front of a working one. CLEARS ANY HOLD, because a hold names a specific deadline and an operator setting terms has answered it. Moving the deadline re-arms both warnings by construction: the outbox is unique on (organisation, kind, billing_starts_on), so a new date simply has none yet and the old ones stay as the record of what was said. Writes an OPERATOR-audience audit row, so a Seat-Admin does not see it - the deadline on their own page can therefore move with nothing in their audit room to mark it, which was the decision taken and is stated here rather than discovered.';

revoke all on function public.set_organisation_billing_terms(uuid, boolean, date)
    from public, anon, authenticated;
