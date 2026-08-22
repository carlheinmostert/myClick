-- public._sweep_organisation_billing_deadlines
--
-- CANONICAL DEFINITION (ADR-0050). Edit in place; never via a migration.

-- ---------------------------------------------------------------------------
-- _sweep_organisation_billing_deadlines() -> jsonb, what it did
--
-- A58. THE DAILY CLOCK ON EVERY PROOF-OF-CONCEPT DEADLINE. Scheduled at 03:40 UTC by
-- migration 0137. Three phases, in this order, on every tick:
--
--   1. RAISE THE THIRTY-DAY WARNING for a deadline thirty days out or nearer.
--   2. RAISE THE SEVEN-DAY WARNING for a deadline seven days out or nearer.
--   3. MEET THE DEADLINE: end the exemption if the seven-day warning is PROVED
--      DELIVERED, and otherwise HOLD and tell the operator.
--
-- Relay machinery, not a client surface: SECURITY DEFINER, no client EXECUTE, run by
-- pg_cron. Same posture as _sweep_dead_organisation_invitation_addresses (0130) and
-- _ttl_shred_expired_blobs (0050).
--
-- ===========================================================================
-- IT SKIPS ANY ORGANISATION WHOSE STATE IS NOT ACTIVE (founder decision, 2026-08-19)
-- ===========================================================================
-- `o.state = 'active'` is on the driving query of all three phases and is not a tidiness
-- filter. A SUSPENDED Organisation has already lost every surface in the product -
-- is_organisation_admin refuses it, so its admins cannot even read the page the warning
-- points at - and a CLOSED one is gone. Emailing either about a charge that is about to
-- start, or quietly flipping a closed Organisation to billable, are both worse than doing
-- nothing.
--
-- The deadline is not lost by being skipped: it stays on the row, and an Organisation
-- restored to active is picked up by the next tick, meets phase 3 with no delivered
-- seven-day warning, and HOLDS. That is the correct answer for a school whose account was
-- suspended across its own deadline - an operator looks at it, rather than a cron job
-- deciding.
--
-- ===========================================================================
-- ONE WARNING PER ORGANISATION PER TICK
-- ===========================================================================
-- Phase 2 excludes every Organisation phase 1 just wrote for. Without that, a deadline set
-- five days out satisfies both windows on the same night and a school receives two emails
-- within a minute of each other, one saying thirty days and one saying seven, both about
-- the same date. With it, the thirty-day goes tonight and the seven-day tomorrow: still
-- exactly two warnings, in the order they read, a day apart.
--
-- It needs no state to do this. The exclusion is the array of ids phase 1 returned.
--
-- ===========================================================================
-- PHASE 3 IS FAIL-CLOSED, AND WHAT THAT COSTS TODAY
-- ===========================================================================
-- Billing may not start unless the SEVEN-DAY warning for THAT deadline carries
-- delivered_at. Not email_state = 'sent': that means our send call returned, which is a
-- fact about our outbound leg and says nothing about whether a mailbox accepted it.
-- delivered_at is written by lane `bounce-ingestion` from the provider's webhooks and by
-- nothing in this lane, which is the only arrangement under which it is evidence at all.
--
-- THE THIRTY-DAY WARNING DOES NOT GATE, deliberately. If it bounces, the operator is told
-- at that point and has three weeks to fix the address; the seven-day then goes to the
-- fixed address and gates on its own delivery. Requiring both would hold billing over a
-- bounce that was noticed and repaired, which punishes the fix.
--
-- UNTIL bounce-ingestion LANDS, delivered_at IS NULL EVERYWHERE AND NOTHING EVER BILLS.
-- Every deadline reaches phase 3, finds no delivery confirmation, holds, and raises to the
-- operator. That is this design working rather than failing: an exemption that ended
-- because a warning was posted into a void, and a school invoiced for a period it never
-- heard about, is the outcome the gate exists to refuse. What the lane depends on is one
-- column, named in 0137's header, and nothing here duplicates it.
--
-- ENDING THE EXEMPTION IS NOT AN INVOICE. It sets billing_exempt = false, which means
-- "billable from here". Raising the invoice, taking the money and reconciling it belong to
-- an accounting system this repo holds no credential for. THAT IS THE SEAM, and it is one
-- boolean wide: whatever integration lands reads billing_exempt = false and takes it from
-- there. Nothing about a POC deadline needs to know how a school pays.
--
-- ===========================================================================
-- THE HOLD SAYS ITSELF ONCE
-- ===========================================================================
-- A held deadline is met again on every tick, forever, until an operator acts. Writing an
-- audit row each time would bury the log; writing none would mean the operator is never
-- told. So the hold is recorded ON THE ORGANISATION - billing_start_held_for plus a
-- reason - and the audit row is written only when that PAIR CHANGES. A bounce that stays
-- a bounce is one row. A bounce that later becomes a confirmed non-delivery, or a deadline
-- the operator moves and which then holds again, is a new row saying the new thing.
--
-- ===========================================================================
-- AN ORGANISATION WITH A BLANK BILLING ADDRESS IS SKIPPED, NOT RAISED ON
-- ===========================================================================
-- organisation.billing_email is NOT NULL, but nothing constrains it to be non-blank, and
-- organisation_billing_notice.recipient_email refuses a blank one. An insert that hit that
-- CHECK would abort the whole tick and every other Organisation's warning with it - one
-- bad row silencing the clock for everybody, which is the wrong trade for a sweep.
--
-- So blank-address Organisations are excluded from phases 1 and 2, and phase 3 then finds
-- no seven-day warning and holds with 'the seven-day warning was never raised'. The
-- operator is told, thirty days later than would be ideal. That lateness is a known limit,
-- recorded here rather than papered over with a third alert nobody asked for.
--
-- THE RETURN IS jsonb AND NOT AN INTEGER, unlike the other sweeps in this repo. Four
-- different things happen on a tick and any single count would be a number whose meaning a
-- reader has to guess. pg_cron discards it; a hand-run in psql reads it.
-- ---------------------------------------------------------------------------
create or replace function public._sweep_organisation_billing_deadlines()
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_thirty_orgs uuid[] := '{}';
    v_seven       integer := 0;
    v_started     integer := 0;
    v_held        integer := 0;
    r             record;
