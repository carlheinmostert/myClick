-- public.withdraw_stream_sponsorship
--
-- CANONICAL DEFINITION (ADR-0050). Edit in place; never via a migration.

-- ---------------------------------------------------------------------------
-- withdraw_stream_sponsorship(licence_id)
-- Admin-gated. Frees the seat and drops the entitlement DOWN the precedence
-- list: an account with its own active subscription is untouched; an account
-- that was only sponsored lapses. Forward-only — photos already downloaded stay
-- with the parent, as everywhere else in the product. Idempotent.
--
-- The lapse itself is delegated to _release_sponsored_receive, which is also what
-- the other five callers use: revoke_licence, transfer_licence, assign_licence,
-- propose_capture and remove_organisation_member. Six callers in all; there are
-- EIGHT writers of licence.assignee_id, and the two that deliberately do not call
-- it are sponsor_stream_seat and accept_organisation_invitation's 0117 redemption
-- bind — neither can have a previous assignee to release. There is exactly one
-- implementation of "the
-- entitlement follows the seat", so no path can drift from the others. The lapse
-- is SILENT in-app; the helper enqueues the owed email notice (founder decision,
-- 2026-07-27).
--
-- The audit append fires whether or not anything lapsed — it records the ACT.
-- The owed notice does not: it is gated inside the helper on a row actually
-- having lapsed, so a self-paying parent is never told otherwise.
--
-- LOCK ORDER — LICENCE, THEN (INSIDE THE HELPER) STREAM_ENTITLEMENT. The seat row
-- is locked by the same statement that reads assignee_id, so the previous assignee
-- handed to the helper is provably the one this call displaced rather than one a
-- concurrent transaction has already moved. The helper then takes the entitlement
-- lock, which is what stops two withdrawals of two different seats funding the same
-- parent from both deciding the other seat is still paying.
-- ---------------------------------------------------------------------------
create or replace function public.withdraw_stream_sponsorship(p_licence_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_org      uuid;
    v_product  public.licence_product;
    v_assignee uuid;
begin
    select l.organisation_id, l.product, l.assignee_id
      into v_org, v_product, v_assignee
      from public.licence l
     where l.id = p_licence_id
       for update;

    if not found then
        raise exception 'withdraw_stream_sponsorship: licence % does not exist', p_licence_id;
    end if;
    if v_org is null then
        raise exception 'withdraw_stream_sponsorship: % is not an organisation seat', p_licence_id
            using errcode = 'insufficient_privilege';
    end if;
    if not public.is_organisation_admin(v_org) then
        raise exception 'withdraw_stream_sponsorship: caller is not an admin of %', v_org
            using errcode = 'insufficient_privilege';
    end if;
    if v_product <> 'streaming' then
        raise exception 'withdraw_stream_sponsorship: seat % is a % seat, not a streaming seat', p_licence_id, v_product;
    end if;

    update public.licence set assignee_id = null where id = p_licence_id;

    if v_assignee is null then
        return;  -- idempotent
    end if;

    perform public._release_sponsored_receive(p_licence_id, v_assignee);

    perform public._audit_append(
        null, 'organisation.sponsorship_withdrawn', 'organisation', v_org,
        jsonb_build_object('account_id', v_assignee, 'licence_id', p_licence_id)
    );
end;
$$;

comment on function public.withdraw_stream_sponsorship(uuid) is
    'ADR-0055 — ends a sponsorship: frees the seat and lapses the entitlement unless the account pays for itself. Locks the seat row before reading its assignee, so the account handed to the release helper is the one this call actually displaced. Forward-only.';

revoke execute on function public.withdraw_stream_sponsorship(uuid) from public, anon;
grant execute on function public.withdraw_stream_sponsorship(uuid)  to authenticated;
