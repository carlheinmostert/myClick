"""Unit tests for scripts/waveboard.py.

The helper is a single stdlib-only file invoked as
`python3 <(git show origin/main:scripts/waveboard.py)`, so it cannot import a
sibling module and cannot be imported as a package. It is loaded here by path.

Everything tested here is a PURE function over plain dicts with git facts
injected. Nothing in this file touches git, the network, or the real board.
"""

import copy
import importlib.util
import unittest
from pathlib import Path

HELPER = Path(__file__).resolve().parents[1] / "waveboard.py"
_spec = importlib.util.spec_from_file_location("waveboard", HELPER)
wb = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(wb)


class RowMembersTest(unittest.TestCase):
    def test_legacy_row_synthesises_an_implicit_head(self):
        row = {
            "label": "A",
            "featureBranch": "feat/thing",
            "mergeTarget": "integ/wave",
        }
        self.assertEqual(
            wb.row_members(row),
            [
                {
                    "branch": "feat/thing",
                    "role": "head",
                    "mergeTarget": "integ/wave",
                    "status": "open",
                }
            ],
        )

    def test_legacy_row_falls_back_to_the_wave_integration_branch(self):
        row = {"label": "A", "featureBranch": "feat/thing"}
        wave = {"id": "w", "integrationBranch": "integ/wave"}
        self.assertEqual(wb.row_members(row, wave)[0]["mergeTarget"], "integ/wave")

    def test_stored_members_are_returned_as_they_are(self):
        members = [
            {"branch": "feat/head", "role": "head",
             "mergeTarget": "integ/wave", "status": "open"},
            {"branch": "feat/child", "role": "spawn",
             "mergeTarget": "feat/head", "status": "open"},
        ]
        row = {"label": "A", "featureBranch": "feat/head", "branches": members}
        self.assertEqual(wb.row_members(row), members)

    def test_a_row_with_no_branch_at_all_has_no_members(self):
        # Row S on the live board really does carry featureBranch: null.
        self.assertEqual(wb.row_members({"label": "S", "featureBranch": None}), [])

    def test_reading_members_never_mutates_the_row(self):
        # row_members synthesises the implicit head for a legacy row (one
        # written before branches[] existed) without writing it back onto
        # `row`. That purity is what keeps the schema change additive over
        # the 39 rows already on the live board: if this function ever
        # started stamping a "branches" key onto what it reads, every one
        # of those rows would be silently rewritten the next time something
        # merely looked at it. A shallow copy would not catch a mutation of
        # a nested dict/list (both copies would share the same nested
        # objects), so snapshot with copy.deepcopy and compare afterwards.
        row = {
            "label": "A",
            "featureBranch": "feat/thing",
            "mergeTarget": "integ/wave",
            "notes": "",
            "tests": [{"id": "A1", "text": "some test", "status": "Pass"}],
            "prs": [572],
        }
        snapshot = copy.deepcopy(row)
        wb.row_members(row)
        self.assertEqual(row, snapshot)


def _board(rows):
    return {
        "meta": {},
        "waves": [{"id": "w", "integrationBranch": "integ/wave", "rows": rows}],
    }


class FindRowTest(unittest.TestCase):
    def setUp(self):
        self.spawned = {
            "label": "U",
            "featureBranch": "feat/head",
            "branches": [
                {"branch": "feat/head", "role": "head",
                 "mergeTarget": "integ/wave", "status": "open"},
                {"branch": "feat/child", "role": "spawn",
                 "mergeTarget": "feat/head", "status": "open"},
            ],
        }
        self.legacy = {"label": "A", "featureBranch": "feat/legacy"}
        self.board = _board([self.spawned, self.legacy])

    def test_a_spawned_branch_finds_its_row(self):
        _, row = wb.find_row(self.board, branch="feat/child")
        self.assertIsNotNone(row)
        self.assertEqual(row["label"], "U")

    def test_the_head_still_finds_its_row(self):
        _, row = wb.find_row(self.board, branch="feat/head")
        self.assertEqual(row["label"], "U")

    def test_a_legacy_row_is_still_found_by_its_feature_branch(self):
        _, row = wb.find_row(self.board, branch="feat/legacy")
        self.assertEqual(row["label"], "A")

    def test_lookup_by_label_is_unchanged(self):
        _, row = wb.find_row(self.board, label="A")
        self.assertEqual(row["label"], "A")

    def test_an_unknown_branch_finds_nothing(self):
        wave, row = wb.find_row(self.board, branch="feat/nope")
        self.assertIsNone(wave)
        self.assertIsNone(row)

    def test_the_wave_is_returned_alongside_the_row(self):
        wave, _ = wb.find_row(self.board, branch="feat/child")
        self.assertEqual(wave["id"], "w")


