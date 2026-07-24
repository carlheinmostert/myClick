-- public.opt_in_person
--
-- CANONICAL DEFINITION. This file is the single source of truth for this function: edit it IN
-- PLACE and git will diff it like any other source file, so a dropped line shows up red in
-- review instead of vanishing inside the database at apply time (ADR-0050).
--
-- Do NOT add a new migration to change this function. Migrations own tables, columns, types,
-- indexes, policies and data backfills; functions live here.
--
-- CONSENT MODEL (ADR "immediate opt-in", migration 0053): a guardian opting their OWN child into a
-- Click is IMMEDIATE and authoritative — opt_in_person mints state='approved' directly (no admin
-- pre-approval). The admin curates the roster by REMOVAL (admin_remove_person marks 'rejected'); a
-- guardian cannot silently re-add a child an admin removed (this function fails loud on a 'rejected' row).
--
-- CONSENT_REF SHAPE GUARD (DUP-1, ADR-0052). optin.consent_ref is stored in the CLEAR, so it must never
-- carry free-text PII. Migration 0025 closed that door by rejecting ANY non-null consent_ref. Migration
-- 0053 rebuilt this function from a pre-0025 base and SILENTLY DROPPED that guard (exactly the ADR-0050
-- failure mode), reopening the hole. Meanwhile the live iOS client now stamps a STRUCTURED, identity-free
-- marker — `inline-consent-v1:<ISO8601 timestamp>` — that records THAT inline consent was given, and when,
-- never who or any PII (ClickRecognisedPeopleSection.swift `inlineConsentRef()`). So we restore the PII
-- stop SHAPE-SCOPED, not blanket: NULL is accepted; the identity-free marker is accepted; ANY other
-- non-null value (free-text PII) is REJECTED fail-loud. Free-text consent notes stay rejected until the
-- encrypted-consent-record slice lands (data-model.md §9.5). There is no live server-side reader of
-- consent_ref — export_click_consent_csv was dropped in 0032 — so this column now only ever holds the
-- identity-free marker for a future client-assembled consent record.
--
-- Additive + idempotent (CREATE OR REPLACE). Conventions: SECURITY DEFINER, pinned empty search_path,
-- schema-qualified, EXECUTE authenticated-only.

create or replace function public.opt_in_person(
    p_click_id    uuid,
    p_person_id   uuid,
    p_consent_ref text default null
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_optin_id uuid;
    v_ts_text  text;
begin
    -- The biometric self-protection rule, enforced as code (§8.3.2): only a guardian opts in a child.
    if not public.is_guardian(p_person_id) then
        raise exception 'opt_in_person: caller is not a guardian of %', p_person_id;
    end if;
    if not exists (select 1 from public.click c where c.id = p_click_id and c.archived_at is null) then
        raise exception 'opt_in_person: click % not found or archived', p_click_id;
    end if;

    -- CONSENT_REF SHAPE GUARD (DUP-1, ADR-0052; see the file header). consent_ref lands in the clear, so
    -- it must NEVER carry free-text PII. NULL is accepted (every legacy caller). A non-null value is
    -- accepted ONLY when it is the identity-free inline-consent marker `inline-consent-v1:<ISO8601>` the
    -- live client stamps. The regex is strict — after the fixed prefix only digits and the timestamp
    -- punctuation are permitted (Z or a numeric ±HH:MM offset), so a free-text note like 'John Smith,
    -- room 4' can never match and PII cannot be smuggled through the marker. A timestamptz cast then
    -- rejects a well-shaped-but-impossible instant. Anything else RAISES (no silent fallback).
    if p_consent_ref is not null then
        v_ts_text := substring(p_consent_ref from '^inline-consent-v1:(.+)$');
        if v_ts_text is null
           or v_ts_text !~ '^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(\.\d+)?(Z|[+-]\d{2}:\d{2})$' then
            raise exception 'opt_in_person: consent_ref must be null or the identity-free inline-consent marker (inline-consent-v1:<ISO8601 timestamp>); free-text values are rejected to keep PII out of the clear (encrypted-consent-record slice pending)';
        end if;
        -- Belt-and-suspenders: the timestamp must be a REAL instant — rejects a regex-shaped but impossible
        -- value such as inline-consent-v1:2026-13-45T99:99:99Z. The cast RAISES on an out-of-range field.
        perform v_ts_text::timestamptz;
    end if;

    -- An admin REMOVED this child from the Click (state 'rejected'). The admin's removal stands — a
    -- guardian cannot silently re-add. Fail loud (no silent fallback); an admin must re-admit.
    if exists (select 1 from public.optin o
                where o.person_id = p_person_id and o.click_id = p_click_id and o.state = 'rejected') then
        raise exception 'opt_in_person: % was removed from this Click by an admin and cannot be re-added by a guardian', p_person_id;
    end if;

    -- IMMEDIATE: mint 'approved' (was 'pending'). A guardian re-opting-in after their OWN opt-out (or a
    -- legacy 'pending') revives to 'approved'; an already-'approved' row stays approved (idempotent).
    insert into public.optin (person_id, click_id, state, consent_ref)
    values (p_person_id, p_click_id, 'approved', p_consent_ref)
    on conflict (person_id, click_id) do update
        set state       = case
                              when public.optin.state in ('opted_out', 'pending') then 'approved'::public.optin_state
                              else public.optin.state
                           end,
            consent_ref = coalesce(excluded.consent_ref, public.optin.consent_ref)
    returning id into v_optin_id;

    return v_optin_id;
end;
$$;

comment on function public.opt_in_person(uuid, uuid, text) is
    'data-model.md §7.5 / ADR (immediate opt-in) — a guardian opts their OWN child into a Click. is_guardian-gated. IMMEDIATE: mints state=''approved'' directly (no admin pre-approval). Raises if the child was removed by an admin (state ''rejected''): the admin''s removal stands until an admin re-admits. consent_ref SHAPE GUARD (DUP-1, ADR-0052): NULL or the identity-free marker ''inline-consent-v1:<ISO8601>'' is accepted; any other non-null value (free-text PII) is REJECTED, restoring the PII stop 0053 dropped, until the encrypted-consent-record slice ships.';

-- EXECUTE posture — authenticated only; revoke public + anon. Never widen these.
revoke execute on function public.opt_in_person(uuid, uuid, text) from public, anon;
grant  execute on function public.opt_in_person(uuid, uuid, text) to authenticated;
