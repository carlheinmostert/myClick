-- 0083_membership_admitted_at_join_window.sql
--
-- THE JOIN WINDOW: a member sees Stream photos published at or after the moment they were
-- admitted, and not one photo older. Founder's rule, stated plainly: "you only see pictures
-- from the time you joined."
--
-- THE DEFECT THIS CLOSES. Today, the moment an admin admits a new member to a Click, that
-- member can list and decrypt the ENTIRE back catalogue of that Click's Stream — every photo
-- ever published to it, going back to the Click's creation. Nobody consented to that. A parent
-- who joins a class Click in July did not agree to receive every photo taken since February,
-- and the parents who published those photos did not agree to hand them to a person who was
-- not in the room. The five-clause delivery gate (migration 0044, PROTOCOL.md §11.4) checks
-- membership, entitlement, receive_scope, liveness and standing withdrawal — but it has no
-- notion of WHEN you joined, so an admission is retroactive to the beginning of time.
--
-- WHAT THIS IS, AND WHAT IT IS NOT. Read this before trusting it.
--
--   This is a GATE, not a LOCK. It is SERVER-ENFORCED AUTHORIZATION: the relay declines to
--   hand over the ciphertext and declines to list the blob. It is NOT cryptographic exclusion.
--   A member admitted today still holds a group key that can, mathematically, open Stream
--   history sealed under the epoch bootstrap — they simply cannot get the bytes from us to try.
--   PROTOCOL.md §6.2.2 requires the cryptographic form: an independent random Stream epoch key
--   distributed per-recipient via stream-epoch-recipient-wrap-v1, so that history is excluded
--   BY CONSTRUCTION and no server decision is load-bearing. That has not shipped. Until it
--   does, this migration is a named interim bridge, recorded alongside the epoch bootstrap and
--   the transport binding in ADR-0038. Do not describe it to anyone, in copy or in an audit,
--   as history being cryptographically out of reach. It is not. It is us not serving it.
--
-- WHY admitted_at AND NOT created_at. This is the trap, and it is worth the paragraph.
--   membership.created_at is the FIRST-EVER join and is never rewritten. join_click (latest
--   definition: 0066) upserts a departed member's row from 'left' back to 'pending' and leaves
--   created_at untouched, by design. So a rule written against created_at would hand a
--   REJOINING member their entire original back catalogue on readmission — the precise
--   opposite of the founder's rule, and worse than today's behaviour because it would look
--   deliberate. admitted_at is therefore stamped on EVERY pending -> active admission, not set
--   once at row creation. Leave and rejoin, and your window starts again at the second
--   admission. The existing `and state = 'pending'` guard in admit_member is what makes this
--   safe in the other direction: re-running admit_member against an already-active member
--   matches no rows, so an idempotent re-admit can never move a member's window forward and
--   silently amputate the history they legitimately hold.
--
-- THE DAY-ZERO BOUNDARY. NOBODY ALREADY IN A CLICK LOSES ANYTHING. This is non-negotiable and
-- it is the thing a future reader will most need explained. The new rule binds admissions from
-- this migration FORWARD. Every membership row that exists when this migration runs is
-- backfilled to a timestamp at or before the earliest photo that could possibly exist in that
-- Click, so every clause-6 comparison for an existing member passes and their access is
-- byte-for-byte what it was yesterday. We are not retroactively revoking anyone; we are
-- changing what admission means from here on. Concretely the backfill takes the LEAST of the
-- Click's created_at, the membership's own created_at, and the oldest blob actually present in
-- that Click. The Click's created_at alone would be sufficient in theory (a blob cannot precede
-- its Click), but the third term makes the guarantee hold even against clock skew or a row
-- inserted out of band, and it costs one scan of a small table exactly once.
--
-- ORDERING IS LOAD-BEARING. The column is added with NO default, then backfilled, and ONLY
-- THEN given its default. `ALTER TABLE ... ADD COLUMN ... DEFAULT now()` would evaluate now()
-- once at DDL time and stamp every pre-existing row with the migration's own timestamp — which
-- is exactly the day-zero violation this migration exists to avoid. Adding the default last
-- keeps the two concerns apart. The column then goes NOT NULL, so a membership without an
-- admission timestamp is impossible by construction and clause 6 never has to guess what a
-- NULL would have meant.
--
-- ONE GATE, FOUR CALLERS. The clause lands in _stream_blob_deliverable_to and nowhere else.
-- That single helper is what list_stream, fetch_stream_blob_ciphertext (latest definition:
-- 0076), the sidecar delivery (0073) and the Stream notification eligibility check (0065) all
-- consult, so all four inherit the window from one place. The clause is deliberately NOT
-- duplicated at any call site; a second copy is a second thing to forget to update.
--
-- Base definitions taken from the TRUE LATEST of each function, not the original:
--   admit_member                 <- 0064_request_outcome_notifications.sql (NOT 0017, NOT 0026).
--                                   0026 set can_capture on admission; 0058/0064 deliberately
--                                   stopped doing that (ADR-0025, membership only). Rebuilding
--                                   from 0017 or 0026 would silently revert that decision.
--   _stream_blob_deliverable_to  <- 0044_stream_publish_and_delivery_gate.sql (its only
--                                   definition; 0065/0073/0076 call it but never redefine it).
--
-- NOT TOUCHED, ON PURPOSE:
--   fetch_for_reblur (0045) does not consult this helper and gets no window. A guardian must
--     always be able to reach an older photo containing their own child in order to blur that
--     child out of it. Gating the re-blur path would trap a parent's child in a photo they are
--     trying to withdraw from — the consent machinery would be defeated by the privacy gate.
--   list_my_published_stream (0044) is the photographer's own outbound view and is ungated.
--   The own-blob bypass in fetch_stream_blob_ciphertext (0076) is untouched.
--
-- Conventions: additive + idempotent. No table grants; everything stays behind SECURITY
-- DEFINER RPCs. CREATE OR REPLACE preserves existing EXECUTE privileges; the grants are
-- re-asserted at the end anyway, defensively and idempotently.

