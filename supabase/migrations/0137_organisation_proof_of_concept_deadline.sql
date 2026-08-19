-- 0137_organisation_proof_of_concept_deadline.sql
--
-- A58 (founder decisions, 2026-08-19). A SCHOOL RUNNING A PROOF OF CONCEPT IS NOT BILLED
-- YET, AND THERE IS A DATE ON WHICH THAT STOPS.
--
-- Every Organisation in this schema has been billable from the moment it was created.
-- A proof of concept is the commonest shape of a real school arriving -- a term of free
-- use while somebody decides -- and until now the only ways to express it were to not
-- charge them and remember, or to invent a state. This migration gives it a date.
--
-- Tables and columns only. The sweep, the operator write, the school's read and the
-- outbox claim/mark all live in supabase/schema/functions/ (ADR-0050) and are edited in
-- place there.
--
-- ===========================================================================
-- A NULLABLE DATE, NOT A FOURTH organisation_state
-- ===========================================================================
-- public.organisation_state is active | suspended | closed (0104), and every gate in the
-- Organisation surface turns on it -- is_organisation_admin alone puts `o.state =
-- 'active'` in front of every organisation-scoped read and write. A POC Organisation is
-- FULLY ACTIVE: its admins invite, assign seats, publish and read exactly as a paying
-- school's do. The only thing that is different is that nobody has been charged yet.
--
-- A fourth value would force every one of those existing checks to learn about it, and
-- each one that was missed would silently deny a live school a surface it is entitled to.
-- The enum is deliberately untouched.
--
-- ===========================================================================
-- TWO COLUMNS, AND THE PAIR IS THE WHOLE MODEL
-- ===========================================================================
--   billing_exempt     ARE WE BILLING THEM TODAY.   false for every existing row.
--   billing_starts_on  THE DATE THE EXEMPTION ENDS. null when it has no end.
--
-- Four combinations, all of them meaningful, and no fifth is representable:
--
--   exempt=false, starts_on=null      a normal paying customer. THE DEFAULT, and what
--                                     every row in every database already is.
--   exempt=true,  starts_on=<date>    A PROOF OF CONCEPT. Not billed, and there is a
--                                     date on which that stops. This is the case A58 is
--                                     about.
--   exempt=true,  starts_on=null      not billed, with nothing that will ever end it.
--                                     A permanent arrangement, and legible AS one --
--                                     which is exactly why it must not be spelled the
--                                     same way as a POC whose date somebody forgot.
--   exempt=false, starts_on=<past>    a POC THAT CONVERTED. The date is kept because it
--                                     records when the charging began.
--
-- The contradiction -- exempt=false with a FUTURE starts_on, meaning "we are billing them
-- and billing starts later" -- is refused by set_organisation_billing_terms rather than by
-- a CHECK, because the predicate needs current_date and a CHECK constraint must be
-- IMMUTABLE. The refusal is stated there and the gap is stated here: a writer going round
-- the RPC can store that pair, and the RPC is the only door.
--
-- ===========================================================================
-- billing_exempt IS NOT is_test_rig, AND THE TWO MUST NEVER BE ONE FLAG
-- ===========================================================================
-- The temptation is real: 0126 already added organisation.is_test_rig, it already means
-- "this Organisation is not a paying customer", and reusing it would save a column.
--
-- is_test_rig AUTHORISES A WIPE. It is the hard boundary on reset_test_organisation,
-- which raises for any Organisation where it is not true and otherwise DESTROYS the
-- Organisation's data. Overloading it would mean that marking a real school
-- billing-exempt for the duration of a proof of concept ALSO armed a destructive reset
-- against that school's live data -- and the moment somebody wired a nightly reset of the
-- test rig, a real customer would be inside the blast radius with nothing said.
--
-- Two flags, always. They are independent booleans on the same table and they mean
-- unrelated things: one is a commercial arrangement, the other is a demolition permit.
--
-- ===========================================================================
-- THE WARNINGS, AND WHY THE ROW IS THE OUTBOX
-- ===========================================================================
-- Two warnings before the deadline: THIRTY DAYS and SEVEN. Not one, and not a 30/7/1
-- ladder. Thirty days is while a bursar can still raise a purchase order, which is the
-- act the warning exists to make possible; seven is the this-is-real nudge. Every extra
-- send is another thing that can bounce, and a bounce is what holds the billing (below),
-- so more warnings is strictly more ways to fail.
--
-- public.organisation_billing_notice is the outbox, in the shape 0125 established for
-- invitation email and 0108 for account notices: pending / sending / sent / failed, an
-- attempt count, an availability stamp for backoff, a lock stamp and a last error. What
-- is NOT copied from those two is the recipient: an invitation carries the address it was
-- sent to, and this carries organisation.billing_email as it stood when the warning was
-- composed. It is snapshotted rather than joined so a bounce is attributable to the
-- address that actually received it, after somebody has changed the billing address in
-- response to the bounce.
--
-- ===========================================================================
-- THE SUMMARY IS A QUOTE, AND IT IS NEVER AN INVOICE
-- ===========================================================================
-- charge_summary is jsonb, taken from _quote_organisation_seat_money -- the same single
-- copy of the arithmetic the Licences page prints from, so the figure in the warning and
-- the figure on the school's own screen cannot disagree.
--
-- THERE IS DELIBERATELY NO invoice_number ON THIS TABLE. A tax invoice dated before the
-- period it covers is wrong -- it asserts a supply that has not happened -- and a column
-- for one would be an invitation to raise it here. The warning says what the charge WILL
-- be. Whatever raises the actual invoice is outside this repo entirely (see the seam
-- note below).
--
-- ===========================================================================
-- THE DELIVERY SEAM, AND WHAT IT DEPENDS ON THAT DOES NOT EXIST YET
-- ===========================================================================
-- delivered_at, bounced_at and bounce_detail are written by NOTHING in this lane. They
-- belong to lane `bounce-ingestion`, which ingests the provider's delivery and bounce
-- webhooks. Nothing here writes them, deliberately: a lane that could stamp its own
-- delivery proof is not proof.
--
-- email_state = 'sent' IS NOT DELIVERY. It means the send call returned, which is a claim
-- about our own outbound leg and says nothing about whether a mailbox accepted it. The
-- billing gate reads delivered_at and never email_state, and that distinction is the
-- entire point of both columns existing.
--
-- CONSEQUENCE, STATED PLAINLY RATHER THAN DISCOVERED LATER: until bounce-ingestion lands,
-- delivered_at is null on every row, so _sweep_organisation_billing_deadlines NEVER ends
-- an exemption on its own. It raises the two warnings, reaches the deadline, HOLDS, and
-- tells the operator. That is the fail-closed behaviour working, not a defect -- a
-- deadline that started charging a school which never saw a warning is the outcome worth
-- refusing.
--
-- ===========================================================================
-- WHAT THIS MIGRATION IS NOT
-- ===========================================================================
-- IT DOES NOT BILL ANYBODY. Ending an exemption sets billing_exempt = false, which means
-- "this Organisation is now billable". Raising an invoice, taking a payment and
-- reconciling it are a separate system (Xero) for which this repo holds no credential and
-- no connected account. The seam is exactly one boolean wide and is named in
-- _sweep_organisation_billing_deadlines' header.

