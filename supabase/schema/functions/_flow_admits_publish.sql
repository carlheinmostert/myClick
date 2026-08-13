-- public._flow_admits_publish
--
-- CANONICAL DEFINITION (ADR-0050). Edit in place; never via a migration.

-- ---------------------------------------------------------------------------
-- _flow_admits_publish(account) -> boolean
--
-- ADR-0042 §2.5's overflow behaviour, as a predicate, and NOW PER PHOTOGRAPHER.
-- False ONLY when THIS ACCOUNT has been exhausted for longer than the grace window;
-- true in every other case. It replaces _organisation_flow_admits_publish, which
-- took an organisation and paused everybody in it — the exact property ADR-0055
-- §2.3's amendment reverses. One teacher running out no longer stops a colleague
-- publishing, because the row this reads is the colleague's own.
--
-- THE GRACE WINDOW IS SEVEN DAYS, and it is NOT written here. It comes from
-- _organisation_flow_grace_window(), which holds the only literal, because the
-- console needs the same number to say 'grace' rather than 'paused' and to compute
-- the date grace ends. A copy in each place is how the enforcer and the screen come
-- to disagree.
--
-- IT FAILS OPEN, DELIBERATELY, and the original's reasoning transfers wholesale.
-- The house rule is fail-closed, and that rule governs SECURITY decisions — who may
-- read or write what — every one of which is unchanged here. This is an ALLOWANCE
-- decision: no period row, no exhaustion stamp, or a live grace window all mean
-- "publish". Refusing a school's entire photo day because a counter row was missing
-- would be a worse failure than letting one photo through, and nothing about
-- consent, membership or encryption depends on the answer.
--
-- WHAT IT DOES NOT PAUSE: capture keeps working (it never touches the server),
-- already-published photos stay live and keep being delivered, and nothing on any
-- device is lost. Only a NEW publish is refused.
--
-- A PERSONAL PUBLISHER IS NEVER PAUSED, AND THAT NEEDS NO SPECIAL CASE HERE. The
-- amendment's scope is the ORGANISATION case, so _organisation_flow_reconcile_exhaustion
-- stamps exhausted_at only on organisation-attributed rows; a personal row therefore
-- never carries the stamp and this predicate is true for it by construction.
-- Switching the personal pause on later is one predicate in the reconcile plus a
-- founder decision, and nothing in this function moves.
--
-- Internal: no client EXECUTE. publish_stream_blob is its only caller.
-- ---------------------------------------------------------------------------
create or replace function public._flow_admits_publish(p_account uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
    select not exists (
        select 1
          from public.flow_usage_period f
         where f.account_id   = p_account
           and f.period_start = date_trunc('month', now())::date
           and f.exhausted_at is not null
           and f.exhausted_at + public._organisation_flow_grace_window() <= now()
    );
$$;

comment on function public._flow_admits_publish(uuid) is
    'ADR-0042 §2.5 / ADR-0055 §2.3 (amended 2026-08-09) — false only once THIS PHOTOGRAPHER has been over their own allowance for longer than the seven-day grace window. Replaces _organisation_flow_admits_publish, which paused a whole organisation: a colleague publishing alongside an exhausted photographer is unaffected. Capture and already-published photos are untouched; only a NEW publish is refused. Fails open: this is an allowance decision, not a security one.';

revoke all on function public._flow_admits_publish(uuid) from public, anon, authenticated;
