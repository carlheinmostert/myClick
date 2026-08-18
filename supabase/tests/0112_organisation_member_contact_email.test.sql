-- 0112_organisation_member_contact_email.test.sql
--
-- ADR-0057 — the address an Organisation has on record for one of its members.
--
-- Contract under test:
--   A. Accepting an invitation records the account's CONFIRMED address with
--      provenance 'snapshot' and a non-null recorded_at. Break the insert and
--      every member who joins after this ships is a UUID again, silently — the
--      0112 backfill is one-shot and nothing else would notice.
--   B. IT IS A SNAPSHOT. Changing auth.users.email afterwards does NOT move the
--      recorded value. This is the founder decision the whole column exists to
--      implement, and the tempting "fix" is a join in the read.
--   C. create_organisation records the FOUNDER's own address. Without it every
--      Organisation founded after 0112 has a founding admin permanently rendered
--      as a UUID to their co-admins and masked on their own screen by "You".
--   D. An UNCONFIRMED address records nothing, the member still joins, and still
--      appears in the roster reading 'none_recorded'. Exclude the VALUE, never
--      the MEMBER (ADR-0046 §2.2 applied to a write).
--   E. An admin reads address, provenance, date and status back through
--      list_organisation_members, and the ROW COUNT is unchanged by the widening.
--   F. A plain member of the same Organisation gets ZERO ROWS — ADR-0046 §7's
--      explicitly rejected "return a member's email to any member".
--   G. remove_organisation_member DELETES the membership row (A29, ADR-0059), so
--      the address goes with it — and the AUDIT ROW keeps it, captured at write
--      time. That is the whole of what makes the delete acceptable: ADR-0057 §6
--      rejected erasing the address on removal partly because the console could no
--      longer say who was ejected, and the audit row is where that reading now
--      lives. Since A41 (0133) there is ONE audit log and the address lands in
--      public.audit_log BY DESIGN: exactly one row, carrying the RECORDED address
--      rather than a live lookup, at audience 'organisation' so the school can read
--      back who it removed. It is RETAINED, not erasable — nothing has ever deleted
--      an audit row here, which is why A29's "the other log was erasable" carve-out
--      could not survive the merge and had to be replaced rather than restated.
--   H. reinstate_organisation_member is RETIRED and always raises, so there is no
--      readmission path that could re-read an address off the account.
--   I. close_account erases the address in EVERY Organisation and the read reports
--      'account_closed' with a null address — while the membership row, its role
--      and its state are untouched. This is the ONLY eraser.
--   J. NEGATIVE CONTROLS on the two CHECKs. Each asserts the refusal AND that the
--      refusal names the right constraint, so a test cannot pass by being refused
--      for an unrelated reason.
--   K. NEGATIVE CONTROLS on the ratchet: an in-place edit of the address raises, an
--      in-place rewrite of the provenance raises, and erasure always passes.
--   L. ACL + STRUCTURE. anon and PUBLIC cannot execute the widened read,
--      authenticated still can, the auth.users resolver is executable by no
--      client role, the table itself is still deny-all, and the read's shipped
--      definition does not mention auth.users.
--   M. THE ERASURE RIGHT IS NOT HERE, and that is asserted rather than assumed:
--      no forget/record RPC exists and no forgotten-at column exists. ADR-0057 §8
--      records the obligation as owed. If somebody ships one, this test tells them
--      to go and read §8 first.

begin;

create or replace function pg_temp.become(p uuid) returns void
language sql as $$
    select set_config('request.jwt.claim.sub', p::text, true);
    select set_config('request.jwt.claims', json_build_object('sub', p::text)::text, true);
$$;

do $$
declare
    v_admin   uuid := gen_random_uuid();
    v_joiner  uuid := gen_random_uuid();
    v_unconf  uuid := gen_random_uuid();
    v_gone    uuid := gen_random_uuid();
    v_closer  uuid := gen_random_uuid();
    v_org     uuid;
    v_org2    uuid;
    v_token   text;
    v_token2  text;
    -- B.1's UNADDRESSED cohort token. Its own variable rather than a reuse of
    -- v_token2, which is still holding the v_org2 invitation minted in the setup.
    v_tok_open text;
    v_email   text;
    v_prov    public.organisation_contact_provenance;
    v_status  text;
    v_rec     timestamptz;
    v_state   public.organisation_member_state;
    v_role    public.organisation_role;
    v_removed timestamptz;
    v_n       int;
    v_count   integer;
    v_raised  boolean;
    v_err     text;
    -- Case G reads audit_log's own shipped comment back out of the catalogue. Its own
    -- variable rather than a reuse of v_err, which case H immediately loads with a
    -- refusal message and would make the two reads read like one.
    v_comment text;
    -- A date that is deliberately NOT now(). See the anchoring note in case G:
    -- now() is frozen for the whole transaction, so a recorded_at captured before
    -- an operation is byte-identical to the one a re-record would stamp, and
    -- comparing the two proves nothing at all. Anchoring the row to a value no
    -- writer would produce is what gives the G and H date assertions teeth.
    v_anchor  timestamptz := now() - interval '90 days';
