-- public.list_my_published_stream
--
-- CANONICAL DEFINITION. This file is the single source of truth for this function: edit it IN
-- PLACE and git will diff it like any other source file, so a dropped line shows up red in
-- review instead of vanishing inside the database at apply time (ADR-0050).
--
-- Do NOT add a new migration to change this function. Migrations own tables, columns, types,
-- indexes, policies and data backfills; functions live here.
--
-- Resolved from migration history: defined 1 time(s) across 0044_stream_publish_and_delivery_gate.sql, 0089_revoke_public_anon_execute.sql.
-- True-latest definition taken from 0044_stream_publish_and_delivery_gate.sql.

-- ===========================================================================
-- Merged follow-on from staging version 20260628073956:
-- list_my_published_stream (a later streaming read RPC, folded here so it keeps a pure-integer version)
-- ===========================================================================

-- The OUTBOUND server path: the caller's OWN published live blobs for a Click, ungated by receive_scope
-- (your own publishes are always visible to you). is_member-gated. Mirrors list_stream's blob shape so the
-- client decodes it identically. list_stream stays receive-only; this is the missing outbound half.
create or replace function public.list_my_published_stream(p_click_id uuid)
returns table(blobs jsonb)
language plpgsql
stable security definer
set search_path to 'public', 'pg_temp'
as $function$
declare
  v_account uuid := auth.uid();
  v_blobs   jsonb;
begin
  if v_account is null then
    raise exception 'list_my_published_stream: no authenticated account';
  end if;

  if not public.is_member(p_click_id := p_click_id) then
    raise exception 'list_my_published_stream: not a member of click %', p_click_id
      using errcode = '42501';
  end if;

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
    and sb.uploaded_by = v_account;

  return query select v_blobs;
end;
$function$;

-- EXECUTE posture, replayed in migration order. Never widen these.
revoke all on function public.list_my_published_stream(uuid) from anon;
grant execute on function public.list_my_published_stream(uuid) to authenticated;
-- Mechanism 3, PUBLIC side. Observed: no anon entry (0044:542 removed it),
-- `=X/postgres` still present. The `from public` below is the operative half.
revoke execute on function public.list_my_published_stream(uuid) from public, anon;
grant  execute on function public.list_my_published_stream(uuid) to authenticated;
