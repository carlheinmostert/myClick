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
-- ---------------------------------------------------------------------------
-- AND THE SCHOOL CAN READ IT, WHICH IT COULD NOT BEFORE
-- ---------------------------------------------------------------------------
-- A41 (0133) gave audit_log an audience and settled every member-lifecycle event; this
-- writer was deliberately left out of that scope and kept what it had, which was
-- audience 'operator' on a row whose organisation_id was NULL. The call passed
-- 'organisation' as the TARGET KIND and the org id as the TARGET ID and left
-- p_organisation_id unset, so the audience derived to 'operator'. That is two failures
-- rather than one — list_organisation_audit_log filters on the audience AND on
-- organisation_id — and naming only one of them would have looked like a fix and shown
-- a school nothing. Both are named here, the same repair member_joined needed.
--
-- CARL'S TEST (2026-08-18): does the event answer a question a school admin will
-- actually ask about their own people? "Why did this parent stop getting photos?" is
-- exactly that question, and this row is the answer to it. The audit log was silent on
-- it, which is the worst posture of the three: the school could see the sponsorship it
-- started and nothing about the day it ended.
--
-- ONE ROW, NOT TWO. Leaving this call operator-side and appending a sibling at the
-- Organisation audience is the dual write A41 exists to abolish — two rows, one event,
-- one action string, the shape that made list_organisation_flow_topups report every
-- top-up twice until it gained an audience filter. The operator loses nothing by the
-- promotion: audience is a ladder of REACH and the operator reads audit_log directly at
-- every level, gaining an organisation_id the old row left NULL.
--
-- WIDER READERSHIP IS NOT WIDER CONTENT. The detail is an account_id and a licence_id,
-- both already on the Seat-Admin's own member and licence lists. It carries no price,
-- no address, and no other Organisation's id — unlike two of the rows in
-- _light_sponsored_receive, which is why those stay operator-side pending a decision.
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
        jsonb_build_object('account_id', v_assignee, 'licence_id', p_licence_id),
        p_audience => 'organisation', p_organisation_id => v_org
    );
end;
$$;

comment on function public.withdraw_stream_sponsorship(uuid) is
    'ADR-0055 — ends a sponsorship: frees the seat and lapses the entitlement unless the account pays for itself. Locks the seat row before reading its assignee, so the account handed to the release helper is the one this call actually displaced. Forward-only. AUDITED TO THE ORGANISATION, in ONE row under organisation.sponsorship_withdrawn at audience ''organisation'' with organisation_id set. A41 (0133) left this writer out of scope and it kept audience ''operator'' with a null organisation_id, which failed BOTH halves of list_organisation_audit_log''s predicate, so "why did this parent stop getting photos?" — the question a Seat-Admin actually asks about their own people — had no answer in the room built for it. It is one row promoted rather than a second row appended, because a dual write under one action string is what A41 abolished; the operator loses nothing, audience being a ladder of reach it reads at every level. The detail is an account id and a licence id and nothing that is not already on the Seat-Admin''s own lists.';

revoke execute on function public.withdraw_stream_sponsorship(uuid) from public, anon;
grant execute on function public.withdraw_stream_sponsorship(uuid)  to authenticated;
