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
-- Amended in place (SB1, fix/gate-school-narrowing-recipient-principal): the school-Click
-- 'all'-narrowing now reads is_admin off the RECIPIENT's own membership row instead of calling
-- public.is_admin(), which resolves auth.uid() — the SESSION identity. Every other clause
-- already evaluated p_account_id; on the notification enqueue path (publish_stream_blob ->
-- _enqueue_stream_notifications -> _stream_notification_recipient_eligible) auth.uid() is the
-- PUBLISHER while p_account_id iterates recipients, so an admin publisher let every ordinary
-- school parent with receive_scope='all' pass the narrowing (over-delivery), and a non-admin
-- publisher symmetrically stripped pokes from genuinely entitled school admins. This file
-- supersedes the 0086 body; 0044/0086 are inert history (ADR-0050).

-- ===========================================================================
-- 3. _stream_blob_deliverable_to — the SIXTH clause.
--    Base: 0044_stream_publish_and_delivery_gate.sql, its only definition. Clause 5
--    (standing withdrawal) and clause 3 (receive_scope, incl. the asymmetric school-Click
--    narrowing) are reproduced verbatim. The only addition is clause 6.
--    (The school-Click narrowing has since been corrected to the recipient principal —
--    see the amendment note above.)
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
  v_is_admin      boolean;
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

  -- Clause 3 (receive_scope): the RECIPIENT's per-Click scope. Clause 6 needs the admission
  -- timestamp off the same row, and the school-Click narrowing below needs the recipient's
  -- is_admin flag (NOT the session's — see the amendment note in the header), so all three
  -- come out of one lookup. is_admin is boolean NOT NULL DEFAULT false (0001), so v_is_admin
  -- is never null once this row is found.
  select m.receive_scope, m.admitted_at, m.is_admin
    into v_scope, v_admitted_at, v_is_admin
  from public.membership m
  where m.click_id = v_click_id
    and m.account_id = p_account_id
    and m.state = 'active';
  if v_scope is null then
    return false;  -- not an active member (clause 1 belt-and-braces)
  end if;

  -- Clause 6 (JOIN WINDOW — migration 0086): the blob must have been published at or after
  -- the moment this account's current admission began. "You only see pictures from the time
  -- you joined." admitted_at is NOT NULL by construction, so there is no null case to fall
  -- through; a member admitted before the blob was published passes, one admitted after does
  -- not. Existing members were backfilled to the earliest possible moment for their Click, so
  -- this clause is a no-op for everyone who was already in a Click when 0086 landed.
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
    -- The narrowing consults the RECIPIENT's own membership row (v_is_admin, fetched with
    -- clause 3 above) — every clause of this gate is evaluated for p_account_id, and
    -- public.is_admin() would instead resolve auth.uid(), the session identity, which on the
    -- notification enqueue path is the PUBLISHER, not the recipient being gated.
    select c.category into v_category from public.click c where c.id = v_click_id;
    if v_category = 'school' and not v_is_admin then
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
    'Internal delivery-gate helper (PROTOCOL.md §11.4). Every clause is evaluated for p_account_id, the RECIPIENT being gated — including the asymmetric school-Click narrowing, which consults the recipient''s own membership row (is_admin), never the session identity. Evaluates clause 3 (receive_scope, incl. that narrowing), clause 5 (standing withdrawal) and clause 6 (the JOIN WINDOW: stream_blob.uploaded_at >= membership.admitted_at, the recipient''s own publishes exempt). Clause 1 (membership) and clause 4 (liveness) are checked by callers. Server-only, no EXECUTE grant. Clause 6 is server-enforced AUTHORIZATION and NOT cryptographic exclusion — PROTOCOL.md §6.2.2 requires per-recipient Stream-epoch wraps for the cryptographic form; until those ship this is a named interim bridge (ADR-0038).';

-- EXECUTE posture, replayed in migration order. Never widen these.
revoke all on function public._stream_blob_deliverable_to(uuid,uuid) from public, anon, authenticated;
revoke all on function public._stream_blob_deliverable_to(uuid, uuid) from public, anon, authenticated;