-- ===========================================================================
-- 1. membership.admitted_at — when this account's CURRENT admission began.
-- ===========================================================================

alter table public.membership
    add column if not exists admitted_at timestamptz;

-- Day-zero backfill. Runs before the default exists, so it sees genuine NULLs and only
-- genuine NULLs; `where admitted_at is null` also makes a re-run a no-op.
update public.membership m
   set admitted_at = least(
           c.created_at,
           m.created_at,
           (select min(sb.uploaded_at)
              from public.stream_blob sb
             where sb.click_id = m.click_id)
       )
  from public.click c
 where c.id = m.click_id
   and m.admitted_at is null;

-- Only now is it safe to attach the default: from here on a fresh membership row is stamped
-- at insert (the Click creator's own active row in create_click, and a pending row minted by
-- join_click), and admit_member overwrites it on the pending -> active transition.
alter table public.membership
    alter column admitted_at set default now();

alter table public.membership
    alter column admitted_at set not null;

comment on column public.membership.admitted_at is
    'When this account''s CURRENT admission to this Click began. Stamped by admit_member on EVERY pending->active transition (migration 0083) and defaulted to now() on insert. Deliberately NOT membership.created_at: created_at is the first-ever join and survives a leave/rejoin, so a rejoining member would inherit their original back catalogue. Clause 6 of the delivery gate compares stream_blob.uploaded_at against this value. Rows that predate migration 0083 were backfilled to the earliest possible moment for their Click so that no existing member lost any access on the day the rule landed.';

-- ===========================================================================
-- 2. admit_member — stamp the window on every admission.
--    Base: 0064_request_outcome_notifications.sql (the true latest). The ONLY change is
--    `admitted_at = now()` in the UPDATE; the admin gate, the membership-only semantics
--    (can_capture untouched, ADR-0025) and the request-outcome APNs enqueue are verbatim.
-- ===========================================================================

