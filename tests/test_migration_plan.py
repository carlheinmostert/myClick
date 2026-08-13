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
    # 45 of staging's 120 rows carry an ordinal; 75 are bare; fourteen of the 45 carry an
    # ordinal that DISAGREES with git because ADR-0043 renumbered them. All three forms must
    # match. (Counted with the matcher's own RE_ORDINAL, which accepts the 0039a/0042a
    # letter-suffixed forms -- an earlier 43/77 here missed exactly those two, and the fixture
    # below deliberately includes one of them.)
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

    def test_declared_orphan_rows_are_not_an_error(self):
        # Eight rows on staging have no git file -- companions ADR-0043 folded into their
        # parents. They are DECLARED, so they are accounted for and the deploy proceeds.
        # Failing on them would fail every deploy on healthy history.
        missing, _, gate = migration_plan(self.LEDGER, self.FILES)
        self.assertEqual((missing, gate), ([], None))
        for row in ("key_distribution_conflict_fix",
                    "0042a_drop_old_rotate_group_key_overload"):
            self.assertIn(row, sql_functions.DECLARED_ORPHAN_LEDGER_ROWS)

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


class NoLedgerRowVouchesForAFileItWasNotDeclaredAgainst(unittest.TestCase):
    """The one failure mode that ships a GREEN deploy against a database missing a migration.

    While pass 2 was a RULE that stripped the ordinal off both sides, ANY ledger row pass 1
    could not place became a donor: it would vouch for a future file whose descriptive part
    happened to match it. The file is reported as already applied, the plan comes back empty,
    the applier prints "nothing to apply ... this is a SUCCESS" and exits 0, and the canonical
    functions land on a database that never got the migration.

    Nothing else catches it. The contiguity gate does not fire (an empty missing set IS a
    contiguous tail); the unaccounted-row refusal that should have caught the deletion is
    HEALED by the new file instead of by a human; and proof h1 calls this same matcher, so the
    proof agrees with the bug.

    Pass 2 is now DECLARED_LEDGER_ALIASES -- a written-down table -- so a row vouches only for
    the stem it was recorded against.
    """

    def test_a_deleted_migrations_row_does_not_absorb_a_new_file(self):
        # The general case, and the one that was live for 112 of staging's 120 rows: an applied
        # 0004_delta.sql is deleted from git and a genuinely new 0066_delta.sql is committed.
        # The row must NOT be handed to the new file -- and the deletion must still refuse.
        missing, _, gate = migration_plan(
            ["0001_a", "0004_delta"],
            ["0001_a.sql", "0066_delta.sql"])
        self.assertEqual(missing, ["0066_delta.sql"])
        self.assertIsNotNone(gate)
        self.assertEqual(gate["unaccounted"], ["0004_delta"])

    def test_a_renamed_migrations_row_does_not_absorb_its_own_renumbering(self):
        # Same shape, arrived at by rename rather than deletion: a bare-named row cannot be
        # claimed by any file that is not declared against it, however plausible the match.
        missing, _, gate = migration_plan(["0001_a", "widget"],
                                          ["0001_a.sql", "0123_widget.sql"])
        self.assertEqual(missing, ["0123_widget.sql"])
        self.assertEqual(gate["unaccounted"], ["widget"])

    def test_an_orphan_row_does_not_absorb_a_new_file_with_the_same_bare_name(self):
        for row in sorted(sql_functions.DECLARED_ORPHAN_LEDGER_ROWS):
            bare = sql_functions.RE_ORDINAL.sub("", row)
            new_file = "0123_{}.sql".format(bare)
            files = ["0001_a.sql", new_file]
            missing, _, gate = migration_plan(["0001_a", row], files)
            self.assertEqual(missing, [new_file],
                             "orphan {!r} silently absorbed {!r}".format(row, new_file))
            self.assertIsNone(gate)

    def test_an_exact_stem_match_still_wins_over_the_declaration(self):
        # Declaring a row must never make a real file look missing, so the declaration is
        # applied AFTER the exact pass, not before it.
        row = "0042a_drop_old_rotate_group_key_overload"
        missing, _, gate = migration_plan([row], [row + ".sql"])
        self.assertEqual(missing, [])
        self.assertIsNone(gate)

    def test_a_declared_alias_still_matches_its_renumbered_file(self):
        # Pass 2 must keep doing its real job: ADR-0043 renumbered 0033 -> 0040, and the row
        # says 0033 forever.
        missing, _, gate = migration_plan(
            ["0033_distribution_revocation_and_epoch"],
            ["0040_distribution_revocation_and_epoch.sql"])
        self.assertEqual(missing, [])
        self.assertIsNone(gate)

    def test_a_declared_alias_is_consumed_once_not_once_per_file(self):
        # 0003_premises and 0008_premises are BOTH declared against the row `premises`, and the
        # ledger genuinely carries two. One row must satisfy exactly one file.
        missing, _, _ = migration_plan(["premises"], ["0003_premises.sql", "0008_premises.sql"])
        self.assertEqual(missing, ["0008_premises.sql"])

    def test_every_declared_pair_is_a_renumbering_of_itself(self):
        # The table is data, and a typo in data is silent: pairing a stem with the WRONG row
        # would report one migration as applied and strand another. Every legitimate entry has
        # the same descriptive remainder on both sides.
        self.assertEqual(sql_functions.malformed_ledger_aliases(), [])


