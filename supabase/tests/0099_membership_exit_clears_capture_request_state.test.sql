-- 0099_membership_exit_clears_capture_request_state.test.sql
--
-- Transactional contract test for migration 0099: a membership EXIT clears the photographer grant
-- AND its provenance stamp together. Canonical functions:
-- supabase/schema/functions/leave_click.sql and supabase/schema/functions/remove_member.sql;
-- DDL restatement + backfill: supabase/migrations/0099_membership_exit_clears_capture_request_state.sql.
--
-- THE CONTRACT UNDER TEST. membership.can_capture and membership.capture_request_state must never
-- come apart. leave_click and remove_member cleared the grant and left the stamp standing, and
-- because request_capture only moves out of ('none', 'declined') the returning member was
-- PERMANENTLY WEDGED at (can_capture = false, capture_request_state = 'approved') with no RPC able
-- to clear it. A stale 'requested' was the second symptom: it re-appeared in the admin's
-- list_pending_capture_requests queue as a request nobody made.
--
--   CASE A  leave_click   from (true,  'approved')  -> (false, 'none'), and still stamps needs_rotation
--   CASE B  remove_member from (true,  'approved')  -> (false, 'none'), still stamps needs_rotation,
--           and does NOT tell an ACTIVE member their join was rejected (the negative branch of
--           remove_member's notification conditional, whose positive branch is CASE E)
--   CASE C  leave_click   from (false, 'requested') -> (false, 'none'); the phantom request does NOT
--                                                      come back into the admin queue on re-join
--   CASE D  THE REGRESSION: leave -> re-join -> admit -> request_capture -> approve_capture SUCCEEDS.
--           Before the fix the re-request was a SILENT no-op: the stamp stayed 'approved', nothing was
--           enqueued, nothing errored, and the member could never ask for the role again. The round
--           trip runs all the way to the grant, because both function comments claim the returning
--           member can HOLD the role again, not merely ask for it.
--   CASE E  remove_member still enqueues member-request-rejected for a prior 'pending' state and
--           still raises click.needs_rotation — the fix broke neither.
--   CASE F  a repeated exit is still an idempotent no-op that does NOT re-flag needs_rotation, so
--           the get diagnostics / row_count stamp survived the change.
--   CASE G  THE SHIPPED MIGRATION, \i'd and applied TWICE. Its backfill repairs (false, 'approved')
--           and (false, 'self_granted') in ANY state, and an abandoned 'requested' in EVERY
--           non-active state — including 'pending', the state a re-joiner lands in — while leaving
--           every legitimate combination alone, especially (true, 'none'), (false, 'declined') and a
--           LIVE (false, 'requested'). It also spares a 'declined' that rode through an EXIT, which
--           is NOT legitimate and is deliberately outside clause B's value scope all the same: that
--           stamp is the only record there is of an admin's decision. Every fixture row is checked
--           as a full (state, can_capture, capture_request_state) TRIPLE, never as a stamp on its
--           own, because a backfill that also widened can_capture would satisfy every stamp-only
--           read while handing out the photographer role. Above those sits a WHOLE-TABLE before/after
--           diff, snapshotted before the first \i: the set of rows whose contents changed must be
--           EXACTLY the set the backfill owes, and on each of those the ONLY column permitted to
--           differ is capture_request_state — compared without naming a column, so a clause that
--           starts writing is_admin, receive_scope, admitted_at or something added to
--           public.membership next year goes red without anyone having thought of it in advance.
--           The second apply must move nothing at all.
--           And because the migration itself is applied, the function bodies it RESTATES are the
--           live ones afterwards, so CASE G holds them against a snapshot of the CANONICAL bodies
--           taken before the first \i — an equality, not a keyword grep.
--
-- Run from the REPOSITORY ROOT against a throwaway/local database with the migration chain applied:
--
--   psql "$LOCAL_DB_URL" -v ON_ERROR_STOP=1 -f supabase/tests/0099_membership_exit_clears_capture_request_state.test.sql
--
-- TEST-RIG CHOICES:
--   1. THREE ARTIFACTS ARE APPLIED INSIDE THIS TRANSACTION, and the order is load-bearing. First the
--      two CANONICAL function files (supabase/schema/functions/), so cases A-F assert the canonical
--      text regardless of what body the harness built from the migration chain — and so the file
--      stays meaningful against a database built from migrations alone. Then, at the head of CASE G,
--      THE SHIPPED MIGRATION ITSELF, twice.
--
--      An earlier draft deliberately did NOT \i the migration, on the grounds that a one-shot
--      backfill would muddy which body was under test; CASE G re-ran a private COPY of the two
--      backfill statements instead. That was the wrong call, and provably so: delete the state scope
--      from the migration's clause B — so the shipped backfill cancels every live outstanding capture
--      request in the database — and a CASE G built on its own copy still passes green, including its
--      own assertion that a live request survives. The backfill is the ONLY repair path for rows that
--      are already wedged, so the artifact with the largest blast radius had no real coverage at all.
--      It is now the artifact under test, which is the stronger choice on both counts: the copy could
--      only ever prove that a copy behaves, and the migration is what actually runs on staging.
--
--      Applying the migration also REPLACES both function bodies with the restatements the migration
--      carries for a from-zero `db reset` chain. Nothing used to read those restatements, so
--      reverting the fix in the migration while leaving the canonical files correct passed the whole
--      suite; CASE G now asserts the APPLIED bodies (pg_proc.prosrc, plus the SECURITY DEFINER and
--      pinned-search_path posture) for exactly that reason. It asserts them as an EQUALITY against
--      the canonical bodies, snapshotted out of pg_proc in the moment BEFORE the first \i, and not
--      as a keyword match: a regex that looks only for the one line this change added still passes
--      when the restatement quietly loses the UPDATE's `state in ('pending','active')` filter,
--      remove_member's `v_prior_state = 'pending'` notification guard, the `get diagnostics`
--      idempotency stamp or `can_capture = false`. Those are the stale-base accidents this
--      migration's own header cites (0053 reverting 0025's guard, 0063 dropping 0055's receive_scope
--      default), and only a whole-body comparison sees them.
--
--      Applying it here is safe, and applying it twice is the point: section 3 of the migration
--      states the backfill is idempotent by construction (pure UPDATEs with self-limiting predicates,
--      no guard flag, no DO block), and the second \i is that claim under test on the real artifact.
--      Sibling tests \i their own migrations the same way — 0100's test line 23, 0094's line 27.
--   2. ONE FRESH PRINCIPAL PER CASE, and each case ASSERTS ITS PRECONDITION before exercising the
--      function under test. This is 0064's hard-won lesson: capture_request_state accumulating from
--      one case into the next hid two broken cases for three weeks, precisely because request_capture
--      is a state-stamped SILENT no-op when the stamp is wrong.
--   3. The grant is acquired through the REAL path (request_capture -> approve_capture) rather than
--      by direct UPDATE, so the legitimate (true, 'approved') shape the exit has to clear is the one
--      the RPC surface actually produces. The leave/re-join round trip likewise goes through
--      create_invite -> join_click -> admit_member, because join_click's ON CONFLICT path — which
--      updates state and NOTHING else — is the mechanism that carries the stale stamp back in.
--   4. click.needs_rotation is reset to false immediately before each rotation assertion, because
--      earlier cases in the same Click raise it and a stale true would make the assertion vacuous.
--   5. Everything runs in ONE transaction that ROLLS BACK at the end — no residue, no ordering
--      dependency on any other file in supabase/tests.

begin;

\i supabase/schema/functions/leave_click.sql
\i supabase/schema/functions/remove_member.sql

create or replace function pg_temp.become(p uuid) returns void
language sql as $$
    select set_config('request.jwt.claim.sub', p::text, true);
    select set_config('request.jwt.claims', json_build_object('sub', p::text)::text, true);
$$;

-- Read one membership's capture stamp. Used everywhere below; keeps the assertions readable.
create or replace function pg_temp.stamp_of(p_click uuid, p_account uuid) returns text
language sql as $$
    select m.capture_request_state
      from public.membership m
     where m.click_id = p_click and m.account_id = p_account;
$$;

-- Seed one fresh member principal and leave it PENDING on the Click: auth.users + account row, a
-- registered push token (deliveries are only enqueued for accounts that have one -- see
-- _enqueue_approval_notification_for_account), and a join. Leaves the session BECOME'd as the new
-- principal. Each case calls this for its own account so no state leaks between cases.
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

