-- public._organisation_flow_admits_publish
--
-- CANONICAL DEFINITION (ADR-0050). Edit in place; never via a migration.

-- ---------------------------------------------------------------------------
-- _organisation_flow_admits_publish(organisation) -> boolean
--
-- ADR-0042 §2.5's overflow behaviour, as a predicate. False ONLY when the pool
-- has been exhausted for longer than the grace window; true in every other case,
-- including a NULL organisation (a personal publisher, who has no organisation
-- pool to exhaust).
--
-- THE GRACE WINDOW IS SEVEN DAYS, and it is NOT written here. It comes from
-- _organisation_flow_grace_window(), which holds the only literal, because
-- get_organisation_flow_pool needs the same number twice — for the 'paused' state
-- and for grace_expires_at — and a copy in each place is how the enforcer and the
-- gauge come to disagree. Changing the window is a one-line edit in that helper
-- and nowhere else. The same seven days is stated in the slice 1 design §4.4, so
-- the documents cannot drift either.
--
-- IT FAILS OPEN, DELIBERATELY. The house rule is fail-closed, and that rule
-- governs SECURITY decisions — who may read or write what — every one of which
-- is unchanged by this function. This is an ALLOWANCE decision: no period row, no
-- exhaustion, or a live grace window all mean "publish". Refusing a school's
-- entire photo day because a counter row was missing would be a worse failure
-- than letting one photo through, and nothing about consent, membership or
-- encryption depends on the answer.
--
-- WHAT IT DOES NOT PAUSE: capture keeps working (it never touches the server),
-- already-published photos stay live and keep being delivered, and nothing on any
-- device is lost. Only a NEW publish is refused.
--
-- Internal: no client EXECUTE. publish_stream_blob is its only caller.
-- ---------------------------------------------------------------------------
create or replace function public._organisation_flow_admits_publish(p_organisation_id uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
    select not exists (
        select 1
          from public.organisation_flow_period p
         where p.organisation_id = p_organisation_id
           and p.period_start = date_trunc('month', now())::date
           and p.exhausted_at is not null
           and p.exhausted_at + public._organisation_flow_grace_window() <= now()
    );
$$;

comment on function public._organisation_flow_admits_publish(uuid) is
    'ADR-0042 §2.5 / ADR-0055 — false only once an organisation Flow pool has been exhausted for longer than the seven-day grace window. Capture and already-published photos are unaffected; only a NEW publish is refused. Fails open: this is an allowance decision, not a security one.';

revoke all on function public._organisation_flow_admits_publish(uuid) from public, anon, authenticated;