-- ---------------------------------------------------------------------------
-- 1. THE TWO COLUMNS ON THE ORGANISATION
--
--    billing_exempt is NOT NULL DEFAULT false, so every existing row in every database
--    reads as a paying customer without a backfill, which is what they all are.
--
--    THE HOLD COLUMNS ARE HERE TOO. billing_start_held_for / _hold_reason / _held_at are
--    the sweep's memory of a deadline it refused to act on. Without them the sweep either
--    writes an operator audit row every single night for a school whose address bounced
--    once, or it writes none and the operator is told nothing -- and this codebase does
--    not have a third habit for "a loud thing that must be said once". They are on the
--    organisation rather than on the notice because the hold is about the DEADLINE, and a
--    deadline with no notice row at all (the operator set it four days out) is precisely
--    the case with nowhere else to record it.
-- ---------------------------------------------------------------------------
alter table public.organisation
    add column if not exists billing_exempt boolean not null default false;

alter table public.organisation
    add column if not exists billing_starts_on date;

alter table public.organisation
    add column if not exists billing_start_held_for date;

alter table public.organisation
    add column if not exists billing_start_hold_reason text;

alter table public.organisation
    add column if not exists billing_start_held_at timestamptz;

comment on column public.organisation.billing_exempt is
    'A58 - ARE WE BILLING THIS ORGANISATION TODAY. false (the default, and every pre-A58 row) means a normal paying customer. true means not billed: a proof of concept when billing_starts_on carries a date, and a permanent arrangement when it does not. IT IS NOT is_test_rig AND MUST NEVER BE MERGED WITH IT: that flag authorises reset_test_organisation to DESTROY the Organisation, so a real school marked exempt for a proof of concept would be inside the blast radius of a destructive reset. Two flags, always. Written by set_organisation_billing_terms (operator, granted to nobody) and by _sweep_organisation_billing_deadlines when a deadline is reached AND the seven-day warning is proved delivered. Setting it false means BILLABLE, not billed: raising the invoice is Xero''s job and is outside this repo.';

