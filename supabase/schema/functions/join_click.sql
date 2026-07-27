-- public.join_click
--
-- CANONICAL DEFINITION. This file is the single source of truth for this function: edit it IN
-- PLACE and git will diff it like any other source file, so a dropped line shows up red in
-- review instead of vanishing inside the database at apply time (ADR-0050).
--
-- Do NOT add a new migration to change this function. Migrations own tables, columns, types,
-- indexes, policies and data backfills; functions live here.
--
-- Resolved from migration history: defined 7 time(s) across 0007_clicks_membership_optin.sql, 0016_clicks_read_and_durable_invite.sql, 0017_membership_admit_and_pending.sql, 0055_receive_scope_category_default.sql, 0063_approval_notification_delivery.sql, 0066_member_request_inviter_notifications.sql, 0088_join_click_receive_scope_default.sql.
-- True-latest definition taken from 0088_join_click_receive_scope_default.sql.

-- 0088_join_click_receive_scope_default.sql
--
-- RESTORE the receive_scope CATEGORY DEFAULT to join_click, which migration 0063 dropped by
-- rebuilding the function from a stale base, and backfill the peer members who joined while it
-- was missing. Founder decision, 2026-07-19.
--
-- THE DEFECT, IN ONE LINE. A new member joining a PEER Click gets receive_scope 'mine' instead of
--   'all', so their Stream is effectively empty on arrival -- they see only photos of their own
--   people, in a symmetric cohort whose entire point is the shared stream. Nothing errors. The
--   feature simply looks dead.
--
-- HOW IT HAPPENED -- THE STALE-BASE TRAP, TWICE:
--
--   0055_receive_scope_category_default.sql. Introduced the rule in BOTH membership-minting RPCs:
--     create_click for the founder, join_click for a joiner. A fresh peer membership defaults to
--     'all'; school / family default to 'mine'. Correct, and covered by a repo test
--     (supabase/tests/0055_receive_scope_category_default.test.sql).
--
--   0063_approval_notification_delivery.sql. Needed to add member-request push notifications to
--     join_click. It issued CREATE OR REPLACE over a body copied from the PRE-0055 definition
--     (0017). The notification code it meant to add landed. The receive_scope code it did not
--     mean to touch SILENTLY VANISHED -- no error, no conflict, because CREATE OR REPLACE simply
--     accepts whatever body it is handed. Three lines were lost: the v_category declaration, the
--     category-resolving SELECT, and the receive_scope column + CASE in the INSERT.
--
--   0066_member_request_inviter_notifications.sql. Needed to add the invite creator to the
--     notification recipients. It correctly based itself on 0063 -- the true latest at that
--     moment -- and so faithfully INHERITED the omission. 0066 did nothing wrong; it copied a
--     body that was already missing the rule.
--
--   Net effect: the rule shipped in 0055, was gone by 0063, and has been absent ever since.
--
-- WHY NOBODY CAUGHT IT. The repo test at supabase/tests/0055_receive_scope_category_default.test.sql
--   asserts exactly this contract and FAILS on the deployed definition. It has never been executed
--   by CI. There is no SQL/pgTAP workflow in .github/workflows/ at all -- the gate is a known,
--   tracked gap (see the note in ios-ci.yml, issues #419 and #429; it is blocked on Docker
--   availability on the self-hosted runner). A test nobody runs did not stop the regression
--   shipping twice. That gap is NOT addressed here; this migration is the data/behaviour fix only.
--
-- HOW THIS MIGRATION AVOIDS REPEATING THE TRAP. The body below is 0066's -- the TRUE LATEST
--   definition, established by grepping every migration for a join_click definition site and
--   taking the highest ordinal that actually DEFINES it:
--     0007, 0016, 0017, 0055, 0063, 0066 define it; 0027 and 0086 only MENTION it in prose.
--   0066 is therefore the base, and the ONLY changes are the three pieces 0063 dropped. The
--   notification behaviour added by 0063 and 0066 is carried forward verbatim and untouched.
--
-- CREATE OR REPLACE, NEVER DROP. The signature is unchanged, so REPLACE is sufficient and
--   preserves privileges. This follows the 0032 precedent: a DROP + recreate is precisely how a
--   later security fix gets silently reverted, which is the same class of accident as the one
--   being repaired here.
--
-- THE CASE EXPRESSION IS create_click's, NOT A PARAPHRASE. It is copied from the LIVE create_click
--   (migration 0078, which is the true latest definition of THAT function -- 0055 is not), so the
--   two membership-minting paths cannot drift:
--       case when <category> = 'peer' then 'all'::public.receive_scope
--            else 'mine'::public.receive_scope end
--   The only difference is the operand: create_click reads the category from its p_category
--   PARAMETER, join_click resolves it from the Click row into v_category. Branch order, casts and
--   the else-fallback are identical. 'mine' as the else is the FAIL-CLOSED side: an unknown or
--   future category narrows the stream rather than opening it.
--
-- A RE-JOINER KEEPS THEIR PRIOR SCOPE. The ON CONFLICT path updates state ONLY -- it never writes
--   receive_scope. A member who left and returns keeps whatever scope they last chose; readmission
--   must not silently reset a deliberate choice. This is why receive_scope appears in the INSERT
--   values and nowhere in the DO UPDATE.
--
-- STATE-ONLY IS THE WHOLE WRITE SET, AND THAT IS DELIBERATE FOR EVERY OTHER COLUMN TOO (0101).
--   The audit behind 0099 and 0101 asked whether the conflict path should also scrub the columns a
--   re-joiner might carry back in. It should not, and the reason is the same in every case: the
--   idempotent no-op re-call by an ALREADY-PENDING or ALREADY-ACTIVE member goes through this exact
--   DO UPDATE, so an unscoped write here fires on a live membership and destroys live state.
--
--     receive_scope          -- NOT written. 0088's decision above, unchanged: a re-joiner keeps
--                               the scope they chose.
--     capture_request_state  -- NOT written. 0099 closed both exit doors (leave_click and
--                               remove_member reset it to 'none' alongside can_capture), so a
--                               re-joiner already arrives clean. Writing it here would need a CASE
--                               scoped to the 'left' branch, because an unscoped write on the
--                               no-op re-call would wipe a LIVE outstanding 'requested' or a
--                               legitimate 'approved'. Real complexity for a door already shut.
--     is_admin               -- NOT written. Same argument: both exit RPCs already clear it, and
--                               with 0101's `and state = 'active'` filter on set_admin no writer
--                               can put it back on a dead row. A belt here would fire on the no-op
--                               re-call and strip a live admin's rights.
--     admitted_at            -- NOT written, and this is the load-bearing one. With 0101 removing
--                               accept_capture's and set_admin's rogue activations, admit_member is
--                               the ONLY writer of the pending -> active edge and it re-stamps
--                               admitted_at on that edge. _stream_blob_deliverable_to is the only
--                               READER and it reads state = 'active' rows only, so a value carried
--                               through 'left' -> 'pending' is dead data that is always overwritten
--                               before it can be read. An unscoped write here would move an
--                               already-ACTIVE re-caller's window FORWARD and amputate history they
--                               legitimately hold -- exactly the harm admit_member's
--                               `and state = 'pending'` guard exists to prevent (0086's own
--                               comment) -- and it would make admitted_at a two-writer column,
--                               breaking the single-writer invariant with the very belt meant to
--                               protect it.
--
--   THIS IS ONLY SAFE BECAUSE 0101 REMOVED THE TWO ROGUE ACTIVATION PATHS. If a new pending ->
--   active writer is ever added, it MUST stamp admitted_at on the edge, or this decision has to be
--   revisited here.
--
-- THE BACKFILL, AND WHY IT IS SAFE. Every PEER, NON-ADMIN membership currently sitting at 'mine'
--   is moved to 'all'. The founder has never deliberately set a peer Click to only-my-people, so
--   every such row is a casualty of this bug rather than a preference being overwritten. The
--   backfill is deliberately NOT filtered by membership state or by the Click's archived_at:
--   a 'removed' or 'left' member, or a member of an archived Click, would otherwise carry the
--   defect dormant and have it surface later as a fresh mystery on readmission or unarchive.
--   Fixing them now costs nothing and removes a latent bug.
--   This cannot create a state the RPC surface would refuse: set_receive_scope (0047) permits
--   'all' for ANY member of a SYMMETRIC (family / peer) Click; the asymmetric cap that limits an
--   ordinary member to 'mine' applies only to category='school', which this backfill never touches.
--   Admin rows are excluded because they are already 'all' by create_click and are not the
--   affected population.
--
-- CONVENTIONS: additive + idempotent. CREATE OR REPLACE is idempotent by nature; the backfill
--   matches zero rows on any re-run because the rows it targets are no longer 'mine'. No table is
--   altered, no column added, no grant widened.

