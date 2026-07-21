-- public.self_grant_capture
--
-- CANONICAL DEFINITION. This file is the single source of truth for this function: edit it IN
-- PLACE and git will diff it like any other source file, so a dropped line shows up red in
-- review instead of vanishing inside the database at apply time (ADR-0050).
--
-- Do NOT add a new migration to change this function. Migrations own tables, columns, types,
-- indexes, policies and data backfills; functions live here.
--
-- Resolved from migration history: defined 1 time(s) across 0083_self_capture_control.sql.
-- True-latest definition taken from 0083_self_capture_control.sql.

-- ===========================================================================
-- 3. self_grant_capture(click_id) — an ADMIN grants the role to THEMSELVES. [is_admin]
-- ===========================================================================
--
-- ADMIN-gated and SELF-SCOPED: it can only ever reach the caller's own membership (auth.uid() in the
-- predicate, no target-account parameter). Granting the role to ANOTHER account still requires that
-- member's own outstanding request plus approve_capture — this carve-out does not widen that path by one
-- inch.
--
-- FAILS LOUD for a non-admin, rather than a silent no-op. That is a deliberate departure from the
-- idempotent-no-op shape the sibling RPCs use for their row predicates: a non-admin reaching this
-- function is a CLIENT BUG (the UI must not offer the affordance), and the house rule is that
-- load-bearing failures fail loud rather than degrade silently. A silent no-op here would leave the
-- client believing it had granted a biometric-processing capability when it had not.
--
-- Accepts ANY prior capture_request_state, including 'declined' and 'requested'. The 'requested' case is
-- real and worth naming: an ordinary member asks for the role, is then promoted to admin, and now
-- self-grants — which correctly clears them from their own approval queue in the same statement. The row
-- predicate is can_capture = false, so an admin who already holds the role matches no rows and this is an
-- idempotent no-op (their existing state stamp — 'approved' from a genuine peer approval, or a
-- grandfathered grant — is NOT overwritten with 'self_granted', which would rewrite history).
--
-- No crypto in SQL and no rotation — see the header.
create or replace function public.self_grant_capture(
    p_click_id uuid
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_account_id uuid := auth.uid();
begin
    if v_account_id is null then
        raise exception 'self_grant_capture: no authenticated principal';
    end if;
    if not public.is_admin(p_click_id) then
        raise exception 'self_grant_capture: caller is not an admin of %', p_click_id;
    end if;

    -- State-stamped and self-scoped: the caller's OWN active membership only, and only while it does
    -- NOT already hold the grant — so an admin who already holds it keeps their existing stamp
    -- ('approved' from a genuine peer approval, or a grandfathered grant) rather than having it
    -- rewritten to 'self_granted', which would falsify the record.
    update public.membership
       set can_capture           = true,
           capture_request_state = 'self_granted'
     where click_id = p_click_id
       and account_id = v_account_id
       and state = 'active'
       and can_capture = false;
end;
$$;

comment on function public.self_grant_capture(uuid) is
    'data-model.md §7.4 / ADR-0025 §6 / PROTOCOL.md §6.2.1 — an ADMIN grants the photographer role to their OWN membership in ONE ATOMIC ACT: flips can_capture = true and stamps capture_request_state -> self_granted. No request, no waiting state: the two-party rule protects a member FROM an admin, and where one principal holds both roles there is no second party to protect. is_admin-gated and it RAISES for a non-admin (a client bug must fail loud, not no-op silently). SELF-SCOPED — it cannot reach another account; granting to someone else still needs their own request + approve_capture. Stamps self_granted and NEVER approved, so an audit trail can distinguish an admin granting themselves from a member who asked and an admin who said yes. Accepts any prior state including requested (correctly clearing a since-promoted admin from their own queue) and declined. Idempotent no-op when the caller already holds the grant, leaving their existing state stamp intact. Distributes no key material and triggers NO group-key rotation. No crypto in SQL.';

-- EXECUTE posture, replayed in migration order. Never widen these.
revoke execute on function public.self_grant_capture(uuid) from public, anon;
grant  execute on function public.self_grant_capture(uuid)  to authenticated;