comment on column public.organisation.billing_starts_on is
    'A58 - THE PROOF-OF-CONCEPT DEADLINE: the date on which billing_exempt is to end. NULL means the exemption has no end (or, on a non-exempt row, that there never was one). A DATE and not a timestamptz: a bursar''s deadline is a day, not an instant, and the sweep runs once a day. The school SEES this date through get_organisation_billing_terms and CANNOT move it - the same posture discount_percent has had since 0104, where the admin reads the number and set_organisation_discount is granted to nobody. Kept after conversion rather than nulled, because a past date on a non-exempt row records when the charging began.';

comment on column public.organisation.billing_start_held_for is
    'A58 - the deadline the sweep REFUSED to act on, and the guard that makes the refusal say itself once instead of every night. Set with billing_start_hold_reason when a deadline arrives and the seven-day warning is not proved delivered; the sweep writes its operator audit row only when this pair CHANGES, so a school whose address bounced does not generate a nightly row. Cleared by set_organisation_billing_terms, because a hold is about a specific date and an operator who moves the date has answered it.';

comment on column public.organisation.billing_start_hold_reason is
    'A58 - why billing did not start on billing_start_held_for, in words the operator can act on: no warning was raised, the warning was never sent, it bounced, or it was sent and no delivery has been confirmed. THE OPERATOR''S OWN PROSE. get_organisation_billing_terms returns it beside the boolean, so any surface wanting the reason rather than a rendering of it has it - but the console prints its own sentence from the closed warning-state vocabulary instead, because a renderer keying off free text breaks the day somebody improves a sentence. The HOLD itself is not hidden from the school: an Organisation whose billing address is bouncing needs to know that more than we need to keep it quiet.';

comment on column public.organisation.billing_start_held_at is
    'A58 - when the hold recorded in billing_start_held_for / billing_start_hold_reason was last raised. Bookkeeping for the operator; nothing gates on it.';

-- ---------------------------------------------------------------------------
-- 2. THE WARNING OUTBOX
--
--    ONE ROW PER (Organisation, warning, DEADLINE). The deadline is in the key on
--    purpose: an operator who moves the date has changed what the school was told, so
--    the warnings for the new date are fresh rows and the old ones stay as the record of
--    what was said about the date that no longer applies. Nothing is rewritten and
--    nothing is deleted.
-- ---------------------------------------------------------------------------
create table if not exists public.organisation_billing_notice (
    id                  uuid primary key default gen_random_uuid(),
    organisation_id     uuid not null references public.organisation (id) on delete cascade,

    -- Which of the two warnings this is. Two values and no third; see the header.
    notice_kind         text not null,

    -- The deadline this warning is ABOUT, copied from organisation.billing_starts_on at
    -- compose time. Part of the unique key, and the reason a moved deadline re-arms.
    billing_starts_on   date not null,

    -- Where it was sent, snapshotted from organisation.billing_email. A bounce has to be
    -- attributable to the address that received it, including after somebody changes the
    -- billing address in response to the bounce.
    recipient_email     text not null,

    -- WHAT WILL BE CHARGED, from _quote_organisation_seat_money -- the one copy of the
    -- arithmetic the Licences page also prints from. A SUMMARY AND NEVER AN INVOICE:
    -- there is no invoice_number column here and the header says why.
    charge_summary      jsonb not null,

    -- Delivery, in the 0125 / 0108 shape so one drain pattern serves all three.
    email_state         text        not null default 'pending',
    email_attempt_count integer     not null default 0,
    email_available_at  timestamptz not null default now(),
    email_locked_at     timestamptz,
    email_sent_at       timestamptz,
    email_last_error    text,
    -- With the id, the provider Idempotency-Key, exactly as account_notice_delivery.occurred_at is.
    email_occurred_at   timestamptz not null default now(),

    -- ===================================================================
    -- THE SEAM. Lane `bounce-ingestion` owns these three. NOTHING in this lane writes
    -- them, and that is the property that makes delivered_at worth reading: a lane that
    -- can stamp its own delivery proof has not proved anything.
    -- ===================================================================
    delivered_at        timestamptz,
    bounced_at          timestamptz,
    bounce_detail       text,

    created_at          timestamptz not null default now(),

    constraint organisation_billing_notice_kind_check
        check (notice_kind in ('thirty-day', 'seven-day')),
    constraint organisation_billing_notice_email_state_check
        check (email_state in ('pending', 'sending', 'sent', 'failed')),
    -- A row cannot be both delivered and bounced. Two contradictory stamps would leave
    -- the billing gate reading whichever it happened to check first.
    constraint organisation_billing_notice_delivery_exclusive
        check (delivered_at is null or bounced_at is null),
    constraint organisation_billing_notice_recipient_shape
        check (btrim(recipient_email) <> ''),
    -- ONE WARNING OF EACH KIND PER DEADLINE. This is what stops a sweep that runs twice
    -- in a day, or is hand-run during an incident, from sending the same warning again.
    constraint organisation_billing_notice_once
        unique (organisation_id, notice_kind, billing_starts_on)
);

