-- 0123_organisation_audit_log_and_retire_cohort_links.sql
--
-- A22 + A24 (2026-08-13). Two additive changes that belong together:
--
--   1. Organisation cohort (unaddressed) join links are retired. Every live
--      unaddressed invitation is revoked in this migration. The mint and list
--      RPCs are locked in their canonical files to raise fail-loud; this
--      migration is the one-shot data change that cannot live in a function
--      body.
--
--   2. An Organisation-scoped append-only audit log for Seat-Admin monetary-
--      impact events. Ship-forward only (no backfill). Kept forever. Immutable
--      by convention: the only writer is the internal helper; clients have no
--      table grant. invoice_number is null until billing exists; a basket
--      request is an Order and becomes an invoice later.
--
-- Canonical function bodies (_organisation_audit_append,
-- list_organisation_audit_log, and the locked cohort RPCs) land via ADR-0050
-- re-apply after this migration. The table, indexes, RLS and the one-shot
-- revoke are migration work.

-- ---------------------------------------------------------------------------
-- 1. organisation_audit_log
-- ---------------------------------------------------------------------------
create table if not exists public.organisation_audit_log (
    id               uuid primary key default gen_random_uuid(),
    organisation_id  uuid not null references public.organisation (id) on delete cascade,
    actor_id         uuid references public.account (id) on delete set null,
    action           text not null,
    detail           jsonb not null default '{}'::jsonb,
    -- Basket requests are Orders. Billing will fill this; until then it stays null.
    invoice_number   text,
    created_at       timestamptz not null default now()
);

create index if not exists organisation_audit_log_org_idx
    on public.organisation_audit_log (organisation_id, created_at desc);

create index if not exists organisation_audit_log_actor_idx
    on public.organisation_audit_log (actor_id);

comment on table public.organisation_audit_log is
    'A24 — Organisation Seat-Admin monetary-impact audit. Append-only via _organisation_audit_append; deny-all RLS; no client table grant. Ship-forward only; kept forever. detail holds ids/counts/products, not invitee emails (ADR-0057). invoice_number is null until billing.';

comment on column public.organisation_audit_log.invoice_number is
    'Null until billing. A basket seat-change request is an Order and will carry an invoice number when invoices exist.';

alter table public.organisation_audit_log enable row level security;
revoke all on public.organisation_audit_log from anon, authenticated;

-- ---------------------------------------------------------------------------
-- 2. ONE-SHOT: revoke every live Organisation cohort (unaddressed) join link.
--
--    "Live" matches the reusable-cohort predicate: not revoked, not expired, and
--    either unlimited or not yet used up. Addressed invitations are untouched.
--    Idempotent: a second apply matches nothing because revoked_at is set.
-- ---------------------------------------------------------------------------
update public.organisation_invitation i
   set revoked_at = now()
 where i.addressee_email is null
   and i.revoked_at is null
   and i.expiry >= now()
   and (i.max_uses is null or i.used_count < i.max_uses);
