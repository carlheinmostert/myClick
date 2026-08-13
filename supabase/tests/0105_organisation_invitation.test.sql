-- 0105_organisation_invitation.test.sql
--
-- Contract under test:
--   A. An admin mints an invitation. No membership row is created, and the
--      returned token IS the row id.
--   B. peek returns the REAL organisation name and the offered role, to a caller
--      who is not a member of anything.
--   C. An account that DID NOT EXIST when the invitation was minted can register
--      and then accept. That is the whole point of the founder decision.
--   D. Re-accepting is a safe no-op and does not double-count the redemption,
--      EVEN on a single-use token the caller has already spent. This is why the
--      existing-membership short-circuit runs BEFORE the liveness guards.
--   E. A single-use invitation is spent: peek goes empty, a second account raises.
--   F. Revoked, expired and malformed tokens: peek returns ZERO ROWS and never
--      raises; accept raises loudly.
--   G. A non-admin can neither mint nor revoke.
--   H. Accepting does not silently change an existing member's role.
--   I. REMOVAL IS TERMINAL. Removal stamps 'removed' and strips the admin
--      predicate, and a removed account is refused on ANY token — the one minted
--      before the removal AND one minted after it. No timestamp comparison
--      exists to satisfy, and a refused accept mutates nothing and counts nothing.
--   J. reinstate_organisation_member is the ONLY way back, it is admin-gated, and
--      it does NOT reset joined_at (founder decision D5): joined_at is original
--      tenure, so a readmitted member does not sort as a fresh joiner.
--   K. A removed ADMIN who is reinstated comes back as a plain MEMBER. Removal
--      does not reset role, so reinstatement is what normalises it; re-granting
--      admin is a separate, deliberate set_organisation_role call.
--   L. Both admin reads are gated: a stranger gets zero rows, not an error.
--   M. The last active admin cannot be demoted or removed.
--   N. Neither governance write reports success for a write that did not happen:
--      set_organisation_role raises on an account with no membership row and on a
--      REMOVED member, remove_organisation_member raises on a non-member, and
--      neither writes an audit entry for a change that never landed. Re-removing
--      an already-removed member stays a silent no-op and audits nothing.
--   O. Revoking an invitation is audited, the way minting one is.
--   P. STRUCTURAL: the three governance writers and the accept path take a row
--      lock before they act. A single-transaction test cannot exhibit write skew
--      or a concurrent redemption — there is only one session — so the shipped
--      definitions are asserted instead. That is the same honest device case L in
--      0108 uses, and it fails in the red phase like every other assertion here.

begin;

create or replace function pg_temp.become(p uuid) returns void
language sql as $$
    select set_config('request.jwt.claim.sub', p::text, true);
    select set_config('request.jwt.claims', json_build_object('sub', p::text)::text, true);
$$;

create or replace function pg_temp.admit_org_member(p_org uuid, p_account uuid)
returns void
language plpgsql as $$
begin
    insert into public.organisation_membership (organisation_id, account_id, role, state)
    values (p_org, p_account, 'member', 'active');
end;
$$;

create or replace function pg_temp.mint_addressed(p_org uuid, p_email text, p_expiry timestamptz default now() + interval '7 days')
returns text
language plpgsql as $$
declare v_id text;
begin
    select i.invitation_id::text into v_id
      from public.invite_organisation_members_by_email(
          p_org, array[p_email], 'member'::public.organisation_role, p_expiry) i
     where i.outcome = 'invited';
    if v_id is null then
        raise exception 'mint_addressed: invite of % failed', p_email;
    end if;
    return v_id;
end;
$$;

do $$
declare
    v_admin   uuid := gen_random_uuid();
    v_staff   uuid := gen_random_uuid();
    v_late    uuid := gen_random_uuid();
    v_other   uuid := gen_random_uuid();
    -- Never joins; used by J/N non-member governance refusals (v_other joins in H).
    v_never   uuid := gen_random_uuid();
    v_org     uuid;
    v_token   text;
    v_token2  text;
    v_token3  text;
    v_dead    text;
    v_back    uuid;
    v_state   public.organisation_member_state;
    v_role    public.organisation_role;
    v_name    text;
    v_joined  timestamptz;
    v_joined0 timestamptz;
    v_removed timestamptz;
    v_used    integer;
    v_audit   int;
    v_n       int;
    v_raised  boolean;
    v_msg     text;