alter table public.organisation_billing_notice enable row level security;
revoke all on public.organisation_billing_notice from anon, authenticated;

-- The drain's index: pending rows that have come due, oldest first. Partial, so it stays
-- the size of the outbox rather than the size of the history.
create index if not exists organisation_billing_notice_pending_idx
    on public.organisation_billing_notice (email_available_at, created_at)
    where email_state = 'pending';

-- The sweep's index: "has this Organisation already been warned about this date". The
-- unique constraint above already provides it, so this is deliberately NOT duplicated.

comment on table public.organisation_billing_notice is
    'A58 - the two warnings that precede a proof-of-concept deadline, and their delivery. ONE ROW PER (Organisation, kind, deadline): an operator who moves the deadline gets fresh rows for the new date and the old ones stay as the record of what was said about the old one. THE ROW IS THE OUTBOX, in the shape 0125 gave organisation_invitation and 0108 gave account_notice_delivery. It carries a SUMMARY of what will be charged and has NO invoice_number column, deliberately: a tax invoice dated before the period it covers asserts a supply that has not happened. delivered_at / bounced_at / bounce_detail are the DELIVERY SEAM and are written by lane bounce-ingestion and by nothing in this lane - a lane that stamps its own delivery proof has proved nothing. Deny-all RLS, RPC-only access.';

comment on column public.organisation_billing_notice.notice_kind is
    'A58 - thirty-day or seven-day. Two warnings and no third: thirty days is while a bursar can still raise a purchase order, seven is the this-is-real nudge, and every extra send is another thing that can bounce.';

comment on column public.organisation_billing_notice.billing_starts_on is
    'A58 - the deadline this warning is about, copied from organisation.billing_starts_on when the warning was composed. In the unique key, so moving the deadline re-arms both warnings rather than leaving a school warned about a date that has changed.';

comment on column public.organisation_billing_notice.recipient_email is
    'A58 - organisation.billing_email as it stood when this warning was composed. Snapshotted rather than joined at send time so a bounce stays attributable to the address that actually received it, including after the billing address is changed in response to that bounce.';

comment on column public.organisation_billing_notice.charge_summary is
    'A58 - what the Organisation will be charged a month, from _quote_organisation_seat_money: the same single copy of the arithmetic get_organisation_billing and quote_organisation_seat_order use, so the figure in the warning and the figure on the school''s own Licences page cannot disagree. A SUMMARY, NEVER AN INVOICE - see the table comment.';

comment on column public.organisation_billing_notice.email_state is
    'A58 - pending / sending / sent / failed, mirroring organisation_invitation.email_state. ''sent'' MEANS THE SEND CALL RETURNED AND NOTHING MORE. It is not delivery, it is not proof, and the billing gate never reads it: that gate reads delivered_at, which only lane bounce-ingestion writes.';

comment on column public.organisation_billing_notice.delivered_at is
    'A58 - THE SEAM. When the provider confirmed this warning reached the mailbox. Written by lane bounce-ingestion and by NOTHING in this lane. _sweep_organisation_billing_deadlines will not end an exemption unless the seven-day warning for that deadline carries this stamp, so until bounce-ingestion lands it is null everywhere and the sweep holds every deadline and tells the operator. That is fail-closed working, not a defect.';

comment on column public.organisation_billing_notice.bounced_at is
    'A58 - THE SEAM. When the provider reported this warning as undeliverable. Written by lane bounce-ingestion only. A bounce HOLDS the billing start and raises to the operator; it never starts billing and never silently retries into the same dead address.';

comment on column public.organisation_billing_notice.bounce_detail is
    'A58 - THE SEAM. What the provider said about the bounce, in whatever words it used, so an operator can tell a full mailbox from a domain that does not exist. Written by lane bounce-ingestion only.';

-- ---------------------------------------------------------------------------
-- 3. THE DAILY SWEEP
--
--    The routine is a canonical function file (ADR-0050); cron.schedule stores its command
--    as TEXT and does not resolve it, so this does not require the function to exist yet.
--    Migrations apply before the canonical function set in CI and in the deploy, exactly
--    as 0130's address sweep and 0110's notice drain rely on.
--
--    DAILY, not every minute. Every quantity it reads is a DATE. 03:40 UTC keeps it clear
--    of 0130's 03:20 address sweep on the same clock rather than stacking two table-wide
--    jobs on one minute.
--
--    Idempotent: unschedule any prior copy of the job name, then schedule.
-- ---------------------------------------------------------------------------
do $cron$
begin
  perform cron.unschedule(jobid)
  from cron.job
  where jobname = 'sweep-organisation-billing-deadlines-daily';

  perform cron.schedule(
    'sweep-organisation-billing-deadlines-daily',
    '40 3 * * *',
    $job$select public._sweep_organisation_billing_deadlines();$job$
  );
end
$cron$;
