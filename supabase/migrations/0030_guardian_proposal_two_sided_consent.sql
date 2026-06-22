-- 0030_guardian_proposal_two_sided_consent.sql
--
-- SECURITY FIX (CRITICAL — privilege escalation / two-sided-consent bypass).
--
-- THE BUG (in 0006). `accept_guardian(p_person_id)` checked ONLY that the caller
-- was authenticated and that the person existed, then minted
--   insert into guardianship (account_id, person_id, role) values (auth.uid(), p_person_id, 'co').
-- It never verified that any existing guardian ever PROPOSED the caller.
-- `propose_guardian` (0006) persisted NOTHING — its body validated, then `return;`
-- ("no pending-guardianship column in 2a"). So accept_guardian minted
-- co-guardianship FROM NOTHING.
--
-- `person_id` is NOT secret. It is handed to Click members and admins by
-- `list_click_recognised_people` (0028), `get_pending_approvals` (0022),
-- `fetch_roster_ciphertext` (0009) and `list_my_people_click_exposure` (0019).
-- So ANY authenticated account could read a victim child's person_id, call
-- accept_guardian, and self-mint `is_guardian(child) = true`. That predicate
-- (0005) gates the ENTIRE guardian biometric surface: `opt_in_person` (opt the
-- victim's child into an attacker Click), `reenroll_person` (DELETE the child's
-- embeddings), `update_person`, `set_biometric_pause`,
-- `fetch_my_person_vault_wrap` (0029), `store_embedding` / `put_content_key_wraps`.
-- That breaks the core guarantee: "admins can't drop people into
-- biometric-processing roles without consent" (CLAUDE.md; data-model.md §3.2).
--
-- THE FIX (real two-sided, server-enforced consent). A dedicated
-- `guardian_proposal` table makes a pending proposal a first-class, durable row
-- naming the EXACT (person, proposed account, proposer) triple. `propose_guardian`
-- (now gated on the proposer ALREADY being a guardian of the child) WRITES that
-- row. `accept_guardian` is rewritten to require the caller to be the named
-- `proposed_account_id` of an UNCONSUMED pending proposal; only then does it mint
-- the active guardianship and CONSUME the proposal. No matching proposal ->
-- raise exception (fail loud; mint nothing).
--
-- A dedicated table (vs. a 'pending' role on `guardianship`) is the cleaner
-- choice: it keeps `is_guardian` (0005) ACTIVE-ONLY by construction — a pending
-- proposal is in a SEPARATE table, so it can never be mistaken for an active
-- guardianship row, and `guardianship_one_primary_per_person` / the
-- (account, person) unique stay about live guardianships only.
--
-- Conventions (data-model.md §7.1): additive, idempotent where possible,
-- state-stamped, no exception-driven control flow on the happy path. Genuine
-- authorisation failures fail loud (raise exception). Every function is
-- SECURITY DEFINER with a pinned empty search_path and schema-qualified
-- identifiers (anti-injection). EXECUTE is authenticated-only.

-- ===========================================================================
-- 1. Pending-proposal storage — guardian_proposal (durable, first-class)
-- ===========================================================================

-- Proposal lifecycle. 'pending' is a live, unconsumed invite; 'accepted' is a
-- consumed proposal whose co-guardianship row has been minted; 'revoked' is a
-- withdrawn / superseded proposal. State-stamped, not exception-driven (§7.1).
do $$
begin
    -- Schema-qualified existence check (anti-injection rule of this file): only a
    -- type named guardian_proposal_state IN public counts; a same-named type in
    -- another schema must not suppress creation here.
    if not exists (
        select 1
        from pg_type t
        join pg_namespace n on n.oid = t.typnamespace
        where t.typname = 'guardian_proposal_state'
          and n.nspname = 'public'
    ) then
        create type public.guardian_proposal_state as enum ('pending', 'accepted', 'revoked');
    end if;
end$$;

