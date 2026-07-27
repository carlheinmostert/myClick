-- 0101_membership_activation_only_by_admit_member.test.sql
--
-- Transactional contract test for the two canonical function files that carry the fix:
-- supabase/schema/functions/accept_capture.sql and supabase/schema/functions/set_admin.sql, plus the
-- comment-only decision recorded in supabase/schema/functions/join_click.sql. Migration 0101 itself
-- carries only the two `comment on column` statements that record the decision on the table.
--
-- Run from the REPOSITORY ROOT against a throwaway/local database with migrations applied:
--   psql "$LOCAL_DB_URL" -v ON_ERROR_STOP=1 -f supabase/tests/0101_membership_activation_only_by_admit_member.test.sql
--
-- WHAT IT PINS DOWN
--   (1) admit_member is the SOLE writer of the membership pending -> active edge. accept_capture and
--       set_admin both used to cross it; neither may any more, and CASE I proves admit_member still
--       does everything that edge carries (state, admitted_at, the member-request-approved delivery).
--   (2) accept_capture grants the ROLE and stamps capture_request_state in the SAME statement, so the
--       grant and its provenance can never come apart (0099's rule, applied to the third writer).
--   (3) set_admin writes is_admin onto an ACTIVE membership only, so governance rights cannot ride
--       through a leave-and-rejoin on a dead row.
--   (4) join_click's conflict path is still state-only — the columns 0088 and 0099 decided it must
--       NOT start writing.
--
-- THE ACCEPTANCE BAR IS CASES G AND H. Every other case proves a MECHANISM; G and H prove the
-- CONSEQUENCE — a member re-admitted through either rogue path was served the whole back catalogue
-- published while they were gone, because admitted_at (clause 6 of the delivery gate, migration 0086)
-- still held the window of their ORIGINAL admission. Both carry a CONTROL step that reproduces the
-- old behaviour by direct UPDATE and asserts the leak really lands, so the test proves the harm
-- rather than asserting that a guard exists.
--
-- TEST-RIG CHOICES
--   1. The three canonical function files are \i'd at the top so cases A-J assert the CANONICAL text
--      (ADR-0050: that is what deploy and CI re-apply after the migration chain, so it is what runs).
--      Those files are the ONLY copy of these bodies in the tree — supabase/schema/README.md's rule
--      is that a function change is an edit to its file there, never a restatement in a migration, so
--      migration 0101 carries no function text at all. There is consequently no second copy to diff
--      the canonical one against; every case below exercises the installed body directly.
--   2. ONE FRESH PRINCIPAL PER CASE (0064's rule, re-learned in 0099): capture_request_state
--      accumulating from one case into the next hid two broken cases for three weeks.
--   3. Every case ASSERTS ITS PRECONDITION before exercising the function under test. Both functions
--      here are state-stamped, so a silently no-opped setup step would otherwise produce a green that
--      proves nothing — and accept_capture additionally raises on a missing licence, so a licence
--      fixture that failed to apply would fake CASE A's expected raise for entirely the wrong reason.
--   4. now() is the transaction timestamp and never moves, so every instant in G/H/I is an explicit
--      offset written onto the row, the same construction 0086's test uses.
--
-- No dependency on any other file in supabase/tests. Closing ROLLBACK restores prior state.

begin;

\i supabase/schema/functions/accept_capture.sql
\i supabase/schema/functions/set_admin.sql
\i supabase/schema/functions/join_click.sql

create or replace function pg_temp.become(p uuid) returns void
language sql as $$
    select set_config('request.jwt.claim.sub', p::text, true);
    select set_config('request.jwt.claims', json_build_object('sub', p::text)::text, true);
$$;

-- Seed one fresh member principal and leave it PENDING on the Click: auth.users + account row, a
-- registered push token (deliveries are only enqueued for accounts that have one -- see
-- _enqueue_approval_notification_for_account, which CASE I asserts against), and a join. Leaves the
-- session BECOME'd as the new principal.
create or replace function pg_temp.seed_pending_member(
    p_account_id uuid,
    p_email      text,
    p_token_hex  text,
    p_invite     text
) returns void
language plpgsql as $$
begin
    insert into auth.users (id, email) values (p_account_id, p_email);
    insert into public.account (id, auth_ref) values (p_account_id, p_email);

    perform pg_temp.become(p_account_id);
    perform public.upsert_push_token(p_token_hex, 'sandbox', 'camera.myclick.ios.dev');
    perform public.join_click(p_invite);
end;
$$;

-- A free_personal licence OWNED by the account. _licence_applies_to_click admits it for a
-- family-category Click, which is why the main fixture Click below is 'family': without an applicable
-- licence accept_capture raises on the licence rule, and every accept case would go green for the
-- wrong reason. subscription_id stays NULL because licence_paid_has_subscription requires exactly
-- that for a free_personal seat.
create or replace function pg_temp.grant_free_licence(p_account_id uuid) returns void
language sql as $$
    insert into public.licence (kind, owner_id, assignee_id, subscription_id)
    values ('free_personal', p_account_id, p_account_id, null);
$$;

-- Render a membership as the four columns this migration is about, through ONE renderer so the
-- expected and the actual can never disagree on formatting and report a difference that is not there.
-- NULL when there is no such row, which fails the assert: plpgsql's ASSERT raises on false OR null,
-- so a fixture row that vanished is caught rather than silently compared away.
create or replace function pg_temp.shape_of(p_click uuid, p_account uuid) returns text
language sql as $$
    select '(' || m.state::text
        || ', can_capture=' || m.can_capture::text
        || ', is_admin=' || m.is_admin::text
        || ', ' || m.capture_request_state || ')'
      from public.membership m
     where m.click_id = p_click and m.account_id = p_account;
$$;

create or replace function pg_temp.admitted_of(p_click uuid, p_account uuid) returns timestamptz
language sql as $$
    select m.admitted_at from public.membership m
     where m.click_id = p_click and m.account_id = p_account;
$$;

do $$
declare
    v_admin      uuid := gen_random_uuid();
    -- ONE FRESH PRINCIPAL PER CASE (0064's rule).
    v_member_a   uuid := gen_random_uuid();   -- A: pending + licence, accept_capture must refuse
    v_member_b   uuid := gen_random_uuid();   -- B: active (false,'none') -> (true,'self_granted')
    v_member_c1  uuid := gen_random_uuid();   -- C: active (false,'requested')
    v_member_c2  uuid := gen_random_uuid();   -- C: active (false,'declined')
    v_member_d   uuid := gen_random_uuid();   -- D: active (true,'approved') — must NOT be downgraded
    v_member_e   uuid := gen_random_uuid();   -- E: pending, set_admin must refuse
    v_member_f1  uuid := gen_random_uuid();   -- F: 'left'
    v_member_f2  uuid := gen_random_uuid();   -- F: 'removed'
    v_member_g   uuid := gen_random_uuid();   -- G: the set_admin back-catalogue leak
    v_member_h   uuid := gen_random_uuid();   -- H: the accept_capture back-catalogue leak
    v_member_i   uuid := gen_random_uuid();   -- I: admit_member still does the whole edge
    v_member_j   uuid := gen_random_uuid();   -- J: join_click conflict-path regression guard

    v_click      uuid := gen_random_uuid();   -- FAMILY: free_personal licences apply here
    v_peer       uuid := gen_random_uuid();   -- PEER: CASE J needs the 'all' fresh-join default
    v_gkv        uuid;
    v_blob       uuid := gen_random_uuid();
    v_invite     text;
    v_invite_p   text;

    -- The timeline. now() is the transaction timestamp and never moves, so every instant is an
    -- explicit offset written onto the row (0086's construction).
    v_t1         timestamptz := now() - interval '7 days';   -- the ORIGINAL admission window
    v_t_pub      timestamptz := now() - interval '5 days';   -- the blob published while they were out

    v_raised     boolean;
    v_msg        text;
    v_shape      text;
    v_admitted   timestamptz;
    v_prev       timestamptz;
    v_deliver    boolean;
    v_count      integer;
    v_scope      public.receive_scope;
begin
    -- ---------------------------------------------------------------
    -- Fixture: a FAMILY Click (so free_personal licences apply to it) and a PEER Click (so CASE J's
    -- fresh-join receive_scope default is 'all' and a re-join that reset it would be visible), both
    -- with the same admin. The admin memberships go in by direct insert, as 0099's and 0086's
    -- fixtures do — create_click is not under test here and would drag its own licence rules in.
    -- ---------------------------------------------------------------
    insert into auth.users (id, email) values (v_admin, 'act-admin@test.local');
    insert into public.account (id, auth_ref) values (v_admin, 'act-admin@test.local');

    insert into public.click (id, name, category) values
        (v_click, 'Activation Click', 'family'),
        (v_peer,  'Activation Peer',  'peer');

    insert into public.membership (account_id, click_id, can_capture, is_admin, state, receive_scope, admitted_at)
    values (v_admin, v_click, true, true, 'active', 'all', v_t1),
           (v_admin, v_peer,  true, true, 'active', 'all', v_t1);

    insert into public.group_key_version (click_id, version) values (v_click, 1)
    returning id into v_gkv;

    perform pg_temp.become(v_admin);
    perform public.upsert_push_token('00aa11bb22cc', 'sandbox', 'camera.myclick.ios.dev');
    -- One invite per Click serves every case: invite.max_uses is NULL (unlimited) and each case joins
    -- under a DIFFERENT account, so membership is minted fresh per principal.
    v_invite   := public.create_invite(v_click);
    v_invite_p := public.create_invite(v_peer);

    -- ===================================================================
    -- CASE A — accept_capture REFUSES a PENDING member, and writes nothing.
    --
    -- This is the headline. accept_capture used to accept ('pending','active') and write
    -- `state = 'active'` unconditionally, and propose_capture records no durable proposal for it to
    -- verify — so any pending member holding an applicable licence could SELF-ADMIT, with no admin
    -- act, no group-key distribution (ADR-0011 / PROTOCOL.md §6.2), no notification and no
    -- admitted_at stamp.
    -- ===================================================================
    perform pg_temp.seed_pending_member(v_member_a, 'act-member-a@test.local', 'aabb00000001', v_invite);
    perform pg_temp.grant_free_licence(v_member_a);

    -- PRECONDITION 1: the member is genuinely PENDING (join_click mints pending; nothing admitted).
    assert pg_temp.shape_of(v_click, v_member_a) = '(pending, can_capture=false, is_admin=false, none)',
        'CASE A PRECONDITION: expected a fresh PENDING membership, got '
        || coalesce(pg_temp.shape_of(v_click, v_member_a), '<no row>');
    -- PRECONDITION 2: the licence genuinely applies. Without this, accept_capture's licence guard
    -- raises first and CASE A goes green having proved nothing about the admission gate.
    assert public._licence_applies_to_click(v_member_a, v_click),
        'CASE A PRECONDITION: the free_personal licence does not apply to the family Click — the '
        'expected raise would come from the LICENCE guard, not the admission guard, and this case '
        'would prove nothing';

    v_admitted := pg_temp.admitted_of(v_click, v_member_a);

    perform pg_temp.become(v_member_a);
    v_raised := false;
    begin
        perform public.accept_capture(v_click);
    exception when others then
        v_raised := true; v_msg := sqlerrm;
    end;
    assert v_raised,
        'CASE A FAILED: accept_capture did NOT raise for a PENDING member holding a valid licence — '
        'it is a self-admission path, bypassing admit_member''s admin gate, the group-key '
        'distribution (ADR-0011 / PROTOCOL.md §6.2) and the admitted_at join window';
    assert v_msg like '%not an active member%',
        'CASE A FAILED: accept_capture raised, but not with the not-an-active-member refusal; got: '
        || coalesce(v_msg, '<null>');
    assert pg_temp.shape_of(v_click, v_member_a) = '(pending, can_capture=false, is_admin=false, none)',
        'CASE A FAILED: a refused accept_capture wrote something; row is now '
        || coalesce(pg_temp.shape_of(v_click, v_member_a), '<no row>');
    assert pg_temp.admitted_of(v_click, v_member_a) = v_admitted,
        'CASE A FAILED: a refused accept_capture moved admitted_at';

    -- ===================================================================
    -- CASE B — accept_capture on an ACTIVE member grants the role AND stamps it, in one statement,
    -- and touches neither state nor the join window.
    -- ===================================================================
    perform pg_temp.seed_pending_member(v_member_b, 'act-member-b@test.local', 'aabb00000002', v_invite);
    perform pg_temp.grant_free_licence(v_member_b);
    perform pg_temp.become(v_admin);
    perform public.admit_member(v_click, v_member_b);

    assert pg_temp.shape_of(v_click, v_member_b) = '(active, can_capture=false, is_admin=false, none)',
        'CASE B PRECONDITION: expected an admitted member with no grant and no stamp, got '
        || coalesce(pg_temp.shape_of(v_click, v_member_b), '<no row>');
    v_admitted := pg_temp.admitted_of(v_click, v_member_b);

    perform pg_temp.become(v_member_b);
    perform public.accept_capture(v_click);

    assert pg_temp.shape_of(v_click, v_member_b) = '(active, can_capture=true, is_admin=false, self_granted)',
        'CASE B FAILED: expected (active, can_capture=true, self_granted) — the grant and its '
        'provenance stamp must land in the SAME statement (0099''s rule, applied to accept_capture as '
        'the third writer) — got ' || coalesce(pg_temp.shape_of(v_click, v_member_b), '<no row>');
    assert pg_temp.admitted_of(v_click, v_member_b) = v_admitted,
        'CASE B FAILED: accept_capture moved admitted_at — it must not start stamping the join '
        'window either; admit_member owns that edge';

    -- ===================================================================
    -- CASE C — the LYING STAMPS are cleared with the grant, and the admin''s queue empties with them.
    --
    -- Before 0101 accept_capture wrote no stamp at all, so it produced (true,'requested') — a
    -- phantom entry in the admin''s approval queue for a request that has ALREADY been satisfied —
    -- or (true,'declined'), a grant sitting next to a refusal. Both stamps are acquired through the
    -- REAL RPC path, so the shapes under test are the ones the surface actually produces.
    -- ===================================================================
    perform pg_temp.seed_pending_member(v_member_c1, 'act-member-c1@test.local', 'aabb00000003', v_invite);
    perform pg_temp.grant_free_licence(v_member_c1);
    perform pg_temp.become(v_admin);
    perform public.admit_member(v_click, v_member_c1);
    perform pg_temp.become(v_member_c1);
    perform public.request_capture(v_click);

    assert pg_temp.shape_of(v_click, v_member_c1) = '(active, can_capture=false, is_admin=false, requested)',
        'CASE C PRECONDITION: request_capture silently no-opped; got '
        || coalesce(pg_temp.shape_of(v_click, v_member_c1), '<no row>');

    perform public.accept_capture(v_click);
    assert pg_temp.shape_of(v_click, v_member_c1) = '(active, can_capture=true, is_admin=false, self_granted)',
        'CASE C FAILED: an outstanding request left standing beside a fresh grant; got '
        || coalesce(pg_temp.shape_of(v_click, v_member_c1), '<no row>');

    -- THE SYMPTOM, read through the admin''s REAL query rather than off the column: a request that
    -- has been satisfied must not still be in the queue inviting a second grant.
    perform pg_temp.become(v_admin);
    select count(*) into v_count
      from public.list_pending_capture_requests(v_click) r
     where r.account_id = v_member_c1;
    assert v_count = 0,
        'CASE C FAILED: list_pending_capture_requests still returns the member whose request '
        'accept_capture just satisfied — the admin is being invited to grant a biometric-processing '
        'role on the strength of an ask that no longer exists';

    -- The 'declined' half: an admin said no, the member accepted anyway through the billing overlay.
    perform pg_temp.seed_pending_member(v_member_c2, 'act-member-c2@test.local', 'aabb00000004', v_invite);
    perform pg_temp.grant_free_licence(v_member_c2);
    perform pg_temp.become(v_admin);
    perform public.admit_member(v_click, v_member_c2);
    perform pg_temp.become(v_member_c2);
    perform public.request_capture(v_click);
    perform pg_temp.become(v_admin);
    perform public.decline_capture(v_click, v_member_c2);

    assert pg_temp.shape_of(v_click, v_member_c2) = '(active, can_capture=false, is_admin=false, declined)',
        'CASE C PRECONDITION: decline_capture silently no-opped; got '
        || coalesce(pg_temp.shape_of(v_click, v_member_c2), '<no row>');

    perform pg_temp.become(v_member_c2);
    perform public.accept_capture(v_click);
    assert pg_temp.shape_of(v_click, v_member_c2) = '(active, can_capture=true, is_admin=false, self_granted)',
        'CASE C FAILED: a grant left sitting next to an admin''s refusal; got '
        || coalesce(pg_temp.shape_of(v_click, v_member_c2), '<no row>');

    -- ===================================================================
    -- CASE D — GUARD, not a regression: an existing 'approved' provenance is never downgraded.
    --
    -- This is what the `and can_capture = false` row predicate buys, exactly as it does in
    -- self_grant_capture (0083). A member who already holds a peer-reviewed grant calling
    -- accept_capture must be a NO-OP; rewriting the stamp to 'self_granted' would falsify the record
    -- of an admin decision that genuinely happened.
    -- ===================================================================
    perform pg_temp.seed_pending_member(v_member_d, 'act-member-d@test.local', 'aabb00000005', v_invite);
    perform pg_temp.grant_free_licence(v_member_d);
    perform pg_temp.become(v_admin);
    perform public.admit_member(v_click, v_member_d);
    perform pg_temp.become(v_member_d);
    perform public.request_capture(v_click);
    perform pg_temp.become(v_admin);
    perform public.approve_capture(v_click, v_member_d);

    assert pg_temp.shape_of(v_click, v_member_d) = '(active, can_capture=true, is_admin=false, approved)',
        'CASE D PRECONDITION: expected a genuine peer-reviewed grant, got '
        || coalesce(pg_temp.shape_of(v_click, v_member_d), '<no row>');

    perform pg_temp.become(v_member_d);
    perform public.accept_capture(v_click);
    assert pg_temp.shape_of(v_click, v_member_d) = '(active, can_capture=true, is_admin=false, approved)',
        'CASE D FAILED: accept_capture downgraded an ADMIN-APPROVED provenance to self_granted — the '
        '`and can_capture = false` predicate is what stops it, and it is gone';

    -- ===================================================================
    -- CASE E — set_admin REFUSES a PENDING member, and writes nothing.
    --
    -- 0007 documented set_admin as "also serves as the admit path"; 0017 made admit_member THE
    -- admission and never removed the fossil. Promoting a pending member activated them without the
    -- group key, without the notification and without the join-window stamp.
    -- ===================================================================
    perform pg_temp.seed_pending_member(v_member_e, 'act-member-e@test.local', 'aabb00000006', v_invite);
    v_admitted := pg_temp.admitted_of(v_click, v_member_e);

    perform pg_temp.become(v_admin);
    v_raised := false;
    begin
        perform public.set_admin(v_click, v_member_e, true);
    exception when others then
        v_raised := true; v_msg := sqlerrm;
    end;
    assert v_raised,
        'CASE E FAILED: set_admin did NOT raise for a PENDING member — it is still an admission path';
    assert v_msg like '%not an active member%',
        'CASE E FAILED: set_admin raised, but not with the not-an-active-member refusal; got: '
        || coalesce(v_msg, '<null>');
    assert pg_temp.shape_of(v_click, v_member_e) = '(pending, can_capture=false, is_admin=false, none)',
        'CASE E FAILED: a refused set_admin wrote something; row is now '
        || coalesce(pg_temp.shape_of(v_click, v_member_e), '<no row>');
    assert pg_temp.admitted_of(v_click, v_member_e) = v_admitted,
        'CASE E FAILED: a refused set_admin moved admitted_at';

    -- ===================================================================
    -- CASE F — set_admin REFUSES a DEAD membership ('left' and 'removed') and writes nothing.
    --
    -- The UPDATE had NO state filter at all. is_admin() requires state = 'active', so the flag was
    -- inert where it stood — but join_click revives 'left' -> 'pending' writing state ONLY, so the
    -- member came back already carrying governance rights nobody re-granted.
    -- ===================================================================
    perform pg_temp.seed_pending_member(v_member_f1, 'act-member-f1@test.local', 'aabb00000007', v_invite);
    perform pg_temp.become(v_admin);
    perform public.admit_member(v_click, v_member_f1);
    perform pg_temp.become(v_member_f1);
    perform public.leave_click(v_click);
    assert pg_temp.shape_of(v_click, v_member_f1) = '(left, can_capture=false, is_admin=false, none)',
        'CASE F PRECONDITION: leave_click did not produce a clean ''left'' row; got '
        || coalesce(pg_temp.shape_of(v_click, v_member_f1), '<no row>');

    perform pg_temp.become(v_admin);
    v_raised := false;
    begin
        perform public.set_admin(v_click, v_member_f1, true);
    exception when others then
        v_raised := true;
    end;
    assert v_raised,
        'CASE F FAILED: set_admin did not raise for a LEFT membership — `if not found` was satisfied, '
        'which means the UPDATE matched a dead row';
    assert pg_temp.shape_of(v_click, v_member_f1) = '(left, can_capture=false, is_admin=false, none)',
        'CASE F FAILED: set_admin wrote is_admin onto a LEFT membership; row is now '
        || coalesce(pg_temp.shape_of(v_click, v_member_f1), '<no row>');

    perform pg_temp.seed_pending_member(v_member_f2, 'act-member-f2@test.local', 'aabb00000008', v_invite);
    perform pg_temp.become(v_admin);
    perform public.admit_member(v_click, v_member_f2);
    perform public.remove_member(v_click, v_member_f2);
    assert pg_temp.shape_of(v_click, v_member_f2) = '(removed, can_capture=false, is_admin=false, none)',
        'CASE F PRECONDITION: remove_member did not produce a clean ''removed'' row; got '
        || coalesce(pg_temp.shape_of(v_click, v_member_f2), '<no row>');

    v_raised := false;
    begin
        perform public.set_admin(v_click, v_member_f2, true);
    exception when others then
        v_raised := true;
    end;
    assert v_raised,
        'CASE F FAILED: set_admin did not raise for a REMOVED membership';
    assert pg_temp.shape_of(v_click, v_member_f2) = '(removed, can_capture=false, is_admin=false, none)',
        'CASE F FAILED: set_admin wrote is_admin onto a REMOVED membership; row is now '
        || coalesce(pg_temp.shape_of(v_click, v_member_f2), '<no row>');

    -- ===================================================================
    -- CASE G — THE LEAK, END TO END, via set_admin. THIS IS THE ACCEPTANCE BAR.
    --
    -- admit (window T1) -> promoted to admin -> leaves -> the Click publishes blob B at T2 > T1 ->
    -- re-joins ('pending', admitted_at STILL T1) -> an admin promotes them again. Under the old body
    -- that promotion ACTIVATED them on the original window, and clause 6 of the delivery gate
    -- (migration 0086) then served them B and everything else published while they were gone.
    --
    -- The CONTROL step below reproduces exactly what the old code did — a state-only flip to 'active'
    -- — and asserts the leak really lands. Without it this case would only prove that a guard exists,
    -- not that removing it causes harm.
    -- ===================================================================
    perform pg_temp.seed_pending_member(v_member_g, 'act-member-g@test.local', 'aabb00000009', v_invite);
    perform pg_temp.become(v_admin);
    perform public.admit_member(v_click, v_member_g);
    -- Pin the ORIGINAL admission window and the scope (now() never moves inside a transaction).
    update public.membership set admitted_at = v_t1, receive_scope = 'all'
     where click_id = v_click and account_id = v_member_g;
    -- Promoting an ACTIVE member is unchanged behaviour and must still work.
    perform public.set_admin(v_click, v_member_g, true);
    assert pg_temp.shape_of(v_click, v_member_g) = '(active, can_capture=false, is_admin=true, none)',
        'CASE G PRECONDITION: set_admin no longer promotes an ACTIVE member — the fix went too far; got '
        || coalesce(pg_temp.shape_of(v_click, v_member_g), '<no row>');

    perform pg_temp.become(v_member_g);
    perform public.leave_click(v_click);

    -- The Click publishes while they are gone. Inserted directly with a controlled uploaded_at
    -- (0086's idiom); uploaded_by is the ADMIN, so the own-blob exemption in clause 6 cannot apply.
    insert into public.stream_blob (
        id, click_id, group_key_version_id, uploaded_by, uploaded_at, expires_at,
        storage_path, wrapped_blob_key, face_regions_ciphertext,
        consent_epoch, version, state, size_bytes
    ) values (
        v_blob, v_click, v_gkv, v_admin, v_t_pub, now() + interval '30 days',
        'stream/test/activation.bin', '\x00'::bytea, '\x00'::bytea,
        0, 0, 'live', 1024
    );

    perform pg_temp.become(v_member_g);
    perform public.join_click(v_invite);
    assert pg_temp.shape_of(v_click, v_member_g) = '(pending, can_capture=false, is_admin=false, none)',
        'CASE G PRECONDITION: the re-join did not return a clean PENDING row; got '
        || coalesce(pg_temp.shape_of(v_click, v_member_g), '<no row>');
    assert pg_temp.admitted_of(v_click, v_member_g) = v_t1,
        'CASE G PRECONDITION: the re-join moved admitted_at — join_click''s conflict path is supposed '
        'to write state and nothing else, and the STALE window is the whole premise of this case';
    assert v_t1 < v_t_pub,
        'CASE G PRECONDITION: the fixture timeline is wrong — the original window must predate the '
        'publish or there is no back catalogue to leak';

    -- CONTROL: what the OLD set_admin did, reproduced by hand. Proves the harm is real.
    update public.membership set state = 'active'
     where click_id = v_click and account_id = v_member_g;
    select public._stream_blob_deliverable_to(v_member_g, v_blob) into v_deliver;
    assert v_deliver,
        'CASE G CONTROL FAILED: activating this membership on its STALE window did NOT deliver the '
        'back catalogue — the fixture no longer reproduces the leak, so the case below proves nothing';
    update public.membership set state = 'pending'
     where click_id = v_click and account_id = v_member_g;

    -- THE FIX: the promotion now refuses, so the member cannot be activated on the stale window.
    perform pg_temp.become(v_admin);
    v_raised := false;
    begin
        perform public.set_admin(v_click, v_member_g, true);
    exception when others then
        v_raised := true;
    end;
    assert v_raised,
        'CASE G FAILED: set_admin activated a re-joining member on the join window of their ORIGINAL '
        'admission — every photo published while they were gone is now deliverable to them';
    assert pg_temp.shape_of(v_click, v_member_g) = '(pending, can_capture=false, is_admin=false, none)',
        'CASE G FAILED: the refused promotion still wrote something; row is now '
        || coalesce(pg_temp.shape_of(v_click, v_member_g), '<no row>');

    -- THE CORRECT PATH re-stamps the window, and the back catalogue stays closed.
    perform public.admit_member(v_click, v_member_g);
    assert pg_temp.admitted_of(v_click, v_member_g) > v_t_pub,
        'CASE G FAILED: admit_member did not re-stamp the join window on the re-admission';
    select public._stream_blob_deliverable_to(v_member_g, v_blob) into v_deliver;
    assert not v_deliver,
        'CASE G FAILED: a correctly re-admitted member can still see a blob published while they were '
        'gone — clause 6 (migration 0086) is not holding';

    -- ===================================================================
    -- CASE H — THE SAME LEAK via accept_capture. Both fossils are closed by the same rule, not one.
    -- ===================================================================
    perform pg_temp.seed_pending_member(v_member_h, 'act-member-h@test.local', 'aabb0000000a', v_invite);
    perform pg_temp.grant_free_licence(v_member_h);
    perform pg_temp.become(v_admin);
    perform public.admit_member(v_click, v_member_h);
    update public.membership set admitted_at = v_t1, receive_scope = 'all'
     where click_id = v_click and account_id = v_member_h;

    perform pg_temp.become(v_member_h);
    perform public.leave_click(v_click);
    perform public.join_click(v_invite);
    assert pg_temp.shape_of(v_click, v_member_h) = '(pending, can_capture=false, is_admin=false, none)',
        'CASE H PRECONDITION: the re-join did not return a clean PENDING row; got '
        || coalesce(pg_temp.shape_of(v_click, v_member_h), '<no row>');
    assert pg_temp.admitted_of(v_click, v_member_h) = v_t1,
        'CASE H PRECONDITION: the re-join moved admitted_at — the STALE window is the premise';
    assert public._licence_applies_to_click(v_member_h, v_click),
        'CASE H PRECONDITION: the licence does not apply, so the expected raise would come from the '
        'LICENCE guard rather than the admission guard';

    update public.membership set state = 'active'
     where click_id = v_click and account_id = v_member_h;
    select public._stream_blob_deliverable_to(v_member_h, v_blob) into v_deliver;
    assert v_deliver,
        'CASE H CONTROL FAILED: activating on the stale window did NOT deliver the back catalogue — '
        'the fixture no longer reproduces the leak';
    update public.membership set state = 'pending'
     where click_id = v_click and account_id = v_member_h;

    v_raised := false;
    begin
        perform public.accept_capture(v_click);
    exception when others then
        v_raised := true;
    end;
    assert v_raised,
        'CASE H FAILED: accept_capture self-admitted a re-joining member on the join window of their '
        'ORIGINAL admission — no admin act, no group key, and the whole back catalogue delivered';
    assert pg_temp.shape_of(v_click, v_member_h) = '(pending, can_capture=false, is_admin=false, none)',
        'CASE H FAILED: the refused accept_capture still wrote something; row is now '
        || coalesce(pg_temp.shape_of(v_click, v_member_h), '<no row>');

    perform pg_temp.become(v_admin);
    perform public.admit_member(v_click, v_member_h);
    select public._stream_blob_deliverable_to(v_member_h, v_blob) into v_deliver;
    assert not v_deliver,
        'CASE H FAILED: a correctly re-admitted member can still see a blob published while they were gone';

    -- ===================================================================
    -- CASE I — admit_member is now the SOLE writer of the edge, so everything that edge carries has
    -- to still happen on it: state, a FRESH admitted_at, and the member-request-approved delivery.
    -- Plus the negative 0086 exists for: a repeat admit of an ALREADY-ACTIVE member must NOT re-stamp
    -- the window, because that would cut a member off from history they were legitimately admitted to.
    -- ===================================================================
    perform pg_temp.seed_pending_member(v_member_i, 'act-member-i@test.local', 'aabb0000000b', v_invite);
    -- Backdate the row's default admitted_at so "did admit_member stamp it?" is answerable at all:
    -- membership.admitted_at defaults to now() on insert, and now() does not move inside the
    -- transaction, so an unstamped row and a freshly stamped one would otherwise be identical.
    update public.membership set admitted_at = v_t1
     where click_id = v_click and account_id = v_member_i;

    perform pg_temp.become(v_admin);
    perform public.admit_member(v_click, v_member_i);
    assert pg_temp.shape_of(v_click, v_member_i) = '(active, can_capture=false, is_admin=false, none)',
        'CASE I FAILED: admit_member did not activate the member, or granted something it must not '
        '(it grants MEMBERSHIP ONLY); got ' || coalesce(pg_temp.shape_of(v_click, v_member_i), '<no row>');
    assert pg_temp.admitted_of(v_click, v_member_i) = now(),
        'CASE I FAILED: admit_member did not stamp admitted_at on the pending -> active edge';

    select count(*) into v_count
      from public.approval_notification_delivery
     where target_account_id = v_member_i
       and kind = 'member-request-approved'
       and click_id = v_click;
    assert v_count = 1,
        'CASE I FAILED: expected exactly one member-request-approved delivery on admission, got '
        || v_count || ' — the notification rides on this edge and nothing else writes it';

    -- The negative: re-admitting an ALREADY-ACTIVE member must not re-stamp.
    update public.membership set admitted_at = v_t1
     where click_id = v_click and account_id = v_member_i;
    perform public.admit_member(v_click, v_member_i);
    assert pg_temp.admitted_of(v_click, v_member_i) = v_t1,
        'CASE I FAILED: a repeat admit_member on an ALREADY-ACTIVE member re-stamped admitted_at — '
        '0086''s `and state = ''pending''` guard is what stops it, and it is gone';

    -- ===================================================================
    -- CASE J — join_click's conflict path is STILL state-only. 0088 + 0099 regression guard.
    --
    -- Goes RED if someone "hardens" the conflict path by adding a belt-and-braces scrub there: an
    -- unscoped write in the DO UPDATE fires on the idempotent no-op re-call too, and would reset a
    -- deliberately chosen scope, wipe a live request, or strip a live admin's rights.
    -- ===================================================================
    perform pg_temp.seed_pending_member(v_member_j, 'act-member-j@test.local', 'aabb0000000c', v_invite_p);
    perform pg_temp.become(v_admin);
    perform public.admit_member(v_peer, v_member_j);
    perform pg_temp.become(v_member_j);
    -- A PEER Click's fresh-join default is 'all', so a deliberate 'mine' is visibly different from
    -- what a conflict-path reset would produce.
    perform public.set_receive_scope(v_peer, 'mine');
    perform public.request_capture(v_peer);
    perform pg_temp.become(v_admin);
    perform public.approve_capture(v_peer, v_member_j);
    perform public.set_admin(v_peer, v_member_j, true);

    select m.receive_scope into v_scope from public.membership m
     where m.click_id = v_peer and m.account_id = v_member_j;
    assert v_scope = 'mine' and pg_temp.shape_of(v_peer, v_member_j) = '(active, can_capture=true, is_admin=true, approved)',
        'CASE J PRECONDITION: expected a peer member holding scope=mine, the grant, admin and an '
        'approved stamp; got scope=' || coalesce(v_scope::text, '<null>') || ' '
        || coalesce(pg_temp.shape_of(v_peer, v_member_j), '<no row>');

    perform pg_temp.become(v_member_j);
    perform public.leave_click(v_peer);
    perform public.join_click(v_invite_p);

    select m.receive_scope into v_scope from public.membership m
     where m.click_id = v_peer and m.account_id = v_member_j;
    assert v_scope = 'mine',
        'CASE J FAILED: the re-join reset receive_scope to ' || coalesce(v_scope::text, '<null>')
        || ' — 0088''s decision is that a re-joiner KEEPS the scope they chose, and the conflict '
        'path must write state and nothing else';
    assert pg_temp.shape_of(v_peer, v_member_j) = '(pending, can_capture=false, is_admin=false, none)',
        'CASE J FAILED: the returning row is not clean; got '
        || coalesce(pg_temp.shape_of(v_peer, v_member_j), '<no row>')
        || ' — and note this must be true WITHOUT join_click writing any of those three columns: '
        'leave_click (0099) is what cleared them on the way out';

    raise notice 'PASS 0101 (cases A-J): admit_member is the SOLE writer of the membership pending '
                 '-> active edge — accept_capture and set_admin both refuse to cross it and write '
                 'nothing when they refuse, so a re-joining member can no longer be activated on the '
                 'join window of their ORIGINAL admission and served the back catalogue published '
                 'while they were gone; the capture grant and its provenance stamp land in one '
                 'statement without downgrading an admin-approved one; set_admin reaches an ACTIVE '
                 'row only; and join_click''s conflict path is still state-only';
end $$;

-- ===========================================================================
-- CASE K was REMOVED with the migration's function restatements (2026-07-27).
-- ===========================================================================
--
-- It existed to diff the migration's restated bodies against the canonical files and to prove the
-- restatement was idempotent. Migration 0101 now carries only the two column comments: the
-- corrected bodies live solely in supabase/schema/functions/, which cases A-J apply directly by
-- \i above and which config.toml's [db.seed] sql_paths re-applies after the chain. With no second
-- copy of the bodies in the tree there is nothing left to diff, which is exactly what CASE K
-- checked. See supabase/schema/README.md — "To change a function, edit its file here. Do not
-- write a migration."

rollback;
