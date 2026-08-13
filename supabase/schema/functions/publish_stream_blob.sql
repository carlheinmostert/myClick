-- public.publish_stream_blob
--
-- CANONICAL DEFINITION. This file is the single source of truth for this function: edit it IN
-- PLACE and git will diff it like any other source file, so a dropped line shows up red in
-- review instead of vanishing inside the database at apply time (ADR-0050).
--
-- Do NOT add a new migration to change this function. Migrations own tables, columns, types,
-- indexes, policies and data backfills; functions live here.
--
-- Resolved from migration history: defined 4 time(s) across 0044_stream_publish_and_delivery_gate.sql, 0065_stream_notification_delivery.sql, 0077_publish_stream_blob_size_bytes.sql, 0097_publish_stream_blob_streaming_enabled_gate.sql.
-- True-latest definition taken from 0097_publish_stream_blob_streaming_enabled_gate.sql.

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

    -- ADR-0012 §3 / ADR-0042 — THE BILLING OVERLAY, AT THE SHUTTER.
    --
    -- membership.can_capture, checked above, answers ELIGIBILITY: may this account be a
    -- photographer in this Click, by the Click's ACL shape. ADR-0012 split that off from
    -- billing deliberately and it stays split -- re-coupling the two is what took recognition
    -- 100% dark in the beta, because a billing gate nobody could pass silently switched off
    -- every roster in the product. This is the OTHER half that ADR-0012 §3 parked for "when a
    -- paid tier ships with StoreKit": an ELIGIBLE photographer may only actually ship a photo
    -- while a licence covers them -- a paid PHOTOGRAPHER seat, or the signup trial while its
    -- window is open (_signup_trial_window). ADR-0012 §6 left what the paid tier gates open as
    -- a founder decision; this is that decision landing.
    --
    -- PLACED AFTER THE IDEMPOTENCY SHORT-CIRCUIT, for the same reason the Flow-pool check
    -- below is: a retry of a blob that is ALREADY published must keep returning that blob's
    -- id. A batch straddling the last minute of a trial must not turn a landed publish into
    -- an error after the fact.
    --
    -- WHAT THIS DOES NOT TOUCH. can_capture is left exactly as it was, so the DEVICE keeps
    -- recognising and keeps obscuring: a lapsed account still takes photos and still blurs
    -- strangers. Only distribution stops. Gating eligibility instead would blur a parent's own
    -- children because of an unpaid invoice, which is not a thing this product will ever do.
    --
    -- HOW A CLIENT IDENTIFIES THIS REFUSAL, and why the token is in the MESSAGE and not only
    -- in DETAIL. 'licence_lapsed' is the stable machine key and it is raised BOTH ways: as the
    -- DETAIL field, and as a literal token inside the message text. DETAIL alone would be
    -- unreadable by the shipping iOS client -- PostgREST serialises the Postgres DETAIL field
    -- under the JSON key "details" (verified against staging), while supabase-swift's
    -- PostgrestError declares `detail` with no CodingKeys and decodes with a plain JSONDecoder,
    -- so the property silently stays nil for every error the app ever sees. Rather than key the
    -- client on a SENTENCE -- the sentence is copy, it will be rewritten as the product's
    -- wording changes (accept_capture's already has been once), and a client keyed on it breaks
    -- when it does -- the invariant token travels in the message where the client can actually
    -- reach it. Keep 'licence_lapsed' in both places; rewrite the prose around it freely.
    if not public._licence_applies_to_click(v_account, p_click_id) then
        raise exception 'publish_stream_blob: licence_lapsed — no licence covers publishing in click % — the free trial you got at signup has ended, and sending photos needs a paid photographer seat. A streaming seat only lets you receive. Your camera and its blurring keep working, and nothing you have already sent is affected.', p_click_id
            using errcode = '42501', detail = 'licence_lapsed';
    end if;

    -- ADR-0042 §2.5 OVERFLOW PAUSE, PER PHOTOGRAPHER (ADR-0055 §2.3, amended
    -- 2026-08-09). When THIS PUBLISHER has been over their own allowance — their
    -- own 200 GB plus their share of any organisation pack — for longer than the
    -- grace window, a NEW publish is refused. Everything else keeps working:
    -- capture never touches the server, already-published photos stay live and keep
    -- being delivered, and nothing on any device is lost.
    --
    -- IT PAUSES ONE PERSON, NEVER A SCHOOL. This was a two-step check that resolved
    -- the publisher's organisation and then asked whether the ORGANISATION was
    -- exhausted, which paused every colleague alongside the one who ran over. That
    -- is the property the amendment reverses, so it is now one step against the
    -- account. A publisher with no organisation seat has no exhaustion stamp at all
    -- and passes straight through, exactly as before.
    --
    -- THE MESSAGE NAMES THE PHOTOGRAPHER, NOT THE SCHOOL, and that is the
    -- amendment's user-visible point rather than incidental wording: the warning has
    -- to reach the person who can act on it. It carries no organisation id, because
    -- the organisation is no longer what ran out.
    --
    -- PLACED AFTER THE IDEMPOTENCY SHORT-CIRCUIT ABOVE, deliberately: a retry of a
    -- blob that is already published must keep returning that blob's id, and an
    -- allowance that filled up between the first call and the retry must not turn a
    -- successful publish into an error after the fact.
    if not public._flow_admits_publish(v_account) then
        raise exception 'publish_stream_blob: you have used all of your Flow for this month and the grace window has passed, so new publishing is paused. Your camera and its blurring keep working, and everything you have already sent stays live. It resumes when the month rolls over, or as soon as more Flow is added.'
            using errcode = 'disk_full';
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
    'PROTOCOL.md §11.2 / §11.9 / ADR-0042 §2.5 / ADR-0012 §3 — publishes a shared-copy stream blob; on a NEW insert enqueues content-light Stream poke deliveries for eligible recipients. Idempotent retries return the existing blob without re-enqueueing, without consulting the Flow pool, and WITHOUT re-testing the licence. Requires a licence covering capture in the Click (a paid PHOTOGRAPHER seat, or the signup trial while its window is open) — the ADR-0012 §3 billing overlay applied at the SHUTTER, to the act of sending, and never to membership.can_capture: a lapsed account still captures and still obscures, only distribution stops. Refuses a NEW publish when THIS PHOTOGRAPHER has been over their own Flow allowance for longer than the grace window (ADR-0055 §2.3 as amended 2026-08-09); a colleague in the same Organisation is unaffected, and personal publishers are never paused.';

-- EXECUTE posture, replayed in migration order. Never widen these.
-- ----------------------------------------------------------------------
-- 6. EXECUTE grants. CLIENT-FACING -> authenticated (plus service_role since 0077 for the
--    server-side publish path). The internal helpers (_stream_entitlement_admits,
--    _stream_blob_deliverable_to) get no client grant (server-only; _advance_click_epoch is
--    service_role-only). Revoke from public/anon defensively.
--    The 7-arg signature was dropped by 0077 — do not grant/comment it here (REVOKE has no
--    IF EXISTS and aborts a canonical re-apply on any post-0077 database).
-- --------------------------------------------------------------------
revoke all on function public.publish_stream_blob(uuid, uuid, text, text, text, uuid[], uuid, bigint) from public, anon;
grant execute on function public.publish_stream_blob(uuid, uuid, text, text, text, uuid[], uuid, bigint) to authenticated, service_role;