-- ===========================================================================
-- 1. join_click -- 0066's body, with the three pieces 0063 dropped restored
-- ===========================================================================
create or replace function public.join_click(p_invite_token text)
returns uuid
language plpgsql
security definer
set search_path = ''
as $function$
declare
    v_account_id    uuid := auth.uid();
    v_invite        public.invite%rowtype;
    v_membership_id uuid;
    v_inserted      boolean;
    v_prior_state   public.membership_state;
    v_category      public.click_category;   -- RESTORED (0055; dropped by 0063)
begin
    if v_account_id is null then
        raise exception 'join_click: no authenticated principal';
    end if;

    select * into v_invite from public.invite where id = p_invite_token::uuid;
    if not found then
        raise exception 'join_click: invalid invite';
    end if;
    if v_invite.revoked_at is not null then
        raise exception 'join_click: invite revoked';
    end if;
    if v_invite.expiry < now() then
        raise exception 'join_click: invite expired';
    end if;
    if v_invite.max_uses is not null and v_invite.used_count >= v_invite.max_uses then
        raise exception 'join_click: invite fully used';
    end if;

    -- RESTORED (0055; dropped by 0063). Resolve the Click AND its category in one read; an
    -- absent or archived Click still raises, exactly as the EXISTS check this replaces did --
    -- same guard, same fail-loud behaviour, one extra column. The category drives the
    -- receive_scope default below.
    select c.category into v_category
      from public.click c
     where c.id = v_invite.click_id and c.archived_at is null;
    if not found then
        raise exception 'join_click: click % not found or archived', v_invite.click_id;
    end if;

    select m.state into v_prior_state
      from public.membership m
     where m.account_id = v_account_id
       and m.click_id = v_invite.click_id;

    -- Mint membership PENDING on a fresh join (PROTOCOL.md §6.2 -- admission is admin-gated; an
    -- admin admits later, which distributes the group key). A voluntary leaver ('left') re-joining
    -- returns to 'pending' (must be re-admitted); an admin-removed ('removed') member stays
    -- removed (cannot self-rejoin); 'active'/'pending' are left unchanged (idempotent).
    --
    -- receive_scope on a FRESH join follows the category (0055, restored here by 0088): peer ->
    -- 'all' (symmetric whole-stream cohort); school / family -> 'mine' (a school's ordinary feed is
    -- own-people only -- the asymmetric gate in set_receive_scope caps a non-staff member at 'mine'
    -- regardless; family does not stream, so 'mine' is moot there). The CASE mirrors create_click
    -- (0078) so the two minting paths cannot drift.
    --
    -- A re-joining member KEEPS their prior receive_scope: the conflict path below updates state
    -- and NOTHING else. Readmission must not reset a scope the member deliberately chose.
    insert into public.membership (account_id, click_id, can_capture, is_admin, state, receive_scope)
    values (
        v_account_id, v_invite.click_id, false, false, 'pending',
        case when v_category = 'peer' then 'all'::public.receive_scope
             else 'mine'::public.receive_scope end
    )
    on conflict (account_id, click_id) do update
        set state = case
                      when public.membership.state = 'left' then 'pending'
                      else public.membership.state
                    end
    returning id, (xmax = 0) into v_membership_id, v_inserted;

    -- Count a redemption only on a genuinely new membership (xmax = 0 => INSERT).
    if v_inserted then
        update public.invite set used_count = used_count + 1 where id = v_invite.id;
    end if;

    -- Member-request notifications (0063), including the invite creator (0066). Carried forward
    -- verbatim: a fresh join or a genuine rejoin from 'left' notifies; a no-op re-call does not.
    if v_inserted or v_prior_state = 'left' then
        perform public._enqueue_approval_notification_for_admins(
            v_invite.click_id,
            'member-request',
            v_membership_id,
            v_invite.created_by
        );
    end if;

    return v_membership_id;
