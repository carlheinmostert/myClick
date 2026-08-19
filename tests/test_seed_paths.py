"""Unit tests for the [db.seed] sql_paths half of scripts/sql_functions.py.

WHY THESE EXIST

`supabase db reset` reads ONE list -- sql_paths in supabase/config.toml -- and the staging
deploy reads a different source entirely (the directory, via apply_order). When those two
disagree, `db reset` seeds only what is listed, exits 0, prints a success line, and hands the
developer a database missing functions. Nothing anywhere goes red. That is how the list got to
217 entries against 227 files on disk before anybody looked.

So the gate that closes it has to be a gate nobody can quietly walk past, and a gate is only
worth what its own tests are worth. Two things are proved here:

  the LOGIC          -- over hand-built fixtures, including the cases that are awkward to
                        reproduce in the repo (a duplicate entry, a disabled [db.seed], an
                        order that is wrong while the membership is right).
  the REPOSITORY     -- that the committed config.toml is, right now, exactly `apply-order`.
                        This is the regression test for the defect itself. It reads the real
                        files, so it fails the moment somebody adds a function and forgets.
"""

from __future__ import annotations

import importlib.util
import os
import tomllib
import unittest
from pathlib import Path

REPO = Path(__file__).resolve().parents[1]
MODULE_PATH = REPO / "scripts" / "sql_functions.py"
SPEC = importlib.util.spec_from_file_location("sql_functions", MODULE_PATH)
sql_functions = importlib.util.module_from_spec(SPEC)
assert SPEC.loader
SPEC.loader.exec_module(sql_functions)

seed_paths_expected = sql_functions.seed_paths_expected
seed_paths_actual = sql_functions.seed_paths_actual
seed_paths_report = sql_functions.seed_paths_report
rewrite_seed_paths = sql_functions.rewrite_seed_paths


# A config.toml in miniature: prose above, an unrelated table below. Both are there so the
# rewriter is proved to leave them alone -- the real file is mostly comments explaining why each
# function's verify_jwt is what it is, and losing those would be a worse bug than the drift.
FIXTURE = '''\
# a header comment that must survive
project_id = "myclick"

[functions.passkey-login-begin]
verify_jwt = false

# --- the seed list ---
[db.seed]
enabled = true
sql_paths = [
  "./schema/functions/a.sql",
  "./schema/functions/b.sql",
]

[some.other.table]
keep = "me"
'''


class TheRepositoryIsInStep(unittest.TestCase):
    """The regression test for the defect. Reads the real repo, not a fixture."""

    def setUp(self):
        self.text = (REPO / "supabase" / "config.toml").read_text(encoding="utf-8")
        self.enabled, self.actual = seed_paths_actual(self.text)
        self.expected = seed_paths_expected()

    def test_config_lists_exactly_the_files_on_disk_in_apply_order(self):
        self.assertEqual(seed_paths_report(self.expected, self.actual, self.enabled), [])

    def test_every_file_in_the_functions_directory_is_listed(self):
        on_disk = sorted(
            f for f in os.listdir(REPO / "supabase" / "schema" / "functions")
            if f.endswith(".sql")
        )
        listed = sorted(p.rsplit("/", 1)[-1] for p in self.actual)
        self.assertEqual(listed, on_disk)

    def test_seeding_is_enabled(self):
        # scripts/sql-test-rig.sh disables this for the duration of one `supabase start` and
        # restores it on exit. Committed disabled, `db reset` creates zero functions, silently.
        self.assertTrue(self.enabled)

    def test_expected_is_apply_order_with_only_the_prefix_swapped(self):
        self.assertEqual(
            self.expected,
            ["./" + p[len("supabase/"):] for p in sql_functions.apply_order()],
        )


class ParsingFailsLoud(unittest.TestCase):
    def test_missing_db_seed_block_raises_rather_than_reading_as_empty(self):
        # "No [db.seed]" is not "nothing to seed" -- it is `db reset` producing a database with
        # no functions at all. Defaulting to an empty list would report that as in step.
        with self.assertRaises(RuntimeError):
            seed_paths_actual('project_id = "myclick"\n')

    def test_db_seed_without_sql_paths_raises(self):
        with self.assertRaises(RuntimeError):
            seed_paths_actual("[db.seed]\nenabled = true\n")

    def test_reads_enabled_and_paths_in_order(self):
        enabled, paths = seed_paths_actual(FIXTURE)
        self.assertTrue(enabled)
        self.assertEqual(paths, ["./schema/functions/a.sql", "./schema/functions/b.sql"])

    def test_absent_enabled_reads_as_disabled_not_as_true(self):
        enabled, _ = seed_paths_actual('[db.seed]\nsql_paths = ["./x.sql"]\n')
        self.assertFalse(enabled)


