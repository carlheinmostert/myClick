-- 0060_optin_recognised_count_covering_index.sql
--
-- HUB-LOAD PERF (MED-3, supports ADR-0027 #2 / migration 0059) — make the two per-Click
-- recognition counts on list_my_clicks() index-only, so the My Clicks hub load stops doing a
-- heap fetch per approved opt-in.
--
-- THE COST 0059 INTRODUCED. list_my_clicks() now returns, for EVERY Click the caller is in:
--   * recognised_total (M) = count(distinct o.person_id) from optin o
--                            where o.click_id = c.id and o.state = 'approved'
--   * my_recognised   (N) = the same DISTINCT-person count, joined to guardianship on
--                            o.person_id for the caller's own people.
-- Both are evaluated once per returned Click row, on every hub open. The existing partial index
--   optin_roster_idx on optin (click_id) where (state = 'approved')   -- from 0001
-- locates the approved rows for a click_id cheaply, BUT it indexes only click_id — so reading
-- each row's person_id to compute count(DISTINCT person_id) still requires a HEAP fetch per
-- approved opt-in. For a school Click with hundreds of approved children, that is hundreds of
-- heap visits per hub load, multiplied by the caller's Click count.
--
-- THE FIX — a COVERING partial index that carries person_id alongside click_id, scoped to the
-- approved rows the counts read:
--
--   create index if not exists optin_recognised_count_idx
--       on public.optin (click_id, person_id)
--       where (state = 'approved');
--
-- With person_id IN the index (and the WHERE state='approved' predicate baked in), both
-- count(distinct person_id) subqueries can be served INDEX-ONLY for the approved population of a
-- click_id — no heap fetch to read person_id. It also serves my_recognised: the click_id+approved
-- lookup is index-only, and person_id is right there for the join to guardianship (which is already
-- well-indexed by guardianship_account_person_unique on (account_id, person_id) and
-- guardianship_person_idx on (person_id)).
--
-- WHY a NEW covering index rather than dropping optin_roster_idx: optin_roster_idx (click_id-only,
-- partial-approved) still serves the bare roster-membership lookups elsewhere; this index is the
-- count-covering superset. Leaving both is the safe, additive choice — Postgres picks the covering
-- one for the distinct-person counts. (A future cleanup could retire optin_roster_idx if no plan
-- still prefers it, but that is a separate, non-additive change and out of scope here.)
--
-- IDEMPOTENT + ADDITIVE: `create index if not exists` only — no table/enum/function change, no DML,
-- no DROP. Safe to run on a DB that already has it (no-op). Re-running 0059 is unaffected.
--
-- NUMBERING: next free after 0059_list_my_clicks_recognised_counts.sql.
--
-- !!! NOT APPLIED TO ANY DATABASE BY THIS CHANGE. !!! Per the repo's Supabase workflow (apply to
-- STAGING first via MCP/CLI, then promote to prod under the staging->main gate), this file is
-- committed as the source-of-truth migration ONLY. It has deliberately NOT been run against
-- staging or prod here. Whoever lands the staging apply should consider CREATE INDEX CONCURRENTLY
-- (outside a txn) if the optin table is large enough that a brief write-lock matters; the plain
-- form below is correct for an empty/small table and for the migration record.

create index if not exists optin_recognised_count_idx
    on public.optin (click_id, person_id)
    where (state = 'approved');

comment on index public.optin_recognised_count_idx is
    'MED-3 / supports migration 0059 (ADR-0027 #2): covering partial index on (click_id, person_id) for state = ''approved'', so list_my_clicks()''s per-Click count(distinct person_id) recognition counts (recognised_total M, my_recognised N) are index-only instead of heap-fetching person_id per approved opt-in on every hub load. Additive superset of optin_roster_idx (click_id-only).';
