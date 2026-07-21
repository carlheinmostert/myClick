-- public._stream_blob_deliverable_to
--
-- CANONICAL DEFINITION. This file is the single source of truth for this function: edit it IN
-- PLACE and git will diff it like any other source file, so a dropped line shows up red in
-- review instead of vanishing inside the database at apply time (ADR-0050).
--
-- Do NOT add a new migration to change this function. Migrations own tables, columns, types,
-- indexes, policies and data backfills; functions live here.
--
-- Resolved from migration history: defined 2 time(s) across 0044_stream_publish_and_delivery_gate.sql, 0086_membership_admitted_at_join_window.sql.
-- True-latest definition taken from 0086_membership_admitted_at_join_window.sql.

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

-- EXECUTE posture, replayed in migration order. Never widen these.
revoke all on function public._stream_blob_deliverable_to(uuid,uuid) from public, anon, authenticated;
revoke all on function public._stream_blob_deliverable_to(uuid, uuid) from public, anon, authenticated;
