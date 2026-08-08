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
-- REMOVAL IS TERMINAL (founder decision, 2026-07-27). A removed account is
-- refused on ANY token, however fresh — there is no timestamp comparison here
-- and there must never be one. join_click says the same thing in one line: "an
-- admin-removed ('removed') member stays removed (cannot self-rejoin)". The only
-- way back is reinstate_organisation_member, which is a named admin act.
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
-- THE ADDRESS IS RECORDED HERE, AND THIS IS WHERE INVITE-BY-EMAIL LANDS
-- (ADR-0057, register §6.1). Today every join is by BEARER CODE: the invitation
-- names nobody, the address never enters the transaction, so what is recorded is a
-- SNAPSHOT — what the account held at the instant the Organisation recorded it.
-- An honest, weaker fact, and the enum says so.
--
-- When the addressed invitation ships, the only change is the two `case`
-- expressions at the BIND: when the invitation carries an addressee and the caller
-- proved control of it, write that address with provenance 'confirmed'; otherwise
-- fall through to exactly what is written today, because the unaddressed COHORT
-- LINK REMAINS for the forwarding case. No migration, no second column, no
-- backfill. Do not add a parallel write path.
--
-- AND THE ACTIVE-MEMBER SHORT-CIRCUIT ABOVE IS WHY THE EXISTING SEVEN NEEDED A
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
    -- note above: this is what makes the no-op and the terminal refusal both
    -- independent of whether the token happens to still be live.
    select m.state into v_prior_state
      from public.organisation_membership m
     where m.organisation_id = v_invitation.organisation_id
       and m.account_id = v_account;

    if v_prior_state = 'active' then
        return v_invitation.organisation_id;   -- already in: no-op, no redemption
    end if;

    if v_prior_state = 'removed' then
        raise exception 'accept_organisation_invitation: this account was removed from % and cannot rejoin on any invitation; an admin must reinstate it',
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

    -- ADR-0057 — resolved once, AFTER every liveness guard, so a refused accept
    -- reads no address at all. NULL for an unconfirmed address; the member joins
    -- with no address and still lists (exclude the value, not the member).
    v_contact := public._organisation_contact_email(v_account);

    -- THE BIND. Reached only when there is no membership row at all: 'active'
    -- returned above and 'removed' raised above, and those are the only two enum
    -- values. So this is always a fresh join taking the offered role, and an
    -- existing member's role can never be rewritten by presenting a token.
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
         case when v_contact is null then null
              else 'snapshot'::public.organisation_contact_provenance end,
         case when v_contact is null then null else now() end)
    on conflict (organisation_id, account_id) do nothing
    returning (xmax = 0) into v_inserted;

    -- used_count means "distinct accounts that ever joined on this token", not
    -- "attempts": a no-op re-accept, a refused rejoin and a lost concurrent race
    -- all count nothing.
    if coalesce(v_inserted, false) then
        update public.organisation_invitation
           set used_count = used_count + 1
         where id = v_invitation.id;

        -- The payload deliberately does NOT carry the address. audit_log is not
        -- erasable through any RPC, so a copy there would outlive every erasure
        -- ADR-0057 promises.
        perform public._audit_append(
            null, 'organisation.member_joined', 'organisation', v_invitation.organisation_id,
            jsonb_build_object('account_id', v_account, 'role', v_invitation.role)
        );
    end if;

    return v_invitation.organisation_id;
end;
$$;

comment on function public.accept_organisation_invitation(text) is
    'ADR-0055 — redeems an organisation invitation token and returns the organisation id. The ONLY place an invitee is bound: the membership is minted here from auth.uid() at accept time, so somebody with no account when the link was sent can register first. REMOVAL IS TERMINAL: a removed account is refused on any token, however fresh, and only reinstate_organisation_member can bring it back. Idempotent — an already-active member short-circuits before the liveness guards and counts no redemption. The redemption itself is serialised on the invitation row (FOR UPDATE, taken after that short-circuit), so single-use really is single-use under concurrency.';

revoke execute on function public.accept_organisation_invitation(text) from public, anon;
grant execute on function public.accept_organisation_invitation(text)  to authenticated;