class AddMemberTest(unittest.TestCase):
    def setUp(self):
        self.wave = {"id": "w", "integrationBranch": "integ/wave"}
        self.row = {"label": "U", "featureBranch": "feat/head",
                    "mergeTarget": "integ/wave"}

    def test_a_spawn_defaults_to_merging_into_the_head(self):
        wb.add_member(self.row, self.wave, branch="feat/child")
        child = self.row["branches"][1]
        self.assertEqual(child["branch"], "feat/child")
        self.assertEqual(child["role"], "spawn")
        self.assertEqual(child["mergeTarget"], "feat/head")
        self.assertEqual(child["status"], "open")

    def test_adding_a_member_materialises_the_implicit_head(self):
        wb.add_member(self.row, self.wave, branch="feat/child")
        self.assertEqual(self.row["branches"][0]["branch"], "feat/head")
        self.assertEqual(self.row["branches"][0]["role"], "head")

    def test_a_probe_has_no_merge_target(self):
        wb.add_member(self.row, self.wave, branch="spike/x", role="probe")
        self.assertIsNone(self.row["branches"][1]["mergeTarget"])

    def test_an_explicit_merge_target_wins(self):
        wb.add_member(self.row, self.wave, branch="feat/child",
                      merge_target="integ/wave")
        self.assertEqual(self.row["branches"][1]["mergeTarget"], "integ/wave")

    def test_the_stack_id_is_recorded_when_given(self):
        wb.add_member(self.row, self.wave, branch="feat/child", stack_id="U7")
        self.assertEqual(self.row["branches"][1]["stackId"], "U7")

    def test_re_adding_the_same_branch_updates_rather_than_duplicates(self):
        wb.add_member(self.row, self.wave, branch="feat/child")
        wb.add_member(self.row, self.wave, branch="feat/child", stack_id="U9")
        self.assertEqual(len(self.row["branches"]), 2)
        self.assertEqual(self.row["branches"][1]["stackId"], "U9")

    def test_a_second_head_is_refused(self):
        with self.assertRaises(wb.WaveboardError):
            wb.add_member(self.row, self.wave, branch="feat/other", role="head")

    def test_an_unknown_role_is_refused(self):
        with self.assertRaises(wb.WaveboardError):
            wb.add_member(self.row, self.wave, branch="feat/child", role="banana")

    def test_adding_a_non_probe_to_a_headless_row_is_refused(self):
        # Row S on the live board really does carry featureBranch: null.
        # Silently writing mergeTarget: None here would read exactly like a
        # probe — fail loud instead (Finding 2).
        row = {"label": "S", "featureBranch": None}
        with self.assertRaises(wb.WaveboardError):
            wb.add_member(row, self.wave, branch="feat/new")

    def test_adding_a_probe_to_a_headless_row_still_works(self):
        # A probe merges nowhere, so it needs no head to default to.
        row = {"label": "S", "featureBranch": None}
        wb.add_member(row, self.wave, branch="spike/x", role="probe")
        self.assertIsNone(row["branches"][0]["mergeTarget"])

    def test_a_headless_row_still_accepts_an_explicit_merge_target(self):
        # The refusal is specifically for an UNRESOLVABLE default — an
        # explicit --merge-target always wins, headless row or not.
        row = {"label": "S", "featureBranch": None}
        wb.add_member(row, self.wave, branch="feat/new", merge_target="staging")
        self.assertEqual(row["branches"][0]["mergeTarget"], "staging")