class TheDeclarationsResolveTheRealStagingLedger(unittest.TestCase):
    """The whole table, against the ledger it was written from.

    DECLARED_LEDGER_ALIASES and DECLARED_ORPHAN_LEDGER_ROWS are a record of one database's
    history, so the only honest test of them is that database's actual row names -- captured
    read-only on 2026-08-13, when the applier had not yet run against staging. Every row must
    be accounted for and every file except the pending tail must be matched. Drop an entry and
    this fails; that is the point.
    """

    LEDGER = (Path(__file__).resolve().parent / "fixtures"
              / "staging-ledger-2026-08-13.txt")

    def _names(self):
        return [n for n in self.LEDGER.read_text(encoding="utf-8").split("\n")
                if n.strip() and not n.startswith("#")]

    def test_the_snapshot_is_the_shape_the_deploy_meets(self):
        names = self._names()
        self.assertEqual(len(names), 120)

    def test_every_row_is_accounted_for_and_only_the_tail_is_pending(self):
        import os

        names = self._names()
        files = [f for f in os.listdir(sql_functions.MIGRATIONS) if f.endswith(".sql")]
        missing, unaccounted = sql_functions.match_ledger(names, files)
        self.assertEqual(unaccounted, [])
        # Whatever has landed in git since the snapshot is a contiguous tail of it, so the
        # count is asserted as a relationship rather than as a number that rots.
        self.assertEqual(missing, sorted(files)[len(sorted(files)) - len(missing):])
        _, _, gate = migration_plan(names, files)
        self.assertIsNone(gate)


