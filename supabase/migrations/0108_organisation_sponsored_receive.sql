-- 0108_organisation_sponsored_receive.sql
--
-- ADR-0055 — an organisation may fund a parent's Streaming licence.
--
-- The stream_entitlement_source enum ALREADY carries 'school_sponsored' (added
-- in 0042) and the table already has sponsoring_click_id. Sponsorship is
-- organisation-level, not Click-level, so this adds the organisation column and
-- leaves sponsoring_click_id unused. No new enum value.

alter table public.stream_entitlement
    add column if not exists sponsoring_organisation_id uuid
        references public.organisation (id) on delete set null;

-- THE PRE-SPONSORSHIP SNAPSHOT (founder decision D2, 2026-07-28).
--
-- Withdrawing a sponsorship must put the parent back where they were, not below
-- it. 'lapsed' is strictly BELOW an untouched parent: _stream_entitlement_admits
-- admits an account with NO ROW at all and admits status='none' with a null
-- trial_started_at, but denies 'lapsed'; and the latent-trial bootstrap in
-- fetch_stream_blob_ciphertext sits BEHIND that predicate's raise and its UPDATE
-- requires status='none', so a lapsed row reaches neither branch. The only thing
-- in the schema that writes status='none' is _release_sponsored_receive's latent
-- arm, and it fires only for a school_sponsored row whose snapshot was 'none' or
-- 'trial' — a 'lapsed' snapshot restores to 'lapsed' — and nothing deletes from
-- this table. So a parent dropped to 'lapsed' by a school's administrative act
-- could only recover by paying. These two columns are what make the restore
-- possible.
--
-- WRITTEN ON THE TRANSITION INTO SPONSORSHIP ONLY, and cleared on release. A
-- second sponsor, or a re-sponsor of an already-sponsored account, PRESERVES the
-- existing snapshot rather than overwriting it with ('active','school_sponsored')
-- — which would be self-referential and would restore the parent into the very
-- state being unwound. That is what makes the pair survive any number of
-- sponsor/withdraw cycles and any number of simultaneous sponsors.
--
-- pre_sponsorship_status is NOT NULL exactly when a snapshot is held, because
-- stream_entitlement.status is NOT NULL. pre_sponsorship_source may legitimately
-- be null (a latent-trial row has no source), so it cannot carry that signal
-- itself. An account with NO ROW before sponsorship snapshots as ('none', null),
-- which is precisely the latent-trial state the insert would otherwise have
-- destroyed.
alter table public.stream_entitlement
    add column if not exists pre_sponsorship_status public.stream_entitlement_status,
    add column if not exists pre_sponsorship_source public.stream_entitlement_source;

create index if not exists stream_entitlement_sponsoring_org_idx
    on public.stream_entitlement (sponsoring_organisation_id);

comment on column public.stream_entitlement.sponsoring_organisation_id is
    'ADR-0055 — an organisation currently funding this receive entitlement when source = school_sponsored. A POINTER TO ONE LIVE FUNDER, not the authoritative set: two organisations may sponsor the same parent (siblings at different schools), and the authoritative set is the assigned streaming seats. _release_sponsored_receive re-points this at a surviving seat''s organisation when one exists. Account-scoped by decision: the licence covers the parent''s whole myClick, not only the sponsor''s photos.';
comment on column public.stream_entitlement.pre_sponsorship_status is
    'ADR-0055 — the status this row held immediately before organisation sponsorship first overwrote it. NULL when no sponsorship snapshot is held. Written on the transition INTO sponsorship only and cleared on release, so it survives repeated sponsor/withdraw cycles and simultaneous sponsors.';
comment on column public.stream_entitlement.pre_sponsorship_source is
    'ADR-0055 — the source held alongside pre_sponsorship_status. May legitimately be NULL (a latent-trial row has no source); pre_sponsorship_status is what signals that a snapshot exists.';