begin
    -- Confirmed accounts. email_confirmed_at is what _organisation_contact_email
    -- gates on, so an unset one (v_unconf) is a genuinely different account, not a
    -- cosmetic difference.
    insert into auth.users (id, email, email_confirmed_at) values
        (v_admin,  'c-admin@test.local',  now()),
        (v_joiner, 'c-joiner@test.local', now()),
        (v_gone,   'c-gone@test.local',   now()),
        (v_closer, 'c-closer@test.local', now());
    insert into auth.users (id, email) values (v_unconf, 'c-unconf@test.local');

    perform pg_temp.become(v_admin);  perform public.create_account('c-admin@test.local');
    perform pg_temp.become(v_joiner); perform public.create_account('c-joiner@test.local');
    perform pg_temp.become(v_unconf); perform public.create_account('c-unconf@test.local');
    perform pg_temp.become(v_gone);   perform public.create_account('c-gone@test.local');
    perform pg_temp.become(v_closer); perform public.create_account('c-closer@test.local');

    perform pg_temp.become(v_admin);
    v_org  := public.create_organisation('Greenfield School', 'billing@greenfield.test');
    v_org2 := public.create_organisation('Riverside School',  'billing@riverside.test');

    -- ---------------------------------------------------------------------
    -- C. The founder's own address is recorded by create_organisation.
    -- ---------------------------------------------------------------------
    select m.contact_email, m.contact_email_provenance, m.contact_email_recorded_at
      into v_email, v_prov, v_rec
      from public.organisation_membership m
     where m.organisation_id = v_org and m.account_id = v_admin;
    assert v_email = 'c-admin@test.local',
        'C: create_organisation did not record the founder''s address, got ' || coalesce(v_email, '<null>');
    assert v_prov = 'snapshot', 'C: the founder''s address is not a snapshot';
    assert v_rec is not null, 'C: the founder''s address has no recorded_at';

    -- A22: cohort links are retired. Case A uses an addressed invitation; accept
    -- records provenance confirmed (ADR-0058), not snapshot.
    perform pg_temp.become(v_admin);
    select i.invitation_id into v_token
      from public.invite_organisation_members_by_email(
          v_org, array['c-joiner@test.local'], 'member'::public.organisation_role,
          now() + interval '7 days') i
     where i.outcome = 'invited';
    select i.invitation_id into v_token2
      from public.invite_organisation_members_by_email(
          v_org2, array['c-joiner@test.local'], 'member'::public.organisation_role,
          now() + interval '7 days') i
     where i.outcome = 'invited';
    assert v_token is not null and v_token2 is not null, 'A: precondition — addressed invites missing';

    -- ---------------------------------------------------------------------
    -- A. Accepting an addressed invitation records a CONFIRMED address.
    -- ---------------------------------------------------------------------
    perform pg_temp.become(v_joiner);
    perform public.accept_organisation_invitation(v_token::text);

    select m.contact_email, m.contact_email_provenance, m.contact_email_recorded_at
      into v_email, v_prov, v_rec
      from public.organisation_membership m
     where m.organisation_id = v_org and m.account_id = v_joiner;
    assert v_email = 'c-joiner@test.local',
        'A: accept did not record the address, got ' || coalesce(v_email, '<null>');
    assert v_prov = 'confirmed',
        'A: accept recorded provenance ' || coalesce(v_prov::text, '<null>') || ', not confirmed';
    assert v_rec is not null, 'A: accept recorded no date';

    -- ---------------------------------------------------------------------
    -- B. It does not follow a later change to the account -- and the documented
    --    already-active no-op still writes nothing.
    --
    --    MOVING THE ACCOUNT'S ADDRESS FIRST IS WHAT MAKES THIS DETECT ANYTHING.
    --    now() is frozen for the whole transaction, so comparing recorded_at
    --    before and after cannot tell a re-record from a no-op: a writer that
    --    erased and re-recorded would stamp the identical timestamp. Changing the
    --    auth address first means a re-record produces a DIFFERENT VALUE, and the
    --    assertion is on the value. A recorded_at comparison here would be a test
    --    that passes while guarding nothing.
    -- ---------------------------------------------------------------------
    update auth.users set email = 'c-joiner-moved@test.local' where id = v_joiner;
    select m.contact_email into v_email
      from public.organisation_membership m
     where m.organisation_id = v_org and m.account_id = v_joiner;
    assert v_email = 'c-joiner@test.local',
        'B: the recorded address followed a change to auth.users -- it is meant to be a snapshot, got '
        || coalesce(v_email, '<null>');

    --    B.1 THE NO-OP ITSELF, PROBED ON AN UNADDRESSED TOKEN. It used to be probed
    --        with the addressed one above, and A39 made that a refusal rather than a
    --        no-op (B.2 asserts the refusal). The property under test here is
    --        unchanged and still worth a guard: an already-ACTIVE member re-presenting
    --        a token must write NOTHING, whatever the token is. The unaddressed
    --        cohort shape is the path where the membership short-circuit is still the
    --        first thing accept looks at, so it is where the no-op now lives.
    --
    --        The moved address is what gives this teeth, exactly as before: now() is
    --        frozen, so a writer that erased and re-recorded would stamp an identical
    --        timestamp -- only a changed VALUE can betray it.
    perform pg_temp.become(v_admin);
    insert into public.organisation_invitation
        (organisation_id, created_by, role, expiry, max_uses, addressee_email)
    values (v_org, v_admin, 'member', now() + interval '7 days', 1, null)
    returning id::text into v_tok_open;
    perform pg_temp.become(v_joiner);
    perform public.accept_organisation_invitation(v_tok_open);
    select m.contact_email into v_email
      from public.organisation_membership m
     where m.organisation_id = v_org and m.account_id = v_joiner;
    assert v_email = 'c-joiner@test.local',
        'A: re-presenting a token to an ALREADY-ACTIVE member rewrote the contact record -- the documented '
        || 'no-op is broken, got ' || coalesce(v_email, '<null>');
    select i.used_count into v_n from public.organisation_invitation i where i.id = v_tok_open::uuid;
    assert v_n = 0,
        'B.1: the already-active no-op counted a redemption, used_count = ' || v_n;

    --    B.2 A39 -- AND ON AN ADDRESSED TOKEN THE SAME MEMBER IS NOW REFUSED, because
    --        their account address has MOVED and the addressee guard runs ahead of the
    --        membership short-circuit. Founder decision, asserted at the one site in
    --        this suite that already reasons about address drift.
    --
    --        WHY REFUSE SOMEBODY WHO IS ALREADY IN. Nothing stored here separates
    --        "the rightful addressee whose address moved" from "a member who simply
    --        is not the addressee" -- the membership row records the address as at
    --        joining, not which invitation it was redeemed on. Excusing active
    --        members would therefore re-open the traced defect in full (0105 case H:
    --        the account that hit it WAS an active member, and an admin). And the
    --        refusal costs this member nothing: they are still in, with the same
    --        role, the same seat and the same recorded address -- the no-op they lose
    --        was one that wrote nothing anyway. What they gain is a sentence naming
    --        their CURRENT address, which is how the drift reaches the Organisation
    --        that needs to know about it.
    v_raised := false; v_err := '';
    begin
        perform public.accept_organisation_invitation(v_token);
    exception when others then v_raised := true; v_err := sqlerrm;
    end;
    assert v_raised,
        'B.2: an active member whose address has moved silently no-opped on an addressed invitation '
        || 'that is no longer theirs -- the addressee guard is behind the membership short-circuit again';
    assert v_err like '%wrong_address%',
        'B.2: the drift refusal lost the stable wrong_address token the client keys on: ' || v_err;
    assert v_err like '%c-joiner-moved@test.local%',
        'B.2: the refusal did not name the caller''s CURRENT address, which is the whole actionable part: ' || v_err;
    --        And it changed nothing: still active, still carrying the address recorded
    --        at joining.
    select m.state, m.contact_email into v_state, v_email
      from public.organisation_membership m
     where m.organisation_id = v_org and m.account_id = v_joiner;
    assert v_state = 'active', 'B.2: a refused accept disturbed an existing membership';
    assert v_email = 'c-joiner@test.local',
        'B.2: a refused accept rewrote the recorded address, got ' || coalesce(v_email, '<null>');

    perform pg_temp.become(v_admin);
    select r.contact_email into v_email
      from public.list_organisation_members(v_org) r where r.account_id = v_joiner;
    assert v_email = 'c-joiner@test.local',
        'B: the READ resolved a live address instead of the recorded one, got '
        || coalesce(v_email, '<null>');
    -- Put it back, so nothing downstream reasons about the moved address.
    update auth.users set email = 'c-joiner@test.local' where id = v_joiner;

    -- ---------------------------------------------------------------------
    -- D. An unconfirmed address records nothing; the member still joins.
    --    A22: addressed invites refuse an unconfirmed caller. Hand-insert an
    --    unaddressed invitation so this case still exercises the accept bind.
    -- ---------------------------------------------------------------------
    perform pg_temp.become(v_admin);
    insert into public.organisation_invitation
        (organisation_id, created_by, role, expiry, max_uses, addressee_email)
    values (v_org, v_admin, 'member', now() + interval '7 days', 1, null)
    returning id::text into v_token;
    perform pg_temp.become(v_unconf);
    perform public.accept_organisation_invitation(v_token::text);
    select m.state, m.contact_email, m.contact_email_provenance, m.contact_email_recorded_at
      into v_state, v_email, v_prov, v_rec
      from public.organisation_membership m
     where m.organisation_id = v_org and m.account_id = v_unconf;
    assert v_state = 'active', 'D: an unconfirmed address stopped the member joining';
    assert v_email is null, 'D: an UNCONFIRMED address was recorded: ' || coalesce(v_email, '');
    assert v_prov is null and v_rec is null,
        'D: the triple is half-written for an unconfirmed address';

    perform pg_temp.become(v_admin);
    select r.contact_email_status into v_status
      from public.list_organisation_members(v_org) r where r.account_id = v_unconf;
    assert v_status = 'none_recorded',
        'D: an unrecorded member reads ' || coalesce(v_status, '<null>') || ', not none_recorded';

    -- ---------------------------------------------------------------------
    -- E. The admin read carries the four new columns, and loses no rows.
    -- ---------------------------------------------------------------------
    select count(*) into v_n from public.list_organisation_members(v_org);
    assert v_n = 3, 'E: the roster returned ' || v_n || ' rows, expected 3 (admin + joiner + unconfirmed)';
    select count(*) into v_count from public.organisation_membership m where m.organisation_id = v_org;
    assert v_n = v_count,
        'E: the widened read returned ' || v_n || ' rows against ' || v_count || ' membership rows';

    select r.contact_email, r.contact_email_provenance, r.contact_email_recorded_at, r.contact_email_status
      into v_email, v_prov, v_rec, v_status
      from public.list_organisation_members(v_org) r where r.account_id = v_joiner;
    assert v_email = 'c-joiner@test.local', 'E: the read did not return the recorded address';
    assert v_prov = 'confirmed',   'E: the read did not return the provenance';
    assert v_rec is not null,     'E: the read did not return the recorded date';
    assert v_status = 'on_record',
        'E: a recorded address reads status ' || coalesce(v_status, '<null>') || ', not on_record';

    -- ---------------------------------------------------------------------
    -- F. A plain member of the SAME Organisation sees nothing.
    -- ---------------------------------------------------------------------
    perform pg_temp.become(v_joiner);
    select count(*) into v_n from public.list_organisation_members(v_org);
    assert v_n = 0,
        'F: a plain member read ' || v_n || ' roster rows -- every member can now see every other member''s address';

    -- ---------------------------------------------------------------------
    -- G. Removal DELETES the row, so the address goes with it -- and the AUDIT ROW
    --    keeps it.
    -- H. Reinstatement is retired and raises.
    --
    --    ADR-0057 §6 rejected erasing the address on removal on two grounds: the
    --    erased row read exactly like a member whose address was never held -- a raw
    --    UUID beside "No address on record", on the one row an admin uses to work
    --    out who they just ejected -- and reinstatement re-read it straight back off
    --    the account, so the erasure was one click deep against the only party it
    --    constrained. A29's DELETE answers both: there is no row to read wrong, and
    --    no reinstatement to undo it.
    --
    --    WHAT REPLACES THE ADMIN'S READING IS THE AUDIT ROW, and that is founder
    --    decision A29: "We definitely need the name. Nobody will accept an audit
    --    trail where things are just going up and down, but not for which person."
    --    The subject's recorded address is captured at write time onto the audit row,
    --    which is what makes it immutable and what stops the console resolving a
    --    subject by joining to a live table it has just emptied.
    --
    --    A29 PUT THAT ROW IN organisation_audit_log AND A41 (0133) MERGED IT AWAY.
    --    There is one audit log now, so the address lands in public.audit_log at
    --    audience 'organisation'. The assertions at the foot of this case are where
    --    that change is pinned down; read the note there before touching them.
    -- ---------------------------------------------------------------------
    perform pg_temp.become(v_admin);
    select i.invitation_id into v_token
      from public.invite_organisation_members_by_email(
          v_org, array['c-gone@test.local'], 'member'::public.organisation_role,
          now() + interval '7 days') i
     where i.outcome = 'invited';
    assert v_token is not null, 'G: precondition — addressed invite for gone missing';
    perform pg_temp.become(v_gone);
    perform public.accept_organisation_invitation(v_token::text);

    -- SAME TRICK AS B, FOR THE SAME REASON, AND IT IS WHAT MAKES THE AUDIT
    -- ASSERTION MEAN SOMETHING. Move the ACCOUNT's address so it no longer matches
    -- the RECORDED one. The audit row must carry the recorded value; a writer that
    -- resolved the subject live off auth.users would carry c-gone-moved and fail
    -- loudly instead of passing on a coincidence.
    update auth.users set email = 'c-gone-moved@test.local' where id = v_gone;

    -- Anchor the recorded triple 90 days back, the same device case B uses. Nothing
    -- below asserts the DATE any more -- the row that carried it is deleted -- but
    -- the anchor keeps this row visibly distinct from anything a writer could
    -- produce from a frozen now(), which is what stops a future assertion on the
    -- audit row being satisfied by an accident. Erase-then-record is the permitted
    -- way to change a recorded address; case K asserts both halves.
    update public.organisation_membership
       set contact_email             = null,
           contact_email_provenance  = null,
           contact_email_recorded_at = null
     where organisation_id = v_org and account_id = v_gone;
    update public.organisation_membership
       set contact_email             = 'c-gone@test.local',
           contact_email_provenance  = 'snapshot',
           contact_email_recorded_at = v_anchor
     where organisation_id = v_org and account_id = v_gone;

    perform pg_temp.become(v_admin);
    select count(*) into v_n from public.list_organisation_members(v_org);
    assert v_n = 4, 'G: precondition -- expected 4 roster rows before the removal, got ' || v_n;

    perform public.remove_organisation_member(v_org, v_gone);

    select count(*) into v_n from public.organisation_membership m
     where m.organisation_id = v_org and m.account_id = v_gone;
    assert v_n = 0,
        'G: removal left the membership row standing -- A29 deletes it, and the address with it';

    select count(*) into v_n from public.list_organisation_members(v_org);
    assert v_n = 3, 'G: the roster still lists the removed member (got ' || v_n || ' rows, expected 3)';

    -- THE AUDIT ROW KEEPS THE NAME. This is the assertion that makes the delete
    -- survivable: without it the console resolves a subject by joining an audit row
    -- to the live members table, finds nothing, and renders a bare UUID for the one
    -- act that most needs a name on it.
    select a.detail ->> 'subject_address' into v_email
      from public.audit_log a
     where a.organisation_id = v_org
       and a.audience = 'organisation'
       and a.action = 'organisation.member_removed'
     order by a.created_at desc, a.id desc
     limit 1;
    assert v_email = 'c-gone@test.local',
        'G: the removal audit row does not name the person it was about -- expected the RECORDED address '
        || 'c-gone@test.local, got ' || coalesce(v_email, '<null>')
        || '. The membership row it used to be resolved from is deleted, so the audit row is the only '
        || 'surviving record of who was ejected.';

    -- IT IS THE RECORDED ADDRESS, NOT A LIVE LOOKUP. auth.users still carries
    -- c-gone-moved@test.local (moved above, exactly as case B moves it), so a writer
    -- that resolved the subject off the account instead of off the membership row
    -- lands on the wrong string and fails the assertion above rather than passing on
    -- a coincidence.
    select u.email into v_status from auth.users u where u.id = v_gone;
    assert v_status = 'c-gone-moved@test.local',
        'G: precondition -- the account address was supposed to have moved, got ' || coalesce(v_status, '<null>');

    -- ---------------------------------------------------------------------
    -- AND IT LANDS IN THE ONE AUDIT LOG, DELIBERATELY, WITH NOTHING CLAIMING OTHERWISE.
    --
    -- WHAT THIS BLOCK USED TO ASSERT, AND WHY THAT ASSERTION HAD TO GO. It asserted that
    -- the address reached organisation_audit_log and NEVER public.audit_log, on A29's
    -- reasoning that the first log was erasable and the second was not. A41 (founder
    -- decision, 2026-08-15) found that the distinction was never real -- NOTHING HAS EVER
    -- DELETED AN AUDIT ROW IN EITHER TABLE -- merged the two and dropped the second
    -- (0133). The address therefore lands in public.audit_log by design, and the old
    -- assertion was testing a difference that no longer exists. It is rewritten rather
    -- than deleted or loosened: the merge removed a distinction, not a guard, and the
    -- guard is still owed.
    --
    -- WHAT REPLACES IT IS THE CARVE-OUT CARL SETTLED (ADR-0057 §8, as amended
    -- 2026-08-17): erasure clears the TRANSACTIONAL environment, and the AUDIT
    -- environment is retained for child-safety traceability, never used to populate a
    -- list and never used to contact anybody. Four things have to be true for that to be
    -- an honest thing to say, and each is asserted below rather than assumed.
    --
    --   ONE COPY, ONE WRITER. Exactly one audit row anywhere carries this address, and it
    --   is remove_organisation_member's. A29 held the writer set at exactly one because
    --   the narrower it is, the more defensible the retention. With the two logs merged, a
    --   surviving dual write is no longer a duplicate in a log nobody read -- it is a
    --   SECOND RETAINED COPY of a person's address, so the count is worth more now than
    --   the old table-name assertion ever was.
    --
    --   IN THE OPEN, NOT OPERATOR-ONLY. It is at audience 'organisation', so the school it
    --   is about reads it back through its own RPC. An operator-audience row carrying a
    --   school's address would be that school's data held where the school cannot see it,
    --   which is exactly the failure _audit_append refuses to guess its way into.
    --
    --   THE TRANSACTIONAL COPY IS GONE. No membership row anywhere still holds it. That is
    --   the half of the carve-out that erasure actually performs, and it is what makes
    --   "the audit environment is retained" a scope rather than an excuse. Scoped to the
    --   membership row on purpose: the invitation this member accepted keeps its own
    --   addressee_email under its own retention (0130's sweep), and claiming otherwise
    --   here would be the same kind of over-promise this case exists to stop.
    --
    --   AND NOTHING ERASES IT, SO NOTHING MAY CLAIM IT DID. No function in this schema
    --   deletes an audit row -- the fact A41 discovered rather than a rule it introduced.
    --   The console copy was corrected in the same wave to name the audit copy instead of
    --   promising the address is gone everywhere; tests/console/actions.test.mjs pins that
    --   wording, and case M below still asserts there is no erasure RPC to promise it with.
    -- ---------------------------------------------------------------------
    -- SHAPE BEFORE COUNT, and the order is the difference between a useful failure and a
    -- bare number. A stray copy trips both; asked first, this one names what is actually
    -- wrong with it -- wrong writer, wrong audience, or wrong Organisation -- while the
    -- count alone would only say "2".
    assert not exists (
        select 1 from public.audit_log a
         where a.detail::text like '%c-gone@test.local%'
           and (a.action          <> 'organisation.member_removed'
             or a.audience        <> 'organisation'
             or a.organisation_id is distinct from v_org)),
        'G: an address reached an audit row that is not remove_organisation_member''s '
        || 'organisation-audience row for this Organisation. That is either a second writer or a '
        || 'row about a school that the school itself cannot read.';

    -- ...and then exactly one of them. This arm catches the case the shape test cannot: a
    -- genuine dual write, where both copies are correctly shaped and there are simply two.
    select count(*) into v_n
      from public.audit_log a
     where a.detail::text like '%c-gone@test.local%';
    assert v_n = 1,
        'G: the removed member''s address is on ' || v_n || ' audit rows. There is one audit log '
        || 'and exactly one writer permitted to put an address in it (A29); any other count is a '
        || 'second retained copy of a person''s address.';

    -- Read back through the RPC, not the table: the RPC is the only door a Seat-Admin has,
    -- and the audience filter is what decides what comes through it.
    select count(*) into v_n
      from public.list_organisation_audit_log(v_org) r
     where r.detail->>'subject_address' = 'c-gone@test.local';
    assert v_n = 1,
        'G: the school cannot read back the address on its own removal row (got ' || v_n
        || '). Retention is defensible only while the Organisation can see what is held about '
        || 'the people it removed.';

    assert not exists (
        select 1 from public.organisation_membership m
         where m.contact_email = 'c-gone@test.local'),
        'G: a membership row still holds the removed member''s address. The transactional copy '
        || 'is the half erasure actually clears, and without it the audit carve-out is an excuse '
        || 'rather than a scope.';

    assert not exists (
        select 1 from pg_proc p
          join pg_namespace n on n.oid = p.pronamespace
         where n.nspname in ('public', 'private')
           and p.prosrc ~* 'delete[[:space:]]+from[[:space:]]+(public\.)?audit_log'),
        'G: something in this schema deletes audit rows. Nothing ever has, and ADR-0057 '
        || 'section 8''s retention carve-out is written on the fact that nothing does. If this '
        || 'is A42 landing a retention sweep, go and read that section, then rewrite this '
        || 'assertion to describe the window -- do not delete it.';

    -- AND THE SCHEMA SAYS SO OUT LOUD. audit_log's own comment is where a reader meets the
    -- retention, and it is the last place inside the database that a promise of erasure
    -- could survive the copy corrections made everywhere else.
    v_comment := obj_description('public.audit_log'::regclass, 'pg_class');
    assert v_comment like '%RETAINED INDEFINITELY%',
        'G: audit_log no longer states that it is retained. A removed member''s address sits on '
        || 'a row in it, held indefinitely until A42 lands a retention column; the table that '
        || 'holds it has to say so rather than leave a reader to assume an erasure.';

    -- H. Reinstatement is retired: there is no readmission path left that could
    --    re-read an address off the account, which is half of what ADR-0057 §6
    --    objected to. Re-admission is an ordinary invitation.
    v_raised := false; v_err := null;
    begin
        perform public.reinstate_organisation_member(v_org, v_gone);
    exception when others then v_raised := true; v_err := sqlerrm;
    end;
    assert v_raised, 'H: reinstate_organisation_member did not raise -- A29 retired it';
    assert v_err like '%we do not want this function%',
        'H: retirement message missing: ' || coalesce(v_err, '<null>');
    select count(*) into v_n from public.organisation_membership m
     where m.organisation_id = v_org and m.account_id = v_gone;
    assert v_n = 0, 'H: the retired stub resurrected a deleted membership row';

    -- Put it back before the closer's scenario reasons about addresses.
    update auth.users set email = 'c-gone@test.local' where id = v_gone;

    -- ---------------------------------------------------------------------
    -- I. Closing an account erases the address in EVERY Organisation.
    --    The ONLY eraser there is.
    -- ---------------------------------------------------------------------
    perform pg_temp.become(v_admin);
    select i.invitation_id into v_token
      from public.invite_organisation_members_by_email(
          v_org, array['c-closer@test.local'], 'member'::public.organisation_role,
          now() + interval '7 days') i
     where i.outcome = 'invited';
    select i.invitation_id into v_token2
      from public.invite_organisation_members_by_email(
          v_org2, array['c-closer@test.local'], 'member'::public.organisation_role,
          now() + interval '7 days') i
     where i.outcome = 'invited';
    assert v_token is not null and v_token2 is not null,
        'I: precondition — addressed invites for closer missing';
    perform pg_temp.become(v_closer);
    perform public.accept_organisation_invitation(v_token::text);
    perform public.accept_organisation_invitation(v_token2::text);
    select count(*) into v_n
      from public.organisation_membership m
     where m.account_id = v_closer and m.contact_email is not null;
    assert v_n = 2, 'I: precondition failed -- the closer holds ' || v_n || ' recorded addresses, expected 2';

    perform public.close_account();

    select count(*) into v_n
      from public.organisation_membership m
     where m.account_id = v_closer
       and (m.contact_email is not null
            or m.contact_email_provenance is not null
            or m.contact_email_recorded_at is not null);
    assert v_n = 0, 'I: closing the account left ' || v_n || ' addresses on record';

    select m.state, m.role into v_state, v_role
      from public.organisation_membership m
     where m.organisation_id = v_org and m.account_id = v_closer;
    assert v_state = 'active' and v_role = 'member',
        'I: closing the account rewrote the membership row -- belonging is the Organisation''s record';

    perform pg_temp.become(v_admin);
    select r.contact_email, r.contact_email_provenance, r.contact_email_recorded_at, r.contact_email_status
      into v_email, v_prov, v_rec, v_status
      from public.list_organisation_members(v_org) r where r.account_id = v_closer;
    assert v_status = 'account_closed',
        'I: a closed account reads ' || coalesce(v_status, '<null>') || ', not account_closed';
    assert v_email is null and v_prov is null and v_rec is null,
        'I: the read emitted something for a closed account';

    -- ---------------------------------------------------------------------
    -- J. NEGATIVE CONTROLS -- the two CHECK constraints.
    --    Each asserts BOTH that the write was refused and that it was refused for
    --    the right reason. A refusal from an unrelated rule would otherwise read
    --    as a pass.
    -- ---------------------------------------------------------------------
    v_raised := false; v_err := null;
    begin
        update public.organisation_membership
           set contact_email = 'orphan@test.local'
         where organisation_id = v_org and account_id = v_unconf;
    exception when others then v_raised := true; v_err := sqlerrm;
    end;
    assert v_raised, 'J: an address with no provenance and no date was accepted';
    assert v_err like '%organisation_membership_contact_email_triple%',
        'J: the triple write was refused for the WRONG reason: ' || coalesce(v_err, '');

    v_raised := false; v_err := null;
    begin
        update public.organisation_membership
           set contact_email             = v_unconf::text,   -- a raw UUID has no '@'
               contact_email_provenance  = 'snapshot',
               contact_email_recorded_at = now()
         where organisation_id = v_org and account_id = v_unconf;
    exception when others then v_raised := true; v_err := sqlerrm;
    end;
    assert v_raised, 'J: a raw account UUID was accepted as an address -- the auth_ref trap is open';
    assert v_err like '%organisation_membership_contact_email_shape%',
        'J: the UUID write was refused for the WRONG reason: ' || coalesce(v_err, '');

    v_raised := false; v_err := null;
    begin
        update public.organisation_membership
           set contact_email             = 'Mixed@Case.test',
               contact_email_provenance  = 'snapshot',
               contact_email_recorded_at = now()
         where organisation_id = v_org and account_id = v_unconf;
    exception when others then v_raised := true; v_err := sqlerrm;
    end;
    assert v_raised, 'J: an un-normalised address was accepted -- two spellings of one address can now coexist';
    assert v_err like '%organisation_membership_contact_email_shape%',
        'J: the mixed-case write was refused for the WRONG reason: ' || coalesce(v_err, '');

    -- ---------------------------------------------------------------------
    -- K. NEGATIVE CONTROLS -- the ratchet.
    --
    --    This is the part of the trigger that is NOT scaffolding from the erasure
    --    right that ADR-0057 §8 defers: it is what stops a future writer replacing
    --    a value an admin has already acted on, leaving a recorded_at describing a
    --    value that came from somewhere else.
    --
    --    ON v_joiner, NOT v_gone. This case used to ratchet the removed member's
    --    row, which was available precisely because removal left it standing. A29
    --    deletes it, so an UPDATE there would match zero rows, raise nothing, and
    --    every refusal below would report a pass over a guard it never reached.
    --    v_joiner is an active member carrying a recorded address, which is the row
    --    the ratchet actually exists to protect.
    -- ---------------------------------------------------------------------
    v_raised := false; v_err := null;
    begin
        update public.organisation_membership
           set contact_email = 'edited-in-place@test.local'
         where organisation_id = v_org and account_id = v_joiner;
    exception when others then v_raised := true; v_err := sqlerrm;
    end;
    assert v_raised, 'K: a recorded address was edited in place -- recorded_at now describes a different value';
    assert v_err like '%written once%',
        'K: the in-place edit was refused for the WRONG reason: ' || coalesce(v_err, '');

    -- MOVING THE DATE UNDER AN UNCHANGED ADDRESS IS THE SECOND FORM OF THE SAME
    -- DEFECT, and the guard did not cover it until this was written. An UPDATE
    -- touching only recorded_at cleared the all-three early-out, cleared both null
    -- branches, and reached the final IF with the two compared columns unchanged --
    -- so it was ACCEPTED, and the date could be moved to any value at all on a row
    -- already holding an address. Verified on staging before the fix: it moved to
    -- 2029 with no error.
    --
    -- It matters most on exactly the column the console asks an admin to trust. The
    -- shipped copy tells them to check the date before acting on the address, so a
    -- date that can be re-aged under a fixed address makes the one judgement the UI
    -- requests worthless. Erase-and-record-again remains the permitted route, and
    -- the two writes below assert it still works.
    v_raised := false; v_err := null;
    begin
        update public.organisation_membership
           set contact_email_recorded_at = now() + interval '1000 days'
         where organisation_id = v_org and account_id = v_joiner;
    exception when others then v_raised := true; v_err := sqlerrm;
    end;
    assert v_raised,
        'K: the recorded date was MOVED under an unchanged address -- a stale snapshot can be re-aged '
        || 'into a fresh-looking one, and the console tells the admin to trust that date';
    assert v_err like '%written once%',
        'K: the date move was refused for the WRONG reason: ' || coalesce(v_err, '');

    -- Erasure ALWAYS passes. If this raises, close_account cannot close.
    update public.organisation_membership
       set contact_email             = null,
           contact_email_provenance  = null,
           contact_email_recorded_at = null
     where organisation_id = v_org and account_id = v_joiner;
    select m.contact_email into v_email
      from public.organisation_membership m
     where m.organisation_id = v_org and m.account_id = v_joiner;
    assert v_email is null, 'K: the ratchet refused an ERASURE -- erasure is never refused';

    -- ...and recording again after an erasure is the permitted way to change a
    -- value. Without this the ratchet would be a one-way door on the column.
    update public.organisation_membership
       set contact_email             = 're-recorded@test.local',
           contact_email_provenance  = 'snapshot',
           contact_email_recorded_at = now()
     where organisation_id = v_org and account_id = v_joiner;
    select m.contact_email, m.contact_email_provenance into v_email, v_prov
      from public.organisation_membership m
     where m.organisation_id = v_org and m.account_id = v_joiner;
    assert v_email = 're-recorded@test.local',
        'K: the ratchet refused a record after an erasure -- write-once became write-never';
    assert v_prov = 'snapshot', 'K: the re-record did not take the provenance it was given';

    -- REWRITING THE PROVENANCE IN PLACE IS THE THIRD FORM, and it is probed LAST
    -- for a reason worth writing down. The trigger refuses a CHANGE, so a probe
    -- that writes a row's existing value is not a probe at all -- the update is a
    -- no-op, nothing raises, and the assertion passes over a guard it never
    -- reached. v_joiner arrives at this case reading 'confirmed' (case A: an
    -- addressed accept), so the snapshot -> confirmed probe this case has always
    -- used had to move behind the erase-and-re-record above, which puts the row
    -- back on 'snapshot' first. The direction matters: 'confirmed' silently
    -- appearing under an address nobody proved is the version of this defect that
    -- makes the marker worthless.
    v_raised := false; v_err := null;
    begin
        update public.organisation_membership
           set contact_email_provenance = 'confirmed'
         where organisation_id = v_org and account_id = v_joiner;
    exception when others then v_raised := true; v_err := sqlerrm;
    end;
    assert v_raised, 'K: a recorded provenance was rewritten in place -- ''confirmed'' no longer means anybody proved anything';
    assert v_err like '%written once%',
        'K: the provenance rewrite was refused for the WRONG reason: ' || coalesce(v_err, '');
    select m.contact_email_provenance into v_prov
      from public.organisation_membership m
     where m.organisation_id = v_org and m.account_id = v_joiner;
    assert v_prov = 'snapshot', 'K: the refused provenance rewrite still landed, got ' || v_prov;

    -- ---------------------------------------------------------------------
    -- L. ACL + STRUCTURE. The 0018/0032 grant-loss shape, and the tempting join.
    -- ---------------------------------------------------------------------
    assert not has_function_privilege('anon', 'public.list_organisation_members(uuid)', 'EXECUTE'),
        'L: anon can execute list_organisation_members after the 0112 drop + create';
    assert not has_function_privilege('public', 'public.list_organisation_members(uuid)', 'EXECUTE'),
        'L: PUBLIC can execute list_organisation_members after the 0112 drop + create';
    assert has_function_privilege('authenticated', 'public.list_organisation_members(uuid)', 'EXECUTE'),
        'L: authenticated LOST execute on list_organisation_members';
    assert not has_function_privilege('authenticated', 'public._organisation_contact_email(uuid)', 'EXECUTE'),
        'L: the auth.users resolver is executable by a client role';
    assert not has_function_privilege('anon', 'public._organisation_contact_email(uuid)', 'EXECUTE'),
        'L: the auth.users resolver is executable by anon';
    assert not has_table_privilege('authenticated', 'public.organisation_membership', 'SELECT'),
        'L: authenticated can select organisation_membership directly, addresses and all';
    assert pg_get_functiondef(to_regprocedure('public.list_organisation_members(uuid)'))
             not like '%auth.users%',
        'L: list_organisation_members now reads auth.users -- the snapshot must not be freshened on read';

    -- ---------------------------------------------------------------------
    -- M. THE ERASURE RIGHT IS OWED, NOT SHIPPED (ADR-0057 §8).
    --
    --    Asserted rather than assumed, because the first attempt at it landed
    --    broken: the restore path raised 42501 on exactly the caller it existed to
    --    serve -- somebody whose address could not be resolved, which is the state
    --    a member who has just erased theirs is in. If you are here because one of
    --    these failed, you are shipping the erasure right: go and read ADR-0057 §8,
    --    then delete the assertion you just broke.
    -- ---------------------------------------------------------------------
    assert to_regprocedure('public.forget_my_organisation_email(uuid)') is null,
        'M: forget_my_organisation_email exists. Read ADR-0057 section 8 before shipping it.';
    assert to_regprocedure('public.record_my_organisation_email(uuid)') is null,
        'M: record_my_organisation_email exists. Read ADR-0057 section 8 before shipping it.';
    assert not exists (
        select 1 from information_schema.columns
         where table_schema = 'public'
           and table_name   = 'organisation_membership'
           and column_name  = 'contact_email_forgotten_at'),
        'M: contact_email_forgotten_at exists. It records a member objection nothing can set. Read ADR-0057 section 8.';
end $$;

-- `raise notice` does not come back through the MCP relay, so an empty result
-- would be indistinguishable from a file that never ran.
select '0112 organisation member contact email: PASS' as verdict;

rollback;
