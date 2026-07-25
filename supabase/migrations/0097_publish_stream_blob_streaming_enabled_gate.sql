-- 0097_publish_stream_blob_streaming_enabled_gate.sql
--
-- SECURITY FIX SB5 (AN19/20 triage — rec: fix-now). The publish gate
-- publish_stream_blob OMITTED the streaming_enabled predicate that its sibling
-- upload gate (authorize_stream_upload) enforces. A blob could therefore be
-- published — and inherited by the whole downstream distribution plane — in a
-- Click whose admin had turned streaming OFF (click.streaming_enabled = false).
-- Blast radius: active can_capture members of the Click.
--
-- FIX. Add the SAME streaming_enabled predicate the upload gate uses
-- (authorize_stream_upload.sql: read click.streaming_enabled, fail closed on
-- NULL/false) to publish_stream_blob, placed with the other authorization gates
-- (after the membership + can_capture checks, before any state mutation).
-- publish_stream_blob raises fail-loud rather than returning a boolean, so the
-- check raises with errcode 42501 (insufficient_privilege), consistent with the
-- membership gates.
--
-- CANONICAL SOURCE. The single source of truth for this function is
-- supabase/schema/functions/publish_stream_blob.sql (ADR-0050). This migration
-- RESTATES that canonical body verbatim so a fresh `supabase db reset` and a
-- staging apply converge on the identical shape. No signature change (create or
-- replace only), so this is additive + idempotent: re-applying it is a no-op.
--
-- Grants replicate the live function exactly: EXECUTE to authenticated +
-- service_role, none to PUBLIC/anon.

create or replace function public.publish_stream_blob(
    p_click_id uuid,
    p_expected_group_key_version_id uuid,
    p_storage_path text,
    p_wrapped_blob_key_b64 text,
    p_face_regions_ciphertext_b64 text,
    p_subject_person_ids uuid[],
    p_publish_batch_id uuid,
    p_size_bytes bigint default null
)
 returns uuid
 language plpgsql
 security definer
 set search_path to ''
as $function$
declare
    v_account       uuid := auth.uid();
    v_can_capture   boolean;
    v_streaming     boolean;
    v_current_gkv   uuid;
    v_epoch         int;
    v_ttl_days      int;
    v_blob_id       uuid;
    v_pid           uuid;
begin
    if v_account is null then
        raise exception 'publish_stream_blob: no authenticated account';
    end if;

    select m.can_capture into v_can_capture
      from public.membership m
     where m.click_id = p_click_id
       and m.account_id = v_account
       and m.state = 'active';

    if v_can_capture is null then
        raise exception 'publish_stream_blob: caller is not an active member of click %', p_click_id
            using errcode = '42501';
    end if;
    if not v_can_capture then
        raise exception 'publish_stream_blob: caller lacks can_capture in click %', p_click_id
            using errcode = '42501';
    end if;

    -- SB5 (AN19/20 triage): the Click must itself be streaming-enabled. The sibling
    -- upload gate (authorize_stream_upload) already refuses an upload slot unless
    -- click.streaming_enabled = true; the publish gate MUST enforce the SAME predicate,
    -- or a blob can be published and distributed in a Click whose admin turned streaming
    -- OFF — the whole downstream distribution plane inherits publish's blindness. Read
    -- directly from public.click (search_path is pinned empty, so schema-qualify). Fail
    -- closed: a missing Click row (NULL) or streaming_enabled = false both refuse the
    -- publish with the same insufficient-privilege errcode the membership gates use.
    select c.streaming_enabled into v_streaming
      from public.click c
     where c.id = p_click_id;

    if v_streaming is null or v_streaming = false then
        raise exception 'publish_stream_blob: streaming is not enabled for click %', p_click_id
            using errcode = '42501';
    end if;

    if p_publish_batch_id is not null then
        select sb.id into v_blob_id
          from public.stream_blob sb
         where sb.publish_batch_id = p_publish_batch_id
           and sb.click_id = p_click_id;
        if v_blob_id is not null then
            return v_blob_id;
        end if;
    end if;

    select gkv.id into v_current_gkv
      from public.group_key_version gkv
     where gkv.click_id = p_click_id
     order by gkv.version desc
     limit 1;

    if v_current_gkv is null then
        raise exception 'publish_stream_blob: click % has no group key version', p_click_id;
    end if;
    if p_expected_group_key_version_id is distinct from v_current_gkv then
        raise exception 'publish_stream_blob: expected group key version % is not current (%); re-sync and re-wrap',
            p_expected_group_key_version_id, v_current_gkv
            using errcode = '40001';
    end if;

    select coalesce(cde.epoch, 0) into v_epoch
      from public.click c
      left join public.click_distribution_epoch cde on cde.click_id = c.id
     where c.id = p_click_id;

    select c.stream_ttl_days into v_ttl_days
      from public.click c
     where c.id = p_click_id;

    insert into public.stream_blob (
        click_id, group_key_version_id, uploaded_by, uploaded_at, expires_at,
        storage_path, wrapped_blob_key, face_regions_ciphertext,
        consent_epoch, version, state, publish_batch_id, size_bytes
    ) values (
        p_click_id,
        v_current_gkv,
        v_account,
        now(),
        now() + make_interval(days => coalesce(v_ttl_days, 30)),
        p_storage_path,
        decode(p_wrapped_blob_key_b64, 'base64'),
        decode(p_face_regions_ciphertext_b64, 'base64'),
        v_epoch,
        0,
        'live',
        p_publish_batch_id,
        p_size_bytes
    )
    returning id into v_blob_id;

    if p_subject_person_ids is not null then
        foreach v_pid in array p_subject_person_ids loop
            insert into public.stream_blob_subject (blob_id, person_id)
            values (v_blob_id, v_pid)
            on conflict (blob_id, person_id) do nothing;
        end loop;
    end if;

    perform public._enqueue_stream_notifications(v_blob_id);

    return v_blob_id;
end;
$function$;

comment on function public.publish_stream_blob(uuid, uuid, text, text, text, uuid[], uuid, bigint) is
    'PROTOCOL.md §11.2 / §11.9 — publishes a shared-copy stream blob; on a NEW insert enqueues content-light Stream poke deliveries for eligible recipients. Idempotent retries return the existing blob without re-enqueueing. SB5: refuses fail-loud (42501) unless the Click is streaming_enabled, matching authorize_stream_upload.';

revoke all on function public.publish_stream_blob(uuid, uuid, text, text, text, uuid[], uuid, bigint) from public, anon;
grant execute on function public.publish_stream_blob(uuid, uuid, text, text, text, uuid[], uuid, bigint) to authenticated, service_role;
