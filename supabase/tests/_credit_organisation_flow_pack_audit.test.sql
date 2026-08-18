-- _credit_organisation_flow_pack_audit.test.sql
--
-- No ordinal: this change is a canonical-function edit only (ADR-0050) — it adds
-- a second audit append to an existing function body and touches no table,
-- column, index or policy — so there is no migration and no ordinal to match.
-- Follows the precedent of _list_my_organisations.test.sql and
-- _stream_blob_deliverable_to_recipient_principal.test.sql.
--
-- THE DEFECT THIS PINS DOWN.
--
-- credit_organisation_flow_pack has always audited every Flow top-up. It called
-- public._audit_append with click_id = NULL, because a pack belongs to an
-- ORGANISATION and there is no Click it happened in. The sole reader of
-- audit_log is fetch_audit_log, which filters `where a.click_id = p_click_id`
-- under a Click-admin gate, and NULL is never equal to anything — so those rows
-- were written and then unreachable by every client, permanently. It was the one
-- monetary event missing from the twelve actions an Organisation admin can see
-- through list_organisation_audit_log.
--
-- HOW "IT WAS NOT READABLE BEFORE" IS ASSERTED HERE, deliberately as SHAPE
-- rather than as a replay of the bug. Case C does not assert that the old code
-- was broken; it asserts the two structural facts that MADE it unreadable and
-- that both still hold: the general row is still written with a NULL click_id,
-- and fetch_audit_log — an equality filter on click_id — cannot return it for a
-- Click the same admin genuinely administers. If either fact ever changed, this
-- case would fail and the reason for the new append would need restating. A test
-- that instead deleted the fix and re-ran it would prove nothing durable.
--
-- AMENDED BY A41 (2026-08-15). There is ONE audit log now: 0133 merged
-- organisation_audit_log into public.audit_log and dropped it, so every read below
-- moved to audit_log with an `audience = 'organisation'` predicate — the same
-- predicate list_organisation_flow_topups and list_organisation_audit_log apply,
-- so these assertions still describe what the console actually receives.
--
-- Case A's count is worth more after the merge than before it. This function used
-- to write the SAME action string to both tables; with one table, a surviving
-- second write is not a duplicate in a log nobody reads, it is every Flow top-up
-- listed twice on the school's Licences page. `= 1` is that guard.
--
-- Contract under test:
--   A. An operator credit (service role, no auth.uid()) writes EXACTLY ONE audit
--      row at audience organisation: action organisation.flow_pack_credited,
--      detail carrying gb / expires_at / balance_gb, invoice_number NULL.
--   B. A Seat-Admin reads that row through list_organisation_audit_log; a
--      stranger reads nothing.
--   C. That row carries click_id NULL and an organisation_id, and is unreachable
--      through fetch_audit_log for a Click the same admin administers — which
--      since A41 is fetch_audit_log's stated gate rather than an accident of a
--      null comparison.
--   D. NULL ACTOR. The operator row carries actor_id = NULL, and a NULL actor
--      does not filter the row out of the admin's read.
--   E. A credit made by a signed-in principal stamps that principal as actor, so
--      the NULL in D is the service-role case and not the only case.
--   F. balance_gb is the SETTLED balance, not the purchase: a second credit
--      inside the same month reports live + bought, which is what makes the
--      "receipt says 20, gauge moved 10" conversation answerable from the log.
--   G. Price is derivable and is not stored: detail carries gb and nothing
--      resembling a price, because pack pricing is flat R0.50/GB with no volume
--      discount (ADR-0042 section 2.6).
--   H. The ACL is unchanged by this edit. credit_organisation_flow_pack stays
--      granted to nobody, and the two audit helpers stay internal. Restated here
--      because this file edits a granted-to-nobody function and 0018 is this
--      repo's scar for an ACL that quietly widened and stayed wide. A41 moved
--      _audit_append's signature underneath this case -- three arguments added, the
--      old five retired -- so it now asks about the eight-argument one AND asserts
--      that the five-argument one has stayed dropped, which is the thing 0133
--      section 7 says must never come back.

begin;

create or replace function pg_temp.become(p uuid) returns void
language sql as $$
    select set_config('request.jwt.claim.sub', p::text, true);
    select set_config('request.jwt.claims', json_build_object('sub', p::text)::text, true);
$$;

-- The service role has no auth.uid(). Blanking both claims is how every other
-- test in this suite reaches that state (0104 case D, 0091).
create or replace function pg_temp.become_operator() returns void
language sql as $$
    select set_config('request.jwt.claim.sub', '', true);
    select set_config('request.jwt.claims', '', true);
