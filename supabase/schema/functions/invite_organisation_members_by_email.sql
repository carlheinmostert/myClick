-- public.invite_organisation_members_by_email
--
-- CANONICAL DEFINITION (ADR-0050). Edit in place; never via a migration.

-- ---------------------------------------------------------------------------
-- invite_organisation_members_by_email(organisation, addresses[], role, expiry,
--                                      product, message)
--   -> one row per input address, IN INPUT ORDER
--
-- PASTE A CLASS LIST, PRESS ONCE. This is the console's whole add-a-member path
-- (register decision 3): there is no code minting any more, and the row an
-- administrator types an address into IS the invitation.
--
-- SEND THE GOOD ONES. A four-hundred-line paste with one typo in it must not roll
-- back three hundred and ninety-nine good invitations, and it must not silently
-- drop the typo either. So every PER-ADDRESS refusal is a RETURNED ROW carrying a
-- reason, never a raise, and the whole thing is one transaction. Only FOUR things
-- raise, and all four are about the call rather than an address: the caller is not
-- an admin of an ACTIVE Organisation, the array is null or empty, the array is
-- longer than the cap, or (A30) the batch's message carries a web address.
--
-- ===========================================================================
-- A28 (founder decision 2026-08-14) — THE INVITATION CARRIES THE LICENCE IT PROMISES
-- ===========================================================================
-- WHAT WAS WRONG. This function took no product. It minted, set email_state =
-- 'pending' and kicked the drain in one transaction, and the only thing that could
-- reserve a seat — set_organisation_invitation_licence — was reachable ONLY from the
-- Members row afterwards. So the email was licence-less BY CONSTRUCTION, every single
-- time, and the copy hedged accordingly: "Your licence, if they held one for you...".
--
-- THE FIX IS ORDERING, NOT PLUMBING. The reservation happens inside the mint, in the
-- same transaction, BEFORE the drain is kicked. That is the whole of it: with mint and
-- reserve in one transaction there is no window in which the mail can overtake the
-- seat, so there is deliberately NO retry, NO delay and NO "wait for the reservation"
-- workaround anywhere on this path. A timing workaround here would be a confession
-- that the two acts are still separate.
--
-- p_product IS NULLABLE AND THE CONSOLE NEVER SENDS NULL. Founder decision: the invite
-- modal offers Streaming or Photographer only, because inviting somebody with no
-- licence is meaningless. NULL is the members-table control's third state — None —
-- kept reachable on this RPC because that control is a different control and did not
-- change, and because it is the honest spelling of "this mint promises no licence"
-- for a caller that is not the modal. A NULL product mints exactly as this function
-- did before A28.
--
-- SHORTFALL IS MINT-AND-WAIT, AND IT IS NEVER A FAILED BATCH. Forty addresses pasted
-- against twelve spare photographer seats: all forty are minted, twelve reserve a
-- seat and queue their email, and the twenty-eight with no seat are MINTED AND HELD —
-- email_state = 'awaiting_seat', awaiting_licence_product recording what was promised,
-- and the reason on the row. The drain claims only 'pending' (and stale 'sending'), so
-- it skips them with no special case of its own, and they go the moment
-- set_organisation_invitation_licence reserves a seat for them. Two invariants meet
-- here and both are the founder's words: never fail the whole batch, and NEVER SEND A
-- MAIL PROMISING A LICENCE THAT WAS NOT RESERVED.
--
-- THE PICK IS THE SHARED ONE (_take_spare_seat_if_any), which is the point rather than
-- a convenience. One definition of "spare" is what stops the pool being counted one
-- way for a member, another for an invitation and a third at mint — the
-- over-allocation the reservable seat was built to prevent. Calling it once per
-- address in one transaction is safe because the reservation is WRITTEN before the
-- next address asks: _seat_is_spare sees this transaction's own uncommitted write, so
-- the pick moves on. See that function's header.
--
-- THE REFUSAL RULES ARE THE SHARED ONES TOO
-- (_organisation_seat_reservation_refusal). Somebody who already holds a paid licence
-- of that product, or holds photographer when streaming is offered, cannot have a seat
-- held for them — the reservation could never bind. On the console control that is a
-- raise; here it is a HOLD with that sentence as its reason, because one such address
-- in a class list must not take the other three hundred and ninety-nine down with it.
-- Their invitation is real and their row says what is standing in the way.
--
-- ONE MORE THING THE HOLD DELIBERATELY DOES NOT DO: it does not queue the email
-- without a licence. That would be the defect coming back through the side door,
-- dressed as helpfulness. An administrator who decides somebody should be invited with
-- no licence after all says so on the Members row — setting the licence to None
-- releases the hold and sends the invitation.
-- ===========================================================================
--
-- ===========================================================================
-- A30 (founder decision 2026-08-15) — THE ADMINISTRATOR'S OWN MESSAGE
-- ===========================================================================
-- p_message IS PER BATCH, exactly as p_product is. This modal already commits to
-- one-choice-for-the-whole-paste for the licence, and a message box per address would
-- turn a pasted class list back into a form to fill in. It is written onto EVERY row of
-- the batch rather than onto a batch entity, because there is no batch entity: the
-- invitation row is the outbox (0125). That is also why re-send composes for free — the
-- message is already on the row resend_organisation_invitation_email re-queues, and the
-- claim reads it off there.
--
-- BLANK IS STORED AS NULL. An empty message and no message are one fact, and two
-- spellings of one fact is how a renderer ends up drawing a "Message from Greenfield
-- Preparatory" heading over nothing. 0130's CHECK makes the normalisation the only
-- representable outcome rather than merely the usual one.
--
-- A MESSAGE CONTAINING A WEB ADDRESS RAISES, AND IT RAISES FOR THE WHOLE CALL. It joins
-- the three existing raises — not an admin, no addresses, over the cap — because all
-- four are facts about the CALL rather than about any one address, and the per-address
-- rule (send the good ones, never roll back three hundred and ninety-nine) does not
-- apply to a message that is the same for all of them. There is nothing to salvage: a
-- batch minted with the link stripped out would be a batch the administrator did not
-- ask for. The rule and its sentence live in _organisation_invitation_message_refusal;
-- see that function's header for what counts as a web address and what deliberately
-- does not.
--
-- IT IS CHECKED BEFORE THE ORGANISATION ROW IS LOCKED, so a refused message never takes
-- the lock and never blocks a colleague mid-paste.
-- ===========================================================================
--
-- THE OUTCOME VOCABULARY IS CLOSED AND SERVER-SIDE, the same instinct 0112 applied
-- to contact_email_status: the console renders a word it was given rather than
-- inferring one, so no cell can silently render blank.
--
--   invited              a fresh invitation was minted AND, if a licence was asked
--                        for, its seat is reserved; the email is queued
--   invited_awaiting_seat (A28) a fresh invitation was minted and NOTHING WAS EMAILED,
--                        because the licence asked for could not be seated. detail
--                        says which product and what is in the way
--   already_a_member     that account already holds an ACTIVE membership here
--   previously_removed   VESTIGIAL since A29 (2026-08-14). Removal used to leave a
--                        'removed' membership row standing, and this outcome refused
--                        the invitation because accept would refuse it anyway.
--                        Removal now DELETES the row (ADR-0059), so a removed
--                        account has no membership state here at all and takes the
--                        ordinary 'invited' path — re-inviting somebody is exactly
--                        how they come back. Migration 0128 deleted the last rows
--                        that could reach this arm, and nothing writes a new one.
--                        It is kept, with honest copy, because a branch that reads
--                        state must handle every value the enum still carries
--   already_invited      a live unredeemed addressed invitation already exists for
--                        this address here; returns the EXISTING id and mints nothing
--   duplicate_in_request the same normalised address appeared earlier in this array
--   not_an_address       failed the same shape check the column itself carries
--
-- already_invited DELIBERATELY DOES NOT RESERVE A SEAT. It mints nothing, so there is
-- nothing new to seat, and quietly moving a seat onto somebody else's existing
-- invitation because an admin pasted their address a second time would be a write
-- nobody asked for. The Members row's own control is where that invitation's seat is
-- decided.
--
-- A20 (2026-08-13) RETIRED no_account_yet. Migration 0105 already said an
-- organisation invitee does NOT need an existing account; ADR-0058 §2.3 refused
-- those addresses because there was no email rail and no landing page. Both now
-- exist: the invitation is minted for a bare address, the Members row stands as
-- awaiting_email_verification, and the invitation email (hung on this row, not on
-- account_notice_delivery) goes out through Resend. An address with no confirmed,
-- open myClick account is therefore invited, not refused. The account-existence
-- oracle that no_account_yet was (ADR-0058 §4) dies with it — the admin can no
-- longer learn from a refusal whether an address holds an account.
--
-- WHEN AN ACCOUNT DOES EXIST, membership state is still checked. An ACTIVE member is
-- refused with the same words as before; only the "no account" branch changed.
--
-- A29 (2026-08-14) — A PREVIOUSLY REMOVED PERSON IS NOW SIMPLY INVITED. Removal
-- deletes the membership row (ADR-0059), so there is no state left to refuse on and
-- re-inviting is the whole of the way back. The previously_removed arm survives for
-- rows that predate the change; migration 0128 deleted the last of them.
--
-- THE ORGANISATION ROW IS LOCKED FIRST, which makes the whole batch's
-- check-then-insert atomic against a concurrent admin doing the same thing. This
-- adds ORGANISATION -> INVITATION to the fixed lock order (ORGANISATION, LICENCE,
-- STREAM_ENTITLEMENT) and conflicts with nothing, because no other function holds an
-- invitation row and then reaches for an organisation. It is also what replaces the
-- partial unique index 0114 deliberately does not create: a predicate including
-- `expiry >= now()` is not IMMUTABLE and Postgres refuses it, and one omitting
-- expiry would block re-inviting after an expiry, which is the commonest legitimate
-- second invitation. A28 puts the LICENCE step inside that same lock, which is the
-- order every other seat-moving function already takes.
--
-- max_uses IS FORCED TO 1 AND IS NOT A PARAMETER. A multi-use addressed invitation
-- is a contradiction: it names one person. 0114's CHECK enforces the same thing on
-- the table, so a future writer that skips this function still cannot create one.
--
-- EMAIL IS QUEUED ON THE ROW, NOT ON account_notice_delivery. A20 hangs delivery
-- state on organisation_invitation (0125) because the addressee may have no
-- account yet, and account_notice_delivery.target_account_id demands one. Mint
-- sets email_state = 'pending'; the drain (claim_organisation_invitation_emails)
-- sends through the shared Resend rail (ADR-0056).
--
-- ONE AUDIT ROW FOR THE WHOLE BATCH, AND NO ADDRESS IN IT. public.audit_log is not
-- erasable through any RPC, so an address written there would outlive every erasure
-- ADR-0057 promises. The count, the number actually invited and the role are enough
-- to answer "who did this and how big was it" without creating an inerasable PII
-- store. accept_organisation_invitation states the same rule for the same reason.
-- A28 adds the product asked for and how many seats it actually reserved — both are
-- counts and a product name, so the rule is untouched, and "we bought twelve seats
-- and forty people were invited" is exactly the question an audit is for.
--
-- EVERY RESERVATION IS ALSO AUDITED INDIVIDUALLY, with the same two events
-- set_organisation_invitation_licence writes (organisation.seat_reserved). "Who gave
-- this person a seat" must be answerable whether the seat was allocated at the invite
-- modal or from the Members row a week later, and a batch-level count cannot answer
-- it for one person.
--
-- THE CAP IS 200. An unbounded array is an unbounded number of rows in one
-- transaction and an unbounded oracle in one call. A class list fits; a scraped
-- address book does not.
--
-- THE SIGNATURE CHANGED, SO 0127 DROPS THE OLD ONE AND THIS FILE RE-GRANTS. A DROP
-- discards the ACL and the CREATE below restores Postgres' default of EXECUTE TO
-- PUBLIC; 0018 lost a grant exactly that way and left create_account anon-executable
-- for fourteen migrations. The revoke/grant pair at the foot of this file is not
-- decoration, and supabase/tests/0127_invitation_carries_its_licence.test.sql asserts
-- the resulting ACL from pg_proc rather than trusting it.
-- ---------------------------------------------------------------------------
create or replace function public.invite_organisation_members_by_email(
    p_organisation_id uuid,
    p_addresses       text[],
    p_role            public.organisation_role default 'member',
    p_expiry          timestamptz default (now() + interval '14 days'),
    p_product         public.licence_product default null,
    p_message         text default null
)
returns table (
    address       text,
    outcome       text,
    invitation_id uuid,
    detail        text
)
language plpgsql
security definer
set search_path = ''
as $$
declare
    v_role      public.organisation_role := coalesce(p_role, 'member');
    v_expiry    timestamptz := coalesce(p_expiry, now() + interval '14 days');
    v_raw       text;
    v_norm      text;
    v_seen      text[] := array[]::text[];
    v_account   uuid;
    v_state     public.organisation_member_state;
    v_existing  uuid;
    v_new       uuid;
    v_invited   integer := 0;
    v_reserved  integer := 0;
    v_awaiting  integer := 0;
    v_refusal   text;
    v_spare     uuid;
    v_message   text;
