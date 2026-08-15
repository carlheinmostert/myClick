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
-- THE ADDRESSEE GUARD SITS BETWEEN THE LIVENESS BLOCK AND THE BIND, and its
-- position is contract. It must come AFTER the locked re-read, so it tests the row
-- nobody else can change, and BEFORE the used_count increment, so a REFUSED accept
-- consumes no use — otherwise one forwarded link, presented once by the wrong
-- person, would burn the invitation the right person is still waiting for.
--
-- THE REFUSAL NEVER ECHOES addressee_email. Echoing the CALLER'S OWN address
-- discloses nothing to them; echoing the ADDRESSEE would tell any link-holder which
-- address was invited, which is precisely the forwarding resistance the addressed
-- invitation is bought for.
--
-- AND THE ACCOUNT PRE-CHECK IS LEGIBILITY, NOT DEFENCE IN DEPTH. Without it a
-- caller holding a GoTrue session but no public.account row hits the membership
-- foreign key and gets a raw 23503 naming a constraint. Accept must NOT create the
-- account to fix that: create_account mints the free_personal signup trial, and its
-- own header calls that a billing-critical write. One provisioning entry point, and
-- a sentence when it has not been used.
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
-- AND SINCE A30 THIS IS ALSO WHERE A REDEEMED INVITATION FORGETS ITS ADDRESSEE.
-- ADR-0058 §4 recorded the retention of addressee_email as unbounded and OWED; the
-- sweep that pays it (_sweep_dead_organisation_invitation_addresses) waits thirty days
-- after an invitation is revoked or expired, and REDEMPTION DELIBERATELY DOES NOT WAIT.
-- The bind above has just written that same address onto the membership row with
-- stronger provenance — 'confirmed', because the addressee guard proved this caller
-- holds it — so the invitation's copy is redundant the instant it is redeemed, and a
-- thirty-day window on a second copy of a fact we now hold better would be a retention
-- rule with no argument behind it. It happens in the same statement as the redemption
-- count, inside the genuine-insert branch: a REFUSED accept must forget nothing, because
-- clearing the addressee on a wrong-account attempt would disarm the guard that refused
-- it.
--
-- AND THE ACTIVE-MEMBER SHORT-CIRCUIT ABOVE IS WHY EXISTING MEMBERS NEEDED A
-- BACKFILL. An already-active member re-presenting a token returns before every
-- liveness guard and touches nothing, so re-inviting somebody who is already in
-- cannot record an address for them, however the token is addressed. That is
-- correct today and must not be quietly relaxed. Upgrading an existing active
-- member's 'snapshot' to 'confirmed' on an addressed redemption is a NAMED
-- exception to this no-op and belongs in the invite-by-email ADR, not here.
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

    -- Membership state FIRST, before every liveness guard. See the guard-order
    -- note above: this is what makes the no-op independent of whether the token
    -- happens to still be live. (The 'removed' refusal below is vestigial since
    -- A29 — removal deletes the row — but it keeps its position rather than being
    -- moved, because a branch reading state must sit where the state is read.)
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

    -- LEGIBILITY, not defence in depth. See the header: without this the membership
    -- insert below fails on a raw foreign key. Accept must not provision the
    -- account itself — create_account owns the signup trial and is the one entry
    -- point.
    --
    -- BEFORE the addressee guard on purpose. _organisation_contact_email joins
    -- public.account, so an auth principal with a confirmed address but no account
    -- row resolves to NULL and would otherwise get the misleading "no confirmed
    -- address" sentence. An unprovisioned caller must hear create_account first.
    if not exists (select 1 from public.account a where a.id = v_account) then
        raise exception 'accept_organisation_invitation: this account has not been provisioned yet; create_account must run first'
            using errcode = 'insufficient_privilege';
    end if;

    -- ADR-0057 — resolved once, AFTER every liveness guard, so a refused accept
    -- reads no address at all. NULL for an unconfirmed address; the member joins
    -- with no address and still lists (exclude the value, not the member). Resolved
    -- ONCE and reused by both the addressee guard and the bind, so the value that is
    -- checked is provably the value that is stored.
    v_contact := public._organisation_contact_email(v_account);

    -- THE ADDRESSED-INVITATION GUARD (register decision 3). An invitation that names
    -- an address is not a bearer token: possession is no longer the authorisation,
    -- and proving control of that address is. Placed here so a refusal consumes no
    -- use. The refusal deliberately names the CALLER'S address and never the
    -- addressee.
    if v_invitation.addressee_email is not null then
        if v_contact is null then
            raise exception 'accept_organisation_invitation: this invitation was sent to a specific address, and your account has no confirmed address to match against it'
                using errcode = 'insufficient_privilege';
        end if;
        if v_contact <> v_invitation.addressee_email then
            raise exception 'accept_organisation_invitation: this invitation was sent to a different address; ask the Organisation to invite you at %', v_contact
                using errcode = 'insufficient_privilege';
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
        -- A30 — AND THIS IS WHERE A REDEEMED INVITATION FORGETS THE ADDRESS.
        --
        -- The bind two statements up has just written that address onto the membership
        -- row with STRONGER provenance than the invitation ever had: 'confirmed',
        -- because the guard above proved this caller controls it. The invitation's copy
        -- is therefore redundant from this instant, not in thirty days, which is why
        -- redemption does not wait for the sweep
        -- (_sweep_dead_organisation_invitation_addresses handles revoked and expired
        -- rows only, and excludes redeemed ones explicitly).
        --
        -- IT IS IN THE SAME STATEMENT AS THE REDEMPTION COUNT, deliberately: the two
        -- facts are one event, and a second UPDATE would leave a window in which the
        -- invitation is spent but still names somebody.
        --
        -- INSIDE THE GENUINE-INSERT BRANCH, like everything else here. A no-op
        -- re-accept, a refused rejoin and a lost concurrent race must all forget
        -- nothing — a refused accept in particular, because forgetting the addressee on
        -- a wrong-account attempt would DISARM the very guard that refused it and let
        -- the next presenter of that link walk in.
        --
        -- The stamp is what keeps this out of the "row vanished" trap the sweep's own
        -- header describes, though a redeemed row is excluded from
        -- list_organisation_member_rows on used_count anyway.
        update public.organisation_invitation
           set used_count                   = used_count + 1,
               addressee_email              = null,
               addressee_email_forgotten_at = case
                   when addressee_email is not null then now()
                   else addressee_email_forgotten_at
               end
         where id = v_invitation.id;

        -- The payload deliberately does NOT carry the address. audit_log is not
        -- erasable through any RPC, so a copy there would outlive every erasure
        -- ADR-0057 promises.
        perform public._audit_append(
            null, 'organisation.member_joined', 'organisation', v_invitation.organisation_id,
            jsonb_build_object('account_id', v_account, 'role', v_invitation.role)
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
    'ADR-0055 / register decision 3 — redeems an organisation invitation token and returns the organisation id. The ONLY place an invitee is bound: the membership is minted here from auth.uid() at accept time, so somebody with no account when the link was sent can register first. AN ADDRESSED INVITATION IS NOT A BEARER TOKEN — when the row names an address, the caller''s own GoTrue-confirmed address must match it or the accept is refused, consuming no use, with a message that names the caller''s address and never the addressee. Such a join records the address with provenance ''confirmed''; an unaddressed cohort link still records the weaker ''snapshot''. THE ''removed'' REFUSAL IS VESTIGIAL SINCE A29: removal deletes the membership row (ADR-0059), so a previously removed person arrives with no state and joins as a fresh member — what stops a DEPARTED member letting themselves back in is that removal now cancels every live invitation addressed to the address the Organisation held for them, so their link is revoked before they present it. Idempotent — an already-active member short-circuits before the liveness guards and counts no redemption. The redemption itself is serialised on the invitation row (FOR UPDATE, taken after that short-circuit), so single-use really is single-use under concurrency. IT IS ALSO WHERE A RESERVED SEAT BINDS (0117): a seat an admin allocated while this person was only invited is held against the INVITATION, and on a genuine join it becomes an ordinary seat assigned to the account that just proved the address — and to no other. A reserved streaming seat lights its receive entitlement here through _light_sponsored_receive, the one copy of the self-funded precedence rule, because the caller is the invitee and cannot pass sponsor_stream_seat''s admin gate; a reserved photographer seat needs nothing, its bundle following assignee_id. A30 makes it the place a REDEEMED invitation forgets its addressee: the bind has just recorded that address on the membership row with stronger provenance, so the invitation''s copy is redundant immediately and does not wait for the thirty-day sweep that handles revoked and expired rows - done in the same statement as the redemption count and only inside the genuine-insert branch, because forgetting the addressee on a REFUSED accept would disarm the guard that refused it. Finding no reserved seat is deliberately not an error — and neither is finding one the arriving account cannot hold: if they already hold a PAID seat of that product (docs/data-model.md §7.8, enforced by 0119''s index), the reservation is handed back and they join SEATLESS rather than the join aborting on a raw constraint violation.';

revoke execute on function public.accept_organisation_invitation(text) from public, anon;
grant execute on function public.accept_organisation_invitation(text)  to authenticated;