class SetMemberTest(unittest.TestCase):
    def setUp(self):
        self.wave = {"id": "w", "integrationBranch": "integ/wave"}
        self.row = {"label": "U", "featureBranch": "feat/head",
                    "mergeTarget": "integ/wave"}
        wb.add_member(self.row, self.wave, branch="feat/child")

    def test_a_member_can_be_abandoned(self):
        wb.set_member(self.row, self.wave, branch="feat/child", status="abandoned")
        self.assertEqual(self.row["branches"][1]["status"], "abandoned")

    def test_a_member_can_be_reclassified_as_a_probe(self):
        wb.set_member(self.row, self.wave, branch="feat/child", role="probe")
        self.assertEqual(self.row["branches"][1]["role"], "probe")

    def test_an_unknown_branch_is_refused(self):
        with self.assertRaises(wb.WaveboardError):
            wb.set_member(self.row, self.wave, branch="feat/nope", status="merged")

    def test_an_unknown_status_is_refused(self):
        with self.assertRaises(wb.WaveboardError):
            wb.set_member(self.row, self.wave, branch="feat/child", status="fine")

    def test_setting_nothing_is_refused(self):
        with self.assertRaises(wb.WaveboardError):
            wb.set_member(self.row, self.wave, branch="feat/child")

    def test_promoting_a_second_member_to_head_is_refused(self):
        # feat/head is already the row's head; feat/child must not become a
        # second one (the row would then have TWO heads).
        with self.assertRaises(wb.WaveboardError):
            wb.set_member(self.row, self.wave, branch="feat/child", role="head")

    def test_demoting_the_only_head_is_refused(self):
        # feat/head is the ONLY head; moving it off would leave the row with
        # ZERO heads.
        with self.assertRaises(wb.WaveboardError):
            wb.set_member(self.row, self.wave, branch="feat/head", role="probe")

    def test_head_reassignment_is_not_expressible_in_either_order(self):
        # A full head handoff needs two things to happen at once: the old
        # head stepping down and the new one stepping up. branch-set changes
        # one member per call, so neither order works: demoting feat/head
        # first is refused because it would leave the row headless, and
        # promoting feat/child first is refused because feat/head still
        # stands. branch-set intentionally does not support reassigning the
        # head — re-registering the row is the only path.
        with self.assertRaises(wb.WaveboardError):
            wb.set_member(self.row, self.wave, branch="feat/head", role="spawn")
        with self.assertRaises(wb.WaveboardError):
            wb.set_member(self.row, self.wave, branch="feat/child", role="head")

    def test_reclassifying_spawn_to_probe_clears_merge_target(self):
        # A probe merges nowhere, so a stale mergeTarget left over from being
        # a spawn would tell an inconsistent story (Finding 4).
        wb.set_member(self.row, self.wave, branch="feat/child", role="probe")
        self.assertIsNone(self.row["branches"][1]["mergeTarget"])

    def test_reclassifying_probe_to_spawn_restores_the_head_as_merge_target(self):
        # Start already-a-probe with mergeTarget genuinely None (not via two
        # set_member calls back to back — pre-fix, neither call touches
        # mergeTarget at all, so a probe->spawn->assert-feat/head round trip
        # would pass for the wrong reason: the stale value from setUp's
        # add_member never moved). Isolating the fixture this way means only
        # the restore-on-un-probe behavior is under test.
        self.row["branches"][1]["role"] = "probe"
        self.row["branches"][1]["mergeTarget"] = None
        wb.set_member(self.row, self.wave, branch="feat/child", role="spawn")
        self.assertEqual(self.row["branches"][1]["mergeTarget"], "feat/head")

    def test_reclassifying_probe_to_spawn_on_a_headless_row_is_refused(self):
        # Same fail-loud fallback as add_member (Finding 2), reused here: a
        # reclassified member needs a head to default to just as much as a
        # freshly-added one does.
        row = {
            "label": "S",
            "featureBranch": None,
            "branches": [
                {"branch": "spike/x", "role": "probe",
                 "mergeTarget": None, "status": "open"},
            ],
        }
        with self.assertRaises(wb.WaveboardError):
            wb.set_member(row, self.wave, branch="spike/x", role="spawn")

    def test_setting_only_status_leaves_merge_target_untouched(self):
        wb.set_member(self.row, self.wave, branch="feat/child", status="abandoned")
        self.assertEqual(self.row["branches"][1]["mergeTarget"], "feat/head")

    def test_reaffirming_the_same_role_leaves_merge_target_untouched(self):
        wb.set_member(self.row, self.wave, branch="feat/child", role="spawn")
        self.assertEqual(self.row["branches"][1]["mergeTarget"], "feat/head")

    def test_promoting_a_spawn_to_head_on_a_headless_row_sets_merge_target_to_the_integration_branch(self):
        # A head merges into its wave's integration branch, not into whatever
        # the spawn used to merge into. Without this, promoting a spawn to
        # head on a genuinely headless row would leave a stale mergeTarget
        # pointing at a sibling branch (Finding 3).
        row = {
            "label": "S",
            "featureBranch": None,
            "branches": [
                {"branch": "feat/child", "role": "spawn",
                 "mergeTarget": "feat/some-sibling", "status": "open"},
            ],
        }
        wb.set_member(row, self.wave, branch="feat/child", role="head")
        self.assertEqual(row["branches"][0]["mergeTarget"], "integ/wave")


