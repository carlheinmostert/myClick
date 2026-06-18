-- 0011_approvals_audit.sql
--
-- Implements docs/data-model.md §7.9 (Family 8 — Approvals and audit).
--
-- Approvals: bulk opt-in approve/reject and the pending-approvals queue.
-- Audit: the server-side activity feed (§7.1 — "every RPC writes its own audit
-- entry; there is no client-callable audit-append RPC") and the consent CSV
-- export schools need.
--
-- ASSUMPTION (spec silent on storage): the 2a schema (migrations 0001-0004) has
-- NO audit table. §7.1 makes audit a first-class, server-side concern and §7.9
-- names fetch_audit_log + export_click_consent_csv, so this migration adds a
-- minimal audit_log table (deny-all RLS, no policies, no client grants — same
-- posture as every other table) plus an internal append helper that the audit-
-- emitting RPCs call. Only the bulk approval RPCs below wire the helper in this
-- phase (they are the §7.9 family); back-filling audit emission into families
-- 1-7 is a follow-up, noted here so the gap is explicit, not silent.
--
-- Predicates (§8.2): the whole family is is_admin-gated (a Click's governance
-- and its consent record are admin-visible).
-- SECURITY DEFINER, empty search_path, schema-qualified; EXECUTE authenticated.

-- ---------------------------------------------------------------------------
-- audit_log — the server-side activity feed (§7.1). Append-only by convention:
-- the internal _audit_append helper is the only writer; clients have no grant.
-- ---------------------------------------------------------------------------
create table if not exists public.audit_log (
    id          uuid primary key default gen_random_uuid(),
    click_id    uuid references public.click (id) on delete cascade,
    actor_id    uuid references public.account (id) on delete set null,
    action      text not null,           -- e.g. 'approve_optin', 'bulk_reject'
    target_kind text,                     -- e.g. 'optin', 'membership', 'person'
    target_id   uuid,
    detail      jsonb not null default '{}'::jsonb,
    created_at  timestamptz not null default now()
);

create index if not exists audit_log_click_idx on public.audit_log (click_id, created_at desc);
create index if not exists audit_log_actor_idx on public.audit_log (actor_id);

comment on table public.audit_log is
    'data-model.md §7.1 — server-side activity feed; append-only via _audit_append (no client grant).';

-- Deny-all RLS (§8.1): enable, no policies, no client grants.
alter table public.audit_log enable row level security;

-- ---------------------------------------------------------------------------
-- _audit_append(...) — internal append helper. SECURITY DEFINER, search_path-
-- pinned, no client grant. The single writer of audit_log.
-- ---------------------------------------------------------------------------
create or replace function public._audit_append(
    p_click_id    uuid,
    p_action      text,
    p_target_kind text default null,
    p_target_id   uuid default null,
    p_detail      jsonb default '{}'::jsonb
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
    insert into public.audit_log (click_id, actor_id, action, target_kind, target_id, detail)
    values (p_click_id, auth.uid(), p_action, p_target_kind, p_target_id, coalesce(p_detail, '{}'::jsonb));
end;
$$;

comment on function public._audit_append(uuid, text, text, uuid, jsonb) is
    'data-model.md §7.1 — internal audit append (the only writer of audit_log); no client grant.';

-- ---------------------------------------------------------------------------
-- get_pending_approvals(click_id)
--   Lists pending opt-ins with outlier flags (§7.9). Admin-gated. The outlier
--   flag is a quality signal the device computes from embeddings; the server
--   has no plaintext embedding, so it returns a placeholder (false) plus the
--   metadata the admin UI needs. ASSUMPTION: outlier scoring is on-device
--   (consistent with no server-side biometric); the column is surfaced so the
--   client shape is stable.
-- ---------------------------------------------------------------------------
create or replace function public.get_pending_approvals(p_click_id uuid)
returns table (
    optin_id      uuid,
    person_id     uuid,
    display_name  text,
    opted_in_at   timestamptz,
    consent_ref   text,
    outlier_flag  boolean
)
language plpgsql
security definer
set search_path = ''
as $$
begin
    if not public.is_admin(p_click_id) then
        raise exception 'get_pending_approvals: caller is not an admin of %', p_click_id;
    end if;

    return query
        select o.id,
               o.person_id,
               p.display_name,
               o.opted_in_at,
               o.consent_ref,
               false   -- outlier scoring is on-device; placeholder server-side
          from public.optin o
          join public.person p on p.id = o.person_id
         where o.click_id = p_click_id
           and o.state = 'pending'
         order by o.opted_in_at;
end;
$$;

comment on function public.get_pending_approvals(uuid) is
    'data-model.md §7.9 — lists a Click''s pending opt-ins (is_admin-gated; outlier flag is on-device).';

-- ---------------------------------------------------------------------------
-- bulk_approve(optin_ids[])
--   Approves many opt-ins (§7.9). Admin-gated PER opt-in's Click (a batch may
--   only contain opt-ins the caller administers; any foreign one aborts the
--   whole batch — fail loud, no partial silent application). Writes an audit
--   entry. Idempotent: already-approved opt-ins are skipped.
-- ---------------------------------------------------------------------------
create or replace function public.bulk_approve(p_optin_ids uuid[])
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_id      uuid;
    v_click   uuid;
    v_count   integer := 0;
begin
    if p_optin_ids is null then
        return 0;
    end if;

    foreach v_id in array p_optin_ids
    loop
        select click_id into v_click from public.optin where id = v_id;
        if v_click is null then
            raise exception 'bulk_approve: optin % not found', v_id;
        end if;
        if not public.is_admin(v_click) then
            raise exception 'bulk_approve: caller is not an admin of the Click for optin %', v_id;
        end if;

        update public.optin set state = 'approved'
         where id = v_id and state = 'pending';
        if found then
            v_count := v_count + 1;
            perform public._audit_append(v_click, 'approve_optin', 'optin', v_id, '{}'::jsonb);
        end if;
    end loop;

    return v_count;
end;
$$;

comment on function public.bulk_approve(uuid[]) is
    'data-model.md §7.9 — approves many opt-ins (is_admin-gated per Click; audited; idempotent).';

-- ---------------------------------------------------------------------------
-- bulk_reject(optin_ids[], reason)
--   Rejects many opt-ins (§7.9). Admin-gated per opt-in's Click. Audited.
-- ---------------------------------------------------------------------------
create or replace function public.bulk_reject(
    p_optin_ids uuid[],
    p_reason    text default null
)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_id    uuid;
    v_click uuid;
    v_count integer := 0;
begin
    if p_optin_ids is null then
        return 0;
    end if;

    foreach v_id in array p_optin_ids
    loop
        select click_id into v_click from public.optin where id = v_id;
        if v_click is null then
            raise exception 'bulk_reject: optin % not found', v_id;
        end if;
        if not public.is_admin(v_click) then
            raise exception 'bulk_reject: caller is not an admin of the Click for optin %', v_id;
        end if;

        update public.optin set state = 'rejected'
         where id = v_id and state = 'pending';
        if found then
            v_count := v_count + 1;
            perform public._audit_append(v_click, 'reject_optin', 'optin', v_id,
                                         jsonb_build_object('reason', p_reason));
        end if;
    end loop;

    return v_count;
end;
$$;

comment on function public.bulk_reject(uuid[], text) is
    'data-model.md §7.9 — rejects many opt-ins with a reason (is_admin-gated per Click; audited).';

-- ---------------------------------------------------------------------------
-- fetch_audit_log(click_id, filters)
--   Returns the activity feed (§7.9). Admin-gated. filters is an optional jsonb
--   object; supported keys: { "action": text, "since": timestamptz, "limit": int }.
--   ASSUMPTION: §7.9 leaves the filter shape open; a small jsonb filter keeps the
--   signature stable while the UI's needs settle.
-- ---------------------------------------------------------------------------
create or replace function public.fetch_audit_log(
    p_click_id uuid,
    p_filters  jsonb default '{}'::jsonb
)
returns table (
    id          uuid,
    actor_id    uuid,
    action      text,
    target_kind text,
    target_id   uuid,
    detail      jsonb,
    created_at  timestamptz
)
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_action text   := p_filters ->> 'action';
    v_since  timestamptz := nullif(p_filters ->> 'since', '')::timestamptz;
    v_limit  integer := coalesce(nullif(p_filters ->> 'limit', '')::integer, 500);
begin
    if not public.is_admin(p_click_id) then
        raise exception 'fetch_audit_log: caller is not an admin of %', p_click_id;
    end if;

    return query
        select a.id, a.actor_id, a.action, a.target_kind, a.target_id, a.detail, a.created_at
          from public.audit_log a
         where a.click_id = p_click_id
           and (v_action is null or a.action = v_action)
           and (v_since  is null or a.created_at >= v_since)
         order by a.created_at desc
         limit v_limit;
end;
$$;

comment on function public.fetch_audit_log(uuid, jsonb) is
    'data-model.md §7.9 — returns a Click''s audit feed with optional filters (is_admin-gated).';

-- ---------------------------------------------------------------------------
-- export_click_consent_csv(click_id)
--   Returns a consent CSV (§7.9) — the artefact schools need for their consent
--   record. Admin-gated. One row per opt-in: person, state, opted-in time,
--   consent reference. Returned as a single text blob (RFC-4180-ish; values are
--   double-quoted and embedded quotes doubled).
-- ---------------------------------------------------------------------------
create or replace function public.export_click_consent_csv(p_click_id uuid)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_csv text;
begin
    if not public.is_admin(p_click_id) then
        raise exception 'export_click_consent_csv: caller is not an admin of %', p_click_id;
    end if;

    -- Header + one quoted row per opt-in.
    select 'person_id,display_name,optin_state,opted_in_at,consent_ref' || E'\n' ||
           coalesce(string_agg(
               o.person_id::text || ',' ||
               '"' || replace(p.display_name, '"', '""') || '",' ||
               o.state::text || ',' ||
               coalesce(o.opted_in_at::text, '') || ',' ||
               '"' || replace(coalesce(o.consent_ref, ''), '"', '""') || '"',
               E'\n' order by p.display_name
           ), '')
      into v_csv
      from public.optin o
      join public.person p on p.id = o.person_id
     where o.click_id = p_click_id;

    return v_csv;
end;
$$;

comment on function public.export_click_consent_csv(uuid) is
    'data-model.md §7.9 — returns the Click''s consent record as CSV (is_admin-gated).';

-- ===========================================================================
-- EXECUTE grants — authenticated only; revoke public + anon.
-- _audit_append is internal: revoked from all client roles.
-- ===========================================================================
revoke execute on function public._audit_append(uuid, text, text, uuid, jsonb)  from public, anon, authenticated;

revoke execute on function public.get_pending_approvals(uuid)        from public, anon;
revoke execute on function public.bulk_approve(uuid[])               from public, anon;
revoke execute on function public.bulk_reject(uuid[], text)          from public, anon;
revoke execute on function public.fetch_audit_log(uuid, jsonb)       from public, anon;
revoke execute on function public.export_click_consent_csv(uuid)     from public, anon;

grant execute on function public.get_pending_approvals(uuid)         to authenticated;
grant execute on function public.bulk_approve(uuid[])                to authenticated;
grant execute on function public.bulk_reject(uuid[], text)           to authenticated;
grant execute on function public.fetch_audit_log(uuid, jsonb)        to authenticated;
grant execute on function public.export_click_consent_csv(uuid)      to authenticated;
