-- public.approve_optin
--
-- CANONICAL DEFINITION. This file is the single source of truth for this function: edit it IN
-- PLACE and git will diff it like any other source file, so a dropped line shows up red in
-- review instead of vanishing inside the database at apply time (ADR-0050).
--
-- Do NOT add a new migration to change this function. Migrations own tables, columns, types,
-- indexes, policies and data backfills; functions live here.
--
-- Resolved from migration history: defined 1 time(s) across 0007_clicks_membership_optin.sql.
-- True-latest definition taken from 0007_clicks_membership_optin.sql.

-- ---------------------------------------------------------------------------
-- approve_optin(optin_id)  [2]
--   Admin approves; triggers a content-key wrap under the Click group key
--   (§7.5). Admin-gated (admin of the opt-in's Click). Stamps 'approved'; the
--   content-key wrap itself is put via family 6 (put_content_key_wraps) by the
--   device after approval. Idempotent.
-- ---------------------------------------------------------------------------
create or replace function public.approve_optin(p_optin_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_click_id uuid;
begin
    select click_id into v_click_id from public.optin where id = p_optin_id;
    if v_click_id is null then
        raise exception 'approve_optin: optin % not found', p_optin_id;
    end if;
    if not public.is_admin(v_click_id) then
        raise exception 'approve_optin: caller is not an admin of the opt-in''s Click';
    end if;

    update public.optin
       set state = 'approved'
     where id = p_optin_id and state = 'pending';
    -- Idempotent: already-approved is a no-op; rejected/opted_out are not
    -- silently re-approved (must re-opt-in first).
end;
$$;

comment on function public.approve_optin(uuid) is
    'data-model.md §7.5 [2] — admin approves an opt-in (roster join); device then wraps the content key (family 6).';

-- EXECUTE posture, replayed in migration order. Never widen these.
revoke execute on function public.approve_optin(uuid)                          from public, anon;
grant execute on function public.approve_optin(uuid)                           to authenticated;
