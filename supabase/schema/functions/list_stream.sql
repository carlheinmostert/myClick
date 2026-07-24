-- public.list_stream
--
-- CANONICAL DEFINITION. This file is the single source of truth for this function: edit it IN
-- PLACE and git will diff it like any other source file, so a dropped line shows up red in
-- review instead of vanishing inside the database at apply time (ADR-0050).
--
-- Do NOT add a new migration to change this function. Migrations own tables, columns, types,
-- indexes, policies and data backfills; functions live here.
--
-- Resolved from migration history: defined 1 time(s) across 0044_stream_publish_and_delivery_gate.sql.
-- True-latest definition taken from 0044_stream_publish_and_delivery_gate.sql.

-- ---------------------------------------------------------------------
-- 5. list_stream  (PROTOCOL.md §11.4 count rule, data-model §7.10)
--    is_member-gated. For an ENTITLED caller: returns deliverable blob
--    references gated by ALL SIX clauses. For a NON-entitled (lapsed) member:
--    returns only a COUNT of waiting photos computed AFTER receive_scope +
--    state=live + standing-withdrawal + the join window (clause 6) (the honest
--    per-caller deliverable count,
--    never the gross total). receive_scope='off' => 0. Never a teaser.
--    Returns a single row: (entitled, deliverable_count, blobs jsonb).
-- ----------------------------------------------------------------------
create or replace function public.list_stream(p_click_id uuid)
returns table (
  entitled          boolean,
  deliverable_count integer,
  blobs             jsonb
)
language plpgsql
stable
security definer
set search_path = public, pg_temp
as $$
declare
  v_account  uuid := auth.uid();
  v_entitled boolean;
  v_count    integer;
  v_blobs    jsonb;
begin
  if v_account is null then
    raise exception 'list_stream: no authenticated account';
  end if;

  -- is_member-gated.
  if not public.is_member(p_click_id := p_click_id) then
    raise exception 'list_stream: not a member of click %', p_click_id
      using errcode = '42501';
  end if;

  v_entitled := public._stream_entitlement_admits(v_account);

  -- The per-caller deliverable set: live blobs in this Click that pass
  -- receive_scope (clause 3) + standing-withdrawal (clause 5) + the join window
  -- (clause 6). Computed the same
  -- way whether entitled or not — the count an unentitled member sees is the
  -- HONEST count of what WOULD reach them, never the gross total.
  select count(*)::int into v_count
  from public.stream_blob sb
  where sb.click_id = p_click_id
    and sb.state = 'live'
    and public._stream_blob_deliverable_to(v_account, sb.id);

  if v_entitled then
    select coalesce(jsonb_agg(
             jsonb_build_object(
               'blob_id', sb.id,
               'group_key_version_id', sb.group_key_version_id,
               'uploaded_by', sb.uploaded_by,
               'uploaded_at', sb.uploaded_at,
               'expires_at', sb.expires_at,
               'version', sb.version
             ) order by sb.uploaded_at desc
           ), '[]'::jsonb)
      into v_blobs
    from public.stream_blob sb
    where sb.click_id = p_click_id
      and sb.state = 'live'
      and public._stream_blob_deliverable_to(v_account, sb.id);
  else
    -- Non-entitled: COUNT only, never references (no teaser).
    v_blobs := null;
  end if;

  return query select v_entitled, v_count, v_blobs;
end;
$$;

-- EXECUTE posture, replayed in migration order. Never widen these.
revoke all on function public.list_stream(uuid) from public, anon;
grant execute on function public.list_stream(uuid) to authenticated;
