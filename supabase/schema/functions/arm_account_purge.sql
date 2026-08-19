-- public.arm_account_purge
--
-- CANONICAL DEFINITION (ADR-0050). Edit in place; never via a migration.
-- DDL for public.account_purge_control lives in supabase/migrations/0135_purge_closed_accounts.sql.

-- ---------------------------------------------------------------------------
-- arm_account_purge(confirmation, reason) -> when the arming expires
--
-- THE DELIBERATE ACT. public.purge_closed_accounts ships disarmed and irreversibly deletes
-- children's face data when it is not. Carl's decision (2026-08-18) was dry-run only, with
-- enabling it "a deliberate documented act that cannot happen by accident". This is that act,
-- and every part of its shape is that sentence:
--
--   DELIBERATE  -- an exact confirmation phrase, which cannot be arrived at by a typo, a
--                  default, a retry, or a `select * from` gone wrong.
--   DOCUMENTED  -- a written reason, required by CHECK on the table and copied onto the audit
--                  row of every account the armed run purges, so the reason is attached to the
--                  deletions it authorised and not only to the arming.
--   CANNOT HAPPEN BY ACCIDENT -- it EXPIRES after an hour, so an arming cannot outlive the
--                  sitting that threw it, and it is not sufficient on its own: the purge still
--                  refuses unless the caller ALSO passes p_execute => true.
--
-- It does not itself delete anything and it does not run the purge.
--
-- ---------------------------------------------------------------------------
-- READ THIS BEFORE YOU ARM IT: THERE IS NO RESTORE PATH
-- ---------------------------------------------------------------------------
-- PROTOCOL.md 9.5 justifies the 30-day window as allowing "recovery from an accidental or
-- coerced closure". The window exists; the recovery does not. Enumerated across the whole
-- repo: close_account() is the only writer of account.closed_at and it only ever sets it to
-- now(). NOTHING clears it -- no RPC, no admin function, no console surface, no client call.
-- The only way back today is a hand-written UPDATE by somebody with owner access to the
-- database, and that route is not written down anywhere and not tested.
--
-- Until this function is called, that costs nothing: the purge deletes nothing, so a mistaken
-- close is a locked-out account and nothing worse. The moment it IS called, the window becomes
-- the only thing between a mistaken or coerced close and the irreversible deletion of a child's
-- face data -- and coerced closure is not hypothetical for a child-safety product.
--
-- AND ONE PART OF A CLOSE CANNOT BE RESTORED AT ALL, even by an operator with full access.
-- close_account() also NULLs organisation_membership.contact_email (plus its provenance and
-- recorded_at) in the same transaction, immediately, by ADR-0057. That address is destroyed,
-- not hidden. Setting closed_at back to null returns the account and does not return the
-- address, so every Organisation that held a way to reach that person still cannot, until the
-- person supplies it again. Everything ELSE a close does is a live filter -- identity-key
-- publish and claim, licence assignment and transfer, person handover, guardian proposal,
-- stream-seat sponsorship, pubkey visibility, email visibility, Organisation roster reads --
-- and all of it comes back on its own when closed_at goes null.
--
-- So the precondition for calling this is not a formality: a documented, tested way to reverse
-- a close, and an honest statement of the one thing it cannot reverse. This function does not
-- test for one, because "does a restore function exist" is a weak predicate that a stub would
-- satisfy. The gate is that arming is a human act and this paragraph is what the human reads.
--
-- No client grant, on purpose. This is operator machinery reached from a SQL session as the
-- owner; there is no RPC surface, no console button, and no edge function that calls it.
-- ---------------------------------------------------------------------------
create or replace function public.arm_account_purge(
    p_confirmation text,
    p_reason       text
)
returns timestamptz
language plpgsql
security definer
set search_path = ''
as $$
declare
    -- Typed out in full by the operator, every time. Changing this string is a behaviour
    -- change and belongs in a reviewed diff, which is why it is a constant here rather than
    -- a row in the control table.
    c_phrase constant text := 'PURGE CLOSED ACCOUNTS PERMANENTLY';
    v_until  timestamptz;
begin
    if p_confirmation is distinct from c_phrase then
        raise exception
            'arm_account_purge: confirmation phrase does not match. Pass exactly % -- this arms an irreversible deletion of closed accounts and the children''s face data they guard.',
            quote_literal(c_phrase);
    end if;

    if p_reason is null or btrim(p_reason) = '' then
        raise exception
            'arm_account_purge: a written reason is required. It is copied onto the audit row of every account this arming purges.';
    end if;

    v_until := pg_catalog.now() + interval '1 hour';

    update public.account_purge_control c
       set armed_until  = v_until,
           armed_reason = btrim(p_reason),
           armed_by     = auth.uid(),
           armed_at     = pg_catalog.now()
     where c.id;

    if not found then
        raise exception
            'arm_account_purge: public.account_purge_control has no row. Migration 0135 seeds exactly one; refusing to arm a control that does not exist.';
    end if;

    perform public._audit_append(
        null,
        'account_purge.armed',
        'account_purge_control',
        null,
        pg_catalog.jsonb_build_object('armed_until', v_until, 'reason', btrim(p_reason)),
        'operator'::public.audit_audience);

    return v_until;
end;
$$;

comment on function public.arm_account_purge(text, text) is
    'The deliberate act that lets public.purge_closed_accounts delete anything. Demands the exact confirmation phrase and a written reason, arms for ONE HOUR, and audits the arming at operator audience. Arming alone still deletes nothing -- the purge also requires p_execute => true, and refuses loudly rather than downgrading if it is passed while disarmed. No client grant: operator machinery, reached from a SQL session as the owner.';

-- EXECUTE posture, replayed in migration order. Never widen these.
revoke all on function public.arm_account_purge(text, text) from public, anon, authenticated;
