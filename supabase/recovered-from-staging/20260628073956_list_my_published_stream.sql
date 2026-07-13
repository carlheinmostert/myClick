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

revoke all on function public.list_my_published_stream(uuid) from anon;
grant execute on function public.list_my_published_stream(uuid) to authenticated;