class MemberStateTest(unittest.TestCase):
    def test_a_probe_is_a_probe_whatever_git_says(self):
        m = {"branch": "spike/x", "role": "probe", "status": "open"}
        self.assertEqual(wb.member_state(m, merged=False), "probe")

    def test_an_abandoned_member_reads_abandoned(self):
        m = {"branch": "feat/x", "role": "spawn", "status": "abandoned"}
        self.assertEqual(wb.member_state(m, merged=False), "abandoned")

    def test_git_wins_over_a_stale_stored_status(self):
        # Stored "open", but git says it is merged. Git is authoritative.
        m = {"branch": "feat/x", "role": "spawn", "status": "open"}
        self.assertEqual(wb.member_state(m, merged=True), "merged")

    def test_a_stored_merged_is_not_trusted_over_git(self):
        m = {"branch": "feat/x", "role": "spawn", "status": "merged"}
        self.assertEqual(wb.member_state(m, merged=False), "open")

    def test_an_unknown_ref_is_unknown_not_open(self):
        # is_ancestor returns None for a ref git cannot resolve. Treating that
        # as False would silently claim an unmerged verdict we never proved.
        m = {"branch": "feat/x", "role": "spawn", "status": "open"}
        self.assertEqual(wb.member_state(m, merged=None), "unknown")

    def test_an_open_member_is_open(self):
        m = {"branch": "feat/x", "role": "spawn", "status": "open"}
        self.assertEqual(wb.member_state(m, merged=False), "open")

    def test_a_failed_fetch_never_reports_merged_even_if_the_cached_ref_says_so(self):
        # The cached origin/<branch> ref can go stale: if the branch was later
        # force-pushed or rewritten so it is no longer merged, and this run's
        # fetch FAILED (offline, auth, transient), trusting the stale ref
        # would report "merged" on a branch that is not — precisely the
        # failure class the close gate exists to prevent (Finding 1).
        m = {"branch": "feat/x", "role": "spawn", "status": "open"}
        self.assertEqual(wb.member_state(m, merged=True, fetch_ok=False), "unknown")

    def test_a_successful_fetch_still_trusts_a_positive_verdict(self):
        m = {"branch": "feat/x", "role": "spawn", "status": "open"}
        self.assertEqual(wb.member_state(m, merged=True, fetch_ok=True), "merged")

    def test_a_failed_fetch_does_not_touch_a_negative_verdict(self):
        # False already blocks the close gate on its own merits — only a
        # positive verdict needs protecting from a stale cached ref.
        m = {"branch": "feat/x", "role": "spawn", "status": "open"}
        self.assertEqual(wb.member_state(m, merged=False, fetch_ok=False), "open")

    def test_a_probe_resolves_as_probe_even_when_a_fetch_failed(self):
        # Role precedence is checked before fetch_ok is ever consulted, so a
        # failed fetch can never turn a probe into a blocker.
        m = {"branch": "spike/x", "role": "probe", "status": "open"}
        self.assertEqual(wb.member_state(m, merged=True, fetch_ok=False), "probe")

    def test_an_abandoned_member_resolves_as_abandoned_even_when_a_fetch_failed(self):
        # Same precedence guarantee as probe, for the other structural
        # exemption the close gate carves out (Finding 1's nuance).
        m = {"branch": "feat/x", "role": "spawn", "status": "abandoned"}
        self.assertEqual(
            wb.member_state(m, merged=True, fetch_ok=False), "abandoned"
        )