begin
    if not public.is_organisation_admin(p_organisation_id) then
        raise exception 'invite_organisation_members_by_email: caller is not an admin of %', p_organisation_id
            using errcode = 'insufficient_privilege';
    end if;
    if p_addresses is null or array_length(p_addresses, 1) is null then
        raise exception 'invite_organisation_members_by_email: no addresses were given';
    end if;
    if array_length(p_addresses, 1) > 200 then
        raise exception 'invite_organisation_members_by_email: % addresses in one request; the limit is 200. Paste them in smaller batches.',
            array_length(p_addresses, 1);
    end if;

    -- A30 — THE MESSAGE. Normalised to NULL-or-something first, so the length check and
    -- the CHECK on the column are both looking at what will actually be stored.
    v_message := nullif(btrim(coalesce(p_message, '')), '');

    -- The cap is the column's, restated here only so the administrator gets a sentence
    -- with a number in it instead of a constraint name. 0130's CHECK is the enforcement.
    if length(v_message) > 500 then
        raise exception 'invite_organisation_members_by_email: your message is % characters; the limit is 500. Nothing was invited.',
            length(v_message);
    end if;

    -- A30 — a web address in the message raises for the WHOLE call. See the header:
    -- this is a fact about the call, not about any one address, so it joins the three
    -- refusals above rather than becoming a per-address outcome word.
    v_refusal := public._organisation_invitation_message_refusal(v_message);
    if v_refusal is not null then
        raise exception 'invite_organisation_members_by_email: %  Nothing was invited.', v_refusal;
    end if;
    v_refusal := null;

    -- LOCK ORDER STEP 1 — ORGANISATION. Serialises the whole batch's
    -- check-then-insert against another admin inviting the same people at the same
    -- moment, AND (A28) against another admin handing out the same seats. See the
    -- header: this is what stands in for the unique index the shape of the liveness
    -- predicate makes impossible.
    perform 1 from public.organisation o
      where o.id = p_organisation_id
        for update;

    foreach v_raw in array p_addresses loop
        v_norm        := lower(btrim(coalesce(v_raw, '')));
        address       := v_norm;
        invitation_id := null;
        outcome       := null;
        detail        := null;

        -- The same shape the column's own CHECK carries, applied here so a bad
        -- address comes back as a row rather than aborting the transaction.
        if v_norm = '' or v_norm !~ '^[^[:space:]@]+@[^[:space:]@]+$' or length(v_norm) > 320 then
            address := coalesce(btrim(v_raw), '');
            outcome := 'not_an_address';
            detail  := 'That does not look like an email address, so nothing was sent to it.';
            return next;
            continue;
        end if;

        if v_norm = any (v_seen) then
            outcome := 'duplicate_in_request';
            detail  := 'This address appears more than once in what you pasted. It was invited on its first appearance.';
            return next;
            continue;
        end if;
        v_seen := v_seen || v_norm;

        v_account := public._organisation_account_for_address(v_norm);

        -- Membership gates only apply when an account already holds this address.
        -- A20: a bare address with no account is invited; the email starts their journey.
        if v_account is not null then
            select m.state into v_state
              from public.organisation_membership m
             where m.organisation_id = p_organisation_id
               and m.account_id      = v_account;

            if v_state = 'active' then
                outcome := 'already_a_member';
                detail  := 'They are already a member of this Organisation.';
                return next;
                continue;
            end if;

            if v_state = 'removed' then
                outcome := 'previously_removed';
                detail  := 'This account still carries an old removal marker from before removals deleted the record. Nothing was sent. Tell us and we will clear it.';
                return next;
                continue;
            end if;
        end if;

        -- A LIVE, unredeemed, addressed invitation already covering this address.
        -- Expired and revoked ones deliberately do not match: re-inviting after an
        -- expiry is the commonest legitimate second invitation.
        select i.id into v_existing
          from public.organisation_invitation i
         where i.organisation_id = p_organisation_id
           and i.addressee_email = v_norm
           and i.revoked_at is null
           and i.expiry >= now()
           and i.used_count = 0
         order by i.created_at desc
         limit 1;

        if v_existing is not null then
            outcome       := 'already_invited';
            invitation_id := v_existing;
            detail        := 'They already have a live invitation to this Organisation. Use Re-send invite on their Members row to email them again — do not mint a second invitation. Its licence is set from that row.';
            return next;
            continue;
        end if;

        -- A30: invitation_message is the SAME value on every row of the batch. It is a
        -- copy per row rather than a pointer to one because the invitation row is the
        -- outbox and has to be self-sufficient — the claim reads one row and composes
        -- the whole mail from it, and re-send re-queues one row a week later.
        insert into public.organisation_invitation
            (organisation_id, created_by, role, expiry, max_uses, addressee_email,
             email_state, email_available_at, email_occurred_at, invitation_message)
        values
            (p_organisation_id, auth.uid(), v_role, v_expiry, 1, v_norm,
             'pending', now(), now(), v_message)
        returning id into v_new;

        v_invited     := v_invited + 1;
        invitation_id := v_new;

        -- ------------------------------------------------------------------
        -- A28 — THE SEAT, IN THE SAME TRANSACTION AS THE MINT.
        -- ------------------------------------------------------------------
        if p_product is null then
            -- The pre-A28 shape, and the members control's None spelled at mint time.
            -- Nothing is promised, so nothing has to be reserved and the email goes.
            outcome := 'invited';
            detail  := 'Invitation created. An email will go to this address with a link to accept.';
            return next;
            continue;
        end if;

        -- LOCK ORDER STEP 2 — LICENCE. Both halves of "can this address take a seat"
        -- come from the shared definitions, so the mint and the Members row control
        -- cannot drift apart about who may hold what.
        v_refusal := public._organisation_seat_reservation_refusal(v_norm, p_product);
        if v_refusal is null then
            v_spare := public._take_spare_seat_if_any(p_organisation_id, p_product);
            if v_spare is null then
                v_refusal := format(
                    'this Organisation has no spare %s seat right now', p_product);
            end if;
        else
            v_spare := null;
        end if;

        if v_spare is not null then
            -- Setting the reservation also CLEARS any dead one the picked seat still
            -- carried — _take_spare_seat_if_any may legitimately return a seat whose own
            -- invitation was cancelled or expired, and the pointer is simply overwritten.
            update public.licence
               set held_for_invitation_id = v_new
             where id = v_spare;

            perform public._audit_append(
                null, 'organisation.seat_reserved', 'organisation', p_organisation_id,
                jsonb_build_object('invitation_id', v_new,
                                   'licence_id', v_spare,
                                   'product', p_product)
            );
            perform public._organisation_audit_append(
                p_organisation_id,
                'organisation.seat_reserved',
                jsonb_build_object('invitation_id', v_new,
                                   'licence_id', v_spare,
                                   'product', p_product)
            );

            v_reserved := v_reserved + 1;
            outcome    := 'invited';
            detail     := format(
                'Invitation created and a %s seat is held for them. An email will go to this address naming that licence.',
                p_product);
            return next;
            continue;
        end if;

        -- HELD. Minted, and deliberately unsent: see the header. The reason is stored
        -- on the row so the console never has to guess one, and the pairing constraint
        -- (0127) is what stops a held row ever queueing a licence-less mail.
        update public.organisation_invitation
           set email_state              = 'awaiting_seat',
               awaiting_licence_product = p_product,
               email_available_at       = null,
               email_last_error         = v_refusal
         where id = v_new;

        v_awaiting := v_awaiting + 1;
        outcome    := 'invited_awaiting_seat';
        detail     := format(
            'Invitation created, but nothing has been emailed: %s. They are waiting for a %s seat. Give them one from their Members row and the email goes straight out.',
            v_refusal, p_product);
        return next;
    end loop;

    -- ONE row for the batch, and NO ADDRESS in it. See the header: audit_log is not
    -- erasable through any RPC.
    perform public._audit_append(
        null, 'organisation.members_invited', 'organisation', p_organisation_id,
        jsonb_build_object('count', array_length(p_addresses, 1),
                           'invited', v_invited,
                           'role', v_role,
                           'product', p_product,
                           'seats_reserved', v_reserved,
                           'awaiting_seat', v_awaiting,
                           -- A30: WHETHER there was a message, never WHAT it said.
                           -- audit_log is not erasable through any RPC, so the
                           -- administrator's own words written here would outlive
                           -- every erasure ADR-0057 promises, exactly as an address
                           -- would. A boolean answers "was one attached" and stores
                           -- nothing a person wrote.
                           'message', v_message is not null)
    );

    -- Organisation audit (A24): counts only — never addresses (ADR-0057).
    perform public._organisation_audit_append(
        p_organisation_id,
        'organisation.members_invited',
        jsonb_build_object('count', array_length(p_addresses, 1),
                           'invited', v_invited,
                           'role', v_role,
                           'product', p_product,
                           'seats_reserved', v_reserved,
                           'awaiting_seat', v_awaiting,
                           -- A30: WHETHER there was a message, never WHAT it said.
                           -- audit_log is not erasable through any RPC, so the
                           -- administrator's own words written here would outlive
                           -- every erasure ADR-0057 promises, exactly as an address
                           -- would. A boolean answers "was one attached" and stores
                           -- nothing a person wrote.
                           'message', v_message is not null)
    );

    -- Kick the Resend drain in the same transaction as the mint. Cron remains the
    -- backstop; invoking here means a missing Vault secret / edge URL fails the
    -- invite loud instead of leaving email_state=pending while the console claims
    -- success. pg_net is asynchronous — the console still polls email_state before
    -- painting "Invited" as done.
    --
    -- A28: gated on rows that are actually QUEUED, not on rows minted. A batch where
    -- every address is holding for a seat has nothing for the drain to find, and
    -- kicking it would be a network round trip to say so.
    if v_invited - v_awaiting > 0 then
        perform private.dispatch_organisation_invitation_emails_from_cron();
    end if;

    return;
