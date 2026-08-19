-- public.record_organisation_invitation_delivery_event
--
-- CANONICAL DEFINITION (ADR-0050). Edit in place; never via a migration.

-- ---------------------------------------------------------------------------
-- record_organisation_invitation_delivery_event(provider_message_id, event, ...)
--   -> one word saying what was done
--
-- A48. WHAT A DELIVERY WEBHOOK IS ALLOWED TO DO TO AN INVITATION ROW, and the only way
-- in: the resend-delivery-events edge function verifies the signature and then calls
-- this. Service-role only, like every other half of the mail rail.
--
-- ===========================================================================
-- THE JOIN, AND WHY IT IS THE PROVIDER ID AND NOT THE ADDRESS
-- ===========================================================================
-- The probe that opened A48 established that email.bounced carries data.email_id -- the
-- same uuid POST /emails returned -- alongside data.to[]. The address is the tempting key
-- and the wrong one: it is NOT unique on this table. One Organisation may invite the same
-- address twice, and two Organisations may invite it independently, so an address join
-- would attach a bounce to the wrong invitation the first time either happens, silently
-- and with no way to tell afterwards. email_provider_message_id is unique per send and is
-- carried by a unique partial index (0136).
--
-- ===========================================================================
-- AN UNKNOWN ID IS AN ANSWER, NOT A FAILURE
-- ===========================================================================
-- Resend sends events for EVERY email on the account -- account notices, sponsorship
-- withdrawals, anything a later wave adds -- and for invitations sent before A48, which
-- have no id stored. None of those have a row here, and none of them are defects. So this
-- returns 'no_matching_invitation' and the caller answers Resend 200. Raising instead
-- would have Resend retry a well-formed event forever and eventually disable the endpoint,
-- taking the bounces we DO care about down with it.
--
-- That is not a silent fallback: the word is returned, the edge function counts it, and
-- the dispatch summary carries it. A thing that says what it did is not a thing that
-- pretended.
--
-- ===========================================================================
-- THE BOUNCE IS STAMPED ONCE, AND THAT IS WHAT KEEPS THE AUDIT ROW SINGULAR
-- ===========================================================================
-- Webhooks are at-least-once. Svix redelivers on any non-2xx and sometimes on a 2xx it
-- did not hear. `where email_bounced_at is null` is what makes the second delivery of one
-- bounce a no-op, and it is load-bearing for the AUDIT row rather than for the columns:
-- re-stamping a timestamp is harmless, but a second audit row would tell a school its
-- parent bounced twice when they bounced once. The audit append sits inside the same
-- `if found` as the update, so the two cannot come apart.
--
-- A LATER, GENUINELY DIFFERENT BOUNCE still records: mark_organisation_invitation_email
-- clears these three columns on a successful send, so a re-send re-opens the gate. The
-- pairing is deliberate and the two functions' comments both say so.
--
-- ===========================================================================
-- WHAT THE AUDIT ROW SAYS, AND THE TWO THINGS IT DELIBERATELY DOES NOT
-- ===========================================================================
-- Carl's A48 decision, overruling the recommendation that a bounce is infrastructure
-- reporting rather than somebody doing something: an audit log records facts people later
-- RELY on, and a failed delivery of a document that creates an obligation is exactly
-- that. "We invoiced them" is unsupportable if the invoice never arrived. The rule holds
-- in general and not only for invoices, so an invitation that did not arrive is audited
-- for the same reason a bounced invoice would be.
--
-- Audience is 'organisation': the mail went out on the Organisation's behalf and to their
-- invitee, so their Seat-Admins are exactly who is owed the fact.
--
-- IT DOES NOT CARRY THE INVITATION ID. That id IS the redemption token -- the emailed link
-- is /org-invite?invite=<id> and peek_organisation_invitation is anon-executable -- so
-- revoke_organisation_invitation already refuses to log it ("and still never the token").
-- An audit row is a durable, widely-read surface and is the last place to start writing
-- one down. target_id names the ORGANISATION, matching that same writer.
--
-- IT DOES NOT CARRY THE ADDRESS EITHER, and this is the deliberate half. A29 left exactly
-- ONE writer allowed to store a subject's address on an audit row (remove_organisation_
-- member) and said why in one line: the narrower the set, the more defensible the
-- retention, and widening it to every action makes this log a second address book. audit_
-- log is not erasable through any RPC, so an address written here outlives the retention
-- sweep that nulls addressee_email thirty days after a dead invitation (ADR-0058 section
-- 4) -- which would make this function the thing that quietly defeated that sweep.
--
-- SO IT CARRIES THE PROVIDER MESSAGE ID INSTEAD, and that is a better evidence trail than
-- either. It resolves in Resend's own dashboard to the recipient, the subject, the body
-- and the receiving server's verdict, held by the party that actually did the delivering.
-- "This invitation did not arrive, and here is the carrier's reference" is a stronger
-- claim than our own note of an address, and it puts no new copy of a parent's address in
-- a log nothing erases. The administrator who needs the NAME is looking at the Members
-- table, where the row says "Invited - not delivered" against the address itself.
-- ---------------------------------------------------------------------------
create or replace function public.record_organisation_invitation_delivery_event(
    p_provider_message_id text,
    p_event               text,
    p_bounce_kind         text default null,
    p_bounce_detail       text default null
)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_invitation uuid;
    v_org        uuid;
    v_kind       text;