end;
$function$;

comment on function public.join_click(text) is
    'data-model.md §7.4 / PROTOCOL.md §6.2 -- joins a Click via a durable invite token; mints a PENDING membership and enqueues content-light member-request APNs notifications for active admins and the invite creator with registered push tokens. A FRESH membership takes its receive_scope from the Click category (migration 0055, restored by 0088 after 0063 dropped it): peer -> ''all'', school / family -> ''mine'', mirroring create_click (0078). A RE-JOINING member keeps their prior receive_scope -- the conflict path updates state only.';

-- EXECUTE posture, replayed in migration order. Never widen these.
revoke execute on function public.join_click(text)                             from public, anon;
grant execute on function public.join_click(text)                              to authenticated;
revoke execute on function public.join_click(text) from public, anon;
grant  execute on function public.join_click(text) to authenticated;
revoke execute on function public.join_click(text) from public, anon;
grant  execute on function public.join_click(text) to authenticated;
revoke execute on function public.join_click(text)                          from public, anon;
grant  execute on function public.join_click(text)                           to authenticated;
revoke execute on function public.join_click(text) from public, anon;
grant execute on function public.join_click(text) to authenticated;
-- ===========================================================================
-- 4. EXECUTE grants -- unchanged posture, re-issued for explicitness (0055 style)
-- ===========================================================================
-- CREATE OR REPLACE preserves existing privileges, so these are a no-op on a live database; they
-- are restated so a from-zero replay lands the same posture. Identical to the existing grants --
-- authenticated only. Nothing is widened.
revoke execute on function public.join_click(text) from public, anon;
grant  execute on function public.join_click(text) to authenticated;
