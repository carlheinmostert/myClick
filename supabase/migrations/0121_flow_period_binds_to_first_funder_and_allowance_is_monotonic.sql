-- 0121_flow_period_binds_to_first_funder_and_allowance_is_monotonic.sql
--
-- COMMENT ONLY. No DDL, no data, no backfill. It corrects three comments that
-- became false in the same change, and it corrects nothing else.
--
-- WHY IT NEEDS AN ORDINAL AT ALL. Comments on columns and indexes have no canonical
-- file -- ADR-0050 homes function bodies, not object comments -- so a migration is
-- the only place a correction can land. The three being corrected were written in
-- 0113, 0119 and 0120, all of which are on the open PR where reviewers have already
-- read them, and editing a migration in place to fix its own prose drew a flag last
-- pass. 0120 set the precedent of correcting a comment with a NEW ordinal, and this
-- follows it rather than reopening the question.
--
-- WHAT CHANGED IN THE CODE, IN ONE PARAGRAPH. 0120 recorded that
-- flow_usage_period.organisation_id is written on INSERT only. That froze WHO FUNDS a
-- month but left HOW MUCH ALLOWANCE it had recomputed live from current seats, and a
-- frozen payer beside a moving allowance produced two money faults that shipped green:
--
--   ONE. A photographer who published even once BEFORE their seat was assigned froze
--   the stamp at NULL. _organisation_flow_reconcile_exhaustion fans out on that column
--   and is the only writer of exhausted_at, so the row was in no organisation's
--   fan-out: the school paid for the seat, funded nothing, read 0 on both the
--   dashboard and the member row, and could not pause them however much they
--   published. Measured at 801 GB spent showing as 0.
--
--   TWO. One byte delivered AFTER a seat was handed back re-billed the school. The row
--   kept the school's stamp while its bundle was recomputed from licences the person
--   no longer held, so the whole month became overflow against the prepaid pack.
--   Measured: a 500 GB pack fell to 350 GB from a single byte -- 150 GB the school had
--   already bought as a seat, charged a second time.
--
-- The two rules that replace it are one rule in two columns: WHAT A PERIOD RECORDS MAY
-- BE ADDED TO AND MAY NEVER BE TAKEN BACK. The first organisation to actually fund a
-- period owns it and nothing moves it afterwards; the allowance it carries may rise and
-- may never fall. A mid-month seat GAIN takes effect on the NEXT DELIVERY rather than on
-- the assignment -- _flow_debit's upsert is the only writer of either column and no seat
-- writer calls it -- and it binds the period only while that period is still
-- unattributed. A mid-month LOSS takes effect from the next period in both. ADR-0055
-- §2.3 carries the decision and its cost; supabase/schema/functions/_flow_debit.sql
-- carries the argument and the two measurements that bound each half.
--
-- ASSERTED, NOT ONLY DESCRIBED. supabase/tests/0113_per_photographer_flow.test.sql
-- case 12 fails if a NULL stamp cannot bind, case 13 fails if the allowance falls, and
-- case 14 fails if the floor is applied in _flow_debit but not in the reconcile, which
-- is the column's second writer. Case 11 still fails if a non-null stamp can move.
--
-- Replayable: `comment on` is idempotent by construction.

comment on column public.flow_usage_period.organisation_id is
    'ADR-0055 §2.3 (amended 2026-08-09, corrected 2026-08-12) — which organisation''s prepaid pack funds this '
    'account''s overflow for this period, or null while nobody does. THE FIRST ORGANISATION TO FUND A PERIOD OWNS '
    'IT. Written on insert, and on a later delivery only while the column is still NULL (coalesce in _flow_debit''s '
    'on-conflict branch). A non-null stamp is frozen forever and nothing can move it or return it to NULL: no '
    'delivery, seat change, revocation or transfer. Attribution is history in the same sense that '
    'commission_accrual rows are (ADR-0055 §2.5). Deriving it from the seat as it stands NOW refunded a school''s '
    'spent pack when a seat was handed back (one measurement put 101 GB back into a pack that had been spent, '
    'because _organisation_flow_pack_available sums the drawdown over ATTRIBUTED rows) and stranded the departing '
    'photographer, whose row fell out of every reconcile''s reach carrying an exhaustion stamp nothing could clear. '
    'FREEZING A NULL was the opposite fault and is why the coalesce is there: NULL is the absence of an answer, '
    'recorded before the question was asked, and a period frozen at NULL sits in no reconcile''s fan-out — measured '
    'at 801 GB spent while both the dashboard and the member row read 0, with no route to a pause, on a seat the '
    'school was paying for. The price of binding late is that bytes spent before the seat existed are on the same '
    'one row and become the school''s charge when it binds; the alternative is the per-delivery attribution ledger '
    'ADR-0042 §4 refuses. A late-bound row cannot jump the pack queue: the reconcile ranks by overflow_started_at '
    'nulls last, and only the reconcile writes that column. STORED because it cannot be recovered later: '
    'remove_organisation_member nulls assignee_id, transfer_licence moves seats, and public.licence keeps no '
    'history. ON DELETE RESTRICT, matching licence.organisation_id: an organisation is closed by state, never '
    'deleted, and cascading would destroy billing history. Left NULL on rows backfilled by 0113, where it '
    'genuinely cannot be reconstructed.';