begin
    if p_event not in ('delivered', 'bounced') then
        raise exception
            'record_organisation_invitation_delivery_event: unsupported event %', p_event;
    end if;

    if p_provider_message_id is null or btrim(p_provider_message_id) = '' then
        raise exception
            'record_organisation_invitation_delivery_event: provider message id is required; it is the only join back to an invitation';
    end if;

    if p_event = 'delivered' then
        -- EVIDENCE OF DELIVERY, which email_sent_at is not: that column only records that
        -- Resend's API accepted the request. A58's billing rule is fail-closed on
        -- delivery and needs the difference. coalesce keeps the FIRST confirmation, so a
        -- redelivered webhook does not move the timestamp a billing decision may already
        -- have been read off.
        update public.organisation_invitation
           set email_delivered_at = coalesce(email_delivered_at, now())
         where email_provider_message_id = p_provider_message_id
        returning id into v_invitation;

        if v_invitation is null then
            return 'no_matching_invitation';
        end if;
        return 'recorded';
    end if;

    -- 'unknown' rather than a refusal: a bounce whose type Resend has not named is still a
    -- bounce that happened, and losing the fact to protect the vocabulary is the wrong
    -- trade. The constraint in 0136 admits exactly these three.
    v_kind := lower(nullif(btrim(coalesce(p_bounce_kind, '')), ''));
    if v_kind not in ('permanent', 'transient') then
        v_kind := 'unknown';
    end if;

    -- email_state IS NOT TOUCHED. The send happened; Resend accepted it and the row is
    -- 'sent'. A bounce is a fact about what came back afterwards, and writing 'failed'
    -- here would claim we never sent something we did send. It would also re-arm the
    -- drain against a row a human is meant to look at. A bounce WARNS; it does not block
    -- a re-send (A48).
    update public.organisation_invitation
       set email_bounced_at    = now(),
           email_bounce_kind   = v_kind,
           email_bounce_detail = nullif(btrim(coalesce(p_bounce_detail, '')), '')
     where email_provider_message_id = p_provider_message_id
       and email_bounced_at is null
    returning id, organisation_id into v_invitation, v_org;

    if v_invitation is null then
        -- Either not ours, or already stamped. Told apart so the caller's summary can say
        -- which, because "we get a lot of events for other mail" and "Svix is redelivering
        -- the same bounce" are different operational stories.
        if exists (
            select 1 from public.organisation_invitation
             where email_provider_message_id = p_provider_message_id
        ) then
            return 'already_recorded';
        end if;
        return 'no_matching_invitation';
    end if;

    -- See the header for what is in this detail and, at length, for what is not.
    perform public._audit_append(
        null,
        'organisation.invitation_email_bounced',
        'organisation',
        v_org,
        jsonb_build_object(
            'bounce_kind', v_kind,
            'provider_message_id', p_provider_message_id
        ),
        p_audience       => 'organisation',
        p_organisation_id => v_org
    );

    return 'recorded';
end;
$$;

comment on function public.record_organisation_invitation_delivery_event(text, text, text, text) is
    'A48 — service-role sink for Resend delivery webhooks, called only by resend-delivery-events after it verifies the Svix signature. Joins on email_provider_message_id, which is the only key a webhook carries back to an invitation (data.email_id); the address is deliberately NOT the join because it is not unique on this table. A bounce stamps email_bounced_at / kind / detail and writes ONE audit row at audience ''organisation'' — Carl''s A48 ruling that a failed delivery of a document creating an obligation is a fact people later rely on — and leaves email_state alone, because the send did happen and a bounce warns rather than blocks. Stamping only where email_bounced_at is null is what keeps an at-least-once webhook from telling a school its parent bounced twice. The audit detail names the bounce kind and Resend''s message id and deliberately carries neither the invitation id (which is the redemption token) nor the address (A29 leaves exactly one writer allowed to log an address, and this log outlives the ADR-0058 retention sweep). An id with no row returns ''no_matching_invitation'' and the caller answers 200: Resend sends events for all account mail, and raising would have it retry forever and disable the endpoint.';

revoke execute on function public.record_organisation_invitation_delivery_event(text, text, text, text)
    from public, anon, authenticated;
grant execute on function public.record_organisation_invitation_delivery_event(text, text, text, text)
    to service_role;