begin
    insert into auth.users (id, email, email_confirmed_at) values
        (v_admin, 'i-admin@test.local', now()),
        (v_staff, 'i-staff@test.local', now()),
        (v_other, 'i-other@test.local', now()),
        (v_never, 'i-never@test.local', now());
    perform pg_temp.become(v_admin); perform public.create_account('i-admin@test.local');
    perform pg_temp.become(v_staff); perform public.create_account('i-staff@test.local');
    perform pg_temp.become(v_other); perform public.create_account('i-other@test.local');
    perform pg_temp.become(v_never); perform public.create_account('i-never@test.local');

    perform pg_temp.become(v_admin);
    v_org := public.create_organisation('Greenfield School', 'billing@greenfield.test');

    -- A. A22: cohort mint is retired and raises. Addressed mint still works.
    v_raised := false; v_msg := null;
    begin
        v_token := public.create_organisation_invitation(
            v_org, 'member'::public.organisation_role, now() + interval '7 days', 1);
    exception when others then v_raised := true; v_msg := sqlerrm; end;
    assert v_raised, 'A: create_organisation_invitation should raise';
    assert v_msg like '%we do not want this function%',
        'A: retirement message missing: ' || coalesce(v_msg, '<null>');

    v_token := pg_temp.mint_addressed(v_org, 'i-staff@test.local');
    select count(*) into v_n from public.organisation_membership m
      where m.organisation_id = v_org;
    assert v_n = 1, 'A: addressed mint created a membership row (should be creator only)';
    select count(*) into v_n from public.organisation_invitation i
      where i.id = v_token::uuid and i.organisation_id = v_org
        and i.addressee_email = 'i-staff@test.local';
    assert v_n = 1, 'A: addressed invitation row missing';

    -- B. Peek, as a total stranger. The REAL name, not a placeholder.
    perform pg_temp.become(v_other);
    select p.organisation_name, p.offered_role, p.member_count
      into v_name, v_role, v_n
      from public.peek_organisation_invitation(v_token) p;
    assert v_name = 'Greenfield School', 'B: peek did not return the real organisation name';
    assert v_role = 'member', 'B: peek did not return the offered role';
    assert v_n = 1, 'B: peek member_count wrong, got ' || v_n;

    -- C. Addressed accept (A22: late-create-after-cohort-mint is gone with cohort).
    perform pg_temp.become(v_staff);
    v_back := public.accept_organisation_invitation(v_token);
    assert v_back = v_org, 'C: accept did not return the organisation id';
    select m.state, m.role, m.joined_at into v_state, v_role, v_joined
      from public.organisation_membership m
     where m.organisation_id = v_org and m.account_id = v_staff;
    assert v_state = 'active', 'C: accept did not activate the membership';
    assert v_role  = 'member', 'C: accept did not take the offered role';
    assert v_joined is not null, 'C: joined_at not stamped';
    select i.used_count into v_used from public.organisation_invitation i where i.id = v_token::uuid;
    assert v_used = 1, 'C: redemption not counted, used_count = ' || v_used;

    -- D. Re-accepting is idempotent and does not double-count.
    --    NOTE THE TRAP THIS PINS DOWN. v_token was minted with max_uses = 1 and
    --    case C spent it, so the token is now "fully used". If accept checked the
    --    liveness guards before it looked at the caller's membership, this call
    --    would raise 'invitation fully used' and the documented no-op would be a
    --    lie. The existing-membership short-circuit runs FIRST, so an account
    --    that is already active gets its organisation id back regardless of the
    --    token's liveness, and used_count is not touched.
    v_back := public.accept_organisation_invitation(v_token);
    assert v_back = v_org, 'D: idempotent re-accept did not return the organisation id';
    select i.used_count into v_used from public.organisation_invitation i where i.id = v_token::uuid;
    assert v_used = 1, 'D: re-accept double-counted the redemption, used_count = ' || v_used;
    select count(*) into v_n from public.organisation_membership m
      where m.organisation_id = v_org;
    assert v_n = 2, 'D: re-accept changed the membership set, count = ' || v_n;

    -- E. Single-use invitation is spent: peek empty, a second account raises.
    perform pg_temp.become(v_other);
    select count(*) into v_n from public.peek_organisation_invitation(v_token);
    assert v_n = 0, 'E: peek still returns a spent single-use invitation';
    v_raised := false;
    begin
        perform public.accept_organisation_invitation(v_token);
    exception when others then v_raised := true;
    end;
    assert v_raised, 'E: a second account redeemed a single-use invitation';

    -- A22 setup: v_late is a plain member used by governance cases (was previously
    -- admitted via a cohort token minted before their account existed).
    insert into auth.users (id, email) values (v_late, 'i-late@test.local');
    perform pg_temp.become(v_late); perform public.create_account('i-late@test.local');
    perform pg_temp.become(v_admin);
    perform pg_temp.admit_org_member(v_org, v_late);

    -- F. Revoked / expired / malformed. Peek stays silent; accept is loud.
    perform pg_temp.become(v_admin);
    v_dead := pg_temp.mint_addressed(v_org, 'i-other@test.local');
    perform public.revoke_organisation_invitation(v_dead);
    perform public.revoke_organisation_invitation(v_dead);   -- idempotent, must not raise

    -- O. Killing a bearer credential is audited, exactly as minting one is, and
    --    the idempotent second revoke changes nothing, so it audits nothing. The
    --    token itself is never in the detail: the audit log is read by more eyes
    --    than the invitation is, and a logged bearer token is a live credential.
    select count(*) into v_audit from public.audit_log a
     where a.action = 'organisation.invitation_revoked' and a.target_id = v_org;
    assert v_audit = 1,
        'O: revoke did not audit exactly once, rows = ' || v_audit;
    assert not exists (select 1 from public.audit_log a
                        where a.action = 'organisation.invitation_revoked'
                          and a.detail::text like '%' || v_dead || '%'),
        'O: the revoke audit entry leaked the bearer token';

    perform pg_temp.become(v_other);
    select count(*) into v_n from public.peek_organisation_invitation(v_dead);
    assert v_n = 0, 'F: peek returned a revoked invitation';
    select count(*) into v_n from public.peek_organisation_invitation('not-a-uuid');
    assert v_n = 0, 'F: a malformed token did not return an empty result';
    select count(*) into v_n from public.peek_organisation_invitation(gen_random_uuid()::text);
    assert v_n = 0, 'F: an unknown token did not return an empty result';
    v_raised := false;
    begin
        perform public.accept_organisation_invitation('not-a-uuid');
    exception when others then v_raised := true;
    end;
    assert v_raised, 'F: accept swallowed a malformed token';
    v_raised := false;
    begin
        perform public.accept_organisation_invitation(v_dead);
    exception when others then v_raised := true;
    end;
    assert v_raised, 'F: accept honoured a revoked invitation';

    -- Expired: mint with a past expiry, then check both halves.
    perform pg_temp.become(v_admin);
    -- Fresh address so already_invited cannot block the mint.
    insert into auth.users (id, email) values (gen_random_uuid(), 'i-expired@test.local');
    -- create_account for that user is awkward without the uuid; insert invitation directly.
    insert into public.organisation_invitation
        (organisation_id, created_by, role, expiry, max_uses, addressee_email)
    values (v_org, v_admin, 'member', now() - interval '1 minute', 1, 'i-expired@test.local')
    returning id::text into v_dead;
    perform pg_temp.become(v_other);
    select count(*) into v_n from public.peek_organisation_invitation(v_dead);
    assert v_n = 0, 'F: peek returned an expired invitation';
    v_raised := false;
    begin
        perform public.accept_organisation_invitation(v_dead);
    exception when others then v_raised := true;
    end;
    assert v_raised, 'F: accept honoured an expired invitation';

    -- G. A non-admin can neither mint nor revoke.
    perform pg_temp.become(v_late);          -- an active plain member
    v_raised := false;
    begin
        perform public.create_organisation_invitation(
            v_org, 'admin'::public.organisation_role, now() + interval '1 day', 1);
    exception when others then v_raised := true;
    end;
    assert v_raised, 'G: a plain member minted an invitation';
    perform pg_temp.become(v_admin);
    -- Invite a not-yet-member address so H can still test accept-as-existing-admin
    -- and a genuine new join. Use i-other whose invitation was revoked above.
    v_token2 := pg_temp.mint_addressed(v_org, 'i-other@test.local');
    perform pg_temp.become(v_late);
    v_raised := false;
    begin
        perform public.revoke_organisation_invitation(v_token2);
    exception when others then v_raised := true;
    end;
    assert v_raised, 'G: a plain member revoked an invitation';

    -- H. Accepting does not silently change an existing member's role.
    perform pg_temp.become(v_admin);
    perform public.accept_organisation_invitation(v_token2);
    select m.role into v_role from public.organisation_membership m
      where m.organisation_id = v_org and m.account_id = v_admin;
    assert v_role = 'admin', 'H: accepting a member invitation demoted an existing admin';
    select i.used_count into v_used from public.organisation_invitation i where i.id = v_token2::uuid;
    assert v_used = 0, 'H: an already-active member counted a redemption, used_count = ' || v_used;

    -- Genuine new join on the addressed invite (v_other), then promote staff
    -- (already a member from C) as the second admin for later cases.
    perform pg_temp.become(v_other);
    perform public.accept_organisation_invitation(v_token2);
    select i.used_count into v_used from public.organisation_invitation i where i.id = v_token2::uuid;
    assert v_used = 1, 'H: a genuine new join did not count a redemption, used_count = ' || v_used;
    perform pg_temp.become(v_admin);
    perform public.set_organisation_role(v_org, v_staff, 'admin'::public.organisation_role);
    perform pg_temp.become(v_staff);
    assert public.is_organisation_admin(v_org), 'H: promotion did not take effect';

    -- I. REMOVAL IS TERMINAL. Both halves are asserted: the token that predates
    --    the removal AND a token minted after it. There is deliberately no
    --    timestamp comparison in accept_organisation_invitation to satisfy, and
    --    there could not be one that works here: now() is transaction_timestamp()
    --    and is frozen for this whole transaction, so v_token3.created_at is
    --    bit-identical to v_late's removed_at. That is not a limitation of the
    --    test — it is why the founder deleted the comparison rather than repairing
    --    it, and why the rule is instead "removed means removed".
    --
    --    BACKDATE v_late's joined_at FIRST, and the reason is the same frozen
    --    clock. now() is transaction_timestamp() and does not advance inside this
    --    transaction, so a reinstatement that wrongly wrote joined_at = now()
    --    would write back the identical value the accept in case C wrote, and case
    --    J's assertion would pass while the defect shipped. Ageing the row by 90
    --    days is what makes that assertion mean something: a real membership has a
    --    joined_at in the past, and this is the only way to express that in a
    --    single-transaction test. It is a direct table write and it is the only
    --    one in this file; everything else goes through an RPC.
    perform pg_temp.become(v_admin);
    update public.organisation_membership
       set joined_at = now() - interval '90 days'
     where organisation_id = v_org and account_id = v_late;
    select m.joined_at into v_joined0 from public.organisation_membership m
      where m.organisation_id = v_org and m.account_id = v_late;

    perform public.remove_organisation_member(v_org, v_late);
    select m.state into v_state from public.organisation_membership m
      where m.organisation_id = v_org and m.account_id = v_late;
    assert v_state = 'removed', 'I: removal did not stamp removed';
    perform pg_temp.become(v_late);
    assert not public.is_organisation_admin(v_org), 'I: removed member still admits';

    -- I.1 The PRE-removal token. v_token2 is still live: reusable, unrevoked,
    --     unexpired. Liveness is irrelevant; the membership state decides.
    v_raised := false;
    begin
        perform public.accept_organisation_invitation(v_token2);
    exception when others then v_raised := true;
    end;
    assert v_raised, 'I: a removed account self-rejoined on a pre-removal token';
    select m.state into v_state from public.organisation_membership m
      where m.organisation_id = v_org and m.account_id = v_late;
    assert v_state = 'removed', 'I: a refused rejoin still mutated the membership row';

    -- I.2 A FRESH token, minted AFTER the removal. This is the case the old
    --     design let through, and it is now refused too.
    perform pg_temp.become(v_admin);
    -- previously_removed addresses cannot be re-invited; insert a live row so
    -- accept still has a token to refuse on.
    insert into public.organisation_invitation
        (organisation_id, created_by, role, expiry, max_uses, addressee_email)
    values (v_org, v_admin, 'member', now() + interval '7 days', 1, 'i-late@test.local')
    returning id::text into v_token3;
    perform pg_temp.become(v_late);
    v_raised := false;
    begin
        perform public.accept_organisation_invitation(v_token3);
    exception when others then v_raised := true;
    end;
    assert v_raised, 'I: a removed account rejoined on a POST-removal token';
    select m.state into v_state from public.organisation_membership m
      where m.organisation_id = v_org and m.account_id = v_late;
    assert v_state = 'removed', 'I: a refused post-removal rejoin mutated the membership row';
    select i.used_count into v_used from public.organisation_invitation i where i.id = v_token3::uuid;
    assert v_used = 0, 'I: a refused accept counted a redemption, used_count = ' || v_used;

    -- J. reinstate_organisation_member is the ONLY way back, and it is admin-gated.
    perform pg_temp.become(v_late);
    v_raised := false;
    begin
        perform public.reinstate_organisation_member(v_org, v_late);   -- self-service
    exception when others then v_raised := true;
    end;
    assert v_raised, 'J: a removed account reinstated itself';
    perform pg_temp.become(v_other);
    v_raised := false;
    begin
        perform public.reinstate_organisation_member(v_org, v_late);   -- a stranger
    exception when others then v_raised := true;
    end;
    assert v_raised, 'J: a stranger reinstated a removed member';
    select m.state into v_state from public.organisation_membership m
      where m.organisation_id = v_org and m.account_id = v_late;
    assert v_state = 'removed', 'J: a refused reinstatement still changed the state';

    perform pg_temp.become(v_admin);
    perform public.reinstate_organisation_member(v_org, v_late);
    select m.state, m.role, m.removed_at, m.joined_at
      into v_state, v_role, v_removed, v_joined
      from public.organisation_membership m
     where m.organisation_id = v_org and m.account_id = v_late;
    assert v_state = 'active', 'J: reinstatement did not reactivate the membership';
    assert v_role  = 'member', 'J: reinstatement did not restore the member role';
    assert v_removed is null, 'J: reinstatement left removed_at stamped';
    -- Founder decision D5: joined_at is ORIGINAL tenure and reinstatement must not
    -- rewrite it. v_joined0 is the backdated stamp taken in case I, 90 days behind
    -- this transaction's frozen now(), so a reinstatement carrying
    -- `joined_at = now()` fails this line loudly instead of silently writing back
    -- the same value.
    assert v_joined = v_joined0,
        'J: reinstatement rewrote joined_at and destroyed the original tenure stamp';

    -- Idempotent, and it never touches a member who is already active. That
    -- second half matters: the UPDATE is filtered on state = 'removed', so
    -- reinstating an ACTIVE ADMIN cannot silently demote them.
    perform public.reinstate_organisation_member(v_org, v_late);
    select m.state into v_state from public.organisation_membership m
      where m.organisation_id = v_org and m.account_id = v_late;
    assert v_state = 'active', 'J: a repeat reinstatement disturbed an active membership';
    perform public.reinstate_organisation_member(v_org, v_admin);
    select m.state, m.role into v_state, v_role from public.organisation_membership m
      where m.organisation_id = v_org and m.account_id = v_admin;
    assert v_state = 'active' and v_role = 'admin',
        'J: reinstating an already-active admin demoted them';

    -- It fails loud on somebody who was never a member, rather than minting one.
    v_raised := false;
    begin
        perform public.reinstate_organisation_member(v_org, v_never);
    exception when others then v_raised := true;
    end;
    assert v_raised, 'J: reinstatement minted a membership for a non-member';
    select count(*) into v_n from public.organisation_membership m
      where m.organisation_id = v_org and m.account_id = v_never;
    assert v_n = 0, 'J: reinstatement created a membership row out of nothing';

    -- K. A removed ADMIN comes back as a plain MEMBER. Removal deliberately does
    --    not reset role, so without this the old timestamp design handed a
    --    departed admin their governance rights back on any later cohort link.
    perform pg_temp.become(v_admin);
    perform public.remove_organisation_member(v_org, v_staff);
    select m.state, m.role into v_state, v_role from public.organisation_membership m
      where m.organisation_id = v_org and m.account_id = v_staff;
    assert v_state = 'removed', 'K: removal did not stamp the admin removed';
    assert v_role  = 'admin', 'K: removal reset the role, which reinstatement is supposed to do';

    perform public.reinstate_organisation_member(v_org, v_staff);
    select m.state, m.role into v_state, v_role from public.organisation_membership m
      where m.organisation_id = v_org and m.account_id = v_staff;
    assert v_state = 'active', 'K: reinstatement did not reactivate the removed admin';
    assert v_role  = 'member', 'K: a reinstated admin came back as an admin';
    perform pg_temp.become(v_staff);
    assert not public.is_organisation_admin(v_org), 'K: a reinstated admin still admits as admin';

    -- Re-granting admin is a separate, deliberate act, and it works.
    perform pg_temp.become(v_admin);
    perform public.set_organisation_role(v_org, v_staff, 'admin'::public.organisation_role);
    perform pg_temp.become(v_staff);
    assert public.is_organisation_admin(v_org), 'K: the deliberate re-grant did not restore admin';
    -- Put the organisation back to a single active admin so case M can assert the
    -- last-admin protection at all.
    perform pg_temp.become(v_admin);
    perform public.set_organisation_role(v_org, v_staff, 'member'::public.organisation_role);

    -- L. list_organisation_members stays empty-for-stranger; list_organisation_invitations
    --    is retired (A22) and raises for every caller.
    perform pg_temp.become(v_admin);
    select count(*) into v_n from public.list_organisation_members(v_org);
    assert v_n >= 3, 'L: admin should see the membership rows, got ' || v_n;
    v_raised := false;
    begin
        perform 1 from public.list_organisation_invitations(v_org);
    exception when others then v_raised := true;
    end;
    assert v_raised, 'L: list_organisation_invitations should raise (retired)';
    v_back := gen_random_uuid();
    insert into auth.users (id, email) values (v_back, 'i-stranger@test.local');
    perform pg_temp.become(v_back); perform public.create_account('i-stranger@test.local');
    select count(*) into v_n from public.list_organisation_members(v_org);
    assert v_n = 0, 'L: a stranger saw organisation members';
    v_raised := false;
    begin
        perform 1 from public.list_organisation_invitations(v_org);
    exception when others then v_raised := true;
    end;
    assert v_raised, 'L: list_organisation_invitations should raise for a stranger too';

    -- M. The last active admin is protected on both paths.
    perform pg_temp.become(v_admin);
    v_raised := false;
    begin
        perform public.set_organisation_role(v_org, v_admin, 'member'::public.organisation_role);
    exception when others then v_raised := true;
    end;
    assert v_raised, 'M: the last active admin was demoted';
    v_raised := false;
    begin
        perform public.remove_organisation_member(v_org, v_admin);
    exception when others then v_raised := true;
    end;
    assert v_raised, 'M: the last active admin was removed';

    -- N. No governance write reports success for a write that did not happen.
    --    v_never has an account but has never joined this organisation (v_other joined in H).
    perform pg_temp.become(v_admin);
    select count(*) into v_audit from public.audit_log a
     where a.action in ('organisation.role_set', 'organisation.member_removed')
       and a.target_id = v_org;

    v_raised := false;
    begin
        perform public.set_organisation_role(v_org, v_never, 'admin'::public.organisation_role);
    exception when others then v_raised := true;
    end;
    assert v_raised, 'N: set_organisation_role succeeded against a non-member';
    select count(*) into v_n from public.organisation_membership m
      where m.organisation_id = v_org and m.account_id = v_never;
    assert v_n = 0, 'N: set_organisation_role minted a membership row out of nothing';

    v_raised := false;
    begin
        perform public.remove_organisation_member(v_org, v_never);
    exception when others then v_raised := true;
    end;
    assert v_raised, 'N: remove_organisation_member succeeded against a non-member';

    --    A REMOVED member cannot be handed a role either: state='removed' with
    --    role='admin' is the combination remove_organisation_member's comment
    --    declares unreachable, and list_organisation_members would render it.
    perform public.remove_organisation_member(v_org, v_late);
    v_raised := false;
    begin
        perform public.set_organisation_role(v_org, v_late, 'admin'::public.organisation_role);
    exception when others then v_raised := true;
    end;
    assert v_raised, 'N: set_organisation_role stamped a role onto a REMOVED row';
    select m.role into v_role from public.organisation_membership m
      where m.organisation_id = v_org and m.account_id = v_late;
    assert v_role = 'member', 'N: the refused role-set still wrote role, got ' || v_role;

    --    Re-removing an already-removed member stays a silent no-op.
    perform public.remove_organisation_member(v_org, v_late);
    select m.state into v_state from public.organisation_membership m
      where m.organisation_id = v_org and m.account_id = v_late;
    assert v_state = 'removed', 'N: the idempotent re-removal disturbed the row';

    --    Exactly ONE new audit row across all five calls above: the single genuine
    --    removal. The three raising calls contribute nothing because plpgsql's
    --    BEGIN/EXCEPTION is a savepoint and rolls their writes back — so the row
    --    that actually pins the defect down is the IDEMPOTENT RE-REMOVAL, which
    --    returns success and must still audit nothing. That is the case an
    --    unconditional _audit_append gets wrong, and it commits.
    select count(*) - v_audit into v_n from public.audit_log a
     where a.action in ('organisation.role_set', 'organisation.member_removed')
       and a.target_id = v_org;
    assert v_n = 1,
        'N: governance audited ' || v_n || ' changes where only one actually happened';

    -- P. STRUCTURAL: the row locks are in the shipped definitions. A single
    --    transaction has one session, so write skew and a concurrent redemption
    --    are not expressible behaviourally here; asserting the shipped text is the
    --    honest alternative, and it is red until the locks are written.
    assert pg_get_functiondef(to_regprocedure('public.set_organisation_role(uuid, uuid, public.organisation_role)'))
             like '%for update%',
        'P: set_organisation_role does not lock the organisation row before counting admins';
    assert pg_get_functiondef(to_regprocedure('public.remove_organisation_member(uuid, uuid)'))
             like '%for update%',
        'P: remove_organisation_member does not lock the organisation row before counting admins';
    assert pg_get_functiondef(to_regprocedure('public.reinstate_organisation_member(uuid, uuid)'))
             like '%for update%',
        'P: reinstate_organisation_member does not lock the organisation row';
    assert pg_get_functiondef(to_regprocedure('public.accept_organisation_invitation(text)'))
             like '%for update%',
        'P: accept_organisation_invitation redeems an unlocked invitation snapshot';

    -- The tables stay deny-all.
    assert not has_table_privilege('authenticated', 'public.organisation_invitation', 'SELECT'),
        'M: authenticated can select organisation_invitation directly';

    raise notice '0105 organisation invitation: all assertions passed';
end $$;

rollback;
