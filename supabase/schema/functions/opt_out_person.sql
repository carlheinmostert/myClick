-- public.opt_out_person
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
-- opt_out_person(click_id, person_id)
--   Triggers rotation plus wrap removal (§7.5). Guardian-gated (you control
--   your own child's opt-out). Stamps 'opted_out' and removes the person's
--   group-key content-key wraps for this Click's versions (the access removal);
--   the device then rotates the group key (family 6). Idempotent.
-- ---------------------------------------------------------------------------
create or replace function public.opt_out_person(
    p_click_id  uuid,
    p_person_id uuid
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
    if not public.is_guardian(p_person_id) then
        raise exception 'opt_out_person: caller is not a guardian of %', p_person_id;
    end if;

    update public.optin set state = 'opted_out'
     where click_id = p_click_id and person_id = p_person_id
       and state in ('pending', 'approved');

    -- Remove the person's content-key wraps tied to THIS Click's group-key
    -- versions (the access-revocation half). Vault-key wraps are untouched.
    delete from public.content_key_wrap ckw
     where ckw.person_id = p_person_id
       and ckw.wrapped_under = 'group_key'
       and ckw.group_key_version_id in (
           select gkv.id from public.group_key_version gkv where gkv.click_id = p_click_id
       );
end;
$$;

comment on function public.opt_out_person(uuid, uuid) is
    'data-model.md §7.5 — opts a child out (removes group-key wraps); device then rotates (family 6). is_guardian-gated.';

-- EXECUTE posture, replayed in migration order. Never widen these.
revoke execute on function public.opt_out_person(uuid, uuid)                   from public, anon;
grant execute on function public.opt_out_person(uuid, uuid)                    to authenticated;