comment on column public.flow_usage_period.bundled_gb is
    'ADR-0042 §2.2 / ADR-0055 §2.3 (corrected 2026-08-12) — THE MOST THIS ACCOUNT WAS ENTITLED TO DURING THIS '
    'PERIOD: 200 GB per applicable photographer licence they hold, raised whenever their current licences are '
    'worth more than the row already carries and NEVER LOWERED. It is a high-water mark, not a live figure. Both '
    'writers apply the floor — _flow_debit''s upsert and _organisation_flow_reconcile_exhaustion''s update, which '
    'are the only two writers there have ever been — because either one recomputing live undoes the rule for the '
    'other. A seat granted mid-month raises the allowance of the month in progress, which is what stops a '
    'photographer who legitimately gains a seat being metered against nothing; a seat handed back cannot reduce '
    'an allowance the period already recorded, which is what stops one byte after a revocation re-billing the '
    'whole month against the organisation''s prepaid pack. It moves only in the direction that gives the '
    'photographer more room, so nobody is ever paused by an allowance that moved beneath them (ADR-0042 §2.5). '
    'The cost, stated: an allowance granted stays granted for the rest of that calendar month, so a seat assigned '
    'on the 2nd and revoked on the 3rd still funds that person''s 200 GB for that month — and the floor is per '
    'ACCOUNT rather than per seat, so that cost repeats on every account one seat touches inside a month '
    '(measured: three holders, 600 GB funded off a seat worth 200). Stored rather than derived so the console '
    'prints the same allowance the reconcile measured against, and a closed period keeps a truthful record of '
    'what it was allowed at the time. The publish guard does NOT read this column: _flow_admits_publish keys '
    'only on exhausted_at, and reaches this number only through the reconcile that stamps it.';

comment on index public.licence_one_paid_seat_per_assignee_product is
    'docs/data-model.md §7.8 (founder decision 2026-08-09; illustration corrected 2026-08-12) - at most one PAID '
    'licence per (account, product). An account can never be ASSIGNED two photographer seats, nor two streaming '
    'seats, from any combination of Organisations. NOT one paid licence per account: an Organisation STREAMING '
    'seat alongside an Organisation photographer seat is two paid licences on one account and is what ADR-0055 '
    'section 2.4 protects on purpose. (The example this comment carried until 2026-08-12 was a self-funded '
    'Streaming subscription alongside an Organisation photographer seat. That is ONE licence plus an entitlement, '
    'not two licences: sync_stream_subscription writes public.subscription and public.stream_entitlement and never '
    'public.licence, and no path mints a personal paid streaming licence at all, since sync_subscription takes '
    'product at its column default of photographer and sync_organisation_subscription is the only minter that '
    'iterates both products. The carve-out is real; the illustration was not. The same wording is on main in '
    'docs/data-model.md section 7.8 and is owed the same correction.) NOT applicable to free_personal, which '
    'create_account mints for every account with assignee_id set to itself - drop the kind leg and every '
    'organisation photographer collides with their own signup trial. Keyed on assignee_id only: a personal '
    'subscription mints its unassigned seats under one owner, so folding owner_id in would refuse ordinary '
    'inventory. On the INDEX and not only in assign_licence, because a rule living in a function body is one a '
    'second write path walks around.';
