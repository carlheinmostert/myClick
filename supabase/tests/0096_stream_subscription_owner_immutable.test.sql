-- 0096_stream_subscription_owner_immutable.test.sql
--
-- Security regression coverage for finding DUP-2 (migration 0096): the parent
-- receive-subscription reconcile `sync_stream_subscription` must NOT let an
-- authenticated caller steal a subscription row's ownership by replaying the same
-- (provider, external_ref). NOT a migration. Run against a throwaway Supabase
-- BRANCH / local stack after 0001-0096 are applied. Single transaction, ROLLBACK
-- at end (nothing persists).
--
--   psql "$BRANCH_DB_URL" -f supabase/tests/0096_stream_subscription_owner_immutable.test.sql
--
-- NOTE ON STYLE: follows the house convention for supabase/tests — a plain
-- transactional psql script with plpgsql `assert` and a pg_temp.become()
-- impersonation helper (see 0044 / 0045 / 0061 / 0080). No pgTAP in this repo.
--
-- The contract under test:
--   A. Account A reconciles a stream subscription (provider, external_ref) -> a
--      subscription row is created owned by A, and A gets an active entitlement.
--   B. TAKEOVER REFUSED — account B replays the SAME (provider, external_ref).
--      The call RAISES (insufficient_privilege), owner_id STAYS A, and B gets NO
--      entitlement linked to A's subscription. (Before 0096 this silently
--      re-pointed owner_id to B — the DUP-2 cross-account billing-guard defeat.)
--   C. LEGITIMATE RE-SYNC — A re-syncs its own subscription with a new tier; the
--      row stays owned by A and the tier updates in place (no takeover regression
--      broke the happy path).

begin;

create or replace function pg_temp.become(p uuid) returns void
language sql as $$
    select set_config('request.jwt.claim.sub', p::text, true);
    select set_config('request.jwt.claims', json_build_object('sub', p::text)::text, true);
$$;

do $$
declare
    v_a         uuid := gen_random_uuid();   -- legitimate subscription owner
    v_b         uuid := gen_random_uuid();   -- attacker replaying the same ref
    v_ref       text := 'storekit-txn-DUP2-shared';
    v_owner     uuid;
    v_tier      text;
    v_sub_id_a  uuid;
    v_ent_count int;
    v_raised    boolean;
    v_errcode   text;
begin
    -- ---- Seed two principals ----
    insert into auth.users (id, email) values
        (v_a, 'dup2-a@test.local'),
        (v_b, 'dup2-b@test.local');

    perform pg_temp.become(v_a); perform public.create_account('dup2-a@test.local');
    perform pg_temp.become(v_b); perform public.create_account('dup2-b@test.local');

    -- ================================================================
    -- A. A reconciles its stream subscription.
    -- ================================================================
    perform pg_temp.become(v_a);
    perform public.sync_stream_subscription(
        'apple_iap'::public.subscription_provider,
        v_ref,
        'stream_monthly',
        now() + interval '30 days',
        null
    );

    select owner_id, id into v_owner, v_sub_id_a
      from public.subscription
     where provider = 'apple_iap' and external_ref = v_ref;

    assert v_owner = v_a,
        format('A: expected new subscription owned by A, got %s', v_owner);

    select count(*) into v_ent_count
      from public.stream_entitlement
     where account_id = v_a and status = 'active' and subscription_id = v_sub_id_a;
    assert v_ent_count = 1,
        format('A: expected A to hold one active entitlement linked to its sub, got %s', v_ent_count);

    -- ================================================================
    -- B. B replays the SAME (provider, external_ref) -> MUST be refused.
    -- ================================================================
    perform pg_temp.become(v_b);
    v_raised := false;
    begin
        perform public.sync_stream_subscription(
            'apple_iap'::public.subscription_provider,
            v_ref,
            'stream_monthly',
            now() + interval '30 days',
            null
        );
    exception when others then
        v_raised  := true;
        v_errcode := sqlstate;
    end;

    assert v_raised,
        'B: takeover attempt did NOT raise — sync_stream_subscription silently accepted a cross-account replay (DUP-2 regression)';
    assert v_errcode = '42501',
        format('B: expected insufficient_privilege (42501) on takeover refusal, got sqlstate %s', v_errcode);

    -- owner_id must be UNCHANGED — still A.
    select owner_id into v_owner
      from public.subscription
     where provider = 'apple_iap' and external_ref = v_ref;
    assert v_owner = v_a,
        format('B: owner_id was re-pointed away from A to %s — TAKEOVER SUCCEEDED (DUP-2)', v_owner);

    -- B must NOT have gained an entitlement linked to A's subscription.
    select count(*) into v_ent_count
      from public.stream_entitlement
     where account_id = v_b and subscription_id = v_sub_id_a;
    assert v_ent_count = 0,
        format('B: attacker gained %s entitlement(s) linked to A''s subscription', v_ent_count);

    -- ================================================================
    -- C. A's own legitimate re-sync still updates its row in place.
    -- ================================================================
    perform pg_temp.become(v_a);
    perform public.sync_stream_subscription(
        'apple_iap'::public.subscription_provider,
        v_ref,
        'stream_annual',                       -- new tier
        now() + interval '365 days',
        null
    );

    select owner_id, tier into v_owner, v_tier
      from public.subscription
     where provider = 'apple_iap' and external_ref = v_ref;
    assert v_owner = v_a,
        format('C: re-sync changed ownership away from A to %s', v_owner);
    assert v_tier = 'stream_annual',
        format('C: re-sync did not update tier in place, got %s', v_tier);

    raise notice 'DUP-2 stream-subscription owner-immutability: ALL ASSERTIONS PASSED';
end;
$$;

rollback;
