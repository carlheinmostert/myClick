"""Unit tests for the migration-plan half of scripts/sql_functions.py.

WHY THESE EXIST AS UNIT TESTS

scripts/apply-migrations.sh is proven end to end against a real database, but the two decisions
that make it safe to run unattended are pure functions of two lists of strings: which files the
ledger is missing, and whether that missing set is a contiguous tail. Those deserve to be
provable without Docker, in milliseconds, on every PR -- particularly the contiguity gate,
whose whole job is to refuse a case that must never be reproduced against a live target just to
see the refusal fire.

The fixtures are shaped like the REAL staging ledger rather than like a tidy example: three
name forms (bare, full stem, full stem with a disagreeing ordinal), a duplicate bare name, and
ledger rows with no git file at all.
"""

from __future__ import annotations

import importlib.util
import unittest
from pathlib import Path

MODULE_PATH = Path(__file__).resolve().parents[1] / "scripts" / "sql_functions.py"
SPEC = importlib.util.spec_from_file_location("sql_functions", MODULE_PATH)
sql_functions = importlib.util.module_from_spec(SPEC)
assert SPEC.loader
SPEC.loader.exec_module(sql_functions)

migration_plan = sql_functions.migration_plan
pending_migrations = sql_functions.pending_migrations


class OrderIsFilenameByteOrder(unittest.TestCase):
    def test_order_matches_ls_sort_not_parsed_ordinal(self):
        # The applier's apply order is byte order over full filenames -- the same order
        # `ls -1 supabase/migrations/*.sql | sort` gives, which is what supabase-sql-tests.yml
        # replays with. Deliberately shuffled input.
        files = ["0113_b.sql", "0009_a.sql", "0065_stream.sql", "0065_revoke.sql"]
        _, ordered, _ = migration_plan(["x"], files)
        self.assertEqual(
            ordered,
            ["0009_a.sql", "0065_revoke.sql", "0065_stream.sql", "0113_b.sql"],
        )

    def test_duplicate_0065_pair_sorts_into_deployed_order(self):
        # Register decision 7: the pair is not renamed. Byte order already puts
        # revoke_capture (2026-07-04) before stream_notification_delivery (2026-07-05), so the
        # applier needs no special case -- and a "00655_" rename would INVERT it, because
        # '5' (0x35) sorts before '_' (0x5F).
        files = ["0065_stream_notification_delivery.sql", "0065_revoke_capture.sql"]
        _, ordered, _ = migration_plan([], files)
        self.assertEqual(
            ordered,
            ["0065_revoke_capture.sql", "0065_stream_notification_delivery.sql"],
        )

    def test_the_pair_is_told_apart_by_stem_not_by_number(self):
        # One of the two applied, the other not. Keying on the four digits would call both
        # applied (or both missing); keying on the stem gets it right.
        ledger = ["0065_revoke_capture"]
        files = ["0065_revoke_capture.sql", "0065_stream_notification_delivery.sql"]
        missing, _, gate = migration_plan(ledger, files)
        self.assertEqual(missing, ["0065_stream_notification_delivery.sql"])
        self.assertIsNone(gate)


class MatchesTheRealLedgerShape(unittest.TestCase):
    # 43 of staging's 120 rows carry the full stem; 77 are bare; fourteen carry an ordinal that
    # DISAGREES with git because ADR-0043 renumbered them. All three must match.
    LEDGER = [
        "enums_and_core_entities",                      # bare
        "premises",                                     # bare, and duplicated below
        "premises",                                     # the second 0008_premises row
        "0033_distribution_revocation_and_epoch",       # stem, ordinal disagrees with git
        "0112_organisation_member_contact_email",       # stem, ordinal agrees
        "key_distribution_conflict_fix",                # ledger row with NO git file
        "0042a_drop_old_rotate_group_key_overload",     # ledger row with NO git file
    ]
    FILES = [
        "0001_enums_and_core_entities.sql",
        "0003_premises.sql",
        "0008_premises.sql",
        "0040_distribution_revocation_and_epoch.sql",
        "0112_organisation_member_contact_email.sql",
    ]

    def test_all_three_name_forms_match(self):
        missing, _, gate = migration_plan(self.LEDGER, self.FILES)
        self.assertEqual(missing, [])
        self.assertIsNone(gate)

    def test_extra_ledger_rows_are_not_an_error(self):
        # The comparison is one-directional (git -> ledger). Eight rows on staging have no git
        # file at all -- companions ADR-0043 folded into their parents. Reversing the
        # comparison would fail the deploy on healthy history.
        missing, _, gate = migration_plan(self.LEDGER, self.FILES)
        self.assertEqual((missing, gate), ([], None))

    def test_duplicate_bare_name_is_a_multiset_not_a_set(self):
        # ONE `premises` row must not vouch for BOTH 0003_premises and 0008_premises. This is
        # the false all-clear the two-pass matcher exists to prevent, and the applier inherits
        # it: a set test here would silently skip a migration.
        ledger = [n for n in self.LEDGER if n != "premises"] + ["premises"]
        missing, _, _ = migration_plan(ledger, self.FILES)
        self.assertEqual(len(missing), 1)
        self.assertTrue(missing[0].endswith("_premises.sql"))