class UnresolvedMembersTest(unittest.TestCase):
    def setUp(self):
        self.wave = {"id": "w", "integrationBranch": "integ/wave"}
        self.row = {
            "label": "U",
            "featureBranch": "feat/head",
            "branches": [
                {"branch": "feat/head", "role": "head",
                 "mergeTarget": "integ/wave", "status": "open"},
                {"branch": "feat/child", "role": "spawn",
                 "mergeTarget": "feat/head", "status": "open"},
                {"branch": "spike/x", "role": "probe",
                 "mergeTarget": None, "status": "open"},
            ],
        }

    def test_an_open_spawn_blocks_the_close(self):
        states = {"feat/head": "merged", "feat/child": "open", "spike/x": "probe"}
        blocked = wb.unresolved_members(self.row, self.wave, states)
        self.assertEqual([m["branch"] for m in blocked], ["feat/child"])

    def test_a_probe_never_blocks(self):
        states = {"feat/head": "merged", "feat/child": "merged", "spike/x": "probe"}
        self.assertEqual(wb.unresolved_members(self.row, self.wave, states), [])

    def test_an_abandoned_member_never_blocks(self):
        states = {"feat/head": "merged", "feat/child": "abandoned", "spike/x": "probe"}
        self.assertEqual(wb.unresolved_members(self.row, self.wave, states), [])

    def test_an_unknown_state_blocks(self):
        # Fail-closed: a verdict we could not prove must not retire the row.
        states = {"feat/head": "merged", "feat/child": "unknown", "spike/x": "probe"}
        blocked = wb.unresolved_members(self.row, self.wave, states)
        self.assertEqual([m["branch"] for m in blocked], ["feat/child"])

    def test_a_missing_state_blocks(self):
        blocked = wb.unresolved_members(self.row, self.wave, {})
        self.assertEqual(
            [m["branch"] for m in blocked], ["feat/head", "feat/child"]
        )

    def test_the_blocking_member_carries_its_state(self):
        states = {"feat/head": "merged", "feat/child": "open", "spike/x": "probe"}
        blocked = wb.unresolved_members(self.row, self.wave, states)
        self.assertEqual(blocked[0]["state"], "open")

    def test_a_fully_merged_row_is_clear(self):
        states = {"feat/head": "merged", "feat/child": "merged", "spike/x": "probe"}
        self.assertEqual(wb.unresolved_members(self.row, self.wave, states), [])


class DriftVerdictTest(unittest.TestCase):
    def setUp(self):
        self.board = _board([
            {"label": "U", "featureBranch": "feat/head",
             "branches": [
                 {"branch": "feat/head", "role": "head",
                  "mergeTarget": "integ/wave", "status": "open"},
             ]},
        ])

    def test_a_recorded_branch_is_not_drift(self):
        v = wb.drift_verdict(
            self.board, "feat/head", descends_from=lambda a, b: True
        )
        self.assertFalse(v["drift"])

    def test_an_unrecorded_descendant_is_drift(self):
        v = wb.drift_verdict(
            self.board, "feat/child",
            descends_from=lambda parent, child: parent == "feat/head",
        )
        self.assertTrue(v["drift"])
        self.assertEqual(v["parent"], "feat/head")
        self.assertEqual(v["label"], "U")

    def test_an_unrelated_branch_is_not_drift(self):
        v = wb.drift_verdict(
            self.board, "chore/unrelated", descends_from=lambda a, b: False
        )
        self.assertFalse(v["drift"])
        self.assertIsNone(v["parent"])

    def test_the_nearest_matching_ancestor_wins_not_the_first_in_board_order(self):
        # A stacked integration wave means an EARLIER row's branch is often
        # ALSO a git-ancestor of a much later spawn, purely by transitivity:
        # row A merges into the wave before row U is even cut, so A's tip
        # sits in U's history too, and therefore in every later spawn's
        # history. On the live board, feat/light-table-layout-ratios (row A)
        # really is an ancestor of feat/live-photo-output (row U) this way.
        # Reporting the first match in board order names the oldest, most
        # distant ancestor instead of the workline the branch actually spawned
        # from — exactly the failure the live-repo check on
        # feat/lt-live-photo-timer surfaced (it named row A, not row U). The
        # nearer candidate — proven to itself descend from the other match —
        # must win, regardless of which one is scanned first.
        board = _board([
            {"label": "A", "featureBranch": "feat/early",
             "branches": [
                 {"branch": "feat/early", "role": "head",
                  "mergeTarget": "integ/wave", "status": "open"},
             ]},
            {"label": "U", "featureBranch": "feat/head",
             "branches": [
                 {"branch": "feat/head", "role": "head",
                  "mergeTarget": "integ/wave", "status": "open"},
             ]},
        ])
        # feat/early merged first, so it is an ancestor of everything;
        # feat/head is the nearer ancestor of the spawn.
        chain = {
            ("feat/early", "feat/head"): True,
            ("feat/early", "feat/child"): True,
            ("feat/head", "feat/child"): True,
        }
        v = wb.drift_verdict(
            board, "feat/child",
            descends_from=lambda parent, child: chain.get((parent, child), False),
        )
        self.assertTrue(v["drift"])
        self.assertEqual(v["parent"], "feat/head")
        self.assertEqual(v["label"], "U")


if __name__ == "__main__":
    unittest.main()