class TheReport(unittest.TestCase):
    def test_identical_lists_are_silent(self):
        self.assertEqual(seed_paths_report(["a", "b"], ["a", "b"], True), [])

    def test_a_file_on_disk_that_is_not_listed_is_the_silent_case_and_is_named(self):
        problems = seed_paths_report(["a", "b"], ["a"], True)
        self.assertEqual(len(problems), 1)
        self.assertIn("ON DISK, NOT LISTED", problems[0])
        self.assertIn("b", problems[0])

    def test_a_listed_path_with_no_file_is_reported_separately(self):
        problems = seed_paths_report(["a"], ["a", "ghost"], True)
        self.assertEqual(len(problems), 1)
        self.assertIn("LISTED, NOT ON DISK", problems[0])
        self.assertIn("ghost", problems[0])

    def test_a_duplicate_entry_is_caught_even_though_the_sets_match(self):
        problems = seed_paths_report(["a", "b"], ["a", "b", "b"], True)
        self.assertEqual([p for p in problems if p.startswith("LISTED TWICE")],
                         ["LISTED TWICE  b"])

    def test_same_files_wrong_order_is_a_failure_not_a_tidiness_note(self):
        # is_admin listed after its `language sql` caller: the membership is perfect and
        # `db reset` still dies. A set comparison would pass this.
        problems = seed_paths_report(["is_admin", "caller"], ["caller", "is_admin"], True)
        self.assertEqual(len(problems), 1)
        self.assertIn("ORDER DIFFERS at entry 1", problems[0])

    def test_disabled_seeding_is_reported(self):
        problems = seed_paths_report(["a"], ["a"], False)
        self.assertEqual(len(problems), 1)
        self.assertIn("enabled is not true", problems[0])

    def test_disabled_seeding_does_not_mask_a_wrong_order(self):
        problems = seed_paths_report(["a", "b"], ["b", "a"], False)
        self.assertEqual(len(problems), 2)
        self.assertTrue(any("ORDER DIFFERS" in p for p in problems))

    def test_a_membership_gap_suppresses_the_order_complaint(self):
        # With an entry missing, every position after the gap is shifted, so an index into the
        # list would name a line that is not wrong. One true complaint beats two, one bogus.
        problems = seed_paths_report(["a", "b", "c"], ["a", "c"], True)
        self.assertEqual(len(problems), 1)
        self.assertIn("ON DISK, NOT LISTED", problems[0])


class TheRewriter(unittest.TestCase):
    def test_replaces_the_array_and_leaves_everything_else_byte_identical(self):
        out = rewrite_seed_paths(FIXTURE, ["./schema/functions/x.sql"])
        self.assertIn("# a header comment that must survive", out)
        self.assertIn("[functions.passkey-login-begin]", out)
        self.assertIn("# --- the seed list ---", out)
        self.assertIn('keep = "me"', out)
        self.assertNotIn("a.sql", out)

    def test_the_result_parses_back_to_exactly_what_was_asked_for(self):
        want = ["./schema/functions/x.sql", "./schema/functions/y.sql"]
        out = rewrite_seed_paths(FIXTURE, want)
        enabled, got = seed_paths_actual(out)
        self.assertTrue(enabled)
        self.assertEqual(got, want)

    def test_the_rest_of_the_document_survives_a_full_toml_round_trip(self):
        out = rewrite_seed_paths(FIXTURE, ["./schema/functions/x.sql"])
        cfg = tomllib.loads(out)
        self.assertEqual(cfg["project_id"], "myclick")
        self.assertIs(cfg["functions"]["passkey-login-begin"]["verify_jwt"], False)
        self.assertEqual(cfg["some"]["other"]["table"]["keep"], "me")

    def test_it_refuses_to_guess_when_there_is_no_array_to_replace(self):
        with self.assertRaises(RuntimeError):
            rewrite_seed_paths('project_id = "myclick"\n', ["./x.sql"])

    def test_rewriting_an_already_correct_file_is_a_no_op(self):
        _, paths = seed_paths_actual(FIXTURE)
        self.assertEqual(rewrite_seed_paths(FIXTURE, paths), FIXTURE)


if __name__ == "__main__":
    unittest.main()