class EveryLedgerRowMustBeAccountedFor(unittest.TestCase):
    """Position alone cannot catch a rename of the NEWEST migration.

    A healthy missing set is a contiguous tail. Rename the last file and the missing set is
    STILL a contiguous tail -- there is nothing after it to strand -- so the contiguity gate
    structurally cannot fire, and the renamed file re-applies, replaying whatever one-shot
    backfill it carries. The orphaned ledger row is the only evidence, so leftovers are
    counted and an undeclared one is a refusal.
    """

    FILES = ["0001_a.sql", "0002_b.sql", "0003_c.sql", "0004_d.sql"]

    def test_renaming_the_newest_migration_is_refused(self):
        ledger = ["0001_a", "0002_b", "0003_c", "0004_d"]
        files = ["0001_a.sql", "0002_b.sql", "0003_c.sql", "0004_d_v2.sql"]
        missing, _, gate = migration_plan(ledger, files)
        self.assertEqual(missing, ["0004_d_v2.sql"])
        self.assertIsNotNone(gate)
        self.assertEqual(gate["unaccounted"], ["0004_d"])
        # And specifically NOT via contiguity -- that gate cannot see this.
        self.assertNotIn("first_missing", gate)

    def test_renaming_a_middle_migration_trips_both_gates(self):
        missing, _, gate = migration_plan(["0001_a", "0002_OLDNAME", "0003_c", "0004_d"],
                                          self.FILES)
        self.assertEqual(missing, ["0002_b.sql"])
        self.assertEqual(gate["first_missing"], "0002_b.sql")
        self.assertEqual(gate["unaccounted"], ["0002_OLDNAME"])

    def test_deleting_an_applied_migration_is_refused(self):
        missing, _, gate = migration_plan(["0001_a", "0002_b", "0003_c", "0004_d"],
                                          ["0001_a.sql", "0002_b.sql", "0003_c.sql"])
        self.assertEqual(missing, [])
        self.assertEqual(gate["unaccounted"], ["0004_d"])

    def test_a_clean_steady_state_has_nothing_unaccounted(self):
        _, unaccounted = sql_functions.match_ledger(
            ["0001_a", "0002_b", "0003_c", "0004_d"], self.FILES)
        self.assertEqual(unaccounted, [])


class ANamelessLedgerRowIsRefusedNotDropped(unittest.TestCase):
    """The one malformation in the ledger that failed SILENTLY.

    match_ledger builds its pool with `if n:`, so a row whose `name` is NULL or '' is dropped
    before matching. Dropped means it can never be reported as UNACCOUNTED -- and unaccounted is
    the only gate that catches a migration whose file was renamed or deleted, because the
    contiguity gate structurally cannot see a rename of the newest file. So a nameless row
    belonging to the newest migration leaves that file reading as a clean contiguous tail: it
    re-applies, replaying whatever one-shot backfill it carries, with every gate passing and
    every proof agreeing.

    Nothing this pipeline writes can produce one, which is the reason to refuse rather than to
    tolerate: it can only mean the ledger was edited by hand or damaged.
    """

    def test_the_terminating_newline_is_not_a_row(self):
        # psql -t -A ends the last row with a newline. Counting that as a nameless row would
        # refuse every healthy run there has ever been.
        self.assertEqual(sql_functions.ledger_rows("0001_a\n0002_b\n"), ["0001_a", "0002_b"])
        self.assertEqual(sql_functions.blank_ledger_rows(["0001_a", "0002_b"]), [])

    def test_an_empty_result_set_is_no_rows_at_all(self):
        self.assertEqual(sql_functions.ledger_rows(""), [])

    def test_a_blank_line_between_rows_is_a_nameless_row(self):
        rows = sql_functions.ledger_rows("0001_a\n\n0003_c\n")
        self.assertEqual(rows, ["0001_a", "", "0003_c"])
        self.assertEqual(sql_functions.blank_ledger_rows(rows), [2])

    def test_a_nameless_last_row_is_a_row_too(self):
        # The dangerous position: this is where the newest migration's row lives.
        rows = sql_functions.ledger_rows("0001_a\n0002_b\n\n")
        self.assertEqual(sql_functions.blank_ledger_rows(rows), [3])

    def test_whitespace_is_not_a_name(self):
        rows = sql_functions.ledger_rows("0001_a\n   \n")
        self.assertEqual(sql_functions.blank_ledger_rows(rows), [2])

    def test_the_plan_command_refuses_on_one(self):
        # Exit 2, the same as the other two gates: a ledger a human has to look at, not a
        # connection that failed. Written through the real command entry point, because the
        # bug was in how the file was READ and a test of the matcher alone would miss it.
        #
        # THE MESSAGE IS ASSERTED, NOT ONLY THE EXIT CODE, and that is not belt and braces.
        # This fixture's other rows do not match the real migrations directory either, so with
        # the refusal deleted the command still returns 2 -- via the unaccounted-row gate, for
        # a reason that has nothing to do with the nameless row. Mutation-tested: asserting the
        # code alone left this test GREEN against the bug it exists for.
        import contextlib
        import io
        import tempfile

        with tempfile.NamedTemporaryFile("w", suffix=".txt", delete=False) as fh:
            fh.write("0001_a\n\n0003_c\n")
            path = fh.name

        err = io.StringIO()
        with contextlib.redirect_stderr(err):
            rc = sql_functions.migration_plan_cmd(path)
        self.assertEqual(rc, 2)
        self.assertIn("have an EMPTY name", err.getvalue())
        self.assertIn("row 2 in version order", err.getvalue())

        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            rc = sql_functions.pending_migrations_cmd(path)
        self.assertEqual(rc, 1)
        self.assertIn("have an EMPTY name", out.getvalue())