class TheHappyTail(unittest.TestCase):
    FILES = ["0001_a.sql", "0002_b.sql", "0003_c.sql", "0004_d.sql"]

    def test_nothing_missing_is_a_valid_empty_plan(self):
        # The idempotent case. An empty plan is a SUCCESS, not a refusal.
        missing, _, gate = migration_plan(["0001_a", "0002_b", "0003_c", "0004_d"], self.FILES)
        self.assertEqual(missing, [])
        self.assertIsNone(gate)

    def test_a_trailing_run_is_accepted_in_order(self):
        missing, _, gate = migration_plan(["0001_a", "0002_b"], self.FILES)
        self.assertEqual(missing, ["0003_c.sql", "0004_d.sql"])
        self.assertIsNone(gate)

    def test_an_entirely_empty_ledger_is_a_tail_too(self):
        # The gate passes trivially here, which is exactly why the EMPTY-LEDGER refusal in the
        # shell script has to be a refusal and not a warning -- it is the only thing standing
        # between a mislabelled connection string and a full-chain replay.
        missing, _, gate = migration_plan([], self.FILES)
        self.assertEqual(missing, self.FILES)
        self.assertIsNone(gate)


class TheContiguityGate(unittest.TestCase):
    FILES = ["0001_a.sql", "0002_b.sql", "0003_c.sql", "0004_d.sql"]

    def test_a_renamed_applied_migration_is_refused(self):
        # 0002_b was applied, then somebody renamed its descriptive part. Neither matcher pass
        # finds its row, so it reads as missing -- with two applied files after it. Re-applying
        # would replay whatever one-shot backfill it carried.
        missing, _, gate = migration_plan(["0001_a", "0002_OLDNAME", "0003_c", "0004_d"],
                                          self.FILES)
        self.assertEqual(missing, ["0002_b.sql"])
        self.assertIsNotNone(gate)
        self.assertEqual(gate["first_missing"], "0002_b.sql")
        self.assertEqual(gate["first_index"], 1)
        self.assertEqual(gate["applied_after_the_gap"], ["0003_c.sql", "0004_d.sql"])

    def test_a_later_migration_applied_out_of_band_is_refused(self):
        # A human applied 0004 ahead of 0003. Applying 0003 now would land them out of order,
        # which is the exact failure this whole pipeline is built to prevent.
        missing, _, gate = migration_plan(["0001_a", "0002_b", "0004_d"], self.FILES)
        self.assertEqual(missing, ["0003_c.sql"])
        self.assertIsNotNone(gate)
        self.assertEqual(gate["applied_after_the_gap"], ["0004_d.sql"])

    def test_the_gate_reports_the_position_a_human_needs(self):
        _, _, gate = migration_plan(["0002_b", "0003_c", "0004_d"], self.FILES)
        self.assertEqual(gate["first_missing"], "0001_a.sql")
        self.assertEqual(gate["first_index"], 0)
        self.assertEqual(gate["total"], 4)


class TheGateOnTheRealPendingSet(unittest.TestCase):
    def test_the_live_repo_state_is_a_clean_tail(self):
        # Not a fixture: the actual files in supabase/migrations/, against a ledger built from
        # every one of them except the last ten. This is the shape a deploy meets, and it must
        # pass the gate rather than merely be believed to.
        import os

        files = [f for f in os.listdir(sql_functions.MIGRATIONS) if f.endswith(".sql")]
        self.assertGreater(len(files), 100, "expected a real migrations directory")
        ordered = sorted(files)
        ledger = [f[:-4] for f in ordered[:-10]]
        missing, _, gate = migration_plan(ledger, files)
        self.assertIsNone(gate)
        self.assertEqual(missing, ordered[-10:])


if __name__ == "__main__":
    unittest.main()
