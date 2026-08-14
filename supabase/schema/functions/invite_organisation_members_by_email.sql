-- public.invite_organisation_members_by_email
--
-- CANONICAL DEFINITION (ADR-0050). Edit in place; never via a migration.

-- ---------------------------------------------------------------------------
-- invite_organisation_members_by_email(organisation, addresses[], role, expiry)
--   -> one row per input address, IN INPUT ORDER
--
-- PASTE A CLASS LIST, PRESS ONCE. This is the console's whole add-a-member path
-- (register decision 3): there is no code minting any more, and the row an
-- administrator types an address into IS the invitation.
--
-- SEND THE GOOD ONES. A four-hundred-line paste with one typo in it must not roll
-- back three hundred and ninety-nine good invitations, and it must not silently
-- drop the typo either. So every PER-ADDRESS refusal is a RETURNED ROW carrying a
-- reason, never a raise, and the whole thing is one transaction. Only three things
-- raise, and all three are about the call rather than an address: the caller is not
-- an admin of an ACTIVE Organisation, the array is null or empty, or the array is
-- longer than the cap.
--
-- THE OUTCOME VOCABULARY IS CLOSED AND SERVER-SIDE, the same instinct 0112 applied
-- to contact_email_status: the console renders a word it was given rather than
-- inferring one, so no cell can silently render blank.
--
--   invited              a fresh invitation was minted; invitation_id is it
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
-- second invitation.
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
--
-- THE CAP IS 200. An unbounded array is an unbounded number of rows in one
-- transaction and an unbounded oracle in one call. A class list fits; a scraped
-- address book does not.
-- ---------------------------------------------------------------------------
create or replace function public.invite_organisation_members_by_email(
    p_organisation_id uuid,
    p_addresses       text[],
    p_role            public.organisation_role default 'member',
    p_expiry          timestamptz default (now() + interval '14 days')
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
    v_role     public.organisation_role := coalesce(p_role, 'member');
    v_expiry   timestamptz := coalesce(p_expiry, now() + interval '14 days');
    v_raw      text;
    v_norm     text;
    v_seen     text[] := array[]::text[];
    v_account  uuid;
    v_state    public.organisation_member_state;
    v_existing uuid;
    v_new      uuid;
    v_invited  integer := 0;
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

    -- Serialises the whole batch's check-then-insert against another admin inviting
    -- the same people at the same moment. See the header: this is what stands in for
    -- the unique index the shape of the liveness predicate makes impossible.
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
            detail        := 'They already have a live invitation to this Organisation. Use Re-send invite on their Members row to email them again — do not mint a second invitation.';
            return next;
            continue;
        end if;

        insert into public.organisation_invitation
            (organisation_id, created_by, role, expiry, max_uses, addressee_email,
             email_state, email_available_at, email_occurred_at)
        values
            (p_organisation_id, auth.uid(), v_role, v_expiry, 1, v_norm,
             'pending', now(), now())
        returning id into v_new;

        outcome       := 'invited';
        invitation_id := v_new;
        detail        := 'Invitation created. An email will go to this address with a link to accept.';
        v_invited     := v_invited + 1;
        return next;
    end loop;

    -- ONE row for the batch, and NO ADDRESS in it. See the header: audit_log is not
    -- erasable through any RPC.
    perform public._audit_append(
        null, 'organisation.members_invited', 'organisation', p_organisation_id,
        jsonb_build_object('count', array_length(p_addresses, 1),
                           'invited', v_invited,
                           'role', v_role)
    );

    -- Organisation audit (A24): counts only — never addresses (ADR-0057).
    perform public._organisation_audit_append(
        p_organisation_id,
        'organisation.members_invited',
        jsonb_build_object('count', array_length(p_addresses, 1),
                           'invited', v_invited,
                           'role', v_role)
    );

    -- Kick the Resend drain in the same transaction as the mint. Cron remains the
    -- backstop; invoking here means a missing Vault secret / edge URL fails the
    -- invite loud instead of leaving email_state=pending while the console claims
    -- success. pg_net is asynchronous — the console still polls email_state before
    -- painting "Invited" as done.
    if v_invited > 0 then
        perform private.dispatch_organisation_invitation_emails_from_cron();
    end if;

    return;
end;
$$;

comment on function public.invite_organisation_members_by_email(uuid, text[], public.organisation_role, timestamptz) is
    'Register decision 3 / A20 — mints one ADDRESSED, single-use invitation per address, admin-gated, up to 200 at a time. Returns one row per input address in INPUT ORDER with a closed outcome word: invited / already_a_member / previously_removed / already_invited / duplicate_in_request / not_an_address. previously_removed is VESTIGIAL since A29: removal deletes the membership row, so a previously removed person is simply INVITED, which is the whole of the way back. A bad address is never a raise and never a silent drop. A20 mints for addresses with no myClick account yet and queues the invitation email on the row (email_state = pending); no_account_yet is retired. Locks the organisation row so a concurrent admin cannot create a duplicate. Writes ONE audit row for the batch, carrying no address, because audit_log is not erasable.';

revoke execute on function public.invite_organisation_members_by_email(uuid, text[], public.organisation_role, timestamptz) from public, anon;
grant  execute on function public.invite_organisation_members_by_email(uuid, text[], public.organisation_role, timestamptz) to authenticated;
