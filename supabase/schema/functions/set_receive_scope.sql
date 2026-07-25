-- public.set_receive_scope
--
-- CANONICAL DEFINITION. This file is the single source of truth for this function: edit it IN
-- PLACE and git will diff it like any other source file, so a dropped line shows up red in
-- review instead of vanishing inside the database at apply time (ADR-0050).
--
-- Do NOT add a new migration to change this function. Migrations own tables, columns, types,
-- indexes, policies and data backfills; functions live here.
--
-- Resolved from migration history: defined 1 time(s) across 0047_receive_scope_and_subscription.sql.
-- True-latest definition taken from 0047_receive_scope_and_subscription.sql.

-- 0047_receive_scope_and_subscription.sql
--
-- Homed into git's migration replay sequence from the deployed staging control-plane
-- (supabase_migrations.schema_migrations version 20260625090436 on gjwsgizrruxhviuffhqj),
-- captured verbatim. Applied out-of-band before it existed in git; homed so a fresh
-- `supabase db reset` reproduces the deployed streaming backend. Pure-integer version
-- in the reserved 0039-0051 gap (the CLI derives the version from the leading digits;
-- letter-suffixed versions would be skipped). Non-destructive: nothing re-applied,
-- schema_migrations untouched. See ADR-0043.
--

-- =====================================================================
-- 0040_receive_scope_and_subscription
-- PROTOCOL.md §11 (receive / billing) + data-model §7.10
--
--   set_receive_scope(click_id, scope)        is_member; Click-shape gate on 'all'
--   sync_stream_subscription(provider, external_ref, tier, renews_at, trial_ends_at)
--                                             StoreKit reconcile -> entitlement active
-- =====================================================================

-- ---------------------------------------------------------------------
-- set_receive_scope: a member sets their per-Click receive scope.
-- is_member-gated. 'all' is rejected for an ORDINARY member (not is_admin and
-- not can_capture/staff) of an ASYMMETRIC school Click (category='school').
-- A symmetric Click (family / peer) lets any member choose 'all'. 'off'/'mine'
-- are allowed for anyone.
-- ---------------------------------------------------------------------
create or replace function public.set_receive_scope(
  p_click_id uuid,
  p_scope    public.receive_scope
)
returns void
language plpgsql
security definer
set search_path to 'public', 'pg_temp'
as $function$
declare
  v_account   uuid := auth.uid();
  v_category  public.click_category;
  v_is_admin  boolean;
  v_can_capture boolean;
  v_rows      int;
begin
  if v_account is null then
    raise exception 'set_receive_scope: no authenticated account';
  end if;
  if p_scope is null then
    raise exception 'set_receive_scope: scope must be non-null'
      using errcode = '23502';
  end if;

  -- is_member gate.
  if not public.is_member(p_click_id := p_click_id) then
    raise exception 'set_receive_scope: caller is not a member of click %', p_click_id
      using errcode = '42501';
  end if;

  -- Read the Click shape + this member's staff/admin standing for the 'all' gate.
  select c.category into v_category
  from public.click c where c.id = p_click_id;

  select m.is_admin, m.can_capture into v_is_admin, v_can_capture
  from public.membership m
  where m.account_id = v_account and m.click_id = p_click_id and m.state = 'active';

  -- Click-shape gate: 'all' is the firehose. In an ASYMMETRIC school Click only
  -- staff (admin or can_capture) may take the whole-Click feed; an ordinary parent
  -- is capped at 'mine'. Family / peer Clicks are symmetric -> anyone may choose 'all'.
  if p_scope = 'all'
     and v_category = 'school'
     and coalesce(v_is_admin, false) = false
     and coalesce(v_can_capture, false) = false then
    raise exception 'set_receive_scope: receive scope ''all'' is not permitted for an ordinary member of a school click (asymmetric Click-shape rule)'
      using errcode = '42501';
  end if;

  update public.membership
    set receive_scope = p_scope
  where account_id = v_account and click_id = p_click_id;
  get diagnostics v_rows = row_count;

  if v_rows = 0 then
    raise exception 'set_receive_scope: no membership row for caller in click %', p_click_id
      using errcode = 'no_data_found';
  end if;
end;
$function$;

-- EXECUTE posture, replayed in migration order. Never widen these.
revoke all on function public.set_receive_scope(uuid, public.receive_scope) from public;
revoke all on function public.set_receive_scope(uuid, public.receive_scope) from anon;
grant execute on function public.set_receive_scope(uuid, public.receive_scope) to authenticated;
