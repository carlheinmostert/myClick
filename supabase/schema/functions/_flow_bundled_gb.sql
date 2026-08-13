-- public._flow_bundled_gb
--
-- CANONICAL DEFINITION (ADR-0050). Edit in place; never via a migration.

-- ---------------------------------------------------------------------------
-- _flow_bundled_gb(account, period_start) -> gigabytes
--
-- THE DENOMINATOR. It is a ONE-LINE WRAPPER over _flow_bundle_grant, which owns the
-- whole ladder and the argument for it. This function exists because most callers
-- want only the number, and because keeping the shape of every existing call site
-- means the change of 2026-08-12 is a re-route rather than a rebuild.
--
-- WHOSE 200 GB IS IT? THE LICENCE'S, AND IT IS SPENT ON WHOEVER HOLDS IT (founder
-- decision 2026-08-12, the second correction of that day; ADR-0055 §2.3). This
-- paragraph used to read "IT BELONGS TO A PERSON: 200 GB per applicable photographer
-- licence held by this account", and that was the fault: it made the 200 GB a
-- property of every PERSON a seat passed through inside a month, so one seat handed
-- round three photographers funded 600 GB. What is metered against a person is still
-- their own and no colleague can spend it -- ADR-0055 §2.3's 2026-08-09 amendment is
-- untouched, and _organisation_flow_bundled_gb, which returned assigned-seats x 200
-- as ONE organisation allowance, stays abolished. What changed is only WHERE THE
-- MONEY COMES FROM: a licence has 200 GB for a calendar month and no more, so this
-- answers a licence's REMAINING share rather than a flat 200.
--
-- IT NOW TAKES A PERIOD, because a remaining share is only meaningful within one
-- calendar month. It has exactly ONE caller -- list_organisation_member_rows, which
-- passes the current month, the only period its Flow columns describe. (The other two
-- readers of the ladder, _flow_debit and _organisation_flow_reconcile_exhaustion, call
-- _flow_bundle_grant directly, because they want the funding licence as well as the
-- number.) The period is a parameter rather than date_trunc('month', now()) inside the
-- body so nothing that reconciles a CLOSED period can silently read this month's
-- remainder.
--
-- IT IS A MAXIMUM OVER THE ARMS, NOT A PRECEDENCE LADDER AND NOT A SUM. The ladder
-- ("a paid seat wins outright, else the trial") existed to stop trial + seat summing
-- to 400 GB for every organisation photographer, since create_account mints a
-- free_personal photographer licence for every account at signup. A maximum keeps
-- that bound exactly -- it still cannot exceed 200 -- while fixing what the ladder
-- got wrong under the seat rule: a spent seat must never leave somebody worse off
-- than no seat at all. And the owner arm, which used to SUM over owned-and-unassigned
-- paid licences, is capped at one for the reasons _flow_bundle_grant's header sets
-- out. See that file; the argument is not repeated here.
--
-- Internal: no client EXECUTE. The console reaches this figure through
-- list_organisation_member_rows, which is admin-gated.
-- ---------------------------------------------------------------------------
create or replace function public._flow_bundled_gb(p_account uuid, p_period_start date)
returns numeric
language sql
stable
security definer
set search_path = ''
as $$
    select g.bundled_gb from public._flow_bundle_grant(p_account, p_period_start) g;
$$;

comment on function public._flow_bundled_gb(uuid, date) is
    'ADR-0042 §2.2 / ADR-0055 §2.3 (amended 2026-08-09, corrected 2026-08-12 twice) — one account''s Flow bundle for one calendar month: the largest REMAINING share of any photographer licence applicable to them, where a licence''s remaining share is 200 GB less what it has already granted to OTHER accounts that month. A one-line wrapper over _flow_bundle_grant, which owns the ladder and the argument. THE 200 GB BELONGS TO THE LICENCE AND IS SPENT ON WHOEVER HOLDS IT: a seat funds 200 GB per month in total however many people hold it, so reassigning it mid-month hands the new holder the remainder rather than a fresh allowance. What a person has been granted is still theirs and no colleague can spend it. A MAXIMUM over the arms rather than a precedence ladder or a sum — every account is minted a free_personal photographer licence at signup, so a plain row count gave every organisation photographer 400 GB, and a strict ladder would have dropped somebody handed a spent seat below what no seat at all would give them. Replaces _organisation_flow_bundled_gb, which returned one allowance for a whole organisation. The denominator the warnings, the grace window and the publishing pause are computed against. Internal: granted to nobody.';

revoke all on function public._flow_bundled_gb(uuid, date) from public, anon, authenticated;
