-- 0120_flow_attribution_is_written_on_insert_only.sql
--
-- COMMENT ONLY. No DDL, no data. It restates one column's rule on the column itself.
--
-- WHY IT NEEDS AN ORDINAL AT ALL. ADR-0055 §2.3 as amended 2026-08-09 makes
-- flow_usage_period.organisation_id write-once: it is stamped at the FIRST debit of a
-- period and no later delivery, seat change, revocation or transfer may rewrite it.
-- That rule is enforced in exactly one place — the shape of _flow_debit's upsert,
-- where organisation_id sits in the INSERT list and not in the DO UPDATE set — and
-- enforcement by the absence of a line is enforcement a future editor cannot see.
-- 0113 wrote this column's comment before the amendment existed, so a reader
-- inspecting the table is told what the column MEANS and nothing about the rule that
-- governs when it may be written. Comments on columns live in migrations; there is no
-- canonical file for them, so this is the only place the correction can land, and
-- 0113 is applied and must not be edited.
--
-- THE BEHAVIOUR IS ASSERTED, NOT ONLY DESCRIBED. supabase/tests/0113_per_photographer_flow.test.sql
-- case 11 debits under an organisation seat, revokes the seat, debits again, and fails
-- if the period row no longer names the original Organisation. Put organisation_id back
-- into the DO UPDATE set and that case goes red. This comment is the signpost; that
-- case is the guard.
--
-- Replayable: `comment on` is idempotent by construction.

comment on column public.flow_usage_period.organisation_id is
    'ADR-0055 §2.3 (amended 2026-08-09) — which organisation''s prepaid pack funds this account''s overflow for '
    'this period, or null for a personal publisher. WRITTEN ON INSERT ONLY. Attribution is settled at the FIRST '
    'debit of a period and is never recomputed: no later delivery, seat change, revocation or transfer may '
    'rewrite it, in the same sense that commission_accrual rows are history (ADR-0055 §2.5). Deriving it from the '
    'seat as it stands NOW — which is what shipped, as organisation_id = excluded.organisation_id in _flow_debit''s '
    'on-conflict branch — refunded a school''s spent pack when a seat was handed back (one measurement put 101 GB '
    'back into a pack that had been spent, because _organisation_flow_pack_available sums the drawdown over '
    'ATTRIBUTED rows) and stranded the departing photographer, whose row fell out of every reconcile''s reach '
    'carrying an exhaustion stamp nothing could clear. The accepted price of one accumulator per account per '
    'period is that a mid-month seat change takes effect from the NEXT period; the alternative is the per-delivery '
    'attribution ledger ADR-0042 §4 refuses. STORED because it cannot be recovered later: remove_organisation_member '
    'nulls assignee_id, transfer_licence moves seats, and public.licence keeps no history. (0113''s wording also '
    'cited _flow_pool_for_publisher''s created_at tie-break flipping on revoke-and-reissue; since 0119 an account '
    'holds at most one assigned paid photographer seat, so that tie-break no longer decides anything and is dropped '
    'from the reasons rather than left standing.) ON DELETE RESTRICT, matching '
    'licence.organisation_id: an organisation is closed by state, never deleted, and cascading would destroy '
    'billing history. Left NULL on rows backfilled by 0113, where it genuinely cannot be reconstructed.';
