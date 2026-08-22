-- 0138_drop_claim_rpcs_for_rig_flag.test.sql
--
-- WHAT THIS IS ACTUALLY GUARDING. 0138 DROPS two service-role claim RPCs so their
-- canonical files can add a column. DROP does not preserve privileges -- that is the
-- whole reason ADR-0050 replays EXECUTE posture from the epoch after the last drop --
-- so a drop whose recreate forgot its grants would leave both email drains unable to
-- execute, and nothing would mail at all. The failure would look like silence, which is
-- the worst shape a failure can take on a mail path.
--
-- It also asserts the column the drop was FOR is actually there. A drop that landed and
-- a recreate that did not would leave no function; a recreate from a stale body would
-- leave the old shape and the email-layer rig guard could never fire.

begin;

do $$
declare
    v_cols text;
begin
    -- =======================================================================
    -- A. Both functions exist again after the drop, with the new column.
    -- =======================================================================
    assert to_regprocedure('public.claim_account_notice_deliveries(integer)') is not null,
        'A FAILED: claim_account_notice_deliveries is gone; 0138 dropped it and nothing recreated it';
    assert to_regprocedure('public.claim_organisation_invitation_emails(integer)') is not null,
        'A FAILED: claim_organisation_invitation_emails is gone; 0138 dropped it and nothing recreated it';

    -- pg_get_function_result renders the full RETURNS TABLE(...) shape, so the column
    -- is asserted by NAME AND TYPE rather than by a count that a reordering would pass.
    v_cols := pg_get_function_result(
        to_regprocedure('public.claim_account_notice_deliveries(integer)'));
    assert v_cols like '%organisation_is_test_rig boolean%',
        'A FAILED: claim_account_notice_deliveries has no organisation_is_test_rig boolean; '
        'the email-layer rig refusal can never fire. Shape: ' || v_cols;

    v_cols := pg_get_function_result(
        to_regprocedure('public.claim_organisation_invitation_emails(integer)'));
    assert v_cols like '%organisation_is_test_rig boolean%',
        'A FAILED: claim_organisation_invitation_emails has no organisation_is_test_rig boolean. '
        'Shape: ' || v_cols;

    -- =======================================================================
    -- B. The EXECUTE posture survived the drop. service_role only.
    -- =======================================================================
    assert has_function_privilege('service_role',
             'public.claim_account_notice_deliveries(integer)', 'execute'),
        'B FAILED: service_role lost EXECUTE on the account-notice claim; the drain cannot run';
    assert has_function_privilege('service_role',
             'public.claim_organisation_invitation_emails(integer)', 'execute'),
        'B FAILED: service_role lost EXECUTE on the invitation claim; the drain cannot run';

    -- And nobody widened while recreating. These three are the ones that must never hold it.
    assert not has_function_privilege('authenticated',
             'public.claim_account_notice_deliveries(integer)', 'execute'),
        'B FAILED: authenticated can execute the account-notice claim';
    assert not has_function_privilege('anon',
             'public.claim_account_notice_deliveries(integer)', 'execute'),
        'B FAILED: anon can execute the account-notice claim';
    assert not has_function_privilege('authenticated',
             'public.claim_organisation_invitation_emails(integer)', 'execute'),
        'B FAILED: authenticated can execute the invitation claim';
    assert not has_function_privilege('anon',
             'public.claim_organisation_invitation_emails(integer)', 'execute'),
        'B FAILED: anon can execute the invitation claim';

    -- =======================================================================
    -- C. Both are still SECURITY DEFINER with a pinned search_path.
    --
    -- A recreate is a chance to lose these too, and losing either on a service-role
    -- claim is a privilege bug rather than a cosmetic one.
    -- =======================================================================
    assert (select p.prosecdef from pg_proc p
             where p.oid = to_regprocedure('public.claim_account_notice_deliveries(integer)')),
        'C FAILED: the account-notice claim is no longer SECURITY DEFINER';
    assert (select p.prosecdef from pg_proc p
             where p.oid = to_regprocedure('public.claim_organisation_invitation_emails(integer)')),
        'C FAILED: the invitation claim is no longer SECURITY DEFINER';

    assert (select p.proconfig::text like '%search_path=%' from pg_proc p
             where p.oid = to_regprocedure('public.claim_account_notice_deliveries(integer)')),
        'C FAILED: the account-notice claim lost its pinned search_path';
    assert (select p.proconfig::text like '%search_path=%' from pg_proc p
             where p.oid = to_regprocedure('public.claim_organisation_invitation_emails(integer)')),
        'C FAILED: the invitation claim lost its pinned search_path';

    raise notice 'PASS 0138: both claim RPCs recreated with the rig flag, grants and posture intact';
end $$;

rollback;