begin
    -- -----------------------------------------------------------------------
    -- PHASE 1. THE THIRTY-DAY WARNING.
    --
    -- `> current_date` keeps a deadline that has already arrived out of the warning
    -- phases entirely: phase 3 owns that day and every day after it.
    -- -----------------------------------------------------------------------
    with due as (
        select o.id, o.billing_starts_on, btrim(o.billing_email) as billing_email
          from public.organisation o
         where o.state = 'active'
           and o.billing_exempt
           and o.billing_starts_on is not null
           and o.billing_starts_on >  current_date
           and o.billing_starts_on <= current_date + 30
           and btrim(coalesce(o.billing_email, '')) <> ''
           and not exists (
               select 1 from public.organisation_billing_notice n
                where n.organisation_id   = o.id
                  and n.notice_kind       = 'thirty-day'
                  and n.billing_starts_on = o.billing_starts_on)
    ),
    inserted as (
        insert into public.organisation_billing_notice
            (organisation_id, notice_kind, billing_starts_on, recipient_email, charge_summary)
        select d.id, 'thirty-day', d.billing_starts_on, d.billing_email,
               public._organisation_charge_summary(d.id)
          from due d
        returning organisation_id
    )
    select coalesce(array_agg(i.organisation_id), '{}'::uuid[])
      into v_thirty_orgs
      from inserted i;

    -- -----------------------------------------------------------------------
    -- PHASE 2. THE SEVEN-DAY WARNING, never on the same night as the thirty-day.
    -- -----------------------------------------------------------------------
    with due as (
        select o.id, o.billing_starts_on, btrim(o.billing_email) as billing_email
          from public.organisation o
         where o.state = 'active'
           and o.billing_exempt
           and o.billing_starts_on is not null
           and o.billing_starts_on >  current_date
           and o.billing_starts_on <= current_date + 7
           and btrim(coalesce(o.billing_email, '')) <> ''
           and not (o.id = any (v_thirty_orgs))
           and not exists (
               select 1 from public.organisation_billing_notice n
                where n.organisation_id   = o.id
                  and n.notice_kind       = 'seven-day'
                  and n.billing_starts_on = o.billing_starts_on)
    ),
    inserted as (
        insert into public.organisation_billing_notice
            (organisation_id, notice_kind, billing_starts_on, recipient_email, charge_summary)
        select d.id, 'seven-day', d.billing_starts_on, d.billing_email,
               public._organisation_charge_summary(d.id)
          from due d
        returning organisation_id
    )
    select count(*)::integer into v_seven from inserted;

    -- -----------------------------------------------------------------------
    -- PHASE 3. THE DEADLINE.
    --
    -- A LOOP RATHER THAN TWO SET-BASED UPDATES, because each Organisation gets its own
    -- audit row with its own reason, and the number of Organisations meeting a deadline on
    -- any one day is small by construction.
    --
    -- The left join is on (organisation, 'seven-day', THAT deadline). A warning about a
    -- date the operator has since moved does not match, which is what makes a moved
    -- deadline start its warnings again rather than inherit stale evidence.
    -- -----------------------------------------------------------------------
    for r in
        select o.id,
               o.billing_starts_on,
               o.billing_start_held_for,
               o.billing_start_hold_reason,
               case
                   when n.id is null
                       then 'the seven-day warning was never raised'
                   when n.bounced_at is not null
                       then 'the seven-day warning bounced'
                   when n.email_state = 'failed'
                       then 'the seven-day warning could not be sent'
                   when n.email_state <> 'sent'
                       then 'the seven-day warning has not been sent yet'
                   when n.delivered_at is null
                       then 'the seven-day warning was sent and no delivery has been confirmed'
                   else null
               end as hold_reason
          from public.organisation o
          left join public.organisation_billing_notice n
                 on n.organisation_id   = o.id
                and n.notice_kind       = 'seven-day'
                and n.billing_starts_on = o.billing_starts_on
         where o.state = 'active'
           and o.billing_exempt
           and o.billing_starts_on is not null
           and o.billing_starts_on <= current_date
    loop
        if r.hold_reason is null then
            -- BILLABLE FROM HERE. Not invoiced - see the header on the seam.
            update public.organisation
               set billing_exempt            = false,
                   billing_start_held_for    = null,
                   billing_start_hold_reason = null,
                   billing_start_held_at     = null
             where id = r.id;

            -- THE SCHOOL SEES THIS ONE. Its own free period ending is the largest
            -- commercial event that has ever happened to its Organisation, and a row it
            -- cannot read would be an audit log that omits the thing it is most for.
            perform public._audit_append(
                null, 'organisation.billing_started', 'organisation', r.id,
                jsonb_build_object('billing_starts_on', r.billing_starts_on),
                p_audience => 'organisation', p_organisation_id => r.id
            );

            v_started := v_started + 1;

        elsif r.billing_start_held_for    is distinct from r.billing_starts_on
           or r.billing_start_hold_reason is distinct from r.hold_reason then
            -- A NEW THING TO SAY. Record it, say it once, and stop saying it.
            update public.organisation
               set billing_start_held_for    = r.billing_starts_on,
                   billing_start_hold_reason = r.hold_reason,
                   billing_start_held_at     = now()
             where id = r.id;

            -- OPERATOR AUDIENCE. A Seat-Admin cannot fix a bounced billing address from
            -- the console, and the school reads the same reason in words on its own page
            -- through get_organisation_billing_terms. This row is the operator's queue.
            perform public._audit_append(
                null, 'organisation.billing_start_held', 'organisation', r.id,
                jsonb_build_object('billing_starts_on', r.billing_starts_on,
                                   'reason',            r.hold_reason),
                p_audience => 'operator', p_organisation_id => r.id
            );

            v_held := v_held + 1;
        end if;
    end loop;

    return jsonb_build_object(
        'thirty_day_warnings_raised', coalesce(array_length(v_thirty_orgs, 1), 0),
        'seven_day_warnings_raised',  v_seven,
        'exemptions_ended',           v_started,
        'holds_raised',               v_held
    );