end;
$$;

comment on function public.invite_organisation_members_by_email(uuid, text[], public.organisation_role, timestamptz, public.licence_product, text) is
    'Register decision 3 / A20 / A28 / A29 — mints one ADDRESSED, single-use invitation per address, admin-gated, up to 200 at a time, AND reserves the licence seat each one promises in the SAME TRANSACTION. Returns one row per input address in INPUT ORDER with a closed outcome word: invited / invited_awaiting_seat / already_a_member / previously_removed / already_invited / duplicate_in_request / not_an_address. previously_removed is VESTIGIAL since A29: removal deletes the membership row, so a previously removed person has no membership state here at all, takes the ordinary invited path - which now also reserves their seat - and re-inviting them is the whole of the way back. A bad address is never a raise and never a silent drop. A28 (founder decision 2026-08-14) fixed the defect that made the invitation email licence-less by construction: the seat could previously only be reserved from the Members row AFTER the mail had already been queued. Mint and reserve are now one transaction, so there is no ordering window and deliberately no timing workaround. p_product is NULL-able and the console never sends null - the invite modal offers Streaming or Photographer only, because inviting somebody with no licence is meaningless; NULL is the members-table control''s None, kept reachable here because that control did not change. SHORTFALL IS MINT-AND-WAIT: forty addresses against twelve spare seats mints forty, reserves twelve, and holds twenty-eight at email_state = ''awaiting_seat'' with the promised product and the reason on the row - never a failed batch, and never a mail promising a licence that was not reserved. The drain claims only pending, so it skips them with no special case, and they go the moment a seat is reserved. Shares _take_spare_seat_if_any and _organisation_seat_reservation_refusal with the two console licence controls, so the pool cannot be counted one way for a member, another for an invitation and a third at mint. Locks the organisation row so a concurrent admin cannot create a duplicate or hand out the same seat. Writes ONE audit row for the batch, carrying no address, plus one per reservation, because "who gave this person a seat" must be answerable whether it was allocated here or from the Members row a week later. A30 (founder decision 2026-08-15) adds p_message, the administrator''s own words carried into the invitation email as a block headed "Message from <Organisation>" above our own description of what myClick is. It is PER BATCH, exactly as p_product is, and is written onto every row of the batch because the invitation row is the outbox and re-send re-queues one row - which is why re-send composes the message for free. Blank is stored as NULL so there is one spelling of "no message". A MESSAGE CONTAINING A WEB ADDRESS RAISES FOR THE WHOLE CALL, joining the three refusals that were already about the call rather than about an address: this is admin free text leaving our DKIM-signed domain to a stranger, and a batch minted with the link quietly stripped out would be a batch nobody asked for. The rule, and the sentence naming the offending text back, live in _organisation_invitation_message_refusal. The batch audit row records WHETHER a message was attached and never what it said, for the same reason it carries no address.';

revoke execute on function public.invite_organisation_members_by_email(uuid, text[], public.organisation_role, timestamptz, public.licence_product, text) from public, anon;
grant  execute on function public.invite_organisation_members_by_email(uuid, text[], public.organisation_role, timestamptz, public.licence_product, text) to authenticated;
