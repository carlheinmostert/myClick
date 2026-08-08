-- public.accept_capture
--
-- CANONICAL DEFINITION. This file is the single source of truth for this function: edit it IN
-- PLACE and git will diff it like any other source file, so a dropped line shows up red in
-- review instead of vanishing inside the database at apply time (ADR-0050).
--
-- Do NOT add a new migration to change this function. Migrations own tables, columns, types,
-- indexes, policies and data backfills; functions live here.
--
-- Resolved from migration history: defined 2 time(s) across 0007_clicks_membership_optin.sql, 0101_membership_activation_only_by_admit_member.sql.
-- True-latest definition taken from 0101_membership_activation_only_by_admit_member.sql.

-- ---------------------------------------------------------------------------
-- accept_capture(click_id)  [2]
--   The member accepts the photographer role (§7.4). ENFORCES the deferred
--   capture-licence rule: can_capture flips on ONLY if the accepting account
--   holds an applicable licence for this Click. Self-driven (the caller accepts
--   for themselves). Idempotent.
--
--   GRANTS THE ROLE ONLY, NEVER MEMBERSHIP (0101). It used to accept a PENDING
--   member and write `state = 'active'` alongside the grant, which made it a
--   second, ungated admission path: `propose_capture` records nothing durable,
--   so this function cannot verify that any admin ever proposed anything, and
--   any pending member holding an applicable licence could self-admit with no
--   admin act at all. Worse than the missing gate, that activation skipped
--   everything admission carries — the group-key distribution the admin device
--   performs BEFORE admitting (ADR-0011 / PROTOCOL.md §6.2), the
--   member-request-approved notification, and the admitted_at Stream join-window
--   stamp — so it produced an active member holding no group key, on a stale
--   window, silently. `admit_member` is now the sole writer of that edge.
-- ---------------------------------------------------------------------------
create or replace function public.accept_capture(p_click_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_account_id uuid := auth.uid();
begin
    if v_account_id is null then
        raise exception 'accept_capture: no authenticated principal';
    end if;
    -- ACTIVE ONLY, was ('pending','active'). Accepting the photographer role is NOT an admission,
    -- and this RPC must never be the thing that admits: admission is is_admin-gated (admit_member),
    -- it is what distributes the group key (ADR-0011 / PROTOCOL.md §6.2), and it is what stamps the
    -- Stream join window (admitted_at, migration 0086). This function does none of those three, so
    -- every member it used to activate arrived active, keyless and carrying a stale window.
    if not exists (
        select 1 from public.membership m
        where m.click_id = p_click_id and m.account_id = v_account_id
          and m.state = 'active'
    ) then
        raise exception 'accept_capture: caller is not an active member of %', p_click_id;
    end if;

    -- THE DEFERRED RULE: capture requires an applicable licence.
    --
    -- THIS TEXT IS COPY A PERSON READS, so it has to describe what the product
    -- actually does. It used to say "free_personal is family-only; paid is any",
    -- which was true until ADR-0042 and is now wrong twice over: the free licence
    -- is not family-only (it covers any Click) and it is not permanent (it runs
    -- for the signup trial window and then grants nothing). The two honest reasons
    -- a person lands here are that their trial is over, or that the only seat they
    -- hold is a streaming seat — so say both, and do not name a number that lives
    -- in _signup_trial_window.
    if not public._licence_applies_to_click(v_account_id, p_click_id) then
        raise exception 'accept_capture: no licence grants capture in click % — the free trial you got at signup has ended, and taking photos needs a paid photographer seat. A streaming seat only lets you receive.', p_click_id;
    end if;

    -- The stamp lands WITH the grant, never after it and never not at all. 'self_granted' and not
    -- 'approved': propose_capture records no durable proposal, so there is no admin act this
    -- function can point at, and 'approved' means "a member asked and an admin said yes" — a claim
    -- about a second party that nothing here can substantiate. That is the same falsehood 0099
    -- refused to write when it declined to stamp 'declined' on an exit. When the durable proposal
    -- record lands, this becomes 'approved' and this comment goes with it.
    -- `can_capture = false` mirrors self_grant_capture (0083): a re-call is a no-op, so this can
    -- never downgrade an existing 'approved' provenance to 'self_granted'.
    update public.membership
       set can_capture           = true,
           capture_request_state = 'self_granted'
     where click_id = p_click_id
       and account_id = v_account_id
       and state = 'active'
       and can_capture = false;
end;
$$;

comment on function public.accept_capture(uuid) is
    'data-model.md §7.4 [2] / ADR-0012 §3 — the parked billing overlay''s member half: the member accepts the photographer role. GRANTS THE ROLE ONLY, NEVER MEMBERSHIP (migration 0101) — it requires an ALREADY-ACTIVE membership and raises otherwise, where it previously accepted a pending member and activated them, bypassing admit_member''s admin gate, the group-key distribution (ADR-0011 / PROTOCOL.md §6.2) and the admitted_at join-window stamp. Stamps capture_request_state = self_granted in the SAME statement as the grant, because propose_capture records no durable proposal for this function to point at, so approved — which asserts an admin decision — would be a claim it cannot substantiate. Idempotent: state-stamped on can_capture = false, so a member who already holds the role is a no-op and an existing approved provenance is never rewritten. Still ENFORCES the deferred capture-licence rule (§6.1 / ADR-0012).';

-- EXECUTE posture, replayed in migration order. Never widen these.
revoke execute on function public.accept_capture(uuid)                         from public, anon;
grant execute on function public.accept_capture(uuid)                          to authenticated;