-- ---------------------------------------------------------------------------
-- account_notice_delivery — the owed-notice outbox.
--
-- Founder decision, 2026-07-27: a sponsorship lapse is SILENT in-app (no
-- interactive prompt) but the parent must still be TOLD, by email, what happened
-- and who did it. Slice 1 has no email provider, so slice 1 records the owed row
-- and slice 2's delivery drains it. No SMTP is invented here, and the
-- requirement is not dropped.
--
-- NARROWED BY ADR-0056. "Who did it" is the ORGANISATION, never a person. Staff
-- names are E2EE and organisation_membership carries no name column at all, so
-- the acting administrator's EMAIL ADDRESS would have been the only identifier
-- the server could resolve — and that is not something to hand to a parent. The
-- shipped notice names the organisation and no one else. actor_account_id stays:
-- it is still worth holding for audit and for any future surface that can
-- legitimately resolve a name. See 0110 and ADR-0056.
--
-- Faithful copy of the existing outbox idiom (approval_notification_delivery,
-- 0063; stream_notification_delivery, 0065): the same seven lifecycle columns,
-- the same four states, the same three indexes, the same on-conflict re-arm.
-- Three deliberate differences:
--   1. ACCOUNT-KEYED, not device-keyed. Both existing outboxes have
--      push_token_id NOT NULL, so an account with no registered device gets ZERO
--      owed rows. The parent whose sponsorship lapsed is exactly the person who
--      may have no device — which is why the channel is email.
--   2. A channel column, checked at exactly ('email'). Widening it later is a
--      one-line constraint swap; claiming channels we cannot send is dishonest.
--   3. NO email address, ever. auth.users is the only holder of an address
--      (0072 / 0081); the address is resolved at claim time, which is slice 2.
--
-- All four states ship now so slice 2 adds no ALTER. claim_* / mark_* and the
-- edge function are deliberately absent: they are the surface that must read
-- auth.users.email, and that is a posture decision outside slice 1's scope.
-- ---------------------------------------------------------------------------
create table if not exists public.account_notice_delivery (
    id                uuid primary key default gen_random_uuid(),
    target_account_id uuid not null references public.account (id) on delete cascade,
    channel           text not null default 'email',
    kind              text not null,
    organisation_id   uuid references public.organisation (id) on delete cascade,
    licence_id        uuid references public.licence (id) on delete set null,
    -- Who did it, for AUDIT. Narrowed by ADR-0056: the notice itself names the
    -- organisation and never this person. Kept, not dropped — see 0110.
    actor_account_id  uuid references public.account (id) on delete set null,
    occurred_at       timestamptz not null default now(),
    state             text not null default 'pending',
    attempt_count     integer not null default 0,
    available_at      timestamptz not null default now(),
    locked_at         timestamptz,
    sent_at           timestamptz,
    last_error        text,
    created_at        timestamptz not null default now(),
    updated_at        timestamptz not null default now(),
    constraint account_notice_delivery_channel_check check (channel in ('email')),
    constraint account_notice_delivery_kind_check    check (kind in ('sponsorship-withdrawn')),
    constraint account_notice_delivery_state_check
        check (state in ('pending', 'sending', 'sent', 'failed'))
);

alter table public.account_notice_delivery enable row level security;
revoke all on public.account_notice_delivery from anon, authenticated;

create index if not exists account_notice_delivery_pending_idx
    on public.account_notice_delivery (state, available_at, created_at)
    where state = 'pending';

create index if not exists account_notice_delivery_target_idx
    on public.account_notice_delivery (target_account_id);

-- One live notice per account per channel per kind per organisation; sent and
-- failed history is retained. The coalesce is the 0063 idiom and is load-bearing:
-- organisation_id is nullable, and under Postgres' default NULLS DISTINCT two
-- NULL rows would not conflict, so the ON CONFLICT re-arm would silently stop
-- firing and every lapse would write another row.
create unique index if not exists account_notice_delivery_live_unique
    on public.account_notice_delivery (
        target_account_id,
        channel,
        kind,
        coalesce(organisation_id, '00000000-0000-0000-0000-000000000000'::uuid)
    )
    where state in ('pending', 'sending');

comment on table public.account_notice_delivery is
    'ADR-0055 — durable owed-notice outbox for account-addressed notices that are not push. Written in slice 1, drained by slice 2''s email delivery. Account-keyed (not device-keyed) and holds NO email address: auth.users is the only holder and the address is resolved at claim time. Deny-all: RLS on, no policies, no grants.';
