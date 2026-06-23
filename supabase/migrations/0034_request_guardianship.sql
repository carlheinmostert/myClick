-- 0034_request_guardianship.sql
--
-- request_guardianship — the INVERSE of propose_guardian (the missing half of
-- migration 0030; issue #339, ADR-0015, PROTOCOL.md §6.7).
--
-- THE GAP (escalation on #339). Migration 0030 made co-guardianship a two-sided
-- grant: an EXISTING guardian calls propose_guardian (gated on is_guardian) to
-- write a durable pending proposal, and only the named account can accept_guardian
-- to consume it. That direction works when the canonical guardian initiates. But
-- the duplicate-child resolution of ADR-0015 §2.B/§5 surfaces the nudge on the
-- SECOND guardian's device at opt-in time — and that guardian:
--   * is NOT yet a guardian of the canonical record, so propose_guardian raises
--     for them (is_guardian gate), and
--   * cannot name the canonical guardian's account (the in-Click roster the device
--     decrypts exposes only person_id, never the owning account), and
--   * has no channel to ASK the canonical guardian to propose them, and the
--     canonical guardian has no "requests addressed to me" read to act on.
-- So the approved co-guardian CTA had no backend path. This migration adds the
-- inverse flow: the second guardian REQUESTS co-guardianship of an already-enrolled
-- child; the canonical (existing) guardian sees the request and APPROVES it. The
-- grant is still two-sided (the canonical guardian must say yes); only the
-- INITIATING side flips (request-by-future-co-guardian, approve-by-existing-guardian)
-- vs. 0030's propose-by-existing-guardian, accept-by-future-co-guardian.
--
-- WHY THIS IS SAFE (consent + privacy invariants, ADR-0015, PROTOCOL §6.7).
--   * Click-scoped, never cross-boundary. A request may be raised ONLY for a
--     person who is opted into a Click the requester is an ACTIVE member of. That
--     is exactly the roster the requester's device is already entitled to decrypt
--     (PROTOCOL §1.2/§1.3 authorised-member boundary, §7.3). It never reaches
--     across a Click boundary and reveals nothing the member could not already see.
--   * The requester never learns who the canonical guardian is. request_guardianship
--     returns only the request id; there is NO read RPC that maps person_id -> its
--     guardian account for the requester. Only the canonical guardian — via the
--     guardian-gated list_guardianship_requests_for_me — learns who is asking.
--   * Approval is the only mint path, and it is is_guardian-gated: only an existing
--     guardian of the child may approve, and approval mints co-guardianship for the
--     NAMED requester exactly as accept_guardian mints it (insert into guardianship
--     role 'co'). No new key scheme — per ADR-0011 the group-key distribution rides
--     on the existing membership/admission machinery; co-guardianship confers
--     governance over the existing canonical record, it does not move a biometric.
--   * No self-mint. A requester can never elevate themselves; they can only ASK.
--     The active guardianship is minted solely by a consenting existing guardian
--     consuming the request (mirrors the 0030 self-mint fix, inverted).
--
-- Conventions (data-model.md §7.1, mirroring 0030): additive, idempotent where
-- possible, state-stamped (no exception-driven control flow on the happy path).
-- Genuine authorisation failures fail loud (raise). Every function is SECURITY
-- DEFINER with a pinned empty search_path and schema-qualified identifiers
-- (anti-injection). EXECUTE is authenticated-only.

-- ===========================================================================
-- 1. Pending-request storage — guardianship_request (durable, first-class)
-- ===========================================================================

-- Request lifecycle. 'pending' is a live, unresolved ask; 'accepted' is a
-- consumed request whose co-guardianship row has been minted; 'declined' is a
-- request the canonical guardian (or the requester) turned down. State-stamped,
-- not exception-driven (§7.1). Mirrors guardian_proposal_state (0030) but for the
-- inverse direction.
do $$
begin
    -- Schema-qualified existence check (anti-injection rule): only a type named
    -- guardianship_request_state IN public counts.
    if not exists (
        select 1
        from pg_type t
        join pg_namespace n on n.oid = t.typnamespace
        where t.typname = 'guardianship_request_state'
          and n.nspname = 'public'
    ) then
        create type public.guardianship_request_state as enum ('pending', 'accepted', 'declined');
    end if;
end$$;

create table if not exists public.guardianship_request (
    id                  uuid primary key default gen_random_uuid(),
    -- The already-enrolled canonical child the requester wants to co-guardian.
    person_id           uuid not null references public.person (id)  on delete cascade,
    -- The Click in which the duplicate was detected. The membership of THIS Click
    -- (requester is an active member; person is opted into it) is the authorisation
    -- scope — the request is legitimate only inside this one Click (ADR-0015 §2.B).
    click_id            uuid not null references public.click (id)   on delete cascade,
    -- The account asking to be added as a co-guardian (the future co-guardian).
    requester_account_id uuid not null references public.account (id) on delete cascade,
    state               public.guardianship_request_state not null default 'pending',
    created_at          timestamptz not null default now(),
    -- Stamped when accept/decline consumes the request.
    resolved_at         timestamptz,
    -- The existing guardian who resolved it (audit; null while pending).
    resolved_by         uuid references public.account (id) on delete set null
);

comment on table public.guardianship_request is
    'data-model.md §3.2 / §7.3 [2] — a durable PENDING request from a SECOND guardian to co-guardian an already-enrolled child (the inverse of guardian_proposal). request_guardianship writes a row here (Click-scoped); an existing guardian sees it via list_guardianship_requests_for_me and accept_guardianship_request mints the co-guardianship (two-sided consent, initiated by the requester). Fills the #339 / ADR-0015 §5 co-guardian-resolution gap left open by 0030.';

-- At most ONE live (pending) request per (person, requester). A re-request
-- refreshes the existing live row's Click + created_at rather than stacking
-- duplicates (idempotency); accept/decline consumes exactly one. Past
-- accepted/declined rows are retained as an audit trail and do not block a fresh
-- request.
create unique index if not exists guardianship_request_one_live_per_pair
    on public.guardianship_request (person_id, requester_account_id)
    where (state = 'pending');

-- The canonical guardian's read (list_guardianship_requests_for_me) filters by
-- person_id among live requests; the requester's own read filters by requester.
create index if not exists guardianship_request_person_pending_idx
    on public.guardianship_request (person_id) where (state = 'pending');
create index if not exists guardianship_request_requester_idx
    on public.guardianship_request (requester_account_id);
-- Covering indexes for the remaining FKs (click_id, resolved_by) so the
-- database linter's unindexed-foreign-key check stays clean (advisor 0001).
create index if not exists guardianship_request_click_idx
    on public.guardianship_request (click_id);
create index if not exists guardianship_request_resolved_by_idx
    on public.guardianship_request (resolved_by) where (resolved_by is not null);

-- Deny-all RLS, like every other table (0001). The only access path is the
-- SECURITY DEFINER RPC surface below.
alter table public.guardianship_request enable row level security;

-- ===========================================================================
-- 2. request_guardianship — WRITES a durable pending request (member-gated)
-- ===========================================================================
--
-- Callable by an authenticated account that is an ACTIVE member of a Click into
-- which p_person_id is opted (the duplicate-detection scope of ADR-0015 §2.B).
-- The requester must NOT already guard the person (nothing to request) and must
-- not be a stranger to the Click (no cross-boundary leakage). Writes a pending
-- guardianship_request naming the (person, click, requester) triple. Returns the
-- request id. Reveals nothing about the canonical guardian's identity.
create or replace function public.request_guardianship(
    p_person_id uuid,
    p_click_id  uuid
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_account_id uuid := auth.uid();
    v_request_id uuid;
begin
    if v_account_id is null then
        raise exception 'request_guardianship: no authenticated principal';
    end if;
    if p_person_id is null or p_click_id is null then
        raise exception 'request_guardianship: person and click must not be null';
    end if;

    -- Click-scoped authorisation (the privacy line): the caller must be an ACTIVE
    -- member of the Click, AND the person must be opted into THAT Click. This is
    -- exactly the roster the caller's device is already entitled to decrypt
    -- (PROTOCOL §1.2/§1.3, §7.3) — so requesting leaks nothing the member could
    -- not already see, and it can never be raised across a Click boundary.
    if not public.is_member(p_click_id) then
        raise exception 'request_guardianship: caller is not an active member of click %', p_click_id;
    end if;
    if not exists (
        select 1 from public.optin o
        where o.person_id = p_person_id
          and o.click_id  = p_click_id
          and o.state in ('pending', 'approved')
    ) then
        -- The person is not (visibly) in this Click for this caller — refuse,
        -- rather than confirm/deny a child's presence outside the roster the
        -- caller already legitimately reads.
        raise exception 'request_guardianship: person % is not opted into click %', p_person_id, p_click_id;
    end if;

    -- If the caller ALREADY guards the person, there is nothing to request —
    -- idempotent no-op signalled by returning null (no live request needed).
    if public.is_guardian(p_person_id) then
        return null;
    end if;

    -- WRITE the pending request, naming the (person, click, requester) triple.
    -- Idempotent: a re-request for the same live pair refreshes the Click +
    -- created_at rather than stacking duplicates (the partial unique index guards
    -- "one live per pair").
    insert into public.guardianship_request (person_id, click_id, requester_account_id, state)
    values (p_person_id, p_click_id, v_account_id, 'pending')
    on conflict (person_id, requester_account_id) where (state = 'pending')
    do update set click_id   = excluded.click_id,
                  created_at = now()
    returning id into v_request_id;

    return v_request_id;
end;
$$;

comment on function public.request_guardianship(uuid, uuid) is
    'data-model.md §7.3 [2] / ADR-0015 §5 — a SECOND guardian (active member of a Click the child is opted into) REQUESTS co-guardianship of the already-enrolled child. Click-scoped (is_member + person opted into that Click); idempotent; reveals nothing about the canonical guardian. An existing guardian consumes it via accept_guardianship_request (two-sided consent). Migration 0034.';

-- ===========================================================================
-- 3. list_guardianship_requests_for_me — the canonical guardian's read
-- ===========================================================================
--
-- Returns the PENDING requests for any person the CURRENT account is a guardian
-- of (primary OR co). This is the missing notification/inbox channel: the
-- canonical guardian learns that someone wants to co-guardian their child, and
-- by whom (requester_account_id is needed to approve). A non-guardian sees
-- nothing — the requester never learns who the canonical guardian is because
-- there is no inverse read mapping person -> guardian for them.
create or replace function public.list_guardianship_requests_for_me()
returns table (
    request_id           uuid,
    person_id            uuid,
    click_id             uuid,
    requester_account_id uuid,
    created_at           timestamptz
)
language sql
stable
security definer
set search_path = ''
as $$
    select gr.id,
           gr.person_id,
           gr.click_id,
           gr.requester_account_id,
           gr.created_at
    from public.guardianship_request gr
    where gr.state = 'pending'
      -- Only requests over a child the CALLER already guards. is_guardian is the
      -- exact gate that authorises acting on the canonical record (§8.2).
      and public.is_guardian(gr.person_id)
    order by gr.created_at asc;
$$;

comment on function public.list_guardianship_requests_for_me() is
    'data-model.md §7.3 [2] / ADR-0015 §5 — pending co-guardianship requests over a child the CALLER guards (the canonical guardian''s inbox). is_guardian-gated row-by-row; a non-guardian sees nothing. Migration 0034.';

-- ===========================================================================
-- 4. accept_guardianship_request — REWRITE-equivalent of accept_guardian, but
--    consumed by the EXISTING guardian to grant the REQUESTER co-guardianship
-- ===========================================================================
--
-- Callable by an existing guardian of the request's person. Mints the
-- co-guardianship FOR THE NAMED REQUESTER (not the caller) using the SAME effect
-- as accept_guardian (insert into guardianship role 'co'), and consumes the
-- request. This is the two-sided-consent grant: the canonical guardian is the one
-- saying yes. No matching live request the caller may resolve -> raise (mint
-- nothing). Per ADR-0011, no new key scheme — co-guardianship rides the existing
-- distribution; the new co-guardian's device picks up the wraps it is now
-- entitled to exactly as today.
create or replace function public.accept_guardianship_request(p_request_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_account_id   uuid := auth.uid();
    v_person_id    uuid;
    v_requester_id uuid;
    v_state        public.guardianship_request_state;
begin
    if v_account_id is null then
        raise exception 'accept_guardianship_request: no authenticated principal';
    end if;

    -- Find and lock the request so a concurrent accept/decline cannot double-consume.
    select gr.person_id, gr.requester_account_id, gr.state
      into v_person_id, v_requester_id, v_state
      from public.guardianship_request gr
     where gr.id = p_request_id
     for update;

    if v_person_id is null then
        raise exception 'accept_guardianship_request: request % not found', p_request_id;
    end if;

    -- Only an EXISTING guardian of the child may approve. This is the consent gate:
    -- a non-guardian cannot grant co-guardianship over a child they do not guard.
    if not public.is_guardian(v_person_id) then
        raise exception 'accept_guardianship_request: caller is not a guardian of person %', v_person_id;
    end if;

    -- Idempotent re-accept: an already-resolved request is a no-op if it was
    -- accepted (the requester is, or was, granted). A declined request cannot be
    -- silently flipped to accepted (must be re-requested) — fail loud.
    if v_state = 'accepted' then
        return;
    elsif v_state = 'declined' then
        raise exception 'accept_guardianship_request: request % was declined; the requester must request again', p_request_id;
    end if;

    -- Mint the co-guardianship FOR THE REQUESTER. Same effect as accept_guardian
    -- (role 'co'); the (account, person) unique (0001) makes the insert safe and
    -- collapses an already-guardian requester to a no-op.
    insert into public.guardianship (account_id, person_id, role)
    values (v_requester_id, v_person_id, 'co')
    on conflict (account_id, person_id) do nothing;

    -- Consume the request (state-stamp; one accept per request).
    update public.guardianship_request
       set state = 'accepted', resolved_at = now(), resolved_by = v_account_id
     where id = p_request_id;
end;
$$;

comment on function public.accept_guardianship_request(uuid) is
    'data-model.md §7.3 [2] / ADR-0015 §5 — an EXISTING guardian approves a pending request, minting co-guardianship FOR THE NAMED REQUESTER (same effect as accept_guardian, role ''co'') and consuming the request. is_guardian-gated on the request''s person; no new key scheme (rides existing distribution, ADR-0011). Migration 0034.';

-- ===========================================================================
-- 5. decline_guardianship_request — turn down a pending request
-- ===========================================================================
--
-- Callable by an existing guardian of the request's person (the canonical
-- guardian declines), OR by the requester themselves (withdrawing their own ask).
-- Completes the lifecycle so a stale/mistaken request can be cleared without
-- minting anything. Idempotent: no live request the caller may resolve -> no-op.
create or replace function public.decline_guardianship_request(p_request_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_account_id   uuid := auth.uid();
    v_person_id    uuid;
    v_requester_id uuid;
    v_state        public.guardianship_request_state;
begin
    if v_account_id is null then
        raise exception 'decline_guardianship_request: no authenticated principal';
    end if;

    select gr.person_id, gr.requester_account_id, gr.state
      into v_person_id, v_requester_id, v_state
      from public.guardianship_request gr
     where gr.id = p_request_id
     for update;

    -- Not found -> idempotent no-op (nothing to decline).
    if v_person_id is null then
        return;
    end if;

    -- Only the requester themselves, or an existing guardian of the child, may
    -- decline. A stranger cannot probe/resolve a request over a child they neither
    -- requested nor guard.
    if v_account_id <> v_requester_id and not public.is_guardian(v_person_id) then
        raise exception 'decline_guardianship_request: caller may not resolve request %', p_request_id;
    end if;

    -- Only a live (pending) request transitions; already-resolved is a no-op
    -- (state-stamped, idempotent).
    update public.guardianship_request
       set state = 'declined', resolved_at = now(), resolved_by = v_account_id
     where id = p_request_id and state = 'pending';
end;
$$;

comment on function public.decline_guardianship_request(uuid) is
    'data-model.md §7.3 [2] / ADR-0015 §5 — an existing guardian declines a pending co-guardianship request, OR the requester withdraws their own. State-stamped, idempotent. Migration 0034.';

-- ===========================================================================
-- 6. EXECUTE grants — authenticated only; revoke public + anon
-- ===========================================================================
revoke execute on function public.request_guardianship(uuid, uuid)        from public, anon;
revoke execute on function public.list_guardianship_requests_for_me()     from public, anon;
revoke execute on function public.accept_guardianship_request(uuid)       from public, anon;
revoke execute on function public.decline_guardianship_request(uuid)      from public, anon;

grant execute on function public.request_guardianship(uuid, uuid)         to authenticated;
grant execute on function public.list_guardianship_requests_for_me()      to authenticated;
grant execute on function public.accept_guardianship_request(uuid)        to authenticated;
grant execute on function public.decline_guardianship_request(uuid)       to authenticated;