class MigrationsAreSafeAsOneTransaction(unittest.TestCase):
    """apply-migrations.sh runs each file with `psql -1`. Its whole failure contract depends
    on that, and psql cannot enforce it: an inner `commit;` ends the transaction with no error
    at all, so the file half-applies, is not recorded, and the next run wedges replaying it."""

    def _lint(self, files):
        import tempfile
        d = tempfile.mkdtemp()
        for name, body in files.items():
            with open(Path(d) / name, "w", encoding="utf-8") as fh:
                fh.write(body)
        saved, sql_functions.MIGRATIONS = sql_functions.MIGRATIONS, d
        try:
            return sql_functions.lint_migrations()
        finally:
            sql_functions.MIGRATIONS = saved

    def test_the_repo_is_clean(self):
        self.assertEqual(sql_functions.lint_migrations(), [])

    def test_it_catches_what_would_break_the_guarantee(self):
        for name, body in {
            "0901_commit.sql": "create table t(id int);\ncommit;\ninsert into t values (1);\n",
            "0902_begin.sql": "begin;\ncreate table t(id int);\n",
            "0903_index.sql": "create index concurrently i on public.t (id);\n",
            "0904_vacuum.sql": "vacuum analyze public.t;\n",
            "0905_meta.sql": "\\set ON_ERROR_STOP off\n",
            # ABORT is the standard's synonym for ROLLBACK and Postgres accepts it. It was NOT
            # matched, and it is the worst member of this family: the DDL above it is thrown
            # away, the ledger INSERT at the end of the bundle then commits on its own, and the
            # file is recorded as applied while none of it landed -- permanently, because the
            # next run sees the row. All three of the applier's proofs pass through it, because
            # they interrogate the ledger and not the schema.
            "0908_abort.sql": "create table t(id int);\nabort;\n",
            # REINDEX DATABASE / SYSTEM cannot run inside a transaction block either, and only
            # the CONCURRENTLY form was matched.
            "0909_reindex_db.sql": "reindex database postgres;\n",
            "0910_reindex_sys.sql": "reindex system postgres;\n",
        }.items():
            self.assertEqual(len(self._lint({name: body})), 1, name)

    def test_it_does_not_fire_on_the_transaction_safe_reindex(self):
        # REINDEX TABLE is transaction-safe. Reporting it would be a false positive on a
        # statement a migration may legitimately carry.
        self.assertEqual(self._lint({"0911_reindex_table.sql": "reindex table public.t;\n"}), [])

    def test_it_does_not_fire_on_prose_or_on_plpgsql(self):
        # 0060's header is a paragraph recommending CREATE INDEX CONCURRENTLY, and every
        # function-creating migration has begin/end inside a dollar-quoted body. A lint that
        # reported those would be switched off within a week.
        self.assertEqual(self._lint({
            "0906_prose.sql":
                "-- consider CREATE INDEX CONCURRENTLY (outside a txn); do not begin; here\n"
                "create index if not exists i on public.t (id);\n",
            "0907_body.sql":
                "create or replace function f() returns void language plpgsql as $$\n"
                "begin\n  perform 1;\nend $$;\n",
        }), [])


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