create table if not exists public.guardian_proposal (
    id                  uuid primary key default gen_random_uuid(),
    -- The child the co-guardianship is proposed over.
    person_id           uuid not null references public.person (id)  on delete cascade,
    -- The account being invited to co-guardian the person (the future co-guardian).
    proposed_account_id uuid not null references public.account (id) on delete cascade,
    -- The EXISTING guardian who made the proposal (audit + "who invited me").
    proposed_by         uuid not null references public.account (id) on delete cascade,
    state               public.guardian_proposal_state not null default 'pending',
    created_at          timestamptz not null default now(),
    -- Stamped when accept_guardian / revoke consumes the proposal.
    resolved_at         timestamptz
);

comment on table public.guardian_proposal is
    'data-model.md §3.2 / §7.3 [2] — a durable PENDING co-guardian proposal. propose_guardian writes a row here; accept_guardian requires a matching live row addressed to the caller before it mints the guardianship (two-sided consent). Closes the 0006 self-mint bug.';

-- At most ONE live (pending) proposal per (person, proposed account). A
-- re-propose refreshes the existing live row rather than stacking duplicates
-- (idempotency), and accept consumes exactly one. Past accepted/revoked rows
-- are retained as an audit trail and do not block a fresh proposal.
create unique index if not exists guardian_proposal_one_live_per_pair
    on public.guardian_proposal (person_id, proposed_account_id)
    where (state = 'pending');

create index if not exists guardian_proposal_proposed_account_idx
    on public.guardian_proposal (proposed_account_id) where (state = 'pending');
create index if not exists guardian_proposal_person_idx
    on public.guardian_proposal (person_id);

-- Deny-all RLS, like every other table (0001). The only access path is the
-- SECURITY DEFINER RPC surface below.
alter table public.guardian_proposal enable row level security;

-- ===========================================================================
-- 2. propose_guardian — WRITES a durable pending proposal (guardian-gated)
-- ===========================================================================
--
-- Signature change: p_account_id -> p_proposed_account_id (clarity; the named
-- key is the FUTURE co-guardian). The old (uuid, uuid) overload is replaced
-- in place via CREATE OR REPLACE because the parameter TYPES are unchanged, but
-- the parameter NAME changes, so we drop-and-recreate to retire `p_account_id`.
drop function if exists public.propose_guardian(uuid, uuid);