-- CASE G's fixture ids have to survive a psql \i BOUNDARY. CASE G applies the real migration with
-- \i, which is a meta-command and can only be issued at FILE level — so the DO block that seeds the
-- fixture necessarily ENDS before the migration runs, and its DECLARE'd variables die with it. The
-- ids therefore live in a session-temp table: written at seed time, read back once the migration has
-- been applied. (0089's test uses the same create-temporary-table idiom for its allowlist.)
--
-- The table also carries the EXPECTED POST-BACKFILL TRIPLE for each row, and that is not bookkeeping
-- — it is the assertion. Reading capture_request_state alone leaves the suite blind to the one
-- mutation of this migration that fails OPEN: add `can_capture = true` to clause A's SET list and
-- pass 1 hands the photographer role to bf-wedged-removed, bf-wedged-left and bf-wedged-active — a
-- REMOVED membership among them — while every stamp-only assertion stays green, because the stamps
-- are still correctly 'none', because the residue check below matches only can_capture = false and
-- so stops seeing those rows the instant they widen, and because the idempotence snapshot is taken
-- AFTER pass 1 and therefore has nothing to diff. A widened can_capture widens the client's
-- recognition union, which is the defect this migration exists to fix inverted: the original fails
-- CLOSED (faces obscured), that mutation fails OPEN (faces revealed). So every fixture row is
-- checked as a full (state, can_capture, capture_request_state) triple. expect_state and
-- expect_can_capture are always the SEEDED values — capture_request_state is the only column either
-- clause is permitted to write — and expect_stamp is what that clause should have left behind.
--
-- WHAT THE TRIPLE STILL CANNOT SEE, and where that is closed instead. The triple names WHICH row
-- broke and what it was supposed to be, which no whole-table diff can do — but it is three columns
-- of public.membership's dozen, so the very same fail-open mutation ONE COLUMN OVER is invisible to
-- it: add `is_admin = true` to clause A and this table has nothing to compare, the residue check
-- never mentions is_admin, and the pass-2 diff does select it but baselines AFTER pass 1. Widening
-- this to a quad would close is_admin and move the hole to the column after that, so the CLASS is
-- closed elsewhere — pg_temp.bf_before_apply snapshots the whole table before the migration is
-- applied, and part 4 diffs it column-agnostically. Both are needed, and they are not substitutes:
-- the diff proves nothing moved that should not have; only these expectations say where each row
-- was meant to land.
create table pg_temp.bf_ids (
    label              text primary key,
    account_id         uuid not null,
    click_id           uuid not null,
    expect_state       public.membership_state not null,
    expect_can_capture boolean not null,
    expect_stamp       text not null
);

-- Read one fixture id back by the same label it was seeded under. Raises on an unknown label instead
-- of returning NULL: a NULL account id would turn every downstream assertion into a comparison
-- against <null> and blame the backfill for what is really a typo.
create or replace function pg_temp.bf(p_label text) returns uuid
language plpgsql as $$
declare
    v_id uuid;
begin
    select b.account_id into v_id from pg_temp.bf_ids b where b.label = p_label;
    if v_id is null then
        raise exception 'CASE G: no fixture row is labelled %', p_label;
    end if;
    return v_id;
end;
$$;

-- Seed one membership at an EXACT (state, can_capture, capture_request_state) combination, record it
-- in pg_temp.bf_ids under p_label together with the triple the backfill should leave behind, and
-- return its account id. CASE G needs shapes the RPC surface cannot produce — that is the whole
-- point of the backfill — so this one goes in by direct insert, the way 0086 CASE I reconstructs a
-- pre-migration row. The label is the only handle the assertions use, so each row can still be
-- addressed by the shape it represents.
--
-- p_expect_stamp is stated at EVERY call site, including the rows the backfill must not touch, so
-- the seed block reads as the full expectation table it is: seeded stamp on the left, stamp the
-- migration owes on the right. state and can_capture need no such parameter — neither clause may
-- write them, in any state, ever — so they are recorded as expectations exactly as seeded.
create or replace function pg_temp.seed_row(
    p_click        uuid,
    p_label        text,
    p_state        public.membership_state,
    p_can_capture  boolean,
    p_stamp        text,
    p_expect_stamp text
) returns uuid
language plpgsql as $$
declare
    v_id    uuid := gen_random_uuid();
    v_email text := p_label || '@test.local';
begin
    insert into auth.users (id, email) values (v_id, v_email);
    insert into public.account (id, auth_ref) values (v_id, v_email);
    insert into public.membership
        (account_id, click_id, state, can_capture, is_admin, capture_request_state)
    values (v_id, p_click, p_state, p_can_capture, false, p_stamp);
    insert into pg_temp.bf_ids
        (label, account_id, click_id, expect_state, expect_can_capture, expect_stamp)
    values (p_label, v_id, p_click, p_state, p_can_capture, p_expect_stamp);
    return v_id;
end;
$$;

-- Render a (state, can_capture, capture_request_state) triple as text. ONE renderer for both sides
-- of every CASE G comparison, so the expected and the actual can never disagree on formatting and
-- report a difference that is not there.
create or replace function pg_temp.triple(
    p_state       public.membership_state,
    p_can_capture boolean,
    p_stamp       text
) returns text
language sql immutable as $$
    select '(' || coalesce(p_state::text, '<null>')
        || ', can_capture=' || coalesce(p_can_capture::text, '<null>')
        || ', ' || coalesce(p_stamp, '<null>') || ')';
$$;

-- The triple a membership ACTUALLY holds. NULL when there is no such row, which fails the assert:
-- plpgsql's ASSERT raises on false OR null, so a fixture row that vanished is caught rather than
-- silently compared away.
create or replace function pg_temp.triple_of(p_click uuid, p_account uuid) returns text
language sql as $$
    select pg_temp.triple(m.state, m.can_capture, m.capture_request_state)
      from public.membership m
     where m.click_id = p_click and m.account_id = p_account;
$$;

-- The triple a membership is EXPECTED to hold after the backfill, as recorded at seed time. Raises
-- on an unknown label for the same reason pg_temp.bf does: a NULL expectation would turn its
-- assertion into a comparison against <null> and blame the backfill for a typo.
create or replace function pg_temp.expected_triple(p_label text) returns text
language plpgsql as $$
declare
    v_out text;
begin
    select pg_temp.triple(b.expect_state, b.expect_can_capture, b.expect_stamp)
      into v_out
      from pg_temp.bf_ids b where b.label = p_label;
    if v_out is null then
        raise exception 'CASE G: no fixture row is labelled %', p_label;
    end if;
    return v_out;
end;
$$;

-- The KEYS on which two whole-row snapshots disagree, rendered as a sorted list. This is the
-- diagnostic half of the blast-radius assertions in part 4, and it is deliberately COLUMN-AGNOSTIC:
-- it never names a column of public.membership, so the assertion built on it grows with the table
-- rather than having to be remembered when a column is added. It reports keys added, keys dropped and
-- keys whose value moved alike, which is the whole of what a "this column had no business changing"
-- failure needs to say. The two EXCEPT branches are individually parenthesised because EXCEPT and
-- UNION bind at the same precedence and associate LEFT in Postgres — unbracketed, the second branch
-- would silently subtract from the first instead of adding to it.
create or replace function pg_temp.changed_keys(p_before jsonb, p_after jsonb) returns text
language sql immutable as $$
    select coalesce(string_agg(distinct d.key, ', ' order by d.key), '<none>')
      from (
          (select key, value from jsonb_each(coalesce(p_after,  '{}'::jsonb))
           except
           select key, value from jsonb_each(coalesce(p_before, '{}'::jsonb)))
          union all
          (select key, value from jsonb_each(coalesce(p_before, '{}'::jsonb))
           except
           select key, value from jsonb_each(coalesce(p_after,  '{}'::jsonb)))
      ) d;
$$;

-- The CODE PROJECTION of a function body: line comments dropped, every whitespace run collapsed to
-- one space. CASE G compares the migration's restated bodies against the canonical ones through
-- this, and not byte for byte, because the two texts differ TODAY in their comments and legitimately
-- so — the canonical file's comment cites "(0099)" as the migration that added the reset, which the
-- migration's own copy has no reason to say about itself, and remove_member's canonical comment is a
-- longer rewrite of the same point. Comments are not behaviour; every line of CODE is. Everything a
-- stale-base copy actually loses — a WHERE clause, a guard, a `get diagnostics`, a SET-list column —
-- survives this projection and shows up as inequality.
--
-- The one thing it could mask: a difference that lives entirely inside a `--` sequence occurring in
-- a STRING LITERAL, since this strips to end-of-line without lexing quotes. Neither body contains
-- one (their literals are 'left', 'none', 'pending', 'active', 'removed', a notification kind and
-- two raise messages), and a body that grows one would want a real lexer here.
create or replace function pg_temp.code_only(p_src text) returns text
language sql immutable as $$
    select btrim(regexp_replace(regexp_replace(p_src, '--[^\n]*', ' ', 'g'), '\s+', ' ', 'g'));
$$;

-- Everything about an installed function that a from-zero `db reset` chain has to reproduce: the
-- code projection of its body, plus the two attributes that decide what it can reach. A restatement
-- that dropped `security definer` or the pinned `search_path` would leave the body identical and the
-- function broken (or, worse, resolvable through the caller's search_path), and neither cases A-F
-- nor the backfill assertions would notice, because nothing calls these RPCs again after the
-- migration is applied. Raises rather than returning NULL when the signature is not installed at all.
create or replace function pg_temp.fn_shape(p_signature text) returns text
language plpgsql as $$
declare
    v_out text;
begin
    select pg_temp.code_only(p.prosrc)
        || ' | security_definer=' || p.prosecdef::text
        || ' | settings=' || coalesce(array_to_string(p.proconfig, ','), '<none>')
      into v_out
      from pg_proc p
     where p.oid = to_regprocedure(p_signature)::oid;
    if v_out is null then
        raise exception 'CASE G: % is not installed', p_signature;
    end if;
    return v_out;
end;
$$;

do $$
declare
    v_admin     uuid := gen_random_uuid();
    -- One fresh principal per case (0064's rule).
    v_member_a  uuid := gen_random_uuid();
    v_member_b  uuid := gen_random_uuid();
    v_member_c  uuid := gen_random_uuid();
    v_member_d  uuid := gen_random_uuid();
    v_member_e  uuid := gen_random_uuid();
    v_click     uuid := gen_random_uuid();
    v_invite    text;
    v_stamp     text;
    v_capture   boolean;
    v_mstate    public.membership_state;
    v_rotation  boolean;
    v_count     integer;
begin
    -- ---------------------------------------------------------------
    -- Fixture: a peer Click with one admin who holds the grant. The admin membership is the
    -- GRANDFATHERED shape (can_capture = true, stamp 'none') that create_click mints, and CASE G
    -- relies on the backfill leaving it alone.
    -- ---------------------------------------------------------------
    insert into auth.users (id, email) values (v_admin, 'exit-admin@test.local');
    insert into public.account (id, auth_ref) values (v_admin, 'exit-admin@test.local');

    insert into public.click (id, name, category) values (v_click, 'Exit Click', 'peer');

    insert into public.membership (account_id, click_id, can_capture, is_admin, state)
    values (v_admin, v_click, true, true, 'active');

    perform pg_temp.become(v_admin);
    perform public.upsert_push_token('001122aabbcc', 'sandbox', 'camera.myclick.ios.dev');
    -- One invite serves every case: invite.max_uses is NULL (unlimited) and each case joins under a
    -- DIFFERENT account, so membership is minted fresh per principal.
    v_invite := public.create_invite(v_click);

    -- ===================================================================
    -- CASE A — leave_click clears an 'approved' stamp with the grant.
    -- ===================================================================
    perform pg_temp.seed_pending_member(v_member_a, 'exit-member-a@test.local', 'aabbccddee00', v_invite);
    perform pg_temp.become(v_admin);
    perform public.admit_member(v_click, v_member_a);
    perform pg_temp.become(v_member_a);
    perform public.request_capture(v_click);
    perform pg_temp.become(v_admin);
    perform public.approve_capture(v_click, v_member_a);

    -- PRECONDITION: the member must genuinely hold the grant, stamped 'approved' by the real path.
    select m.can_capture, m.capture_request_state into v_capture, v_stamp
      from public.membership m where m.click_id = v_click and m.account_id = v_member_a;
    assert v_capture and v_stamp = 'approved',
        'CASE A PRECONDITION: expected (can_capture=true, approved) before the exit, got (can_capture='
        || v_capture || ', ' || coalesce(v_stamp, '<null>') || ') — request_capture or approve_capture '
        'silently no-opped and the case would prove nothing';

    update public.click set needs_rotation = false where id = v_click;

    perform pg_temp.become(v_member_a);
    perform public.leave_click(v_click);

    select m.state, m.can_capture, m.capture_request_state into v_mstate, v_capture, v_stamp
      from public.membership m where m.click_id = v_click and m.account_id = v_member_a;

    assert v_mstate = 'left',
        'CASE A FAILED: leave_click did not flip state to left, got ' || coalesce(v_mstate::text, '<null>');
    assert not v_capture,
        'CASE A FAILED: leave_click did not clear can_capture';
    assert v_stamp = 'none',
        'CASE A FAILED: leave_click left capture_request_state at ' || coalesce(v_stamp, '<null>')
        || ' — the exit cleared the grant and kept its provenance stamp, which is the wedge';

    select c.needs_rotation into v_rotation from public.click c where c.id = v_click;
    assert v_rotation,
        'CASE A FAILED: leave_click no longer raises click.needs_rotation — the stamp reset broke the '
        'forward-only rotation contract (PROTOCOL.md §6.4)';

    -- ===================================================================
    -- CASE B — remove_member clears an 'approved' stamp with the grant.
    -- ===================================================================
    perform pg_temp.seed_pending_member(v_member_b, 'exit-member-b@test.local', 'aabbccddee01', v_invite);
    perform pg_temp.become(v_admin);
    perform public.admit_member(v_click, v_member_b);
    perform pg_temp.become(v_member_b);
    perform public.request_capture(v_click);
    perform pg_temp.become(v_admin);
    perform public.approve_capture(v_click, v_member_b);

    select m.can_capture, m.capture_request_state into v_capture, v_stamp
      from public.membership m where m.click_id = v_click and m.account_id = v_member_b;
    assert v_capture and v_stamp = 'approved',
        'CASE B PRECONDITION: expected (can_capture=true, approved) before the removal, got (can_capture='
        || v_capture || ', ' || coalesce(v_stamp, '<null>') || ')';

    update public.click set needs_rotation = false where id = v_click;

    perform pg_temp.become(v_admin);
    perform public.remove_member(v_click, v_member_b);

    select m.state, m.can_capture, m.capture_request_state into v_mstate, v_capture, v_stamp
      from public.membership m where m.click_id = v_click and m.account_id = v_member_b;

    assert v_mstate = 'removed',
        'CASE B FAILED: remove_member did not flip state to removed, got ' || coalesce(v_mstate::text, '<null>');
    assert not v_capture,
        'CASE B FAILED: remove_member did not clear can_capture';
    assert v_stamp = 'none',
        'CASE B FAILED: remove_member left capture_request_state at ' || coalesce(v_stamp, '<null>')
        || ' — the admin-side exit has the identical omission and takes the identical fix';

    select c.needs_rotation into v_rotation from public.click c where c.id = v_click;
    assert v_rotation,
        'CASE B FAILED: remove_member no longer raises click.needs_rotation';

    -- THE NEGATIVE BRANCH of remove_member's notification conditional. CASE E proves
    -- member-request-rejected FIRES when the prior state was 'pending'; only this proves it does NOT
    -- fire for an ACTIVE member, who had no join request to reject. v_member_b is the right fixture
    -- for it precisely because seed_pending_member registered a push token — deliveries are only
    -- enqueued for accounts that have one, so a count of 0 here means the guard held, not that the
    -- enqueue was skipped for want of a token. Without this assertion, lifting the enqueue out of its
    -- `v_prior_state = 'pending'` guard leaves CASE B and CASE E both green while every removed
    -- member is told their join was turned down.
    select count(*) into v_count
      from public.approval_notification_delivery
     where target_account_id = v_member_b
       and kind = 'member-request-rejected'
       and click_id = v_click;
    assert v_count = 0,
        'CASE B FAILED: removing an ACTIVE member enqueued ' || v_count || ' member-request-rejected '
        'delivery(ies) — that notification belongs to a REJECTED PENDING JOIN and to nothing else; '
        'firing it here tells a long-standing member that a join request they never made was refused';

    -- ===================================================================
    -- CASE C — an OUTSTANDING request is cleared by the exit, so no phantom request comes back.
    -- ===================================================================
    perform pg_temp.seed_pending_member(v_member_c, 'exit-member-c@test.local', 'aabbccddee02', v_invite);
    perform pg_temp.become(v_admin);
    perform public.admit_member(v_click, v_member_c);
    perform pg_temp.become(v_member_c);
    perform public.request_capture(v_click);

    select m.can_capture, m.capture_request_state into v_capture, v_stamp
      from public.membership m where m.click_id = v_click and m.account_id = v_member_c;
    assert (not v_capture) and v_stamp = 'requested',
        'CASE C PRECONDITION: expected (can_capture=false, requested), got (can_capture='
        || v_capture || ', ' || coalesce(v_stamp, '<null>') || ')';

    -- The request is genuinely in the admin's queue while it is outstanding. Establishing this is
    -- what makes the post-rejoin count of 0 mean something.
    perform pg_temp.become(v_admin);
    select count(*) into v_count
      from public.list_pending_capture_requests(v_click) q
     where q.account_id = v_member_c;
    assert v_count = 1,
        'CASE C PRECONDITION: the outstanding request should be visible in the admin queue, found '
        || v_count;

    perform pg_temp.become(v_member_c);
    perform public.leave_click(v_click);

    assert pg_temp.stamp_of(v_click, v_member_c) = 'none',
        'CASE C FAILED: leave_click left an abandoned request at '
        || coalesce(pg_temp.stamp_of(v_click, v_member_c), '<null>');

    -- Re-join and re-admit. join_click's ON CONFLICT path updates state and NOTHING else, which is
    -- exactly how a stale stamp used to ride back in; admit_member writes state + admitted_at only.
    perform public.join_click(v_invite);
    perform pg_temp.become(v_admin);
    perform public.admit_member(v_click, v_member_c);

    select m.state, m.capture_request_state into v_mstate, v_stamp
      from public.membership m where m.click_id = v_click and m.account_id = v_member_c;
    assert v_mstate = 'active',
        'CASE C PRECONDITION: the re-joined member should be active again, got '
        || coalesce(v_mstate::text, '<null>');
    assert v_stamp = 'none',
        'CASE C FAILED: the re-admitted member came back stamped ' || coalesce(v_stamp, '<null>');

    select count(*) into v_count
      from public.list_pending_capture_requests(v_click) q
     where q.account_id = v_member_c;
    assert v_count = 0,
        'CASE C FAILED: a PHANTOM capture request re-appeared in the admin approval queue after a '
        'leave and re-join — the admin is being asked to grant a biometric-processing role for a '
        'request nobody made (found ' || v_count || ' queued)';

    -- ===================================================================
    -- CASE D — THE REGRESSION. leave -> re-join -> admit -> request_capture must SUCCEED.
    -- Before the fix the member came back at (false, 'approved') and request_capture was a SILENT
    -- no-op: it only moves out of ('none', 'declined'), so the stamp stayed 'approved', no
    -- notification fired, nothing errored, and the member could never ask again through any surface.
    -- ===================================================================
    perform pg_temp.seed_pending_member(v_member_d, 'exit-member-d@test.local', 'aabbccddee03', v_invite);
    perform pg_temp.become(v_admin);
    perform public.admit_member(v_click, v_member_d);
    perform pg_temp.become(v_member_d);
    perform public.request_capture(v_click);
    perform pg_temp.become(v_admin);
    perform public.approve_capture(v_click, v_member_d);

    select m.can_capture, m.capture_request_state into v_capture, v_stamp
      from public.membership m where m.click_id = v_click and m.account_id = v_member_d;
    assert v_capture and v_stamp = 'approved',
        'CASE D PRECONDITION: the member must hold a real grant before leaving, got (can_capture='
        || v_capture || ', ' || coalesce(v_stamp, '<null>') || ')';

    perform pg_temp.become(v_member_d);
    perform public.leave_click(v_click);
    perform public.join_click(v_invite);
    perform pg_temp.become(v_admin);
    perform public.admit_member(v_click, v_member_d);

    select m.state, m.can_capture, m.capture_request_state into v_mstate, v_capture, v_stamp
      from public.membership m where m.click_id = v_click and m.account_id = v_member_d;
    assert v_mstate = 'active' and not v_capture,
        'CASE D PRECONDITION: expected the returning member to be active without the grant, got (state='
        || coalesce(v_mstate::text, '<null>') || ', can_capture=' || v_capture || ')';
    assert v_stamp = 'none',
        'CASE D FAILED: the returning member is stamped ' || coalesce(v_stamp, '<null>')
        || ' — this is the wedge itself: request_capture, cancel_capture_request, revoke_capture and '
        'relinquish_capture all refuse this row, so the member can never hold the role again';

    perform pg_temp.become(v_member_d);
    perform public.request_capture(v_click);

    assert pg_temp.stamp_of(v_click, v_member_d) = 'requested',
        'CASE D FAILED: request_capture after a leave and re-join left the stamp at '
        || coalesce(pg_temp.stamp_of(v_click, v_member_d), '<null>')
        || ' — the member is still wedged; request_capture only moves out of (none, declined) and '
        'silently no-ops otherwise, so nothing errors and the failure is invisible';

    perform pg_temp.become(v_admin);
    select count(*) into v_count
      from public.list_pending_capture_requests(v_click) q
     where q.account_id = v_member_d;
    assert v_count = 1,
        'CASE D FAILED: the re-request never reached the admin approval queue, found ' || v_count;

    -- ASKING AGAIN IS ONLY HALF THE CONTRACT. Both function comments claim the returning member is no
    -- longer wedged out of the ROLE, not merely out of the request queue, so the round trip runs all
    -- the way to the grant. approve_capture's row predicate is (state = 'active' and
    -- capture_request_state = 'requested') — exactly the pair the wedge used to put out of reach,
    -- since the stale 'approved' stamp made request_capture a no-op and nothing could ever restore
    -- 'requested'. Still BECOME'd as the admin from the queue read above.
    perform public.approve_capture(v_click, v_member_d);

    select m.can_capture, m.capture_request_state into v_capture, v_stamp
      from public.membership m where m.click_id = v_click and m.account_id = v_member_d;
    assert v_capture and v_stamp = 'approved',
        'CASE D FAILED: the returning member could ASK for the photographer role again but could not '
        'HOLD it — after approve_capture the membership reads (can_capture=' || v_capture || ', '
        || coalesce(v_stamp, '<null>') || ') rather than (true, approved). The leave/re-join round '
        'trip is only closed when the role itself comes back';

    -- ===================================================================
    -- CASE E — remove_member still notifies a REJECTED pending join, and still stamps rotation.
    -- Its own principal, left PENDING (never admitted): remove_member only enqueues
    -- member-request-rejected when the PRIOR state was 'pending'.
    -- ===================================================================
    perform pg_temp.seed_pending_member(v_member_e, 'exit-member-e@test.local', 'aabbccddee04', v_invite);

    select m.state into v_mstate
      from public.membership m where m.click_id = v_click and m.account_id = v_member_e;
    assert v_mstate = 'pending',
        'CASE E PRECONDITION: the member must still be pending for remove_member to reject a join, got: '
        || coalesce(v_mstate::text, '<null>');

    update public.click set needs_rotation = false where id = v_click;

    perform pg_temp.become(v_admin);
    perform public.remove_member(v_click, v_member_e);

    select count(*) into v_count
      from public.approval_notification_delivery
     where target_account_id = v_member_e
       and kind = 'member-request-rejected'
       and click_id = v_click
       and state = 'pending';
    assert v_count = 1,
        'CASE E FAILED: expected one member-request-rejected delivery for the rejected requester, found '
        || v_count || ' — the capture-stamp reset must not have disturbed the notification block';

    select c.needs_rotation into v_rotation from public.click c where c.id = v_click;
    assert v_rotation,
        'CASE E FAILED: remove_member no longer raises click.needs_rotation on a rejected pending join';

    assert pg_temp.stamp_of(v_click, v_member_e) = 'none',
        'CASE E FAILED: a rejected pending member should end at stamp none, got '
        || coalesce(pg_temp.stamp_of(v_click, v_member_e), '<null>');

    -- ===================================================================
    -- CASE F — a repeated exit is still an idempotent no-op, and must NOT re-flag needs_rotation.
    -- The get diagnostics / row_count stamp is what guarantees that; the SET list grew, so prove it
    -- still guards. Uses CASE A's principal, who is already 'left'.
    -- ===================================================================
    update public.click set needs_rotation = false where id = v_click;

    perform pg_temp.become(v_member_a);
    perform public.leave_click(v_click);

    select c.needs_rotation into v_rotation from public.click c where c.id = v_click;
    assert not v_rotation,
        'CASE F FAILED: a repeated leave_click that transitioned nothing re-flagged click.needs_rotation '
        '— the get diagnostics idempotency stamp was lost when the SET list changed, and an admin is now '
        'told to rotate a Click whose rotation already completed';

    -- The same for remove_member, against CASE B's already-removed principal.
    perform pg_temp.become(v_admin);
    perform public.remove_member(v_click, v_member_b);

    select c.needs_rotation into v_rotation from public.click c where c.id = v_click;
    assert not v_rotation,
        'CASE F FAILED: a repeated remove_member that transitioned nothing re-flagged '
        'click.needs_rotation';

    raise notice 'PASS 0099 (cases A-F): leave_click and remove_member clear capture_request_state '
                 'with the grant; the leave/re-join wedge is gone and the returning member can hold '
                 'the role again; rotation, idempotency and the rejected-join notification are '
                 'intact, and the rejection still fires for a pending join only';
end $$;

-- ---------------------------------------------------------------------------------------------
-- CASE G — THE SHIPPED MIGRATION ITSELF: the backfill it carries, and the two function bodies it
-- restates. Rows already written by the un-fixed exits are unreachable by every RPC, so the
-- migration's one-shot repair is the ONLY path out for them. That makes it the highest-blast-radius
-- artifact in the whole change, and this case applies it VERBATIM with \i rather than copying it.
--
-- WHY A COPY WOULD NOT DO. Delete the state scope from the migration's clause B — so that the shipped
-- backfill cancels every live outstanding capture request in the database — and a CASE G that re-runs
-- its own inline copy of the two statements passes green from top to bottom, INCLUDING the assertion
-- below that a live request survives. A copy can only ever prove that the copy behaves.
--
-- HOW IT IS STRUCTURED, and why it is four top-level pieces rather than one DO block: \i is a psql
-- meta-command and can only be issued at FILE level, so the seed block has to close before the
-- migration runs, taking its DECLARE'd variables with it. The fixture ids cross that boundary in
-- pg_temp.bf_ids (written by pg_temp.seed_row, above).
--
--   1. SEED    — every combination that matters, including the shapes no RPC can produce, each one
--                paired with the triple the backfill owes it.
--   1b. SNAPSHOT — the CANONICAL function bodies, taken in the last moment before the migration
--                overwrites them with its own restatements, AND the whole of public.membership,
--                every column and every row, taken in that same moment for the same kind of reason:
--                it is the only picture there is of the database as the backfill FOUND it.
--   2. \i      — pass 1, the real repair.
--   3. \i      — pass 2, the idempotence proof. Section 3 of the migration claims the backfill is
--                idempotent by construction (self-limiting predicates, no guard flag, no DO block);
--                a snapshot taken BETWEEN the two passes is diffed against the table afterwards, so
--                the claim is checked as "nothing in public.membership moved" — stronger than the
--                per-clause row_count = 0 this case used to assert, because it also catches a second
--                apply that rewrites a row some other clause had already repaired.
--   4. ASSERT  — per-row TRIPLE equalities, the APPLIED function bodies against the 1b snapshot, the
--                pass-2 diff, a whole-table BLAST-RADIUS pair against the 1b membership snapshot
--                (exactly the owed rows moved; on those, capture_request_state is the only column
--                that differs), and one whole-database residue check.
--
-- WHAT WAS GIVEN UP WITH THE COPY, AND WHAT REPLACED IT. `get diagnostics` cannot be read out of an
-- \i'd file, so the old per-clause row_count floors (v_rows_a >= 3, v_rows_b >= 2) are gone. They
-- only ever guarded against a predicate that matches NOTHING — and the per-row equalities below catch
-- exactly that, while naming the row that failed, and the residue check catches it globally. Both are
-- the stronger assertion; the floors were a weaker restatement of them.
--
-- The backfill is deliberately not scoped to this fixture's Click — that is what the migration ships
-- — so the assertions are written to hold wherever this file is run: per-row equalities on the
-- fixture plus one whole-database residue check, and no global counts at all. Every row the CASE A-F
-- block left behind is already at a legitimate value, so on a from-zero chain the fixture is the only
-- thing either clause can match.
--
-- EVERY per-row check is on the whole (state, can_capture, capture_request_state) triple, never on
-- the stamp alone — see the note above pg_temp.bf_ids for the fail-open mutation that a stamp-only
-- suite waves through. The triple is still only three of public.membership's dozen columns, and only
-- the rows somebody thought to enumerate, which is why part 4 also carries a column-agnostic
-- whole-table diff against pg_temp.bf_before_apply: the triples say which row broke and where it was
-- meant to land, the diff says that nothing else in the database moved and that no other column did.
-- ---------------------------------------------------------------------------------------------

-- ---- 1. SEED ----
do $$
declare
    v_click uuid := gen_random_uuid();
begin
    insert into public.click (id, name, category) values (v_click, 'Backfill Click', 'peer');

    -- The two ILLEGITIMATE shapes the fix exists to repair, in every state that can hold them.
    -- 'bf-wedged-removed' is the shape of the one row that actually exists on staging;
    -- 'bf-wedged-active' is a wedged member who has already re-joined and been re-admitted.
    -- The last two columns are the stamp as SEEDED and the stamp the backfill owes it; state and
    -- can_capture are expected back exactly as seeded, and pg_temp.seed_row records them that way.
    perform pg_temp.seed_row(v_click, 'bf-wedged-removed',   'removed', false, 'approved',     'none');
    perform pg_temp.seed_row(v_click, 'bf-wedged-left',      'left',    false, 'self_granted', 'none');
    perform pg_temp.seed_row(v_click, 'bf-wedged-active',    'active',  false, 'approved',     'none');

    -- The abandoned-request shape in EVERY non-active state, and the live ask it has to be told apart
    -- from. 'bf-abandoned-pending' is the row clause B was WIDENED to reach: a member who exits while
    -- 'requested' and re-joins BEFORE the migration runs lands in 'pending', because join_click's ON
    -- CONFLICT path revives 'left' -> 'pending' and writes state ONLY. Under the old
    -- `state in ('left','removed')` scope that row was missed by clause B (not an exit state) and by
    -- clause A (stamp is not approved/self_granted) alike, so the phantom request survived the sweep
    -- and re-entered list_pending_capture_requests the moment an admin re-admitted them.
    perform pg_temp.seed_row(v_click, 'bf-abandoned-left',   'left',    false, 'requested',    'none');
    perform pg_temp.seed_row(v_click, 'bf-abandoned-removed','removed', false, 'requested',    'none');
    perform pg_temp.seed_row(v_click, 'bf-abandoned-pending','pending', false, 'requested',    'none');
    perform pg_temp.seed_row(v_click, 'bf-live-request',     'active',  false, 'requested',    'requested');

    -- Every LEGITIMATE combination, which the backfill must not touch. 'bf-grant-and-request' is
    -- designed rather than merely tolerated — cancel_capture_request documents it.
    perform pg_temp.seed_row(v_click, 'bf-grandfathered',    'active',  true,  'none',         'none');
    perform pg_temp.seed_row(v_click, 'bf-approved-holder',  'active',  true,  'approved',     'approved');
    perform pg_temp.seed_row(v_click, 'bf-selfgrant-holder', 'active',  true,  'self_granted', 'self_granted');
    perform pg_temp.seed_row(v_click, 'bf-declined',         'active',  false, 'declined',     'declined');
    perform pg_temp.seed_row(v_click, 'bf-grant-and-request','active',  true,  'requested',    'requested');

    -- NOT LEGITIMATE, AND DELIBERATELY NOT SWEPT — the row that pins clause B's VALUE scope.
    -- decline_capture writes 'declined' only `where ... and state = 'active'`, so a LEFT membership
    -- carrying that stamp cannot have been declined while left: it was declined while active and
    -- then exited, pre-0099, when neither exit RPC touched the stamp. It is therefore reachable, and
    -- illegitimate by exactly the argument clause B rests on for 'requested'.
    --
    -- It is still not swept, and the test's job is to hold that line. Drop
    -- `capture_request_state = 'requested'` from clause B, leaving `where state <> 'active'`, and
    -- nothing else in this fixture moves: every other non-active row already expects 'none' after
    -- the sweep, so the suite stays green while the shipped backfill silently erases an admin's
    -- decision on any left or removed membership. That is the same erasure the migration's section 3
    -- refuses for clause A, and refuses for the same reason — approve_capture and decline_capture
    -- write no audit_log row, so capture_request_state is the ONLY persisted record that an admin
    -- ever ruled on the request. This row goes red the moment the value scope is dropped.
    perform pg_temp.seed_row(v_click, 'bf-declined-left',    'left',    false, 'declined',     'declined');
end $$;

-- ---- 1b. SNAPSHOT WHAT THE MIGRATION IS ABOUT TO OVERWRITE, WHILE IT IS STILL THE LIVE TRUTH ----
--
-- FIRST, THE CANONICAL BODIES. Nothing between here and the \i touches either function, and that
-- timing is the whole point: the two canonical files were \i'd at the top of this test, so what
-- pg_proc holds right now IS supabase/schema/functions/leave_click.sql and
-- supabase/schema/functions/remove_member.sql. The \i below replaces both with the migration's
-- restatements of them; the assertions in part 4 then hold the restatements against this snapshot.
--
-- WHY A SNAPSHOT AND NOT A GREP. The regex assertions further down prove the migration's text
-- LANDED. They cannot prove it matches the text it is supposed to reproduce, and that is the whole
-- failure mode. Strip `and state in ('pending','active')` from the migration's remove_member UPDATE
-- and a repeat removal rewrites a membership that already left, so `get diagnostics` reports a row
-- and rotation is re-flagged on a Click whose rotation completed; drop the
-- `if v_prior_state = 'pending'` guard and every removed member is told a join request they never
-- made was refused; drop the `get diagnostics` or `can_capture = false` and the idempotency stamp or
-- the grant drop goes with it. Every regex here still matches through all four, while a from-zero
-- `db reset` ships the broken function. That is precisely the stale-base accident the header cites
-- (0053 silently reverting 0025's guard; 0063 dropping 0055's receive_scope default), and only a
-- whole-body comparison sees it. Equality catches EVERY drift between the two texts, not one line.
create table pg_temp.bf_canonical_shape (fn text primary key, shape text not null);
insert into pg_temp.bf_canonical_shape (fn, shape)
values ('public.leave_click(uuid)',        pg_temp.fn_shape('public.leave_click(uuid)')),
       ('public.remove_member(uuid,uuid)', pg_temp.fn_shape('public.remove_member(uuid,uuid)'));

-- SECOND, THE WHOLE MEMBERSHIP TABLE — every column, every row, in this same pre-\i moment. This is
-- the only picture of the database as the backfill FOUND it, and without it every "the backfill moved
-- nothing it should not have" claim in this file rests entirely on the hand-enumerated fixture rows.
--
-- THE HOLE IT CLOSES, and it is the same fail-open class as the one the triples close, one column
-- over. Add `is_admin = true` to the migration's backfill clause A and every other assertion here
-- stays GREEN: pg_temp.triple carries three columns and is_admin is not one of them, the residue
-- check never mentions is_admin, and the pass-2 diff DOES select it but baselines on
-- pg_temp.bf_after_pass1 — taken AFTER pass 1, so a pass-1 widening is already inside the baseline
-- and diffs to zero. That is not academic: public.is_admin (supabase/schema/functions/is_admin.sql)
-- asks only for `m.state = 'active'` and `m.is_admin`, and the bf-wedged-active fixture IS active, so
-- the mutation hands admit_member, remove_member, approve_capture and set_admin — the whole is_admin
-- surface — to a member who holds nothing.
--
-- WHY A SNAPSHOT AND NOT A WIDER TUPLE. Widening the triple to a quad would close is_admin and leave
-- the next column open — receive_scope, admitted_at, whatever lands in public.membership after this
-- file was written. So part 4 diffs THIS instead, as to_jsonb: no column of public.membership is
-- named anywhere in the comparison, which is what makes the assertion survive a future column
-- addition instead of quietly ceasing to cover it. membership.id is the table's primary key (0001),
-- so one row here is one row there and an id on only one side is an insert or a delete.
create table pg_temp.bf_before_apply as
select m.id, to_jsonb(m) as row_json
  from public.membership m;

-- ---- 2. PASS 1 — the shipped artifact, applied for real. This also REPLACES both function bodies
-- with the migration's restatements, which is what makes the body assertions below meaningful:
-- cases A-F ran against the canonical files, and until now nothing read the migration's copies at
-- all. ----
\i supabase/migrations/0099_membership_exit_clears_capture_request_state.sql

-- The idempotence baseline: every membership column the migration can reach, as pass 1 left it.
create table pg_temp.bf_after_pass1 as
select m.id, m.account_id, m.click_id, m.state, m.can_capture, m.is_admin, m.capture_request_state
  from public.membership m;

-- ---- 3. PASS 2 — the same file again, unmodified. ----
\i supabase/migrations/0099_membership_exit_clears_capture_request_state.sql

-- ---- 4. ASSERT ----
do $$
declare
    v_click               uuid;
    -- The two ILLEGITIMATE shapes the fix exists to repair.
    v_wedged_removed      uuid;   -- (false, 'approved')     on a removed membership — the live staging row
    v_wedged_left         uuid;   -- (false, 'self_granted') on a left membership
    v_wedged_active       uuid;   -- (false, 'approved')     on an ACTIVE membership — already re-joined
    -- The abandoned-request shape, and the live one it must be told apart from.
    v_abandoned_left      uuid;   -- (false, 'requested') on left
    v_abandoned_removed   uuid;   -- (false, 'requested') on removed
    v_abandoned_pending   uuid;   -- (false, 'requested') on PENDING — exited requested, re-joined, not yet re-admitted
    v_live_request        uuid;   -- (false, 'requested') on ACTIVE — a real outstanding ask
    -- Every LEGITIMATE combination, which the backfill must not touch.
    v_grandfathered       uuid;   -- (true,  'none')
    v_approved_holder     uuid;   -- (true,  'approved')
    v_selfgrant_holder    uuid;   -- (true,  'self_granted')
    v_declined            uuid;   -- (false, 'declined') on ACTIVE
    v_grant_and_request   uuid;   -- (true,  'requested') — designed, per cancel_capture_request
    -- Illegitimate but deliberately NOT swept: clause B's value scope is what spares it.
    v_declined_left       uuid;   -- (false, 'declined') on LEFT — an admin decision that rode through an exit
    v_count               integer;
    v_detail              text;   -- which rows, or which columns, moved — for the blast-radius messages
    v_def                 text;   -- an APPLIED body, read back out of pg_proc
    v_shape               text;   -- that body's code projection + its security_definer / search_path posture
    v_canonical           text;   -- the same shape, snapshotted from the canonical bodies before pass 1
begin
    -- Read the fixture back across the \i boundary. Both INTO STRICT and pg_temp.bf raise rather than
    -- hand back a NULL, so a mistyped label fails loud as a typo instead of quietly re-reporting
    -- itself as a backfill defect three assertions later.
    select b.click_id into strict v_click from pg_temp.bf_ids b where b.label = 'bf-wedged-removed';
    v_wedged_removed    := pg_temp.bf('bf-wedged-removed');
    v_wedged_left       := pg_temp.bf('bf-wedged-left');
    v_wedged_active     := pg_temp.bf('bf-wedged-active');
    v_abandoned_left    := pg_temp.bf('bf-abandoned-left');
    v_abandoned_removed := pg_temp.bf('bf-abandoned-removed');
    v_abandoned_pending := pg_temp.bf('bf-abandoned-pending');
    v_live_request      := pg_temp.bf('bf-live-request');
    v_grandfathered     := pg_temp.bf('bf-grandfathered');
    v_approved_holder   := pg_temp.bf('bf-approved-holder');
    v_selfgrant_holder  := pg_temp.bf('bf-selfgrant-holder');
    v_declined          := pg_temp.bf('bf-declined');
    v_grant_and_request := pg_temp.bf('bf-grant-and-request');
    v_declined_left     := pg_temp.bf('bf-declined-left');

    -- EVERY per-row check below compares the FULL (state, can_capture, capture_request_state) triple
    -- against the one recorded at seed time, and never the stamp on its own. The stamp-only version
    -- of these assertions was blind to the one mutation of this migration that fails OPEN — clause A
    -- growing `can_capture = true` in its SET list, which grants the photographer role to three
    -- fixture memberships including a REMOVED one, and which every other check here also misses (the
    -- residue predicate below matches can_capture = false and stops seeing the rows the moment they
    -- widen; the idempotence snapshot is taken after pass 1 and has nothing to diff). can_capture is
    -- what the client assembles its recognition union from, so widening it silently widens who may
    -- photograph whom. The full note is above pg_temp.bf_ids.
    --
    -- ---- REPAIRED: the dead-end shape, in every state ----
    assert pg_temp.triple_of(v_click, v_wedged_removed) = pg_temp.expected_triple('bf-wedged-removed'),
        'CASE G FAILED: the removed membership stamped approved at can_capture=false did not come out '
        'at ' || pg_temp.expected_triple('bf-wedged-removed') || ' — got '
        || coalesce(pg_temp.triple_of(v_click, v_wedged_removed), '<row missing>');
    assert pg_temp.triple_of(v_click, v_wedged_left) = pg_temp.expected_triple('bf-wedged-left'),
        'CASE G FAILED: the left membership stamped self_granted at can_capture=false did not come out '
        'at ' || pg_temp.expected_triple('bf-wedged-left') || ' — got '
        || coalesce(pg_temp.triple_of(v_click, v_wedged_left), '<row missing>');
    assert pg_temp.triple_of(v_click, v_wedged_active) = pg_temp.expected_triple('bf-wedged-active'),
        'CASE G FAILED: an ALREADY-REJOINED wedged membership did not come out at '
        || pg_temp.expected_triple('bf-wedged-active') || ' — clause A is deliberately NOT scoped by '
        'state, because scoping it to the exit states would leave exactly the rows that have already '
        'fired; and it must repair the STAMP ONLY, because handing the grant back would authorise a '
        'photographer no admin approved (got '
        || coalesce(pg_temp.triple_of(v_click, v_wedged_active), '<row missing>') || ')';

    -- ---- REPAIRED: the abandoned request, in every NON-ACTIVE state ----
    assert pg_temp.triple_of(v_click, v_abandoned_left) = pg_temp.expected_triple('bf-abandoned-left'),
        'CASE G FAILED: an abandoned request on a LEFT membership did not come out at '
        || pg_temp.expected_triple('bf-abandoned-left') || ' — got '
        || coalesce(pg_temp.triple_of(v_click, v_abandoned_left), '<row missing>');
    assert pg_temp.triple_of(v_click, v_abandoned_removed) = pg_temp.expected_triple('bf-abandoned-removed'),
        'CASE G FAILED: an abandoned request on a REMOVED membership did not come out at '
        || pg_temp.expected_triple('bf-abandoned-removed') || ' — got '
        || coalesce(pg_temp.triple_of(v_click, v_abandoned_removed), '<row missing>');
    -- The row the widened `state <> 'active'` scope exists for. request_capture is the ONLY writer of
    -- 'requested' and its UPDATE carries `and state = 'active'`, so a PENDING membership can never
    -- hold this stamp legitimately — it can only have ridden in through an exit and a re-join.
    assert pg_temp.triple_of(v_click, v_abandoned_pending) = pg_temp.expected_triple('bf-abandoned-pending'),
        'CASE G FAILED: an abandoned request on a PENDING membership was not cleared — clause B is '
        'scoped `state <> ''active''` and not `state in (''left'',''removed'')` precisely because a '
        'member who exits while requested and RE-JOINS before this migration runs lands in pending; '
        'the narrow form leaves the phantom standing, to re-enter the admin queue on re-admission '
        '(expected ' || pg_temp.expected_triple('bf-abandoned-pending') || ', got '
        || coalesce(pg_temp.triple_of(v_click, v_abandoned_pending), '<row missing>') || ')';

    -- ---- UNTOUCHED: a LIVE outstanding ask. THE BOUNDARY the widened clause B must still respect,
    -- and the reason clause B carries a state scope at all while clause A carries none: (false,
    -- 'requested') is ILLEGITIMATE in every state except 'active', where it is the ordinary shape of a
    -- member waiting on an admin. Widening 'left'/'removed' to "not active" reaches one more state; it
    -- does not reach this one, and must not.
    assert pg_temp.triple_of(v_click, v_live_request) = pg_temp.expected_triple('bf-live-request'),
        'CASE G FAILED: the backfill CANCELLED a real outstanding request on an ACTIVE membership — '
        'clause B must stay scoped to `state <> ''active''`, because (false, requested) on a live '
        'membership is a perfectly legitimate ask and an unscoped sweep would silently withdraw every '
        'pending request in the database (expected '
        || pg_temp.expected_triple('bf-live-request') || ', got '
        || coalesce(pg_temp.triple_of(v_click, v_live_request), '<row missing>') || ')';

    -- ---- UNTOUCHED: every legitimate combination ----
    -- The grandfathered shape create_click mints for a founding admin. On the STAMP alone this one
    -- cannot fail — 'none' is also what the backfill writes — so the can_capture half of the triple
    -- is the only thing holding it, and it is the half that moves if either clause ever loses a guard
    -- and starts writing columns it has no business touching.
    assert pg_temp.triple_of(v_click, v_grandfathered) = pg_temp.expected_triple('bf-grandfathered'),
        'CASE G FAILED: the grandfathered (can_capture=true, none) shape was disturbed — expected '
        || pg_temp.expected_triple('bf-grandfathered') || ', got '
        || coalesce(pg_temp.triple_of(v_click, v_grandfathered), '<row missing>');
    assert pg_temp.triple_of(v_click, v_approved_holder) = pg_temp.expected_triple('bf-approved-holder'),
        'CASE G FAILED: a real approved grant was swept — the backfill must only ever match '
        'can_capture = false (expected ' || pg_temp.expected_triple('bf-approved-holder') || ', got '
        || coalesce(pg_temp.triple_of(v_click, v_approved_holder), '<row missing>') || ')';
    assert pg_temp.triple_of(v_click, v_selfgrant_holder) = pg_temp.expected_triple('bf-selfgrant-holder'),
        'CASE G FAILED: a real self-granted admin grant was swept (expected '
        || pg_temp.expected_triple('bf-selfgrant-holder') || ', got '
        || coalesce(pg_temp.triple_of(v_click, v_selfgrant_holder), '<row missing>') || ')';
    assert pg_temp.triple_of(v_click, v_declined) = pg_temp.expected_triple('bf-declined'),
        'CASE G FAILED: an admin decline was erased — declined is an admin''s decision and the '
        'backfill has no business rewriting it (expected '
        || pg_temp.expected_triple('bf-declined') || ', got '
        || coalesce(pg_temp.triple_of(v_click, v_declined), '<row missing>') || ')';
    assert pg_temp.triple_of(v_click, v_grant_and_request) = pg_temp.expected_triple('bf-grant-and-request'),
        'CASE G FAILED: the designed (can_capture=true, requested) shape was swept — '
        'cancel_capture_request documents it as legitimate: a grandfathered holder may still ask '
        '(expected ' || pg_temp.expected_triple('bf-grant-and-request') || ', got '
        || coalesce(pg_temp.triple_of(v_click, v_grant_and_request), '<row missing>') || ')';

    -- ---- UNTOUCHED, AND NOT BECAUSE IT IS LEGITIMATE: a decline that rode through an exit ----
    -- (left, false, 'declined') is a shape no live path can write — decline_capture stamps it only
    -- `where ... and state = 'active'` — so it is reachable ONLY by being declined while active and
    -- then exiting, back when neither exit RPC touched the stamp. Illegitimate by exactly the
    -- argument clause B rests on for 'requested', and swept by neither clause ON PURPOSE.
    --
    -- This is the row that pins clause B's VALUE scope, which nothing else here holds. Drop
    -- `capture_request_state = 'requested'` from clause B, leaving `where state <> 'active'`, and
    -- every other fixture row is content: the non-active rows all expect 'none' after the sweep
    -- anyway. Only this one goes red — and it must, because the shipped backfill would then erase an
    -- admin's decision on every left or removed membership in the database. capture_request_state is
    -- the ONLY persisted record of that decision (approve_capture and decline_capture write no
    -- audit_log row), which is the same reason the migration's section 3 refuses 'declined' as a
    -- landing value for clause A.
    assert pg_temp.triple_of(v_click, v_declined_left) = pg_temp.expected_triple('bf-declined-left'),
        'CASE G FAILED: an admin decline that rode through an EXIT was erased — clause B is scoped to '
        'capture_request_state = ''requested'' as well as to state, and dropping the value scope makes '
        'the sweep cancel real admin decisions on every non-active membership; the stamp is the only '
        'record there is that an admin ever ruled (expected '
        || pg_temp.expected_triple('bf-declined-left') || ', got '
        || coalesce(pg_temp.triple_of(v_click, v_declined_left), '<row missing>') || ')';

    -- ---- THE MIGRATION'S RESTATED FUNCTION BODIES ARE THE LIVE ONES NOW ----
    -- The migration restates both bodies verbatim so a from-zero `db reset` chain carries the fix
    -- (ADR-0050). Cases A-F ran against the CANONICAL files, \i'd at the top of this test, so without
    -- these two assertions the restatements are dead text as far as the suite is concerned: revert
    -- `capture_request_state = 'none'` in the MIGRATION only, leave supabase/schema/functions/
    -- correct, and every other case still passes — while a freshly built database comes up carrying
    -- the bug in full.
    --
    -- 0090's test argues at length against grepping pg_proc.prosrc, and it is right about behaviour:
    -- a body can contain every expected string and still do the wrong thing, so behaviour must be
    -- asserted by calling the function. That argument does not apply here, and the difference is
    -- worth being precise about. The migration's bodies are supposed to be the SAME TEXT as the
    -- canonical files, whose behaviour cases A-F have already exercised end to end. What is left to
    -- check is not "does this body behave" but "did the file's text actually land in the database" —
    -- a provenance question, and text is the only instrument that answers it.
    --
    -- THE PRIMARY INSTRUMENT IS AN EQUALITY, not a keyword match. A regex proves the migration's text
    -- landed; it cannot prove that text MATCHES the canonical body it restates, and everything in
    -- these two bodies except the one added line is restated text that a regex never looks at — the
    -- UPDATE's state filter, the pending-join notification guard, the `get diagnostics` stamp, the
    -- grant drop itself (part 1b walks what each one costs when it goes missing). So each body is
    -- compared WHOLE against the canonical one snapshotted in part 1b, through pg_temp.fn_shape: the
    -- body's code projection (comments dropped, whitespace collapsed — see pg_temp.code_only for why
    -- comment text legitimately differs while behaviour does not) plus its security_definer and
    -- search_path posture, so a restatement that lost `security definer` or the pinned empty
    -- search_path is caught in the same breath.
    --
    -- THE REGEXES STAY, and they are not redundant. Equality is silent about the one case where both
    -- texts are wrong together: revert the fix in the canonical file AND in the migration, and the
    -- two still match. Cases A-F would catch that by behaviour, and these two catch it by name, at
    -- the exact site, with a message that says what is missing. Each instrument covers the other's
    -- blind spot. The regexes are anchored on the assignment with whitespace tolerance, so
    -- re-aligning the SET list (which happens the moment a longer column name joins it) does not go
    -- red for nothing. Same shape as 0086 CASE J.
    select b.shape into strict v_canonical
      from pg_temp.bf_canonical_shape b where b.fn = 'public.leave_click(uuid)';
    v_shape := pg_temp.fn_shape('public.leave_click(uuid)');
    assert v_shape = v_canonical,
        'CASE G FAILED: the leave_click the MIGRATION applied is not the canonical leave_click — the '
        'migration restates the body so a from-zero db reset chain carries the fix, and its copy has '
        'drifted from supabase/schema/functions/leave_click.sql (in code, in SECURITY DEFINER or in '
        'the pinned search_path; comments are excluded). A database built from the migration chain '
        'alone would not be the database this suite tested. Diff it with: select prosrc from pg_proc '
        'where oid = to_regprocedure(''public.leave_click(uuid)'')';
    select b.shape into strict v_canonical
      from pg_temp.bf_canonical_shape b where b.fn = 'public.remove_member(uuid,uuid)';
    v_shape := pg_temp.fn_shape('public.remove_member(uuid,uuid)');
    assert v_shape = v_canonical,
        'CASE G FAILED: the remove_member the MIGRATION applied is not the canonical remove_member — '
        'the same blind spot as leave_click above, on the function with more to lose: its UPDATE''s '
        'state filter, the v_prior_state = ''pending'' rejection-notification guard and the '
        'get diagnostics idempotency stamp are all restated text, all invisible to a keyword match, '
        'and all load-bearing. Diff it with: select prosrc from pg_proc where oid = '
        'to_regprocedure(''public.remove_member(uuid,uuid)'')';

    select p.prosrc into strict v_def
      from pg_proc p where p.oid = to_regprocedure('public.leave_click(uuid)')::oid;
    assert v_def ~ 'capture_request_state\s*=\s*''none''',
        'CASE G FAILED: the leave_click body the MIGRATION applied does not reset '
        'capture_request_state — the canonical file carries the fix, but a database built from the '
        'migration chain alone would still wedge every returning member';
    select p.prosrc into strict v_def
      from pg_proc p where p.oid = to_regprocedure('public.remove_member(uuid,uuid)')::oid;
    assert v_def ~ 'capture_request_state\s*=\s*''none''',
        'CASE G FAILED: the remove_member body the MIGRATION applied does not reset '
        'capture_request_state — the same defect on the admin side, and the same blind spot: the '
        'canonical file and the migration''s restatement of it can drift apart in silence';

    -- ---- IDEMPOTENT: the SECOND apply of the whole migration moved nothing ----
    -- Section 3 claims the backfill is idempotent by construction — pure UPDATEs with self-limiting
    -- predicates, no guard flag, no DO block, no IF NOT EXISTS. This is that claim under test on the
    -- shipped file rather than on a copy of two of its statements, and it is a diff of the WHOLE
    -- membership table against the pass-1 snapshot, so it also catches a second apply that rewrites
    -- some row the first pass had already repaired.
    --
    -- ITS BASELINE IS TAKEN BETWEEN THE PASSES, which is the right baseline for the question it asks
    -- and the wrong one for any other — a pass-1 widening is already inside pg_temp.bf_after_pass1 and
    -- diffs to zero here, so this check says nothing whatever about what pass 1 did. Pass 1 is the
    -- blast-radius pair's business, below, against the pre-\i snapshot. Naming that blind spot out
    -- loud because the identical one, unnamed, is how `is_admin = true` in clause A survived every
    -- assertion in this file until the pre-\i snapshot was added.
    select count(*) into v_count from (
        (select s.id, s.account_id, s.click_id, s.state, s.can_capture, s.is_admin, s.capture_request_state
           from pg_temp.bf_after_pass1 s
          except
         select m.id, m.account_id, m.click_id, m.state, m.can_capture, m.is_admin, m.capture_request_state
           from public.membership m)
        union all
        (select m.id, m.account_id, m.click_id, m.state, m.can_capture, m.is_admin, m.capture_request_state
           from public.membership m
          except
         select s.id, s.account_id, s.click_id, s.state, s.can_capture, s.is_admin, s.capture_request_state
           from pg_temp.bf_after_pass1 s)
    ) d;
    assert v_count = 0,
        'CASE G FAILED: applying the migration a SECOND time moved ' || v_count || ' membership '
        'row(s) — the backfill is meant to be idempotent by construction, so a re-apply (a re-run '
        'migration, a replayed chain, a repeated deploy) must be a no-op';

    -- ---- BLAST RADIUS: EXACTLY the owed rows moved, and on those rows ONLY the stamp moved ----
    -- These two are the whole-table complement of the per-row triples, and between them they close a
    -- CLASS rather than a column. Everything else in this case looks at hand-enumerated rows through
    -- hand-enumerated columns: pg_temp.triple carries three of public.membership's dozen, the residue
    -- check names two of them, and the pass-2 diff names seven but baselines AFTER pass 1. Add
    -- `is_admin = true` to clause A's SET list and every one of those stays green — while a member who
    -- holds nothing is handed admit_member, remove_member, approve_capture and set_admin, because
    -- public.is_admin (supabase/schema/functions/is_admin.sql) asks only for `state = 'active'` and
    -- `is_admin`, and the bf-wedged-active fixture is active. Same fail-open shape as the
    -- `can_capture = true` mutation the triples exist for, one column over; widening the triple to a
    -- quad would close is_admin and only move the hole along to the column after that.
    --
    -- So both assertions are written against pg_temp.bf_before_apply — the whole table, every column,
    -- snapshotted before the first \i — and neither names a column of public.membership except the one
    -- column the backfill is licensed to write:
    --
    --   (a) the set of rows whose CONTENTS changed is exactly the set the backfill owes a repair,
    --       derived from the snapshot and the seeded expectations alone and never from the post-apply
    --       table (which would be checking the backfill against itself). A clause that reaches a row
    --       nobody enumerated — a CASE A-F membership, an unrelated Click, a live staging row — has
    --       nowhere to hide here, and this is the ONLY assertion in the file that can say so.
    --   (b) on the rows that did move, capture_request_state is the only key that differs. state,
    --       can_capture, is_admin, receive_scope, admitted_at, the name ciphertexts — and any column
    --       added to public.membership after this was written — are all compared without being named,
    --       via to_jsonb minus the one permitted key, so the assertion grows with the table instead of
    --       waiting for someone to remember it.
    --
    -- THE BOUNDARY, stated so the closure is not read as wider than it is: this pair covers EVERY
    -- COLUMN of public.membership, not every effect. The snapshot is of that one table, so a backfill
    -- clause that started writing a DIFFERENT table (click.needs_rotation, optin, account) is invisible
    -- here, as is a DDL mutation inside the migration — dropping the capture_request_state check
    -- constraint, altering a column default. Both are outside the fail-open class this was written to
    -- close; neither is covered, and neither should be assumed to be.
    --
    -- The per-row triples above stay exactly as they are. A whole-table diff can only say THAT
    -- something moved which should not have; the triples say which row was meant to end up where, and
    -- why. The pair is what makes a failure diagnosable rather than merely detected.
    --
    -- (a) THE SET-OF-ROWS HALF. Both inputs are fixed before the migration runs — the pre-\i snapshot
    -- and the expectations seeded alongside it — so this compares the backfill against a statement of
    -- intent, not against its own output.
    with changed as (
        -- Rows whose whole-row contents differ between the pre-apply snapshot and now, plus any row
        -- that appeared or vanished outright: a backfill of this shape inserts and deletes nothing, so
        -- an id on one side only is a change like any other.
        select m.id
          from public.membership m
          join pg_temp.bf_before_apply s on s.id = m.id
         where to_jsonb(m) is distinct from s.row_json
        union
        select m.id
          from public.membership m
         where not exists (select 1 from pg_temp.bf_before_apply s where s.id = m.id)
        union
        select s.id
          from pg_temp.bf_before_apply s
         where not exists (select 1 from public.membership m where m.id = s.id)
    ),
    owed as (
        -- The rows the backfill is SUPPOSED to move. A fixture row is owed a move exactly when the
        -- stamp it was seeded with is not the stamp it is expected to end at. Both inputs are
        -- pre-apply — the snapshot and pg_temp.bf_ids — so this set is fully determined before the
        -- migration ever runs.
        select s.id
          from pg_temp.bf_before_apply s
          join pg_temp.bf_ids b
            on b.account_id = (s.row_json ->> 'account_id')::uuid
           and b.click_id   = (s.row_json ->> 'click_id')::uuid
         where s.row_json ->> 'capture_request_state' is distinct from b.expect_stamp
        union
        -- PLUS any PRE-EXISTING row anywhere in the database that the shipped backfill legitimately
        -- matches, whether or not this file seeded it. Without this branch the assertion silently
        -- narrows to "no repairable residue exists outside the fixture", which is true on a from-zero
        -- CI chain and FALSE against a populated database: the migration header records that clause A
        -- matches exactly one real row on staging, so running this file inside a rollback there —
        -- the house validation practice, and the reason the assertions elsewhere use floors rather
        -- than equalities — would go red on a correct migration. That would make the file's own claim
        -- that it holds wherever it is run untrue, and would teach whoever hit it to distrust the
        -- assertion rather than the code.
        --
        -- These two predicates are a COPY of the migration's, and unlike CASE G's backfill (which is
        -- the artifact under test and therefore must be the shipped file) a copy is correct here: this
        -- is a statement of INTENT to compare the shipped behaviour against, so it must be independent
        -- of it. That independence is what preserves the catch — a clause mutated to reach further,
        -- say clause A losing `can_capture = false` and sweeping legitimate (true,'approved') holders,
        -- moves rows this copy does NOT list, so they land in `changed`, miss `owed`, and still fail.
        select s.id
          from pg_temp.bf_before_apply s
         where (    s.row_json ->> 'capture_request_state' in ('approved', 'self_granted')
                and (s.row_json ->> 'can_capture')::boolean = false)
            or (    s.row_json ->> 'capture_request_state' = 'requested'
                and s.row_json ->> 'state' <> 'active')
    ),
    wrong as (
        select c.id, 'MOVED, and the backfill owed it nothing' as why
          from changed c
         where not exists (select 1 from owed o where o.id = c.id)
        union all
        select o.id, 'was owed a repair and DID NOT move' as why
          from owed o
         where not exists (select 1 from changed c where c.id = o.id)
    )
    select count(*),
           coalesce(string_agg(coalesce(b.label, 'membership ' || w.id::text) || ' — ' || w.why,
                               '; ' order by w.why, w.id), '<none>')
      into v_count, v_detail
      from wrong w
      left join pg_temp.bf_before_apply s on s.id = w.id
      left join pg_temp.bf_ids b
             on b.account_id = (s.row_json ->> 'account_id')::uuid
            and b.click_id   = (s.row_json ->> 'click_id')::uuid;
    assert v_count = 0,
        'CASE G FAILED: the backfill did not move exactly the rows it owes — ' || v_count
        || ' row(s) on the wrong side of the line: ' || v_detail || '. A clause that repairs a row '
        'OUTSIDE the fixture set is invisible to every per-row assertion in this file, because those '
        'can only ever check the rows somebody enumerated; this is where that is caught';

    -- (b) THE COLUMN-AGNOSTIC HALF. capture_request_state is stripped from both sides and the rest of
    -- the row is compared whole, so this names no column of public.membership and therefore cannot go
    -- stale when one is added. is_admin is the sharpest instance today — see the note above — but the
    -- assertion knows nothing about is_admin, which is exactly the property being bought.
    select count(*),
           coalesce(string_agg(coalesce(b.label, 'membership ' || m.id::text) || ' also wrote ['
                               || pg_temp.changed_keys(s.row_json      - 'capture_request_state',
                                                       to_jsonb(m)     - 'capture_request_state')
                               || ']', '; ' order by m.id), '<none>')
      into v_count, v_detail
      from public.membership m
      join pg_temp.bf_before_apply s on s.id = m.id
      left join pg_temp.bf_ids b
             on b.account_id = m.account_id and b.click_id = m.click_id
     where (to_jsonb(m) - 'capture_request_state')
           is distinct from (s.row_json - 'capture_request_state');
    assert v_count = 0,
        'CASE G FAILED: the backfill wrote a column it holds no licence to write, on ' || v_count
        || ' row(s): ' || v_detail || '. capture_request_state is the ONLY column either clause may '
        'touch, in any state, ever. If the column named is is_admin, note what that mutation buys: '
        'public.is_admin asks only for state = ''active'' and is_admin, and bf-wedged-active IS '
        'active, so a membership that holds nothing has just been handed admit_member, remove_member, '
        'approve_capture and set_admin — the same fail-open shape as a widened can_capture, one '
        'column over';

    -- NO RESIDUE ANYWHERE. The complement of the idempotence check, and the one assertion that is an
    -- equality on a whole-database count: after the backfill NOTHING in public.membership may still
    -- hold an illegitimate shape. Both halves mirror the migration's clauses exactly, INCLUDING
    -- clause B's widened `state <> 'active'` scope — narrowing this predicate to the two exit states
    -- would under-report by exactly the pending row the widening exists to catch. True on a from-zero
    -- chain and true on staging alike.
    --
    -- Note what this cannot do, and why the per-row triples and the blast-radius pair above carry
    -- that weight instead. The first half matches `can_capture = false`, so a clause that repaired
    -- the stamp AND handed out the grant drops straight out of it — the count goes DOWN, not up. The
    -- second half never mentions can_capture at all, and neither half mentions is_admin or any other
    -- column. A residue sweep can only ever prove the illegitimate shapes are GONE; it is
    -- structurally incapable of proving that nothing else moved. This half of the case proves the
    -- backfill reached far enough; the pair above proves it reached no further.
    select count(*) into v_count
      from public.membership m
     where (m.can_capture = false and m.capture_request_state in ('approved', 'self_granted'))
        or (m.capture_request_state = 'requested' and m.state <> 'active');
    assert v_count = 0,
        'CASE G FAILED: ' || v_count || ' membership row(s) still carry a capture stamp that no '
        'legitimate path can produce — the backfill under-reached';

    raise notice 'PASS 0099 (case G): the SHIPPED migration repairs the wedged and abandoned shapes '
                 'in every state that matters, moves EXACTLY the rows it owes and no others, writes '
                 'no column but capture_request_state on any of them, leaves every legitimate '
                 'combination and an exited admin decline alone, applies twice without moving a row, '
                 'and lands function bodies byte-for-byte equal in code to the canonical ones';
end $$;

rollback;