$$;

do $$
declare
    v_admin    uuid := gen_random_uuid();
    v_stranger uuid := gen_random_uuid();
    v_org      uuid;
    v_click    uuid;
    v_expiry   timestamptz := date_trunc('second', now() + interval '365 days');
    v_n        int;
    v_row      record;
    v_actor    uuid;
    v_detail   jsonb;
begin
    insert into auth.users (id, email, email_confirmed_at) values
        (v_admin,    'flowaudit-admin@test.local',    now()),
        (v_stranger, 'flowaudit-stranger@test.local', now());
    perform pg_temp.become(v_admin);    perform public.create_account('flowaudit-admin@test.local');
    perform pg_temp.become(v_stranger); perform public.create_account('flowaudit-stranger@test.local');

    perform pg_temp.become(v_admin);
    v_org := public.create_organisation('Flow Audit School', 'billing@flowaudit.test');
    -- A Click the SAME account genuinely administers. Case C needs a p_click_id
    -- that passes fetch_audit_log's is_admin gate, so that the empty result is
    -- attributable to the click_id filter and not to the gate refusing the call.
    v_click := public.create_click(encode('sealed-flowaudit'::bytea, 'base64'), 'school');
    assert public.is_admin(v_click), 'precondition: creator should administer the Click';

    -- =====================================================================
    -- A. THE OPERATOR CREDIT.
    -- =====================================================================
    perform pg_temp.become_operator();
    assert auth.uid() is null, 'precondition: operator context should have no auth.uid()';

    perform public.credit_organisation_flow_pack(v_org, 100, v_expiry);

    -- A41: one audit log, and EXACTLY ONE ROW is the assertion that matters most here.
    -- This used to write the same action string to two tables. Merged into one table, a
    -- surviving second write would show up as 2 -- and list_organisation_flow_topups would
    -- report every purchase twice. This count is that guard.
    select count(*) into v_n
      from public.audit_log a
     where a.organisation_id = v_org
       and a.audience = 'organisation'
       and a.action = 'organisation.flow_pack_credited';
    assert v_n = 1,
        'A: expected exactly one organisation.flow_pack_credited row, got ' || v_n;

    select a.* into v_row
      from public.audit_log a
     where a.organisation_id = v_org
       and a.audience = 'organisation'
       and a.action = 'organisation.flow_pack_credited';

    assert (v_row.detail->>'gb')::numeric = 100,
        'A: detail.gb wrong: ' || coalesce(v_row.detail->>'gb', '<null>');
    assert (v_row.detail->>'expires_at')::timestamptz = v_expiry,
        'A: detail.expires_at wrong: ' || coalesce(v_row.detail->>'expires_at', '<null>');
    assert (v_row.detail->>'balance_gb')::numeric = 100,
        'A: detail.balance_gb wrong on a first credit: ' || coalesce(v_row.detail->>'balance_gb', '<null>');
    -- Append-only with no updater, so an invoice that does not exist yet must be
    -- absent rather than a placeholder that nothing can ever replace.
    assert v_row.invoice_number is null,
        'A: invoice_number should be null before a payment rail exists, got ' || v_row.invoice_number;

    -- =====================================================================
    -- D. NULL ACTOR — the operator case, and the row survives it.
    -- =====================================================================
    assert v_row.actor_id is null,
        'D: an operator credit should carry a null actor, got ' || v_row.actor_id::text;

    -- =====================================================================
    -- B. THE ADMIN CAN READ IT. THE STRANGER CANNOT.
    -- =====================================================================
    perform pg_temp.become(v_admin);
    select count(*) into v_n
      from public.list_organisation_audit_log(v_org) r
     where r.action = 'organisation.flow_pack_credited';
    assert v_n = 1,
        'B: an Organisation admin could not read the pack credit, got ' || v_n;

    -- The null actor must not filter the row out of the read. Asserted through
    -- the RPC rather than the table, because the RPC is the only client door.
    select r.actor_id, r.detail into v_actor, v_detail
      from public.list_organisation_audit_log(v_org) r
     where r.action = 'organisation.flow_pack_credited';
    assert v_actor is null,
        'D: list_organisation_audit_log should return the null actor verbatim';
    assert (v_detail->>'gb')::numeric = 100,
        'B: the read did not carry the detail through';

    perform pg_temp.become(v_stranger);
    select count(*) into v_n from public.list_organisation_audit_log(v_org);
    assert v_n = 0, 'B: a stranger saw Organisation audit rows, got ' || v_n;

    -- =====================================================================
    -- C. THE ROW IS UNREACHABLE FROM THE CLICK SIDE, AND SINCE A41 THAT IS A RULE
    --    RATHER THAN AN ACCIDENT.
    --
    --    This block used to prove that the "general" audit_log row was unreachable
    --    because click_id was NULL and fetch_audit_log filters on equality -- true,
    --    but only ever true by luck. There is one log now (0133), so the same row is
    --    the Organisation's row, and fetch_audit_log states its gate: audience =
    --    'click' AND organisation_id IS NULL. The assertions below are unchanged and
    --    still pass, which is the point -- the merge did not open a door.
    --
    --    Proved against a Click this caller really does administer, so an empty
    --    answer is the filter and not the gate.
    -- =====================================================================
    perform pg_temp.become(v_admin);

    select count(*) into v_n
      from public.audit_log a
     where a.action = 'organisation.flow_pack_credited'
       and a.target_id = v_org
       and a.click_id is null;
    assert v_n = 1,
        'C: the audit_log row should be written with a null click_id, got ' || v_n;

    assert not exists (
        select 1 from public.audit_log a
         where a.action = 'organisation.flow_pack_credited'
           and a.target_id = v_org
           and a.click_id is not null),
        'C: a pack credit wrote a row against some Click; it belongs to no Click';

    -- A41: and the gate is now STATED. A Click admin must not reach an Organisation row
    -- even if one were ever written carrying both ids, so fetch_audit_log requires
    -- organisation_id IS NULL as well as the audience. Assert the credit's row really
    -- does carry the organisation_id that predicate turns on -- otherwise the zero at the
    -- end of this section would be passing for the old accidental reason.
    select count(*) into v_n
      from public.audit_log a
     where a.action = 'organisation.flow_pack_credited'
       and a.organisation_id = v_org
       and a.audience = 'organisation';
    assert v_n = 1,
        'C: the credit row does not carry its organisation_id, so fetch_audit_log''s explicit '
        || 'organisation_id IS NULL gate is not the thing excluding it, got ' || v_n;

    -- A CONTROL ROW ON THE CLICK, planted through audit_log's single writer (the
    -- same helper the credit uses), so the zero below is demonstrably the
    -- click_id filter rejecting a NULL and not an empty table or a refused call.
    -- create_click writes no audit row of its own, so without this there would be
    -- nothing on the Click to contrast against.
    perform public._audit_append(v_click, 'test.control', 'click', v_click, '{}'::jsonb);

    select count(*) into v_n from public.fetch_audit_log(v_click) f
     where f.action = 'test.control';
    assert v_n = 1,
        'C: precondition — fetch_audit_log should return this Click''s own row to its admin, got ' || v_n;

    select count(*) into v_n
      from public.fetch_audit_log(v_click) f
     where f.action = 'organisation.flow_pack_credited';
    assert v_n = 0,
        'C: fetch_audit_log returned a null-click_id row, which its equality filter cannot match';

    -- =====================================================================
    -- E. A SIGNED-IN PRINCIPAL IS STAMPED.
    --    Same organisation, second credit, still as the admin.
    -- =====================================================================
    perform public.credit_organisation_flow_pack(v_org, 20, v_expiry);

    select count(*) into v_n
      from public.audit_log a
     where a.organisation_id = v_org
       and a.audience = 'organisation'
       and a.action = 'organisation.flow_pack_credited';
    assert v_n = 2, 'E: the second credit did not append its own row, got ' || v_n;

    -- PICKED BY SIZE, NOT BY ORDER, and that is not fussiness. Both credits land
    -- in THIS transaction, so created_at is the identical transaction timestamp
    -- on both rows and `order by created_at desc, id desc` tie-breaks on a random
    -- uuid — it would return either row about half the time. In production each
    -- credit is its own transaction and the ordering is real; inside a test it is
    -- a coin toss, so the second credit is identified by the 20 GB it bought.
    select a.actor_id, a.detail into v_actor, v_detail
      from public.audit_log a
     where a.organisation_id = v_org
       and a.audience = 'organisation'
       and a.action = 'organisation.flow_pack_credited'
       and (a.detail->>'gb')::numeric = 20;
    assert v_actor = v_admin,
        'E: a credit by a signed-in principal should stamp them as actor, got ' || coalesce(v_actor::text, '<null>');

    -- =====================================================================
    -- F. balance_gb IS THE SETTLED BALANCE, NOT THE PURCHASE.
    --    Nothing has been published, so the first 100 GB is still live and a
    --    20 GB top-up in the same month reports 120.
    -- =====================================================================
    assert (v_detail->>'gb')::numeric = 20,
        'F: the second row should record what was BOUGHT (20), got ' || coalesce(v_detail->>'gb', '<null>');
    assert (v_detail->>'balance_gb')::numeric = 120,
        'F: balance_gb should be live + bought (120), got ' || coalesce(v_detail->>'balance_gb', '<null>');
    assert (v_detail->>'balance_gb')::numeric
             = (select p.balance_gb from public.organisation_flow_pack p where p.organisation_id = v_org),
        'F: the audited balance does not match the pack row it was read off';

    -- =====================================================================
    -- G. PRICE IS DERIVABLE AND IS NOT STORED (ADR-0042 section 2.6).
    -- =====================================================================
    assert (v_detail->>'gb')::numeric * 0.50 = 10.00,
        'G: Paid should be exactly gb x 0.50';
    assert not (v_detail ? 'price'), 'G: detail stored a price';
    assert not (v_detail ? 'amount'), 'G: detail stored an amount';
    assert not (v_detail ? 'rand'), 'G: detail stored a currency figure';
    -- No person in the row, so ADR-0057 erasure has nothing to reach.
    assert v_detail::text not like '%@%',
        'G: detail looks like it carries an address: ' || v_detail::text;

    -- =====================================================================
    -- H. THE ACL DID NOT MOVE.
    -- =====================================================================
    assert not has_function_privilege('authenticated',
        'public.credit_organisation_flow_pack(uuid, numeric, timestamptz)', 'EXECUTE'),
        'H: authenticated can execute credit_organisation_flow_pack';
    assert not has_function_privilege('anon',
        'public.credit_organisation_flow_pack(uuid, numeric, timestamptz)', 'EXECUTE'),
        'H: anon can execute credit_organisation_flow_pack';
    -- Still asserted although A41 retired this one to a raising stub: the stub is kept
    -- deliberately (see its canonical file) and a retired function that clients could call
    -- would be a widened ACL on a name nobody is watching. That it RAISES is 0133's test.
    assert not has_function_privilege('authenticated',
        'public._organisation_audit_append(uuid, text, jsonb, text)', 'EXECUTE'),
        'H: authenticated can execute _organisation_audit_append';
    assert not has_function_privilege('anon',
        'public._organisation_audit_append(uuid, text, jsonb, text)', 'EXECUTE'),
        'H: anon can execute _organisation_audit_append';

    -- A41 GAVE _audit_append THREE MORE ARGUMENTS (audience, organisation_id,
    -- invoice_number) AND RETIRED THE OLD FIVE. The ACL question below is the same one
    -- this case has always asked; only the signature it has to be asked about moved.
    -- Spelled with the old five, has_function_privilege does not return false -- it
    -- RAISES, on a function name it cannot resolve, which is how this line turned red.
    assert not has_function_privilege('authenticated',
        'public._audit_append(uuid, text, text, uuid, jsonb, public.audit_audience, uuid, text)',
        'EXECUTE'),
        'H: authenticated can execute _audit_append';

    -- AND THE FIVE-ARGUMENT SIGNATURE MUST STAY GONE. This is a correctness guard, not
    -- tidiness, and migration 0133 section 7 is where the reasoning lives: `create or
    -- replace` cannot change an argument list, it creates a SECOND function. So if that
    -- drop is ever lost -- a replay from an older chain, a well-meaning restore of 0011's
    -- definition -- the old body is back ALONGSIDE the current one and every five-argument
    -- call site breaks. 0133 predicts it breaks by the old function winning overload
    -- resolution (an exact arity match beats one reached through defaults) and inserting no
    -- audience into a NOT NULL column with no default. Resurrected on a rig, it breaks
    -- EARLIER than that: case C's control-row call above passes untyped literals, both
    -- candidates match, and Postgres refuses it as `_audit_append(...) is not unique`
    -- before any row is written. Either way the suite is right to stop, and this assertion
    -- is what says WHY rather than leaving a reader to work it out from an overload error.
    assert to_regprocedure('public._audit_append(uuid, text, text, uuid, jsonb)') is null,
        'H: the retired five-argument _audit_append is back. Every five-argument call site '
        || 'now either resolves to it and inserts without an audience, which audit_log '
        || 'refuses, or stops resolving at all. See migration 0133 section 7.';

    -- The reader stays granted, or the fix reaches nobody.
    assert has_function_privilege('authenticated',
        'public.list_organisation_audit_log(uuid)', 'EXECUTE'),
        'H: authenticated lost EXECUTE on list_organisation_audit_log';
    assert not has_function_privilege('anon',
        'public.list_organisation_audit_log(uuid)', 'EXECUTE'),
        'H: anon can execute list_organisation_audit_log';
end;
$$;

rollback;
