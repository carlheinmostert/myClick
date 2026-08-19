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