end;
$$;

comment on function public._sweep_organisation_billing_deadlines() is
    'A58 - the daily clock on every proof-of-concept deadline (03:40 UTC, scheduled by 0137). Three phases: raise the thirty-day warning, raise the seven-day warning, then meet the deadline. IT SKIPS ANY ORGANISATION WHOSE STATE IS NOT ACTIVE (founder decision 2026-08-19): a suspended Organisation has already lost every surface the warning points at, and a closed one is gone; the deadline is not lost, and a restored Organisation is met by the next tick and HELD for an operator to look at. ONE WARNING PER ORGANISATION PER TICK, so a deadline set five days out sends the thirty-day tonight and the seven-day tomorrow instead of both within a minute. PHASE 3 IS FAIL-CLOSED: the exemption ends only if the seven-day warning FOR THAT DEADLINE carries delivered_at, which lane bounce-ingestion writes and nothing in this lane does - email_state = ''sent'' means our send call returned and is never read as delivery. The thirty-day warning deliberately does not gate, so a bounce noticed and repaired at day thirty does not hold billing at day zero. UNTIL bounce-ingestion LANDS NOTHING EVER BILLS: every deadline holds and tells the operator, which is the gate working rather than failing. Ending the exemption sets billing_exempt = false and raises no invoice - that seam is one boolean wide and the accounting system is outside this repo. A HOLD SAYS ITSELF ONCE: it is recorded on the Organisation and the operator audit row is written only when the (deadline, reason) pair changes, so a bounce that stays a bounce is one row and not one a night. An Organisation with a BLANK billing address is skipped rather than raised on, because a CHECK failure would abort the tick for everybody; it then holds at the deadline with ''the seven-day warning was never raised'', which is thirty days later than ideal and is a stated limit rather than a hidden one. Returns jsonb because four different things happen and one integer would not say which.';

-- Relay machinery. postgres and service_role retain EXECUTE implicitly as owners; pg_cron
-- runs as the job owner. No client role has any business calling this.
revoke all on function public._sweep_organisation_billing_deadlines()
    from public, anon, authenticated;