create or replace function public.propose_guardian(
    p_person_id           uuid,
    p_proposed_account_id uuid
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
        raise exception 'propose_guardian: no authenticated principal';
    end if;
    -- Only an EXISTING guardian of the child may propose a co-guardian.
    if not public.is_guardian(p_person_id) then
        raise exception 'propose_guardian: caller is not a guardian of %', p_person_id;
    end if;
    if p_proposed_account_id is null then
        raise exception 'propose_guardian: proposed account must not be null';
    end if;
    if not exists (
        select 1 from public.account a
        where a.id = p_proposed_account_id and a.closed_at is null
    ) then
        raise exception 'propose_guardian: proposed account % does not exist', p_proposed_account_id;
    end if;

    -- If the proposed account ALREADY guards the person, there is nothing to
    -- propose — treat as an idempotent no-op (they are already a guardian).
    if exists (
        select 1 from public.guardianship g
        where g.person_id = p_person_id and g.account_id = p_proposed_account_id
    ) then
        return;
    end if;

    -- WRITE the pending proposal, naming the exact (person, proposed account,
    -- proposer) triple. Idempotent: a re-propose for the same live pair refreshes
    -- the proposer + created_at rather than stacking duplicates (the partial
    -- unique index guards "one live per pair").
    insert into public.guardian_proposal (person_id, proposed_account_id, proposed_by, state)
    values (p_person_id, p_proposed_account_id, v_account_id, 'pending')
    on conflict (person_id, proposed_account_id) where (state = 'pending')
    do update set proposed_by = excluded.proposed_by,
                  created_at  = now();
end;
$$;

comment on function public.propose_guardian(uuid, uuid) is
    'data-model.md §7.3 [2] — an EXISTING guardian proposes a co-guardian; WRITES a durable pending guardian_proposal naming (person, proposed account, proposer). is_guardian-gated, idempotent. accept_guardian consumes it (two-sided consent; migration 0030).';

-- ===========================================================================
-- 3. accept_guardian — REWRITE: requires a matching live proposal, consumes it
-- ===========================================================================
--
-- The caller (auth.uid()) must be the proposed_account_id of an UNCONSUMED
-- ('pending') proposal for p_person_id. Only then is the active co-guardianship
-- minted and the proposal stamped 'accepted' (consumed). No matching pending
-- proposal addressed to the caller -> raise exception (fail loud; mint NOTHING).
-- This is the gate that closes the self-mint bug.
create or replace function public.accept_guardian(p_person_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_account_id  uuid := auth.uid();
    v_proposal_id uuid;
begin
    if v_account_id is null then
        raise exception 'accept_guardian: no authenticated principal';
    end if;

    -- Idempotent re-accept: if the caller ALREADY guards the person, this is a
    -- no-op. (Covers a retried accept after the proposal was already consumed.)
    if exists (
        select 1 from public.guardianship g
        where g.person_id = p_person_id and g.account_id = v_account_id
    ) then
        return;
    end if;

    -- Find the live proposal addressed to THIS caller for THIS person. Lock it so
    -- a concurrent accept cannot double-consume. No row -> the caller was never
    -- proposed; fail loud and mint nothing.
    select gp.id
      into v_proposal_id
      from public.guardian_proposal gp
     where gp.person_id           = p_person_id
       and gp.proposed_account_id = v_account_id
       and gp.state               = 'pending'
     for update;

    if v_proposal_id is null then
        raise exception
            'accept_guardian: no pending guardian proposal for caller over person % (a co-guardian must be proposed by an existing guardian first)',
            p_person_id;
    end if;

    -- Mint the co-guardianship. The (account, person) unique (0001) makes this
    -- safe; the pre-check above already handled the already-guardian case.
    insert into public.guardianship (account_id, person_id, role)
    values (v_account_id, p_person_id, 'co')
    on conflict (account_id, person_id) do nothing;

    -- Consume the proposal (state-stamp; one accept per proposal).
    update public.guardian_proposal
       set state = 'accepted', resolved_at = now()
     where id = v_proposal_id;
end;
$$;

comment on function public.accept_guardian(uuid) is
    'data-model.md §7.3 [2] — the PROPOSED co-parent accepts. Requires a live guardian_proposal addressed to the caller for the person; mints the co-Guardianship and consumes the proposal. No matching proposal -> raise (mints nothing). Closes the 0006 self-mint bug (migration 0030).';

-- ===========================================================================
-- 4. revoke_guardian_proposal — let an existing guardian withdraw a proposal
-- ===========================================================================
--
-- Completes the lifecycle so a mistaken / stale invite can be withdrawn before
-- acceptance. Gated on the caller being a guardian of the child (the same right
-- that lets them propose). Idempotent: no live proposal -> no-op.
create or replace function public.revoke_guardian_proposal(
    p_person_id           uuid,
    p_proposed_account_id uuid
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
        raise exception 'revoke_guardian_proposal: no authenticated principal';
    end if;
    if not public.is_guardian(p_person_id) then
        raise exception 'revoke_guardian_proposal: caller is not a guardian of %', p_person_id;
    end if;

    update public.guardian_proposal
       set state = 'revoked', resolved_at = now()
     where person_id           = p_person_id
       and proposed_account_id = p_proposed_account_id
       and state               = 'pending';
end;
$$;

comment on function public.revoke_guardian_proposal(uuid, uuid) is
    'data-model.md §7.3 [2] — an existing guardian withdraws a pending co-guardian proposal (is_guardian-gated, idempotent; migration 0030).';

-- ===========================================================================
-- 5. EXECUTE grants — authenticated only; revoke public + anon (changed fns)
-- ===========================================================================
revoke execute on function public.propose_guardian(uuid, uuid)          from public, anon;
revoke execute on function public.accept_guardian(uuid)                 from public, anon;
revoke execute on function public.revoke_guardian_proposal(uuid, uuid)  from public, anon;

grant execute on function public.propose_guardian(uuid, uuid)           to authenticated;
grant execute on function public.accept_guardian(uuid)                  to authenticated;
grant execute on function public.revoke_guardian_proposal(uuid, uuid)   to authenticated;
