-- public._drop_organisation_streaming_for_photographer
--
-- CANONICAL DEFINITION (ADR-0050). Edit in place; never via a migration.

-- ---------------------------------------------------------------------------
-- _drop_organisation_streaming_for_photographer(account_id) -> seats dropped
--
-- A21 (founder decision 2026-08-13). A photographer seat INCLUDES streaming
-- (ADR-0042: R99 includes R49), so an Organisation streaming seat on the same
-- account is redundant the moment an Organisation photographer seat is assigned.
-- This helper unallocates every paid Organisation streaming seat the account
-- holds — from ANY Organisation — immediately before that photographer assign.
--
-- ORGANISATION SEATS ONLY. Personal / Apple streaming seats have
-- organisation_id null and are untouched. Cancelling an Apple subscription is a
-- manual act for the person; this function invents no IAP cancellation.
--
-- IT IS INTERNAL AND UNGATED. Callers have already established the right to hand
-- the account a photographer seat (assign_licence / propose_capture /
-- transfer_licence / set_organisation_member_licence / accept_organisation_invitation).
-- Requiring is_organisation_admin of each streaming seat's Organisation would make
-- a cross-Organisation supersession impossible — school B could not free school A's
-- redundant streaming seat — which is exactly the case A21 names.
--
-- NOTICE IS SUPPRESSED. _release_sponsored_receive would otherwise enqueue
-- sponsorship-withdrawn, which is wrong here: receive continues via the
-- photographer seat (ADR-0042). The helper sets a transaction-local GUC that the
-- release path honours; it does not fork a second restore implementation.
--
-- AUDIT IS FAIL-LOUD AND PER SEAT'S ORGANISATION. Each dropped seat appends to
-- that seat's Organisation audit log (and the legacy audit_log), so a school that
-- lost a seat to another school's photographer assign still has an honest trail.
-- If either append raises, the surrounding photographer assign rolls back with it.
--
-- LOCK ORDER: for each seat, ORGANISATION then LICENCE then STREAM_ENTITLEMENT
-- (the third inside _release_sponsored_receive). Seats are visited in
-- (organisation_id, id) order so two concurrent supersessions cannot take the
-- same pair of organisations in opposite orders.
-- ---------------------------------------------------------------------------
create or replace function public._drop_organisation_streaming_for_photographer(
    p_account_id uuid
)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_row record;
    v_assignee uuid;
    v_n integer := 0;
begin
    if p_account_id is null then
        return 0;
    end if;

    -- Suppress the sponsorship-withdrawn notice for every release in this
    -- transaction: photographer includes streaming, so access did not end.
    perform set_config('myclick.suppress_sponsorship_notice', '1', true);

    for v_row in
        select l.id, l.organisation_id
          from public.licence l
         where l.assignee_id = p_account_id
           and l.kind = 'paid'
           and l.product = 'streaming'
           and l.organisation_id is not null
         order by l.organisation_id, l.id
    loop
        -- LOCK ORDER STEP 1 — ORGANISATION (the seat's own, which may not be the
        -- caller's).
        perform 1 from public.organisation o
          where o.id = v_row.organisation_id
            for update;

        -- LOCK ORDER STEP 2 — LICENCE. Re-read assignee under the lock so a
        -- concurrent withdraw cannot hand us a stale account.
        select l.assignee_id into v_assignee
          from public.licence l
         where l.id = v_row.id
           for update;

        if v_assignee is distinct from p_account_id then
            continue;
        end if;

        update public.licence
           set assignee_id = null
         where id = v_row.id;

        perform public._release_sponsored_receive(v_row.id, p_account_id);

        perform public._audit_append(
            null,
            'organisation.streaming_superseded_by_photographer',
            'organisation',
            v_row.organisation_id,
            jsonb_build_object(
                'licence_id', v_row.id,
                'account_id', p_account_id,
                'reason', 'photographer_includes_streaming'
            )
        );

        perform public._organisation_audit_append(
            v_row.organisation_id,
            'organisation.streaming_superseded_by_photographer',
            jsonb_build_object(
                'licence_id', v_row.id,
                'account_id', p_account_id,
                'reason', 'photographer_includes_streaming'
            )
        );

        v_n := v_n + 1;
    end loop;

    -- Clear the suppression so a later release in the same transaction (test
    -- suites, or a caller that continues after assign) still owes a real notice.
    -- set_config(..., true) is transaction-local; leaving it set would silence
    -- every subsequent _release_sponsored_receive until COMMIT.
    perform set_config('myclick.suppress_sponsorship_notice', '', true);

    return v_n;
end;
$$;

comment on function public._drop_organisation_streaming_for_photographer(uuid) is
    'A21 — unallocates every paid Organisation streaming seat on an account immediately before an Organisation photographer seat is assigned (ADR-0042: photographer includes streaming). Organisation seats only; Apple/personal streaming untouched. Suppresses sponsorship-withdrawn notice (receive continues). Audits each drop on the seat''s own Organisation. Internal; no client grant.';

revoke execute on function public._drop_organisation_streaming_for_photographer(uuid)
    from public, anon, authenticated;
