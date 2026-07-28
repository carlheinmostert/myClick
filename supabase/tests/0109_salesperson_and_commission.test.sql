-- 0109_salesperson_and_commission.test.sql
--
-- Contract under test:
--   A. The operator functions are granted to NOBODY (not authenticated, not anon).
--   B. accrue_organisation_commission records the rate and revenue at the time,
--      using the per-organisation override when set and the default otherwise.
--   C. The accrual is computed on revenue AFTER the organisation discount.
--   D. Reassigning the salesperson does not rewrite past accruals.
--   E. An organisation with no salesperson accrues nothing.
--   F. The operator writes RAISE on an unknown organisation instead of reporting
--      success for an UPDATE that matched no rows. A mistyped id must not leave an
--      operator believing a negotiated discount was applied, because the accrual
--      it feeds is an immutable ledger row nothing can correct afterwards.

begin;

do $$
declare
    v_admin  uuid := gen_random_uuid();
    v_sales1 uuid := gen_random_uuid();
    v_sales2 uuid := gen_random_uuid();
    -- An organisation id that is well-formed and belongs to nothing. Case F.
    v_ghost  uuid := gen_random_uuid();
    v_org    uuid;
    v_acc    uuid;
    v_who    uuid;
    v_amount numeric;
    v_rate   numeric;
    v_n      int;
    v_raised boolean;
begin
    insert into auth.users (id, email) values
        (v_admin, 'c-admin@test.local'), (v_sales1, 'c-s1@test.local'), (v_sales2, 'c-s2@test.local');
    perform set_config('request.jwt.claim.sub', v_admin::text, true);
    perform set_config('request.jwt.claims', json_build_object('sub', v_admin::text)::text, true);
    perform public.create_account('c-admin@test.local');
    perform set_config('request.jwt.claim.sub', v_sales1::text, true);
    perform set_config('request.jwt.claims', json_build_object('sub', v_sales1::text)::text, true);
    perform public.create_account('c-s1@test.local');
    perform set_config('request.jwt.claim.sub', v_sales2::text, true);
    perform set_config('request.jwt.claims', json_build_object('sub', v_sales2::text)::text, true);
    perform public.create_account('c-s2@test.local');

    perform set_config('request.jwt.claim.sub', v_admin::text, true);
    perform set_config('request.jwt.claims', json_build_object('sub', v_admin::text)::text, true);
    v_org := public.create_organisation('Greenfield School', 'billing@greenfield.test');

    -- A. Operator-only posture.
    assert not has_function_privilege('authenticated', 'public.set_salesperson(uuid, numeric, boolean)', 'EXECUTE'),
        'A: authenticated can call set_salesperson';
    assert not has_function_privilege('authenticated', 'public.set_organisation_discount(uuid, numeric)', 'EXECUTE'),
        'A: authenticated can call set_organisation_discount';
    assert not has_function_privilege('authenticated', 'public.accrue_organisation_commission(uuid, date, date, numeric)', 'EXECUTE'),
        'A: authenticated can call accrue_organisation_commission';
    assert not has_function_privilege('anon', 'public.assign_organisation_salesperson(uuid, uuid)', 'EXECUTE'),
        'A: anon can call assign_organisation_salesperson';

    -- E. No salesperson -> no accrual.
    v_acc := public.accrue_organisation_commission(v_org, date '2026-08-01', date '2026-08-31', 10000);
    assert v_acc is null, 'E: accrued commission with no salesperson assigned';

    -- B. Default rate.
    perform public.set_salesperson(v_sales1, 12.5, true);
    perform public.assign_organisation_salesperson(v_org, v_sales1);
    v_acc := public.accrue_organisation_commission(v_org, date '2026-08-01', date '2026-08-31', 10000);
    select a.amount, a.rate_percent into v_amount, v_rate
      from public.commission_accrual a where a.id = v_acc;
    assert v_rate = 12.5, 'B: wrong rate, got ' || v_rate;
    assert v_amount = 1250, 'B: wrong amount, got ' || v_amount;

    -- C. Discount applies before commission.
    perform public.set_organisation_discount(v_org, 10);
    v_acc := public.accrue_organisation_commission(v_org, date '2026-09-01', date '2026-09-30', 10000);
    select a.amount into v_amount from public.commission_accrual a where a.id = v_acc;
    assert v_amount = 1125, 'C: discount not applied before commission, got ' || v_amount;

    -- D. Reassignment is forward-only.
    perform public.set_salesperson(v_sales2, 20, true);
    perform public.assign_organisation_salesperson(v_org, v_sales2);
    select count(*) into v_n from public.commission_accrual a
      where a.organisation_id = v_org and a.salesperson_account_id = v_sales1;
    assert v_n = 2, 'D: reassignment rewrote past accruals, sales1 rows = ' || v_n;
    v_acc := public.accrue_organisation_commission(v_org, date '2026-10-01', date '2026-10-31', 10000);
    select a.salesperson_account_id into v_who from public.commission_accrual a where a.id = v_acc;
    assert v_who = v_sales2, 'D: new accrual did not go to the new salesperson';

    -- F. An unknown organisation is a loud failure, not a silent no-op.
    v_raised := false;
    begin
        perform public.set_organisation_discount(v_ghost, 25);
    exception when others then v_raised := true;
    end;
    assert v_raised, 'F: set_organisation_discount reported success for an unknown organisation';

    v_raised := false;
    begin
        perform public.assign_organisation_salesperson(v_ghost, v_sales1);
    exception when others then v_raised := true;
    end;
    assert v_raised, 'F: assign_organisation_salesperson reported success for an unknown organisation';

    --    And the real organisation is untouched by either refused call.
    select o.discount_percent, o.salesperson_account_id into v_rate, v_who
      from public.organisation o where o.id = v_org;
    assert v_rate = 10, 'F: a refused discount write changed the real organisation, got ' || v_rate;
    assert v_who = v_sales2, 'F: a refused salesperson write changed the real organisation';

    raise notice '0109 salesperson and commission: all assertions passed';
end $$;

rollback;
