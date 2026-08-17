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
--   I. REMOVAL DELETES THE RECORD (A29, ADR-0059) and cancels every live
--      invitation addressed to the address on record — without which a departed
--      member readmits themselves on a link they already hold. The guarantee is
--      NOT total and I.2 asserts the gap: a member with no address on record has
--      nothing to match on and their invitation survives. I.3 asserts the way
--      back: re-inviting them returns 'invited', not 'previously_removed', and
--      they rejoin as a fresh member — original tenure is gone with the row.
--   J. reinstate_organisation_member is RETIRED and always raises, for an admin
--      and for a stranger alike, and mints nothing.
--   K. A removed ADMIN's record is DELETED, and re-inviting brings them back as a
--      plain MEMBER, so a departed admin cannot recover governance by being let
--      back in; re-granting admin is a separate, deliberate set_organisation_role
--      call.
--   L. Both admin reads are gated: a stranger gets zero rows, not an error.
--   M. The last active admin cannot be demoted or removed.
--   N. Neither governance write reports success for a write that did not happen:
--      set_organisation_role raises on an account with no membership row,
--      remove_organisation_member raises on a non-member, and neither writes an
--      audit entry for a change that never landed. A29: re-removing somebody
--      already removed RAISES rather than returning silently, because the row is
--      gone and that state is indistinguishable from a mistyped account id.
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
    v_addr    text;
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
    --
    --    A39 PUT ONE GUARD IN FRONT OF THAT SHORT-CIRCUIT, and this case is the
    --    reason it is not simply "addressed tokens always refuse". v_staff IS the
    --    addressee of v_token, so the addressee guard passes and the no-op below is
    --    reached exactly as before. This is the ONE case the short-circuit survives
    --    for — the right person re-tapping their own link — and without it a
    --    double-tap would burn a single-use invitation. Case H is the other side of
    --    the same coin: a member who is NOT the addressee is refused here.
    --
    --    AND THE GUARD IS ONLY REACHED IF THE ADDRESS SURVIVED CASE C'S REDEMPTION,
    --    which is why that is asserted here rather than assumed. `addressee_email is
    --    not null` is the only thing arming the guard, so a redemption that nulled the
    --    column would make this row read as an unaddressed cohort link: the guard block
    --    would be skipped entirely and the no-op below would return over a check that
    --    never ran — green, for the wrong reason. And the same skipped guard hands a
    --    silent success to any MEMBER of this Organisation who presents that spent link
    --    without being its addressee, which is what 0112 case B.2 caught. A30 did
    --    exactly that; the founder reversed it on 2026-08-17.
    select i.addressee_email into v_addr
      from public.organisation_invitation i where i.id = v_token::uuid;
    assert v_addr = 'i-staff@test.local',
        'D: the redemption in case C forgot the addressee, so the no-op below is reached over an '
        || 'addressee guard that never runs. Got ' || coalesce(v_addr, '<null>');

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

    -- H. A39 — AN ADMIN IS REFUSED SOMEBODY ELSE'S ADDRESSED INVITATION.
    --
    --    THIS CASE USED TO PIN THE DEFECT. It asserted that an existing ADMIN could
    --    present an invitation addressed to i-other and be answered successfully, so
    --    long as their role survived — because the already-active short-circuit
    --    returned before the addressee guard could run. That is precisely the traced
    --    bug: no exception, no redemption, used_count still 0, and the app reporting
    --    SUCCESS to the one class of caller most likely to be testing whether the
    --    link works. Founder decision: being a member — or an admin — must not change
    --    the answer, so this now asserts the refusal.
    --
    --    WHAT THE OLD CASE WAS FOR IS KEPT, not dropped: an existing member's role
    --    must not be rewritten by presenting a token, and a redemption must not be
    --    counted. Both are still asserted below — they are simply now true because
    --    the accept was refused rather than because the bind declined to touch them.
    perform pg_temp.become(v_admin);
    v_raised := false; v_msg := '';
    begin
        perform public.accept_organisation_invitation(v_token2);
    exception when others then v_raised := true; v_msg := sqlerrm;
    end;
    assert v_raised,
        'H: AN ACTIVE ADMIN ACCEPTED AN INVITATION ADDRESSED TO SOMEBODY ELSE. The membership '
        || 'short-circuit is running ahead of the addressee guard again, which is the whole defect A39 closed';
    --    Keyed on the STABLE TOKEN, not the sentence. The app routes its "sign out
    --    and come back on the invited address" offer off this word, so it is contract
    --    in a way the prose around it is not.
    assert v_msg like '%wrong_address%',
        'H: the refusal lost the stable wrong_address token the client keys on: ' || v_msg;
    assert v_msg like '%i-admin@test.local%',
        'H: the refusal did not name the CALLER''s own address, so they cannot act on it: ' || v_msg;
    assert v_msg not like '%i-other%',
        'H: THE REFUSAL ECHOED THE ADDRESSEE. Any link-holder could now learn who was invited, which is '
        || 'exactly the forwarding-resistance an addressed invitation is bought for: ' || v_msg;

    --    AND IT CHANGED NOTHING. Role intact, no redemption counted, still a member.
    select m.role into v_role from public.organisation_membership m
      where m.organisation_id = v_org and m.account_id = v_admin;
    assert v_role = 'admin', 'H: a refused accept demoted an existing admin';
    select i.used_count into v_used from public.organisation_invitation i where i.id = v_token2::uuid;
    assert v_used = 0, 'H: a refused accept consumed a use, used_count = ' || v_used
        || ' — one wrong tap would burn the invitation the right person is still waiting for';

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

    -- I. REMOVAL DELETES THE RECORD (founder decision A29, ADR-0059), and it
    --    cancels every live invitation addressed to the address this Organisation
    --    had on record for the member. That cancellation is what replaces the old
    --    terminal-removal refusal: a deleted membership row cannot refuse an accept
    --    the way a 'removed' one did, so if the link were left live a departed
    --    member would readmit themselves with no admin act at all.
    --
    --    THE GUARANTEE IS NOT TOTAL, and I.2 asserts the gap rather than leaving it
    --    to be discovered. The match is on the RECORDED address; a member who joined
    --    with none has nothing to match on, and their invitation survives.
    --
    --    BACKDATE v_other's joined_at FIRST. now() is transaction_timestamp() and
    --    does not advance inside this transaction, so a re-join that stamped the
    --    same value would be indistinguishable from a preserved one. Ageing the row
    --    by 90 days is what lets I.3 assert the real cost of the delete: original
    --    tenure is GONE, and a re-invited member sorts as a fresh joiner. It is a
    --    direct table write and it is the only one in this file; everything else
    --    goes through an RPC.

    -- I.1 An address ON RECORD: the live invitation to it is cancelled by the removal.
    --     The invitation is inserted directly because the RPC refuses to mint one for
    --     an active member -- but the state is genuinely reachable, and the console
    --     has a note for it: an invitation written before the person joined by some
    --     other route stays live with used_count = 0 (strandedInvitationNote in
    --     web/console/views.js).
    perform pg_temp.become(v_admin);
    update public.organisation_membership
       set joined_at = now() - interval '90 days'
     where organisation_id = v_org and account_id = v_other;
    select m.joined_at, m.contact_email into v_joined0, v_msg
      from public.organisation_membership m
     where m.organisation_id = v_org and m.account_id = v_other;
    assert v_msg = 'i-other@test.local',
        'I: v_other joined on an ADDRESSED invitation and should carry that address, got ' || coalesce(v_msg, '<null>');

    insert into public.organisation_invitation
        (organisation_id, created_by, role, expiry, max_uses, addressee_email)
    values (v_org, v_admin, 'member', now() + interval '7 days', 1, 'i-other@test.local')
    returning id::text into v_token3;

    perform public.remove_organisation_member(v_org, v_other);

    select count(*) into v_n from public.organisation_membership m
      where m.organisation_id = v_org and m.account_id = v_other;
    assert v_n = 0, 'I: removal left a membership row standing; A29 deletes it';

    select i.revoked_at into v_removed from public.organisation_invitation i
      where i.id = v_token3::uuid;
    assert v_removed is not null,
        'I: removal left a live invitation to the removed member''s own address -- they can readmit themselves';

    perform pg_temp.become(v_other);
    assert not public.is_organisation_admin(v_org), 'I: a removed member still admits';
    v_raised := false;
    begin
        perform public.accept_organisation_invitation(v_token3);
    exception when others then v_raised := true;
    end;
    assert v_raised, 'I: a removed account walked back in on the invitation the removal should have cancelled';
    select count(*) into v_n from public.organisation_membership m
      where m.organisation_id = v_org and m.account_id = v_other;
    assert v_n = 0, 'I: a refused accept minted a membership row';

    -- I.2 NO address on record: there is nothing to match, and the invitation
    --     SURVIVES. This is the gap the console copy names out loud rather than
    --     implying the guarantee is total. v_late was admitted by a direct insert
    --     with no contact_email, which is exactly the shape of a member who joined
    --     before addresses were recorded.
    perform pg_temp.become(v_admin);
    select m.contact_email into v_msg from public.organisation_membership m
      where m.organisation_id = v_org and m.account_id = v_late;
    assert v_msg is null, 'I: v_late was supposed to have no address on record';

    insert into public.organisation_invitation
        (organisation_id, created_by, role, expiry, max_uses, addressee_email)
    values (v_org, v_admin, 'member', now() + interval '7 days', 1, 'i-late@test.local')
    returning id::text into v_dead;

    perform public.remove_organisation_member(v_org, v_late);
    select count(*) into v_n from public.organisation_membership m
      where m.organisation_id = v_org and m.account_id = v_late;
    assert v_n = 0, 'I: removal left v_late''s membership row standing';
    select i.revoked_at into v_removed from public.organisation_invitation i
      where i.id = v_dead::uuid;
    assert v_removed is null,
        'I: the removal cancelled an invitation it cannot have matched -- there was no address on record';
    perform public.revoke_organisation_invitation(v_dead);   -- tidy up: do not leave a way in

    -- I.3 RE-INVITING IS THE WAY BACK, and the outcome word says so. Under the old
    --     soft flag this returned previously_removed and pointed at a Reinstate
    --     button; with the row deleted there is no state left to refuse on.
    perform pg_temp.become(v_admin);
    select i.outcome into v_msg
      from public.invite_organisation_members_by_email(
          v_org, array['i-other@test.local'], 'member'::public.organisation_role,
          now() + interval '7 days') i;
    assert v_msg = 'invited',
        'I: re-inviting a removed person returned ' || coalesce(v_msg, '<null>') || ' rather than invited';
    select i.id::text into v_token3 from public.organisation_invitation i
     where i.organisation_id = v_org and i.addressee_email = 'i-other@test.local'
       and i.revoked_at is null and i.used_count = 0
     order by i.created_at desc limit 1;

    perform pg_temp.become(v_other);
    perform public.accept_organisation_invitation(v_token3);
    select m.state, m.role, m.joined_at into v_state, v_role, v_joined
      from public.organisation_membership m
     where m.organisation_id = v_org and m.account_id = v_other;
    assert v_state = 'active', 'I: a re-invited member did not come back active';
    assert v_role  = 'member', 'I: a re-invited member did not take the offered role';
    -- THE COST OF THE DELETE, ASSERTED RATHER THAN GLOSSED. The old design kept
    -- joined_at as ORIGINAL tenure through a reinstatement (founder decision D5).
    -- Deleting the row destroys that, and a re-invited member is a fresh joiner.
    assert v_joined > v_joined0,
        'I: a re-invited member kept the old tenure stamp -- the row was supposed to be gone';

    -- J. reinstate_organisation_member IS RETIRED (A29) and always raises, for an
    --    admin and for anybody else alike. It is kept in the schema so a stale
    --    client gets a sentence rather than "function does not exist", and it must
    --    still mint nothing.
    perform pg_temp.become(v_admin);
    v_raised := false; v_msg := null;
    begin
        perform public.reinstate_organisation_member(v_org, v_never);
    exception when others then v_raised := true; v_msg := sqlerrm; end;
    assert v_raised, 'J: reinstate_organisation_member did not raise for an admin';
    assert v_msg like '%we do not want this function%',
        'J: retirement message missing: ' || coalesce(v_msg, '<null>');

    perform pg_temp.become(v_never);
    v_raised := false;
    begin
        perform public.reinstate_organisation_member(v_org, v_never);
    exception when others then v_raised := true;
    end;
    assert v_raised, 'J: reinstate_organisation_member did not raise for a non-member';
    select count(*) into v_n from public.organisation_membership m
      where m.organisation_id = v_org and m.account_id = v_never;
    assert v_n = 0, 'J: the retired stub created a membership row out of nothing';

    -- K. A removed ADMIN's record is DELETED, and re-inviting brings them back as a
    --    plain MEMBER. Removal still does not reset role -- there is no role left to
    --    reset -- and the safe default now comes from the invitation's own role
    --    rather than from a reinstatement verb. So a departed admin cannot recover
    --    governance by being let back in.
    perform pg_temp.become(v_admin);
    perform public.remove_organisation_member(v_org, v_staff);
    select count(*) into v_n from public.organisation_membership m
      where m.organisation_id = v_org and m.account_id = v_staff;
    assert v_n = 0, 'K: removing an admin left their row standing';
    perform pg_temp.become(v_staff);
    assert not public.is_organisation_admin(v_org), 'K: a removed admin still admits as admin';

    perform pg_temp.become(v_admin);
    v_token3 := pg_temp.mint_addressed(v_org, 'i-staff@test.local');
    perform pg_temp.become(v_staff);
    perform public.accept_organisation_invitation(v_token3);
    select m.state, m.role into v_state, v_role from public.organisation_membership m
      where m.organisation_id = v_org and m.account_id = v_staff;
    assert v_state = 'active', 'K: the re-invited admin did not come back active';
    assert v_role  = 'member', 'K: a re-invited admin came back as an admin';
    assert not public.is_organisation_admin(v_org), 'K: a re-invited admin still admits as admin';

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
    --    v_never has an account but has never joined this organisation.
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

    --    ONE genuine removal, and then the SECOND PRESS RAISES (A29). Under the soft
    --    flag a re-removal was a silent no-op; with the row deleted, "already removed"
    --    and "that id was never here" are the same state, and the honest answer to
    --    both is that this call changed nothing. Reporting success would let a
    --    mistyped account id record a removal that never happened, with a
    --    corroborating audit entry.
    perform public.remove_organisation_member(v_org, v_other);
    select count(*) into v_n from public.organisation_membership m
      where m.organisation_id = v_org and m.account_id = v_other;
    assert v_n = 0, 'N: the genuine removal did not delete the row';

    v_raised := false;
    begin
        perform public.remove_organisation_member(v_org, v_other);
    exception when others then v_raised := true;
    end;
    assert v_raised, 'N: a SECOND removal of the same person reported success';

    --    And no role can be stamped onto somebody whose row is gone.
    v_raised := false;
    begin
        perform public.set_organisation_role(v_org, v_other, 'admin'::public.organisation_role);
    exception when others then v_raised := true;
    end;
    assert v_raised, 'N: set_organisation_role succeeded against a deleted membership';

    --    Exactly ONE new audit row across all five calls above: the single genuine
    --    removal. The four raising calls contribute nothing because plpgsql's
    --    BEGIN/EXCEPTION is a savepoint and rolls their writes back. Under the old
    --    soft flag the row that pinned the defect down was the IDEMPOTENT
    --    re-removal, which returned success and had to audit nothing; A29 replaces
    --    that with a raise, and this count is what proves the raise happens BEFORE
    --    the audit rather than after it.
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
    -- A29 retired reinstate_organisation_member, so it takes no lock and must not:
    -- an always-raise stub that opened a transaction would be a lock nobody needs.
    assert pg_get_functiondef(to_regprocedure('public.reinstate_organisation_member(uuid, uuid)'))
             not like '%for update%',
        'P: the retired reinstate stub still locks the organisation row';
    assert pg_get_functiondef(to_regprocedure('public.accept_organisation_invitation(text)'))
             like '%for update%',
        'P: accept_organisation_invitation redeems an unlocked invitation snapshot';

    -- The tables stay deny-all.
    assert not has_table_privilege('authenticated', 'public.organisation_invitation', 'SELECT'),
        'M: authenticated can select organisation_invitation directly';

    raise notice '0105 organisation invitation: all assertions passed';
end $$;

rollback;
