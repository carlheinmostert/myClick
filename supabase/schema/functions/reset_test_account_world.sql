-- public.reset_test_account_world
--
-- CANONICAL DEFINITION (ADR-0050). Edit this file in place; do NOT add a migration to change it.
--
-- HAND-AUTHORED, like _stream_notification_recipient_eligible: no migration defines this body as
-- literal text (the DDL it depends on — account.is_test_rig — lands in migration 0100; the body
-- lives only here). `scripts/sql_functions.py apply-order` reads the DIRECTORY, so this file is
-- deployed on every db reset / staging apply; `verify --live` reports it UNRESOLVED rather than
-- green, exactly as it does for the one other hand-authored file (schema/README.md "Known gaps").
--
-- WHAT IT IS. The A-B automated testing rig's world-reset primitive: it tears a single test
-- account's world back down to nothing before a run, by ORCHESTRATING the existing removal RPCs
-- (never by hand-deleting rows), so the 0094 tombstone semantics and every consent invariant those
-- primitives own are preserved. Invoked by the service-role reset-world.mjs helper before each run.
--
-- THE HARD BOUNDARY. It raises for ANY account whose is_test_rig is not TRUE (a real account, or a
-- non-existent id). This is the whole reason the flag exists: a destructive reset must be
-- structurally incapable of touching production data.
--
-- HOW IT REUSES THE PRIMITIVES. delete_person / delete_click / leave_click each gate on auth.uid()
-- (guardian / admin / self). This RPC takes p_account_id explicitly (the service-role caller has no
-- session), so it ACTS AS the target account for the duration by setting request.jwt.claim.sub
-- transaction-locally — the same become() shim the SQL tests use — then restores the prior value.
-- In production each RPC is its own transaction, so the restore is a formality; it keeps a
-- multi-statement caller's auth.uid() unsurprising.
--
-- Idempotent throughout: an already-empty account is a no-op success. delete_person is idempotent;
-- leave_click only transitions pending/active; delete_click is enumerated once per still-admin'd
-- Click within a run, and a re-run finds zero admin'd Clicks so it never re-raises.
--
-- NOTE on remove_member vs leave_click: remove_member is the ADMIN-ejects-ANOTHER primitive and is
-- NOT needed for a self-world reset — deleting a Click the account admins cascades every remaining
-- membership, and the account drops its OWN non-admin memberships via leave_click.
create or replace function public.reset_test_account_world(p_account_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_is_rig    boolean;
    v_prior_sub text := current_setting('request.jwt.claim.sub', true);
    r_person    record;
    r_click     record;
    r_member    record;
begin
    if p_account_id is null then
        raise exception 'reset_test_account_world: account id must not be null';
    end if;

    -- HARD GATE. Only ever touch an account explicitly flagged as a test-rig account. `is distinct
    -- from true` catches BOTH a missing row (NULL) and a real account (false) and fails loud.
    select a.is_test_rig into v_is_rig
      from public.account a
     where a.id = p_account_id;
    if v_is_rig is distinct from true then
        raise exception
          'reset_test_account_world: account % is not a test-rig account (is_test_rig is not true) — refusing to reset',
          p_account_id;
    end if;

    -- Act AS the target account so the guardian/admin/self gates in the reused primitives resolve
    -- to it. Transaction-local; restored at the end.
    perform set_config('request.jwt.claim.sub', p_account_id::text, true);

    -- (1) Delete every person the account guards (delete_person: guardian-gated, idempotent, honours
    --     the 0094 distribution-withhold tombstone).
    for r_person in
        select g.person_id
          from public.guardianship g
         where g.account_id = p_account_id
    loop
        perform public.delete_person(r_person.person_id);
    end loop;

    -- (2) Leave every Click the account is a LIVE member of WITHOUT admin rights (leave_click:
    --     self-scoped, forward-only, idempotent).
    for r_member in
        select m.click_id
          from public.membership m
         where m.account_id = p_account_id
           and m.state in ('pending', 'active')
           and not m.is_admin
    loop
        perform public.leave_click(r_member.click_id);
    end loop;

    -- (3) Delete every Click the account ADMINS (delete_click: is_admin-gated; cascades remaining
    --     memberships + the Click's crypto). Enumerated once per admin'd Click, so no double-delete
    --     within a run; a re-run finds none.
    for r_click in
        select m.click_id
          from public.membership m
         where m.account_id = p_account_id
           and m.state = 'active'
           and m.is_admin
    loop
        perform public.delete_click(r_click.click_id);
    end loop;

    -- Restore the caller's prior principal (transaction-local).
    perform set_config('request.jwt.claim.sub', coalesce(v_prior_sub, ''), true);
end;
$$;

comment on function public.reset_test_account_world(uuid) is
    'A-B automated testing rig — tear a single flagged test account''s world down to nothing by orchestrating delete_person (each guarded person), leave_click (each non-admin membership) and delete_click (each admin''d Click). RAISES for any account where account.is_test_rig is not TRUE, so it can never touch a real account. SECURITY DEFINER; acts AS the target account via a transaction-local request.jwt.claim.sub so the reused primitives'' guardian/admin/self gates resolve; idempotent (already-empty account is a no-op). service_role EXECUTE only — the driver''s reset-world.mjs calls it with the service-role key.';

-- EXECUTE posture, replayed in migration order. Never widen these.
-- service_role ONLY: the sole caller is the service-role reset-world.mjs helper. (If an in-app
-- self-reset affordance is ever added, Task A4 widens this to authenticated.)
revoke execute on function public.reset_test_account_world(uuid) from public, anon, authenticated;
grant  execute on function public.reset_test_account_world(uuid) to service_role;
