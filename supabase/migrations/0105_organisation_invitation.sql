-- 0105_organisation_invitation.sql
--
-- ADR-0055 — the organisation invitation. Founder decision, 2026-07-27: an
-- organisation invitee does NOT need an existing account. The invitee receives a
-- link, registers if they have not already, and then presents the token; binding
-- happens at accept time from auth.uid(). This replaces the earlier
-- invite-by-account-id design, which could not express a school inviting four
-- hundred parents who have never installed myClick.
--
-- Shape mirrored from public.invite (0016_clicks_read_and_durable_invite.sql):
-- the row id IS the shareable bearer token, deny-all RLS with zero policies, and
-- no invitee column of any kind. What is NOT mirrored is the Click's crypto
-- scaffolding — no inviter_name_ciphertext (sealed under a group key that does
-- not exist here, and already dead even for Clicks) and no pending-name path.
--
-- Table only; the functions live in supabase/schema/functions (ADR-0050).

create table if not exists public.organisation_invitation (
    -- The id IS the shareable invitation token: a random, unguessable uuid. The
    -- holder presents it to peek_organisation_invitation /
    -- accept_organisation_invitation; revoke_organisation_invitation kills it.
    -- There is deliberately no separate token column, and no invitee column: no
    -- email, no phone, no accepted_by, no used_at. Nothing at mint time
    -- identifies who the invitation is for.
    id              uuid primary key default gen_random_uuid(),
    organisation_id uuid not null references public.organisation (id) on delete cascade,
    created_by      uuid not null references public.account (id) on delete cascade,
    -- The OFFERED role. Accepting takes it on a fresh join ONLY. An existing
    -- member's role is never changed by presenting a token (set_organisation_role
    -- is the admin path), and a REMOVED account is refused outright whatever the
    -- token says — removal is terminal, and reinstate_organisation_member is the
    -- only way back. No column here is ever compared against removed_at.
    role            public.organisation_role not null default 'member',
    expiry          timestamptz not null,
    -- null = unlimited (a reusable cohort link). Unlike the Click's create_invite,
    -- which never writes this column and leaves the enforcement path dead,
    -- create_organisation_invitation defaults it to 1 so a link handed to one
    -- person is single-use.
    max_uses        integer,
    used_count      integer not null default 0,
    -- null = live; revoke_organisation_invitation stamps it.
    revoked_at      timestamptz,
    created_at      timestamptz not null default now(),
    constraint organisation_invitation_max_uses_positive
        check (max_uses is null or max_uses > 0)
);

create index if not exists organisation_invitation_org_idx
    on public.organisation_invitation (organisation_id);

alter table public.organisation_invitation enable row level security;
revoke all on public.organisation_invitation from anon, authenticated;

comment on table public.organisation_invitation is
    'ADR-0055 — durable, revocable, redemption-tracked organisation invitation. The row id IS the shareable bearer token; possession is the whole of the authorisation. Names no invitee: binding happens at accept time from auth.uid(), so somebody with no account when the link was sent can register and then present it. Deny-all RLS, RPC-only access.';
