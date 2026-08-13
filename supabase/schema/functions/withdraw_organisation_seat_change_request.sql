-- public.withdraw_organisation_seat_change_request
--
-- CANONICAL DEFINITION (ADR-0050). Edit in place; never via a migration.

-- ---------------------------------------------------------------------------
-- withdraw_organisation_seat_change_request(request)
--
-- The admin changed their mind. Admin-gated on the organisation the request belongs
-- to, resolved off the row rather than passed in, so a caller cannot name one
-- organisation while withdrawing another's request.
--
-- IDEMPOTENT: the update matches only an 'open' row, so withdrawing twice changes
-- nothing, raises nothing, and preserves the ORIGINAL settled_at. The audit append
-- is gated on a row actually changing, exactly as revoke_organisation_invitation's
-- is, so a second call records nothing rather than logging an act that did not
-- happen.
--
-- A REQUEST THAT WAS ALREADY FULFILLED CANNOT BE WITHDRAWN, and that falls out of
-- the same predicate rather than needing a branch. An operator has acted on it; the
-- record of what was asked for and what was done must survive.
--
-- IT DOES NOT RAISE ON AN UNKNOWN ID. A request the caller cannot see and a request
-- that does not exist must be indistinguishable, or this is an oracle for the
-- existence of other organisations' rows.
-- ---------------------------------------------------------------------------
create or replace function public.withdraw_organisation_seat_change_request(p_request_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_org     uuid;
    v_changed boolean := false;
begin
    if p_request_id is null then
        raise exception 'withdraw_organisation_seat_change_request: no request was named';
    end if;

    select q.organisation_id into v_org
      from public.organisation_seat_change_request q
     where q.id = p_request_id;
    if v_org is null then
        return;   -- unknown or invisible: indistinguishable, deliberately
    end if;

    if not public.is_organisation_admin(v_org) then
        raise exception 'withdraw_organisation_seat_change_request: caller is not an admin of %', v_org
            using errcode = 'insufficient_privilege';
    end if;

    update public.organisation_seat_change_request
       set state        = 'withdrawn',
           settled_at   = now(),
           settled_note = coalesce(settled_note, 'withdrawn by an administrator')
     where id = p_request_id
       and state = 'open';

    get diagnostics v_changed = row_count;

    if v_changed then
        perform public._audit_append(
            null, 'organisation.seat_change_withdrawn', 'organisation', v_org,
            jsonb_build_object('request_id', p_request_id)
        );
        perform public._organisation_audit_append(
            v_org,
            'organisation.seat_change_withdrawn',
            jsonb_build_object('request_id', p_request_id)
        );
    end if;
end;
$$;

comment on function public.withdraw_organisation_seat_change_request(uuid) is
    'Cancels an Organisation''s open seat-change request (admin-gated on the organisation resolved off the row, idempotent). A fulfilled request cannot be withdrawn, which falls out of the same predicate: the record of what was asked for and what was done must survive. An unknown id returns silently rather than raising, so it cannot be used to probe for other Organisations'' rows. Audited only when a row actually changed.';

revoke execute on function public.withdraw_organisation_seat_change_request(uuid) from public, anon;
grant  execute on function public.withdraw_organisation_seat_change_request(uuid)  to authenticated;