create or replace function public.admit_member(
    p_click_id   uuid,
    p_account_id uuid
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
    if not public.is_admin(p_click_id) then
        raise exception 'admit_member: caller is not an admin of %', p_click_id;
    end if;

    -- Idempotent: a non-pending member (already active / left / removed / absent) matches no
    -- rows and is a silent no-op. That guard is also what protects admitted_at — a repeated
    -- admit of an ALREADY-ACTIVE member must never re-stamp the window forward, because doing
    -- so would silently cut that member off from history they were legitimately admitted to.
    -- The stamp therefore lands on the pending -> active EDGE, never on the active state.
    update public.membership
       set state = 'active',
           admitted_at = now()
     where click_id = p_click_id
       and account_id = p_account_id
       and state = 'pending';

    if found then
        perform public._enqueue_approval_notification_for_account(
            p_account_id,
            'member-request-approved',
            p_click_id,
            null
        );
    end if;
end;
$$;

comment on function public.admit_member(uuid, uuid) is
    'data-model.md §7.4 / PROTOCOL.md §6.2 / ADR-0025 / ADR-0038 — admits a pending member (state pending->active; is_admin-gated; idempotent no-op for a non-pending member). Grants MEMBERSHIP ONLY: can_capture is NOT set. Stamps membership.admitted_at = now() on the pending->active edge (migration 0083), which opens the member''s Stream join window: they receive photos published at or after this instant and no earlier ones. A leave-and-rejoin re-stamps, so a returning member does not recover their original back catalogue. On admission, enqueues content-light member-request-approved APNs to the requester. The group-key distribution is the admin device''s job; this RPC only flips state.';

-- ===========================================================================
-- 3. _stream_blob_deliverable_to — the SIXTH clause.
--    Base: 0044_stream_publish_and_delivery_gate.sql, its only definition. Clause 5
--    (standing withdrawal) and clause 3 (receive_scope, incl. the asymmetric school-Click
--    narrowing) are reproduced verbatim. The only addition is clause 6.
-- ===========================================================================

create or replace function public._stream_blob_deliverable_to(
  p_account_id uuid,
  p_blob_id    uuid
) returns boolean
language plpgsql
stable
security definer
set search_path = public, pg_temp
as $$
declare
  v_click_id      uuid;
  v_consent_epoch int;
  v_uploaded_at   timestamptz;
  v_uploaded_by   uuid;
  v_admitted_at   timestamptz;
  v_scope         public.receive_scope;
  v_category      public.click_category;
begin
  select sb.click_id, sb.consent_epoch, sb.uploaded_at, sb.uploaded_by
    into v_click_id, v_consent_epoch, v_uploaded_at, v_uploaded_by
  from public.stream_blob sb
  where sb.id = p_blob_id;
  if v_click_id is null then
    return false;
  end if;

  -- Clause 5 (standing withdrawal): deny if ANY subject of the blob carries a
  -- revoked_epoch > the blob's consent_epoch. Absence of a revocation row = 0,
  -- which is never > consent_epoch, so an un-withdrawn subject never trips it.
  if exists (
    select 1
    from public.stream_blob_subject sbs
    join public.distribution_revocation dr
      on dr.person_id = sbs.person_id
     and dr.click_id  = v_click_id
    where sbs.blob_id = p_blob_id
      and dr.revoked_epoch > v_consent_epoch
  ) then
    return false;
  end if;

  -- Clause 3 (receive_scope): the caller's per-Click scope. Clause 6 needs the admission
  -- timestamp off the same row, so both come out of one lookup.
  select m.receive_scope, m.admitted_at
    into v_scope, v_admitted_at
  from public.membership m
  where m.click_id = v_click_id
    and m.account_id = p_account_id
    and m.state = 'active';
  if v_scope is null then
    return false;  -- not an active member (clause 1 belt-and-braces)
  end if;

  -- Clause 6 (JOIN WINDOW — migration 0083): the blob must have been published at or after
  -- the moment this account's current admission began. "You only see pictures from the time
  -- you joined." admitted_at is NOT NULL by construction, so there is no null case to fall
  -- through; a member admitted before the blob was published passes, one admitted after does
  -- not. Existing members were backfilled to the earliest possible moment for their Click, so
  -- this clause is a no-op for everyone who was already in a Click when 0083 landed.
  --
  -- The caller's OWN publishes are exempt. A photo you took yourself is not somebody else's
  -- back catalogue — you already hold it — so the window can never be the reason a
  -- photographer loses sight of their own work after a leave and rejoin. This mirrors the
  -- own-blob bypass already established in fetch_stream_blob_ciphertext (0076). The exemption
  -- is scoped to THIS clause only: clauses 3 and 5 still apply to your own blobs exactly as
  -- they did before, so it cannot widen delivery of anyone else's photo by a single byte.
  if v_uploaded_by is distinct from p_account_id and v_uploaded_at < v_admitted_at then
    return false;
  end if;

  if v_scope = 'off' then
    return false;  -- 'off' never delivers
  elsif v_scope = 'mine' then
    -- 'mine' requires the blob's subject set to intersect the caller's guarded
    -- persons (the dependents they guard).
    return exists (
      select 1
      from public.stream_blob_subject sbs
      join public.guardianship g
        on g.person_id = sbs.person_id
       and g.account_id = p_account_id
      where sbs.blob_id = p_blob_id
    );
  else -- v_scope = 'all'
    -- 'all' subject to the Click-shape gate: in an asymmetric (school) Click,
    -- 'all' is staff/admin only; an ordinary member is held to just-mine.
    select c.category into v_category from public.click c where c.id = v_click_id;
    if v_category = 'school' and not public.is_admin(p_click_id := v_click_id) then
      -- ordinary school member with scope 'all' -> behaves as 'mine'
      return exists (
        select 1
        from public.stream_blob_subject sbs
        join public.guardianship g
          on g.person_id = sbs.person_id
         and g.account_id = p_account_id
        where sbs.blob_id = p_blob_id
      );
    end if;
    return true;  -- symmetric Click, or school staff/admin: full 'all'
  end if;
end;
$$;

comment on function public._stream_blob_deliverable_to(uuid, uuid) is
    'Internal delivery-gate helper (PROTOCOL.md §11.4). Evaluates clause 3 (receive_scope, incl. the asymmetric school-Click narrowing), clause 5 (standing withdrawal) and clause 6 (the JOIN WINDOW: stream_blob.uploaded_at >= membership.admitted_at, the caller''s own publishes exempt). Clause 1 (membership) and clause 4 (liveness) are checked by callers. Server-only, no EXECUTE grant. Clause 6 is server-enforced AUTHORIZATION and NOT cryptographic exclusion — PROTOCOL.md §6.2.2 requires per-recipient Stream-epoch wraps for the cryptographic form; until those ship this is a named interim bridge (ADR-0038).';

-- ===========================================================================
-- 4. Grants. Unchanged from the definitions above; re-asserted defensively.
--    admit_member stays client-facing (authenticated). The gate helper stays server-only:
--    no EXECUTE for anyone, including authenticated.
-- ===========================================================================

revoke execute on function public.admit_member(uuid, uuid) from public, anon;
grant  execute on function public.admit_member(uuid, uuid) to authenticated;

revoke all on function public._stream_blob_deliverable_to(uuid, uuid) from public, anon, authenticated;
