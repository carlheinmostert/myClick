-- public.accept_organisation_invitation
--
-- CANONICAL DEFINITION (ADR-0050). Edit in place; never via a migration.

-- ---------------------------------------------------------------------------
-- accept_organisation_invitation(token) -> organisation id
--
-- The ACCEPT half. THIS IS WHERE BINDING HAPPENS: the invitation row names
-- nobody, so the membership is created here, once, from auth.uid() at accept
-- time. That is what lets somebody who had no account when the link was sent
-- register first and then present it. The invitation row only ever learns that
-- SOMEONE redeemed (used_count), never who.
--
-- Loud where the peek is silent: every clause of the peek's liveness predicate
-- raises here with its own message.
--
-- THE 'removed' ARM IS VESTIGIAL SINCE A29 (2026-08-14), AND WHAT REPLACED IT IS
-- NOT HERE. The 2026-07-27 decision made removal terminal by refusing a removed
-- account on ANY token, however fresh — the refusal below. Removal now DELETES the
-- membership row (remove_organisation_member, ADR-0059), so this arm can no longer
-- fire: there is no membership row left to read a state off. Migration 0128 deleted
-- the last rows that could reach it.
--
-- THE PROTECTION MOVED TO THE OTHER END. What the terminal refusal was for is that a
-- departed member must not readmit themselves on a link they still hold, with no
-- admin act. Deleting the row deletes that refusal, so REMOVAL ITSELF now cancels
-- every live invitation addressed to the address the Organisation had on record for
-- them, in the same transaction. By the time a departed member presents their link
-- it is revoked, and the revoked_at guard below is what refuses them. That is a
-- weaker guarantee than the one it replaces and the copy says so: an invitation to
-- an address the Organisation never recorded is not matched and still works.
--
-- The arm is KEPT rather than deleted because the enum still carries 'removed' and a
-- branch reading state must handle every value it can hold. It is not a load-bearing
-- guard any more.
--
-- An earlier draft compared this invitation's created_at against the membership's
-- removed_at so that a POST-removal invitation could reinstate. It was deleted,
-- not repaired, for two reasons. It could not work: now() is
-- transaction_timestamp() and is frozen for a transaction, so an invitation
-- minted after a removal in the same transaction carries a created_at
-- bit-identical to removed_at and no operator separates them. And it was a
-- privilege escalation: removal does not reset role and the bind below
-- deliberately never overwrites role, so a removed ADMIN presenting any later
-- member-role cohort link came back as an active admin.
--
-- GUARD ORDER IS PART OF THE CONTRACT. The caller's prior membership is resolved
-- BEFORE any liveness guard, so an already-active member gets a true no-op even
-- on a single-use token they themselves spent. Checking max_uses first — which is
-- what join_click does, harmlessly, because it promises no idempotence — would
-- make the documented no-op raise 'invitation fully used' for the one person it
-- was written for.
--
-- AND SINCE A39 (2026-08-15) THE ADDRESS COMES BEFORE EVEN THAT. Founder decision:
-- BEING A MEMBER — OR AN ADMIN — MUST NOT CHANGE THE ANSWER. For an ADDRESSED
-- invitation the addressee guard runs FIRST, ahead of the membership read, and
-- refuses anybody whose confirmed address is not the addressee's whoever they are.
--
-- What that fixes was live and traced: an account that was already the
-- Organisation's ACTIVE ADMIN opened an invitation addressed to somebody else and
-- was told it had worked. Nothing had. The short-circuit above returned the
-- organisation id before the addressee guard could run, so there was no exception,
-- no redemption, and used_count stayed 0 — a success message for an act that did
-- nothing, handed to the one class of caller most likely to be testing whether the
-- link works. 0105 case H pinned that behaviour as correct; it now pins the
-- refusal.
--
-- THE SHORT-CIRCUIT SURVIVES FOR EXACTLY ONE CASE: the RIGHT person re-tapping
-- their OWN link. The address matches, the guard falls through, and the no-op
-- returns as it always did — which is what keeps a double-tap from burning a
-- single-use invitation. 0105 case D is that case and is unchanged.
--
-- AN ALREADY-ACTIVE MEMBER WHOSE ADDRESS HAS SINCE MOVED IS REFUSED, and that is a
-- decision rather than a side effect (A39; 0112 case B asserts it at the one site
-- that already reasons about drift). Address drift is real — contact_email_provenance
-- exists because of it — but NOTHING STORED HERE DISTINGUISHES IT FROM THE BUG
-- ABOVE. The membership row records the address as at joining, not which invitation
-- it was redeemed on, so "the rightful addressee whose address moved" and "a member
-- who is simply not the addressee" are the same row. Re-opening the no-op for
-- active members would therefore re-open the traced defect in full, since the admin
-- who hit it was an active member.
--
-- The refusal costs the drifted member nothing: they are already in, and their
-- membership, role, seat and recorded address are all untouched — the header below
-- already says an active member's re-accept records nothing, so the only thing lost
-- is a re-tap that was never going to do anything. What they gain is a sentence
-- naming their CURRENT address and telling them to ask the Organisation to invite
-- them at it, which surfaces the drift to the party that needs to know rather than
-- swallowing it. One rule, no membership-dependent branch, and "being a member does
-- not change the answer" is readable off the code instead of intended.
--
-- THE UNADDRESSED COHORT LINK KEEPS TODAY'S ORDER EXACTLY. There is no address to
-- arbitrate with, so membership is the only identity signal there is, and moving
-- anything on that path would be change without a reason. The two paths are
-- separated by the `addressee_email is not null` test below and nowhere else.
--
-- SINGLE-USE IS A REAL GUARANTEE, SO THE REDEMPTION IS SERIALISED. The first read
-- below is unlocked on purpose: it only has to name the organisation so the prior
-- membership can be resolved. The liveness guards then run against a SECOND read
-- taken FOR UPDATE, and that ordering is the whole point. An unlocked read of
-- used_count followed by an unlocked increment is not single-use: the ON CONFLICT
-- below arbitrates on (organisation_id, account_id), so it only absorbs the SAME
-- account racing itself — two DIFFERENT accounts redeeming a max_uses = 1 link
-- concurrently insert two different membership rows, both see used_count = 0, and
-- both are admitted on a link the design sells as single-use by default. The same
-- window lets an accept already in flight beat a revoke_organisation_invitation
-- that commits between the read and the insert. The lock is taken AFTER the
-- membership short-circuit so an already-active member never blocks on the row,
-- and after the 'removed' raise so a refused rejoin never waits either.
--
-- Idempotent: an already-active member re-presenting a token is a no-op that
-- returns the same organisation id, does not re-count the redemption, and does
-- not touch the membership row.
--
-- THE ADDRESS IS RECORDED HERE, AND INVITE-BY-EMAIL HAS NOW LANDED (ADR-0057,
-- register decision 3, ADR-0058). A join by unaddressed COHORT LINK still records a
-- SNAPSHOT — the invitation names nobody, so what is written is what the account
-- held at the instant the Organisation recorded it, an honest but weaker fact, and
-- the enum says so. A join on an ADDRESSED invitation records 'confirmed', because
-- the caller proved control of that exact address to GoTrue and the guard below
-- checked it.
--
-- THAT IS THE WHOLE CHANGE: one guard block, and the two `case` expressions at the
-- BIND that this header predicted. No migration in this function, no second column,
-- no parallel write path.
--
-- THE ADDRESSEE GUARD NOW SITS AHEAD OF EVERYTHING (A39), and its position is
-- contract. It used to sit between the liveness block and the bind; the paragraph
-- above says why it moved.
--
-- IT READS THE UNLOCKED FIRST COPY OF THE ROW, and that is safe rather than
-- convenient — but the reason is narrower than it used to be written. This block once
-- claimed organisation_invitation.addressee_email had NO UPDATE PATH ANYWHERE in the
-- schema. That stopped being true the day the retention sweep landed, and leaving the
-- claim standing is what let a second lane null the column from inside this very
-- function without anybody noticing the guard above had been disarmed.
--
-- THE HONEST STATEMENT: the column is written at insert by
-- invite_organisation_members_by_email, and has exactly ONE other writer in the whole
-- schema — _sweep_dead_organisation_invitation_addresses, which only ever touches rows
-- that DIED at least thirty days ago. Accept does not write it at all. So for any row
-- somebody can still present and actually redeem, the unlocked value IS the locked
-- value: a row the sweep is willing to touch is one that is revoked or expired, which
-- the liveness guards below refuse long before the addressee decides anything.
--
-- The alternative, taking the lock before the membership read, was rejected: the lock
-- is deliberately taken AFTER the short-circuit so an already-active member never
-- blocks on the row, and hoisting it would trade a real property for a theoretical
-- one. A cheap re-assertion against the LOCKED copy sits at the foot of the liveness
-- block anyway, so a value that moved underneath this read fails loud instead of
-- binding under an addressee nobody checked.
--
-- REFUSING CONSUMES NO USE, and it does so structurally: every refusal here RAISES,
-- which rolls the transaction back, so the increment at the foot can never have
-- happened. One forwarded link, presented by the wrong person, cannot burn the
-- invitation the right person is still waiting for.
--
-- THE REFUSAL NEVER ECHOES addressee_email. Echoing the CALLER'S OWN address
-- discloses nothing to them; echoing the ADDRESSEE would tell any link-holder which
-- address was invited, which is precisely the forwarding resistance the addressed
-- invitation is bought for.
--
-- BOTH REFUSALS CARRY A STABLE TOKEN IN THE MESSAGE — 'wrong_address' and
-- 'no_confirmed_address' — as well as in DETAIL. The house idiom
-- (authorize_stream_upload's 'licence_lapsed'): DETAIL is the structurally correct
-- place for a machine key, but PostgREST serialises it under "details" while
-- supabase-swift's PostgrestError declares `detail` with no CodingKeys, so a client
-- can only reach it in the message. The client keys on the TOKEN and never on the
-- sentence; the sentence is copy and will be rewritten, and the app's A39 offer
-- ("sign out and come back on the invited address") is routed off 'wrong_address'.
--
-- AND THE ACCOUNT PRE-CHECK MOVED WITH THE GUARD, staying IN FRONT of it. It is
-- legibility, not defence in depth: without it a caller holding a GoTrue session but
-- no public.account row hits the membership foreign key and gets a raw 23503 naming
-- a constraint. Accept must NOT create the account to fix that — create_account
-- mints the free_personal signup trial, and its own header calls that a
-- billing-critical write. One provisioning entry point, and a sentence when it has
-- not been used.
--
-- IT HAD TO TRAVEL WITH THE GUARD RATHER THAN STAY PUT. _organisation_contact_email
-- JOINS public.account, so an auth principal with a confirmed address and no account
-- row resolves to NULL and would hear the misleading "no confirmed address" sentence
-- instead of "create_account must run first". 0114 case H asserts exactly that
-- message; move the guard without the pre-check and case H is what tells you.
--
-- ONE PROPERTY WAS DELIBERATELY GIVEN UP. The old note said the address was resolved
-- after every liveness guard "so a refused accept reads no address at all". On the
-- ADDRESSED path it is now read first, because the guard cannot run without it. What
-- is read is the CALLER'S OWN address, resolved for the caller's own request and
-- returned to nobody else, so nothing is disclosed — only the ordering claim is
-- retired, and it is retired out loud rather than left stale.
--
-- AND SINCE 0117 THIS IS ALSO WHERE A RESERVED SEAT BINDS. An admin may allocate a
-- seat to somebody who has only been invited; it is held against the INVITATION,
-- because an invited person has no membership row to point a seat at. The bind at
-- the foot of this function is where it stops being held and becomes an ordinary
-- seat assigned to the account that just proved the address — the same account this
-- function binds the membership to, and no other, which is exactly what the
-- addressee guard above is for. It sits inside the genuine-insert branch so a no-op
-- re-accept, a refused rejoin and a lost concurrent race all bind nothing. Finding
-- no seat is NOT an error: most invitations carry no reservation, and an admin may
-- have taken one back between the invite and the accept.
--
-- A REDEEMED INVITATION KEEPS ITS ADDRESSEE (founder decision 2026-08-17, reversing
-- A30). A30 nulled the column right here, at accept time, on the argument that the bind
-- has just written the same address onto the membership row with stronger provenance so
-- the invitation's copy is redundant the instant it is redeemed. The argument was right
-- about the ADDRESS and wrong about the COLUMN. Nulling it does not merely drop a
-- redundant fact: `addressee_email is not null` is the ONLY thing separating an
-- addressed invitation from an unaddressed cohort link, here and in every other reader,
-- so a redeemed addressed invitation BECAME a cohort link — and the whole addressee
-- guard below, which is armed off exactly that test, was skipped the next time anybody
-- presented the link. Control fell to the membership read, and the caller was told it
-- had worked. That is the A39 defect back in full, on the second tap instead of the
-- first. 0112 case B.2 is what caught it.
--
-- SO RETENTION IS PAID ON ONE CLOCK BY ONE WRITER. The address is forgotten thirty days
-- after the invitation's EXPIRY by _sweep_dead_organisation_invitation_addresses, on the
-- same clock that already forgets revoked and expired ones. Redemption is a third way to
-- be dead, not an exemption from the window, and a redeemed row carries an expiry to
-- count from like every other row. This function writes used_count and nothing else.
--
-- AND THE ACTIVE-MEMBER SHORT-CIRCUIT ABOVE IS WHY EXISTING MEMBERS NEEDED A
-- BACKFILL. An already-active member re-presenting a token returns before every
-- liveness guard and touches nothing, so re-inviting somebody who is already in
-- cannot record an address for them, however the token is addressed. That is
-- correct today and must not be quietly relaxed. Upgrading an existing active
-- member's 'snapshot' to 'confirmed' on an addressed redemption is a NAMED
-- exception to this no-op and belongs in the invite-by-email ADR, not here.
-- (A39 narrowed WHO reaches that short-circuit on an addressed token — only the
-- matching addressee does — but did not change what it writes, which is nothing.)
-- ---------------------------------------------------------------------------
create or replace function public.accept_organisation_invitation(p_invitation_token text)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_account     uuid := auth.uid();
    v_invitation  public.organisation_invitation%rowtype;
    v_org_state   public.organisation_state;
    v_prior_state public.organisation_member_state;
    v_inserted    boolean;
    v_contact     text;
    v_seat        record;
begin
    if v_account is null then
        raise exception 'accept_organisation_invitation: no authenticated principal';
    end if;
    if p_invitation_token is null
       or p_invitation_token !~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then
        raise exception 'accept_organisation_invitation: invalid invitation';
    end if;

    select * into v_invitation
      from public.organisation_invitation
     where id = p_invitation_token::uuid;
    if not found then
        raise exception 'accept_organisation_invitation: invalid invitation';
    end if;

    -- ===================================================================
    -- A39 — THE ADDRESS DECIDES, AND IT DECIDES FIRST.
    --
    -- An addressed invitation is not a bearer token: possession stopped being the
    -- authorisation and proving control of the address became it. So for an
    -- ADDRESSED row this whole block runs BEFORE the membership read below, and
    -- being a member — or an admin — cannot change the answer. See the guard-order
    -- note in the header for the defect this closes and for why a drifted member is
    -- refused rather than excused.
    --
    -- An UNADDRESSED cohort link skips it entirely and keeps today's order exactly:
    -- there is no address to arbitrate with, so membership is the only identity
    -- signal available.
    -- ===================================================================
    if v_invitation.addressee_email is not null then
        -- IN FRONT OF THE GUARD, NOT BESIDE IT. _organisation_contact_email joins
        -- public.account, so a caller with a confirmed address and no account row
        -- resolves to NULL and would hear "no confirmed address" instead of the
        -- sentence that actually helps them. 0114 case H is the assertion.
        if not exists (select 1 from public.account a where a.id = v_account) then
            raise exception 'accept_organisation_invitation: this account has not been provisioned yet; create_account must run first'
                using errcode = 'insufficient_privilege';
        end if;

        -- Resolved ONCE and reused by both the guard and the bind, so the value that
        -- is checked is provably the value that is stored.
        v_contact := public._organisation_contact_email(v_account);

        if v_contact is null then
            raise exception 'accept_organisation_invitation: no_confirmed_address — this invitation was sent to a specific address, and your account has no confirmed address to match against it'
                using errcode = '42501', detail = 'no_confirmed_address';
        end if;
        if v_contact <> v_invitation.addressee_email then
            raise exception 'accept_organisation_invitation: wrong_address — this invitation was sent to a different address; ask the Organisation to invite you at %', v_contact
                using errcode = '42501', detail = 'wrong_address';
        end if;
    end if;

    -- Membership state, before every liveness guard. See the guard-order note
    -- above: this is what makes the no-op independent of whether the token
    -- happens to still be live. On an ADDRESSED token it is now reached only by
    -- the matching addressee, so the no-op it grants is the right person
    -- re-tapping their own link and nobody else. (The 'removed' refusal below is
    -- vestigial since A29 — removal deletes the row — but it keeps its position
    -- rather than being moved, because a branch reading state must sit where the
    -- state is read.)
    select m.state into v_prior_state
      from public.organisation_membership m
     where m.organisation_id = v_invitation.organisation_id
       and m.account_id = v_account;

    if v_prior_state = 'active' then
        return v_invitation.organisation_id;   -- already in: no-op, no redemption
    end if;

    if v_prior_state = 'removed' then
        raise exception 'accept_organisation_invitation: this account carries an old removal marker for % and cannot join on any invitation; ask an admin to invite you again',
            v_invitation.organisation_id
            using errcode = 'insufficient_privilege';
    end if;

    -- Re-read the invitation UNDER LOCK, and run every liveness guard against the
    -- locked copy. From here to commit, no other transaction can redeem this
    -- token, so the max_uses guard below and the increment at the end are one
    -- atomic claim rather than a check and a hope.
    select * into v_invitation
      from public.organisation_invitation
     where id = v_invitation.id
       for update;
    if not found then
        raise exception 'accept_organisation_invitation: invalid invitation';
    end if;

    if v_invitation.revoked_at is not null then
        raise exception 'accept_organisation_invitation: invitation revoked';
    end if;
    if v_invitation.expiry < now() then
        raise exception 'accept_organisation_invitation: invitation expired';
    end if;
    if v_invitation.max_uses is not null
       and v_invitation.used_count >= v_invitation.max_uses then
        raise exception 'accept_organisation_invitation: invitation fully used';
    end if;

    select o.state into v_org_state
      from public.organisation o where o.id = v_invitation.organisation_id;
    if v_org_state is distinct from 'active' then
        raise exception 'accept_organisation_invitation: organisation % is not active',
            v_invitation.organisation_id;
    end if;

    -- THE UNADDRESSED PATH, UNCHANGED. Everything above this point that an addressed
    -- invitation already did — the account pre-check and the address resolution — a
    -- cohort link still does HERE, in the position and the order it always has:
    -- after every liveness guard, so a refused accept reads no address at all.
    -- Guarded rather than hoisted precisely so that claim stays true for the path it
    -- was written about.
    --
    -- LEGIBILITY, not defence in depth. Without this the membership insert below
    -- fails on a raw foreign key. Accept must not provision the account itself —
    -- create_account owns the signup trial and is the one entry point.
    --
    -- ADR-0057 — v_contact is NULL for an unconfirmed address; the member joins with
    -- no address and still lists (exclude the value, not the member).
    if v_invitation.addressee_email is null then
        if not exists (select 1 from public.account a where a.id = v_account) then
            raise exception 'accept_organisation_invitation: this account has not been provisioned yet; create_account must run first'
                using errcode = 'insufficient_privilege';
        end if;

        v_contact := public._organisation_contact_email(v_account);
    else
        -- THE RE-ASSERTION AGAINST THE LOCKED COPY. The guard at the top read the
        -- unlocked snapshot, which is sound because the only writer of
        -- addressee_email is the retention sweep and it only touches rows that died
        -- thirty days ago — rows the liveness guards just above refused anyway. This
        -- is what makes that a CHECKED invariant rather than an assumption: if the
        -- value ever moves between the two reads, the accept fails loud here instead
        -- of binding under an addressee nobody verified. Same token, same sentence,
        -- same silence about the addressee.
        if v_contact is distinct from v_invitation.addressee_email then
            raise exception 'accept_organisation_invitation: wrong_address — this invitation was sent to a different address; ask the Organisation to invite you at %', v_contact
                using errcode = '42501', detail = 'wrong_address';
        end if;
    end if;

    -- THE BIND. Reached only when there is no membership row at all: 'active'
    -- returned above and 'removed' raised above, and those are the only two enum
    -- values. So this is always a fresh join taking the offered role, and an
    -- existing member's role can never be rewritten by presenting a token. Since
    -- A29 a previously removed person reaches here too — their row was deleted, so
    -- they arrive with no state at all and join as a fresh member, which is exactly
    -- what re-inviting them is supposed to mean.
    -- DO NOTHING rather than DO UPDATE, because there is no state left to
    -- reconcile; it exists only to absorb a concurrent duplicate accept, which
    -- must not count a second redemption. With DO NOTHING the RETURNING clause
    -- emits a row only for a genuine insert, so v_inserted is TRUE on a real join
    -- and NULL when the concurrent insert won.
    insert into public.organisation_membership
        (organisation_id, account_id, role, state, joined_at,
         contact_email, contact_email_provenance, contact_email_recorded_at)
    values
        (v_invitation.organisation_id, v_account, v_invitation.role, 'active', now(),
         v_contact,
         -- 'confirmed' only when the invitation named this address AND the guard
         -- above proved the caller holds it. Everything else is the honest weaker
         -- fact: a snapshot read off the account at this instant.
         case when v_contact is null then null
              when v_invitation.addressee_email is not null
                   then 'confirmed'::public.organisation_contact_provenance
              else 'snapshot'::public.organisation_contact_provenance end,
         case when v_contact is null then null else now() end)
    on conflict (organisation_id, account_id) do nothing
    returning (xmax = 0) into v_inserted;

    -- used_count means "distinct accounts that ever joined on this token", not
    -- "attempts": a no-op re-accept, a refused rejoin and a lost concurrent race
    -- all count nothing.
    if coalesce(v_inserted, false) then
        -- THE COUNT, AND NOTHING ELSE. Redeeming does NOT clear addressee_email, and
        -- that is the decision rather than an omission: the column is the only mark
        -- that says this row is addressed at all, so clearing it here turns a spent
        -- addressed invitation into a cohort link and disarms the guard at the top of
        -- this function for every later presentation of the same link. A30 did exactly
        -- that and 0112 case B.2 caught it; the header says why it was reverted.
        -- Forgetting the address is the sweep's job, thirty days after this
        -- invitation's expiry, on the clock revoked and expired rows already use.
        update public.organisation_invitation
           set used_count = used_count + 1
         where id = v_invitation.id;

        -- The payload deliberately does NOT carry the address. The audit log is retained
        -- and no RPC erases a row from it, so a copy there would outlive every erasure
        -- ADR-0057 promises. A41 merged the two audit logs and did not relax this: the ONE
        -- exception permitted to store a person's address is remove_organisation_member,
        -- which needs it because removal deletes the row its subject could otherwise be
        -- resolved from. Joining deletes nothing, so this row stays nameless by id only.
        --
        -- AUDIENCE 'organisation', AND WHY THAT IS A CORRECTION RATHER THAN A WIDENING.
        -- A41 (0133) promoted this Organisation's historical member_joined rows into the
        -- Seat-Admin's view, because this writer never paired with the retired table and
        -- so its rows had no partner to be double-counted against. It left the WRITER
        -- alone, which is what its own header flagged: a school could see the joins that
        -- had already happened and none of the joins after it. An audit log that shows you
        -- your history and then stops recording the same event is worse than one that
        -- never showed it, because the reader cannot tell "nobody joined" from "nothing
        -- was written down". Naming the audience here is what makes the two eras agree.
        --
        -- ONE ROW, NOT TWO. The obvious alternative -- leave this call operator-side and
        -- append a second row at audience 'organisation' -- is precisely the dual write
        -- A41 exists to abolish, and it would land two rows under one action string for
        -- one event, which is the shape that made list_organisation_flow_topups report
        -- every top-up twice until it gained an audience filter. The operator loses
        -- nothing by the promotion: audience is a ladder of REACH, and the operator reads
        -- audit_log directly at every audience.
        --
        -- Every other stage of a membership's life -- members_invited, seat_reserved,
        -- seat_reservation_released, invitation_revoked, role_set, licence_set,
        -- member_removed -- already writes at audience 'organisation'. Joining was the
        -- only gap in that sequence, and the four writers A41 left out of scope
        -- (create_organisation, sync_organisation_subscription, _light_sponsored_receive,
        -- withdraw_stream_sponsorship) are other families, still owed a decision.
        --
        -- It discloses nothing new. The detail is an account_id and a role, and both are
        -- already on the Seat-Admin's own member list; what changes is that the JOIN now
        -- has a timestamp and an actor in the room built for that question.
        perform public._audit_append(
            null, 'organisation.member_joined', 'organisation', v_invitation.organisation_id,
            jsonb_build_object('account_id', v_account, 'role', v_invitation.role),
            p_audience => 'organisation', p_organisation_id => v_invitation.organisation_id
        );

        -- THE RESERVED SEAT BINDS HERE (0117). An admin may have allocated a seat to
        -- this person while they were still only invited; this is the moment it
        -- stops being held for an INVITATION and becomes an ordinary seat assigned
        -- to the ACCOUNT that just proved the address. Inside the genuine-insert
        -- branch on purpose: a no-op re-accept, a refused rejoin and a lost
        -- concurrent race must all bind nothing, and the winner of that race does
        -- the bind exactly once.
        --
        -- LOCK ORDER STEP 2 — LICENCE. This function takes exactly TWO locks: the
        -- invitation above, then the seat here. It never locks the organisation row
        -- at all, so it simply STARTS BELOW that level in the global order
        -- ORGANISATION -> INVITATION -> LICENCE -> STREAM_ENTITLEMENT rather than
        -- holding every rung of it.
        --
        -- This used to be numbered STEP 3, which asserted a level this function does
        -- not hold and collided with _light_sponsored_receive -- whose own STREAM_
        -- ENTITLEMENT lock is also called STEP 3, and which this function calls
        -- immediately after taking the seat. Two different step 3s, sequential, in
        -- one chain. Renumbering here keeps that helper's number correct as the level
        -- beneath this one.
        --
        -- What actually has to hold is the direction, not the count: nothing after
        -- this point may reach back for the organisation row. It does not, and must
        -- not be made to.
        --
        -- Looked up by the raw pointer rather than through the liveness predicate,
        -- and that is deliberate: used_count was incremented immediately above, so
        -- the invitation is no longer "live" by the time this runs. Liveness is what
        -- keeps a seat OUT of the pool; the pointer is what says whose it is.
        select l.id, l.product, l.kind into v_seat
          from public.licence l
         where l.held_for_invitation_id = v_invitation.id
           for update;

        -- NO SEAT IS NOT AN ERROR, and this silence is a decision. Most invitations
        -- carry no reservation at all. An admin may also have taken one back between
        -- the invite and the accept, which is their right. Raising here would refuse
        -- a legitimate join over a seat somebody deliberately withdrew, so the member
        -- joins seatless and the admin sets their licence from the members table.
        if v_seat.id is not null then
          -- AND A SEAT THIS PERSON CANNOT HOLD IS HANDED BACK RATHER THAN RAISED ON
          -- (founder decision 2026-08-09; docs/data-model.md §7.8). At most one PAID
          -- licence per (account, product), enforced by 0119's partial unique index --
          -- so if the arriving account already holds a paid seat of the reserved
          -- seat's product, the bind below is a raw 23505 that ABORTS THE WHOLE JOIN.
          -- That is the wrong outcome twice over: it refuses a legitimate join over a
          -- seat, which is what the paragraph above already decided against, and it
          -- does it with a constraint name nothing can act on.
          --
          -- set_organisation_invitation_licence refuses to CREATE such a reservation,
          -- so reaching here means the state changed in between: the person was
          -- seated elsewhere while this invitation sat unredeemed. Real, and not
          -- their fault. The reservation is handed back and they join SEATLESS,
          -- exactly as if an admin had withdrawn the seat. Nulling the pointer
          -- returns the seat to the pool now rather than leaving _seat_is_spare to
          -- infer it from the invitation's liveness.
          --
          -- Not audited, and that is consistent rather than an omission: the audit
          -- row for a reservation records the ADMIN who allocated it
          -- (set_organisation_invitation_licence's header says why), and the actor
          -- here is the invitee, who decided nothing.
          if v_seat.kind = 'paid'
             and exists (select 1 from public.licence l
                          where l.assignee_id = v_account
                            and l.kind        = 'paid'
                            and l.product     = v_seat.product
                            and l.id         <> v_seat.id) then
            update public.licence
               set held_for_invitation_id = null
             where id = v_seat.id;
          -- A21: a reserved STREAMING seat cannot bind to somebody who already
          -- holds a paid photographer seat (photographer includes streaming).
          -- Hand the reservation back and join seatless — same outcome as the
          -- same-product case above, and never abort the join on 0124's index.
          elsif v_seat.kind = 'paid'
             and v_seat.product = 'streaming'
             and exists (select 1 from public.licence l
                          where l.assignee_id = v_account
                            and l.kind        = 'paid'
                            and l.product     = 'photographer') then
            update public.licence
               set held_for_invitation_id = null
             where id = v_seat.id;
          else
            -- A21: a reserved PHOTOGRAPHER seat supersedes any Organisation
            -- streaming seat the arriver already holds. Drop first or 0124's
            -- index aborts the whole join.
            if v_seat.product = 'photographer' then
                perform public._drop_organisation_streaming_for_photographer(v_account);
            end if;

            -- assignee_id and held_for_invitation_id move in ONE statement:
            -- licence_assignee_or_reservation forbids both being set at once, so a
            -- two-step bind would fail on the constraint halfway through.
            update public.licence
               set assignee_id            = v_account,
                   held_for_invitation_id = null
             where id = v_seat.id;

            -- A reserved STREAMING seat has lit no entitlement until now: the
            -- reservation deliberately writes none, because there was no account to
            -- write one for. This is where it is lit, through the ONE copy of the
            -- self-funded precedence rule. It cannot go through sponsor_stream_seat
            -- — the caller here is the INVITEE, who is not an admin — and writing
            -- that rule a second time is the duplication this codebase refuses,
            -- because it is the single place a self-funding subscriber can be
            -- silently displaced. A parent who already pays keeps their own
            -- entitlement and the school keeps the seat: same outcome as sponsoring
            -- an active member, audited the same way.
            --
            -- A reserved PHOTOGRAPHER seat needs nothing here. Its 200 GB bundle
            -- follows _flow_bundled_gb, which reads assignee_id — so the bundle
            -- appears the instant the line above commits, and contributed nothing
            -- while the seat was merely held (ADR-0055 §2.3 as amended: the bundle
            -- follows the photographer, and a held seat has no photographer yet).
            if v_seat.product = 'streaming' then
                perform public._light_sponsored_receive(
                    v_seat.id, v_account, v_invitation.organisation_id);
            end if;
          end if;
        end if;
    end if;

    return v_invitation.organisation_id;
end;
$$;

comment on function public.accept_organisation_invitation(text) is
    'ADR-0055 / register decision 3 — redeems an organisation invitation token and returns the organisation id. The ONLY place an invitee is bound: the membership is minted here from auth.uid() at accept time, so somebody with no account when the link was sent can register first. AN ADDRESSED INVITATION IS NOT A BEARER TOKEN — when the row names an address, the caller''s own GoTrue-confirmed address must match it or the accept is refused, consuming no use, with a message that names the caller''s address and never the addressee. SINCE A39 THAT CHECK RUNS FIRST, ahead of the membership read: being a member — or an admin — does not change the answer, which closes a traced defect where an account that was already the Organisation''s active admin opened somebody else''s invitation and was told it had worked. The already-member no-op survives for exactly one case, the matching addressee re-tapping their own link, so a double-tap still cannot burn a single-use invitation; an active member whose account address has since MOVED is refused, deliberately, because nothing stored distinguishes drift from the defect and the refusal costs them nothing (they are already in, and an active member''s re-accept was always a no-op that recorded nothing). Both refusals carry a stable token — ''wrong_address'' / ''no_confirmed_address'' — in DETAIL and repeated in the message, because PostgREST does not surface DETAIL to the clients; the app routes its "sign out and come back on the invited address" offer off ''wrong_address''. An UNADDRESSED cohort link keeps the original guard order exactly, having no address to arbitrate with. Such a join records the address with provenance ''confirmed''; an unaddressed cohort link still records the weaker ''snapshot''. THE ''removed'' REFUSAL IS VESTIGIAL SINCE A29: removal deletes the membership row (ADR-0059), so a previously removed person arrives with no state and joins as a fresh member — what stops a DEPARTED member letting themselves back in is that removal now cancels every live invitation addressed to the address the Organisation held for them, so their link is revoked before they present it. Idempotent — an already-active member short-circuits before the liveness guards and counts no redemption. The redemption itself is serialised on the invitation row (FOR UPDATE, taken after that short-circuit), so single-use really is single-use under concurrency. IT IS ALSO WHERE A RESERVED SEAT BINDS (0117): a seat an admin allocated while this person was only invited is held against the INVITATION, and on a genuine join it becomes an ordinary seat assigned to the account that just proved the address — and to no other. A reserved streaming seat lights its receive entitlement here through _light_sponsored_receive, the one copy of the self-funded precedence rule, because the caller is the invitee and cannot pass sponsor_stream_seat''s admin gate; a reserved photographer seat needs nothing, its bundle following assignee_id. REDEEMING WRITES used_count AND NOTHING ELSE - a redeemed invitation KEEPS its addressee (founder decision 2026-08-17, reversing A30, which nulled it here). addressee_email being present is the only mark that says a row is addressed, so clearing it on redemption turned a spent addressed invitation into a cohort link and the addressee guard above was skipped entirely the next time somebody tapped that link, which is the same defect A39 closed arriving one tap later. Forgetting the address is _sweep_dead_organisation_invitation_addresses'' job, thirty days after this invitation''s expiry, on the clock revoked and expired rows already use. Finding no reserved seat is deliberately not an error — and neither is finding one the arriving account cannot hold: if they already hold a PAID seat of that product (docs/data-model.md §7.8, enforced by 0119''s index), the reservation is handed back and they join SEATLESS rather than the join aborting on a raw constraint violation. THE JOIN IS AUDITED TO THE ORGANISATION, in ONE row under organisation.member_joined at audience ''organisation'', carrying the account id and the role and never the address. A41 (0133) promoted this Organisation''s historical joins into the Seat-Admin''s view but left this writer operator-side, so a school could see the joins that had already happened and none after; naming the audience here is what makes the two eras agree, and it is one row rather than a second because a dual write under one action string is exactly what A41 abolished. The operator loses nothing — audience is a ladder of reach and the operator reads audit_log directly at every level.';

revoke execute on function public.accept_organisation_invitation(text) from public, anon;
grant execute on function public.accept_organisation_invitation(text)  to authenticated;
