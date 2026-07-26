"""Unit tests for scripts/waveboard.py.

The helper is a single stdlib-only file invoked as
`python3 <(git show origin/main:scripts/waveboard.py)`, so it cannot import a
sibling module and cannot be imported as a package. It is loaded here by path.

Most of what is tested here is a PURE function over plain dicts with git
facts injected. Nothing in this file touches git, the network, or the real
board. The one deliberate exception is MemberStatesTest/PruneLaneRowsTest
(Finding I9): `_member_states` and `_prune_lane_rows` call the module's own
git-plumbing functions (`ref_exists`, `is_ancestor`, `git_ok`,
`branch_confirmed_absent_on_remote`) directly rather than taking them as
injected parameters, so those two classes use `unittest.mock.patch.multiple`
to swap in a fake git backend for the duration of each test — still never a
real repo, real network, or the real board.
"""

import copy
import importlib.util
import tempfile
import types
import unittest
from pathlib import Path
from unittest import mock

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
        # row_members(row) returns row["branches"] itself (no copy) when
        # branches[] is already stored -- so `members` here IS that same
        # list object. Comparing against `members` directly would compare
        # the returned object to itself: trivially equal by identity even
        # if row_members mutated it in place along the way. Snapshot an
        # INDEPENDENT deep copy before the call so this actually checks
        # content, not identity.
        expected = copy.deepcopy(members)
        self.assertEqual(wb.row_members(row), expected)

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


class ApplyRegisterUpdateTest(unittest.TestCase):
    """Finding C3: find_row matches ANY member, but register's idempotent
    path predates that broadening -- it must only take the "update in place"
    branch when the matched branch is the row's HEAD. Matching a spawn or
    probe must fail loud instead of silently overwriting the parent row's
    head-level fields and reporting its label back as this session's own."""

    def setUp(self):
        self.wave = {"id": "w", "integrationBranch": "integ/wave"}
        self.row = {
            "label": "U",
            "featureBranch": "feat/head",
            "base": "integ/wave",
            "mergeTarget": "integ/wave",
            "worktree": "/old/path",
            "branches": [
                {"branch": "feat/head", "role": "head",
                 "mergeTarget": "integ/wave", "status": "open"},
                {"branch": "feat/child", "role": "spawn",
                 "mergeTarget": "feat/head", "status": "open"},
                {"branch": "spike/x", "role": "probe",
                 "mergeTarget": None, "status": "open"},
            ],
        }

    def test_registering_the_head_again_is_idempotent(self):
        wb._apply_register_update(
            self.row, self.wave, branch="feat/head",
            base="staging", merge_target="integ/new", worktree="/new/path",
        )
        self.assertEqual(self.row["base"], "staging")
        self.assertEqual(self.row["mergeTarget"], "integ/new")
        self.assertEqual(self.row["worktree"], "/new/path")

    def test_registering_a_spawn_branch_is_refused(self):
        with self.assertRaises(wb.WaveboardError):
            wb._apply_register_update(
                self.row, self.wave, branch="feat/child",
                base="staging", merge_target=None, worktree=None,
            )

    def test_registering_a_probe_branch_is_refused_too(self):
        with self.assertRaises(wb.WaveboardError):
            wb._apply_register_update(
                self.row, self.wave, branch="spike/x",
                base=None, merge_target=None, worktree="/somewhere",
            )

    def test_the_refusal_names_the_parent_row_and_its_head(self):
        with self.assertRaises(wb.WaveboardError) as cm:
            wb._apply_register_update(
                self.row, self.wave, branch="feat/child",
                base=None, merge_target=None, worktree=None,
            )
        message = str(cm.exception)
        self.assertIn("U", message)
        self.assertIn("feat/head", message)
        self.assertIn("feat/child", message)

    def test_a_refused_registration_does_not_mutate_the_row(self):
        snapshot = copy.deepcopy(self.row)
        with self.assertRaises(wb.WaveboardError):
            wb._apply_register_update(
                self.row, self.wave, branch="feat/child",
                base="staging", merge_target="integ/new", worktree="/new/path",
            )
        self.assertEqual(self.row, snapshot)

    def test_a_legacy_rows_implicit_head_is_still_idempotent(self):
        # No materialised branches[] at all -- row_members synthesises the
        # implicit head from featureBranch, and that head equals the branch
        # being re-registered, so this is the normal, unaffected path.
        row = {"label": "A", "featureBranch": "feat/legacy",
               "base": "staging", "mergeTarget": "staging"}
        wb._apply_register_update(
            row, self.wave, branch="feat/legacy",
            base=None, merge_target="integ/new", worktree="/wt",
        )
        self.assertEqual(row["mergeTarget"], "integ/new")
        self.assertEqual(row["worktree"], "/wt")

    def test_a_headless_row_matched_by_a_probe_is_also_refused(self):
        # Row S on the live board really does carry featureBranch: null. A
        # probe match on a headless row has no head to equal, so this must
        # refuse just as surely as a non-head match on a headed row.
        row = {
            "label": "S", "featureBranch": None,
            "branches": [
                {"branch": "spike/x", "role": "probe",
                 "mergeTarget": None, "status": "open"},
            ],
        }
        with self.assertRaises(wb.WaveboardError):
            wb._apply_register_update(
                row, self.wave, branch="spike/x",
                base=None, merge_target=None, worktree=None,
            )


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

    # -- Finding I5: the ordinary flow (merge, delete the branch, remove
    # the worktree) makes it permanently impossible for git to re-prove the
    # merge. A stored "merged" status is trusted ONLY once the branch is
    # positively confirmed gone -- never merely because merged is None for
    # some other reason.

    def test_a_branch_found_nowhere_with_no_stored_status_stays_unknown(self):
        # The fail-closed default: gone AND no assertion about it at all
        # must still block, exactly as before this finding.
        m = {"branch": "feat/x", "role": "spawn", "status": "open"}
        self.assertEqual(
            wb.member_state(m, merged=None, branch_gone=True), "unknown"
        )

    def test_a_branch_found_nowhere_with_a_stored_merged_status_resolves_merged(self):
        # The happy path this finding unblocks: merge the PR, delete the
        # branch, remove the worktree -- git can no longer check, but the
        # explicit, honest disposition is trusted because there is nothing
        # left for a stale status to hide behind.
        m = {"branch": "feat/x", "role": "spawn", "status": "merged"}
        self.assertEqual(
            wb.member_state(m, merged=None, branch_gone=True), "merged"
        )

    def test_branch_gone_alone_does_not_manufacture_a_merged_verdict(self):
        # branch_gone is not "assume merged" -- it only unlocks an EXISTING
        # stored assertion. A gone branch with status still "open" (never
        # dispositioned) must not silently read as merged.
        m = {"branch": "feat/x", "role": "spawn", "status": "open"}
        self.assertEqual(
            wb.member_state(m, merged=None, branch_gone=False), "unknown"
        )

    def test_a_stored_merged_status_is_not_trusted_while_the_branch_still_exists(self):
        # branch_gone=False (the branch resolved -- normal live-git path)
        # must go on deferring to git's own verdict, never the stored
        # status, exactly as the pre-existing "stale status" guard requires.
        # This is the risk the blanket distrust exists to prevent, and this
        # finding must not reopen it.
        m = {"branch": "feat/x", "role": "spawn", "status": "merged"}
        self.assertEqual(
            wb.member_state(m, merged=False, branch_gone=False), "open"
        )

    def test_a_live_positive_git_verdict_wins_over_branch_gone_entirely(self):
        # merged=True together with branch_gone=True is not a combination
        # _member_states actually produces, but member_state's own
        # precedence must still be sane if it ever happened: a live True
        # verdict is checked BEFORE the merged-is-None branch_gone clause,
        # so it wins outright.
        m = {"branch": "feat/x", "role": "spawn", "status": "open"}
        self.assertEqual(
            wb.member_state(m, merged=True, branch_gone=True), "merged"
        )

    def test_branch_gone_defaults_to_false(self):
        # Existing callers that never pass branch_gone must be unaffected.
        m = {"branch": "feat/x", "role": "spawn", "status": "merged"}
        self.assertEqual(wb.member_state(m, merged=None), "unknown")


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

    def test_a_probe_never_blocks_regardless_of_the_rest_of_the_row(self):
        # Byte-identical to test_a_fully_merged_row_is_clear until this fix
        # (both used the all-resolved fixture and asserted an empty
        # blocked list, so neither actually isolated what its own name
        # claimed). Here NEITHER other member is resolved, so the row as a
        # whole is very much blocked -- proving the probe's own exclusion
        # holds independently, not merely as a side effect of an
        # otherwise-clean row.
        states = {"feat/head": "open", "feat/child": "unknown", "spike/x": "probe"}
        blocked = wb.unresolved_members(self.row, self.wave, states)
        self.assertNotIn("spike/x", [m["branch"] for m in blocked])
        self.assertEqual(len(blocked), 2)  # feat/head and feat/child block; spike/x does not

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

    def test_a_memberless_row_is_vacuously_clear(self):
        # Finding 4: the live board's row S shape (featureBranch: null, no
        # branches[]) -- row_members returns [], so there is nothing to
        # iterate and nothing can be unresolved. cmd_close_check reads this
        # as EXIT 0 on purpose (see its own docstring); _prune_lane_rows
        # reads the same [] but does NOT treat it as drop-eligible on its
        # own (see _has_members and _prune_lane_rows' docstring) -- a
        # deliberate divergence pinned on the prune side by
        # PruneLaneRowsTest's memberless-row tests.
        row = {"label": "S", "featureBranch": None}
        self.assertEqual(wb.unresolved_members(row, self.wave, {}), [])


class HasMembersTest(unittest.TestCase):
    """Finding 4: the explicit, named "does this row have anything to
    check" primitive both cmd_close_check and _prune_lane_rows now share,
    replacing _prune_lane_rows' old implicit read of its own `states` dict
    truthiness for the same question."""

    def test_a_row_with_stored_branches_has_members(self):
        row = {"label": "U", "featureBranch": "feat/head",
               "branches": [{"branch": "feat/head", "role": "head",
                             "mergeTarget": "integ/wave", "status": "open"}]}
        self.assertTrue(wb._has_members(row, None))

    def test_a_legacy_row_with_only_featurebranch_has_members(self):
        # The synthesised-head shape row_members exists to support.
        row = {"label": "U", "featureBranch": "feat/head"}
        self.assertTrue(wb._has_members(row, None))

    def test_row_s_shape_has_no_members(self):
        row = {"label": "S", "featureBranch": None}
        self.assertFalse(wb._has_members(row, None))

    def test_a_row_with_an_empty_branches_list_has_no_members(self):
        row = {"label": "S", "featureBranch": None, "branches": []}
        self.assertFalse(wb._has_members(row, None))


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
        # commit_time is required but never consulted on this path — a
        # recorded branch returns before the scan that would call it.
        v = wb.drift_verdict(
            self.board, "feat/head",
            descends_from=lambda a, b: True, commit_time=lambda b: 0,
        )
        self.assertFalse(v["drift"])

    def test_an_unrecorded_descendant_is_drift(self):
        # Exactly one match — no tiebreak, so commit_time is never called.
        v = wb.drift_verdict(
            self.board, "feat/child",
            descends_from=lambda parent, child: parent == "feat/head",
            commit_time=lambda b: 0,
        )
        self.assertTrue(v["drift"])
        self.assertEqual(v["parent"], "feat/head")
        self.assertEqual(v["label"], "U")

    def test_an_unrelated_branch_is_not_drift(self):
        # No matches at all — commit_time is never called.
        v = wb.drift_verdict(
            self.board, "chore/unrelated",
            descends_from=lambda a, b: False, commit_time=lambda b: 0,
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
        # feat/early -> feat/head is a proven descends_from match, so the
        # scan resolves this one on ancestry alone; commit_time is never
        # reached.
        v = wb.drift_verdict(
            board, "feat/child",
            descends_from=lambda parent, child: chain.get((parent, child), False),
            commit_time=lambda b: 0,
        )
        self.assertTrue(v["drift"])
        self.assertEqual(v["parent"], "feat/head")
        self.assertEqual(v["label"], "U")

    def test_mutually_incomparable_matches_break_ties_by_commit_time_not_order(self):
        # Two ancestors of the same unrecorded branch that are NOT ancestors
        # of each other — the shape a merge commit produces (`branch` merges
        # both independent lines in, so both are real ancestors, but neither
        # is downstream of the other). descends_from cannot order this pair.
        #
        # Pre-fix, the scan kept whichever candidate it met first: board
        # order [P, Q] named feat/a, order [Q, P] named feat/z — the exact
        # array-order accident the old docstring claimed could "never"
        # happen (Task 7's finding, reproduced here). This test fails
        # against that code (v_pq != v_qp below). The fix breaks the tie by
        # commit_time — the same newest-wins rule pick_parent already uses —
        # so both orderings must converge on the SAME, newer-tipped branch.
        #
        # feat/a is deliberately the LEXICOGRAPHICALLY SMALLER name but the
        # NEWER tip: greatest-name and newest-time must disagree, or this
        # test cannot tell "picks the newer commit" apart from "picks the
        # greater name" — a wrong implementation using the name-tiebreak
        # rule alone (the sibling test's rule, for when times genuinely
        # tie) would silently pass here too if the two rules happened to
        # agree, which is exactly what this test must rule out.
        row_p = {
            "label": "P", "featureBranch": "feat/a",
            "branches": [
                {"branch": "feat/a", "role": "head",
                 "mergeTarget": "integ/wave", "status": "open"},
            ],
        }
        row_q = {
            "label": "Q", "featureBranch": "feat/z",
            "branches": [
                {"branch": "feat/z", "role": "head",
                 "mergeTarget": "integ/wave", "status": "open"},
            ],
        }
        chain = {
            ("feat/a", "feat/spawn"): True,
            ("feat/z", "feat/spawn"): True,
            # Neither is an ancestor of the other -- mutually incomparable.
            ("feat/a", "feat/z"): False,
            ("feat/z", "feat/a"): False,
        }
        # feat/a has the newer tip despite the lexicographically smaller
        # name -- see the comment above for why that disagreement matters.
        times = {"feat/a": 200, "feat/z": 100}

        def descends_from(parent, child):
            return chain.get((parent, child), False)

        def commit_time(b):
            return times[b]

        v_pq = wb.drift_verdict(
            _board([row_p, row_q]), "feat/spawn",
            descends_from=descends_from, commit_time=commit_time,
        )
        v_qp = wb.drift_verdict(
            _board([row_q, row_p]), "feat/spawn",
            descends_from=descends_from, commit_time=commit_time,
        )
        self.assertEqual(v_pq["parent"], v_qp["parent"])
        self.assertEqual(v_pq["parent"], "feat/a")
        self.assertEqual(v_pq["label"], "P")
        self.assertEqual(v_qp["parent"], "feat/a")
        self.assertEqual(v_qp["label"], "P")

    def test_mutually_incomparable_tie_falls_back_to_branch_name_when_times_tie(self):
        # Equal (or equally unresolvable) commit times must still resolve
        # deterministically -- otherwise the tiebreak itself would be an
        # order accident. The lexicographically greater name wins, and that
        # must hold regardless of scan order.
        row_x = {
            "label": "X", "featureBranch": "feat/x",
            "branches": [
                {"branch": "feat/x", "role": "head",
                 "mergeTarget": "integ/wave", "status": "open"},
            ],
        }
        row_y = {
            "label": "Y", "featureBranch": "feat/y",
            "branches": [
                {"branch": "feat/y", "role": "head",
                 "mergeTarget": "integ/wave", "status": "open"},
            ],
        }
        chain = {
            ("feat/x", "feat/spawn"): True,
            ("feat/y", "feat/spawn"): True,
            ("feat/x", "feat/y"): False,
            ("feat/y", "feat/x"): False,
        }

        def descends_from(parent, child):
            return chain.get((parent, child), False)

        v_xy = wb.drift_verdict(
            _board([row_x, row_y]), "feat/spawn",
            descends_from=descends_from, commit_time=lambda b: 100,
        )
        v_yx = wb.drift_verdict(
            _board([row_y, row_x]), "feat/spawn",
            descends_from=descends_from, commit_time=lambda b: 100,
        )
        self.assertEqual(v_xy["parent"], v_yx["parent"])
        self.assertEqual(v_xy["parent"], "feat/y")  # "feat/y" > "feat/x"


class PickParentTest(unittest.TestCase):
    """The discriminator: does the child share commits with a candidate BEYOND
    their common integration point? An ancestor test alone claims almost every
    row, because every branch cut off integ has dozens of ancestors."""

    def test_a_branch_sharing_only_integ_has_no_parent(self):
        # The chore/help-review-* case: cut off integ, related to nothing.
        parent = wb.pick_parent(
            "chore/help",
            ["feat/head"],
            merge_base=lambda a, b: "INTEG_SHA",
            integ_base="INTEG_SHA",
            commit_time=lambda sha: 100,
        )
        self.assertIsNone(parent)

    def test_a_true_descendant_finds_its_parent(self):
        parent = wb.pick_parent(
            "feat/child",
            ["feat/head"],
            merge_base=lambda a, b: "HEAD_SHA",
            integ_base="INTEG_SHA",
            commit_time=lambda sha: 100,
        )
        self.assertEqual(parent, "feat/head")

    def test_the_closest_parent_wins_when_several_qualify(self):
        # feat/outer is an ancestor of feat/inner, which is an ancestor of the
        # child. The child belongs to feat/inner — the NEWEST merge-base.
        bases = {"feat/outer": "OLD_SHA", "feat/inner": "NEW_SHA"}
        times = {"OLD_SHA": 100, "NEW_SHA": 200}
        parent = wb.pick_parent(
            "feat/child",
            ["feat/outer", "feat/inner"],
            merge_base=lambda cand, child: bases[cand],
            integ_base="INTEG_SHA",
            commit_time=lambda sha: times[sha],
        )
        self.assertEqual(parent, "feat/inner")

    def test_an_unresolvable_candidate_is_skipped_not_claimed(self):
        parent = wb.pick_parent(
            "feat/child",
            ["feat/gone", "feat/head"],
            merge_base=lambda cand, child: (
                None if cand == "feat/gone" else "HEAD_SHA"
            ),
            integ_base="INTEG_SHA",
            commit_time=lambda sha: 100,
        )
        self.assertEqual(parent, "feat/head")

    def test_no_candidates_means_no_parent(self):
        self.assertIsNone(
            wb.pick_parent(
                "feat/child", [],
                merge_base=lambda a, b: "X",
                integ_base="INTEG_SHA",
                commit_time=lambda sha: 1,
            )
        )

    def test_a_branch_is_never_its_own_parent(self):
        parent = wb.pick_parent(
            "feat/head",
            ["feat/head"],
            merge_base=lambda a, b: "HEAD_SHA",
            integ_base="INTEG_SHA",
            commit_time=lambda sha: 100,
        )
        self.assertIsNone(parent)


class TrueAncestorsTest(unittest.TestCase):
    """pick_parent's own discriminator (shares history beyond integ) is not
    enough on its own: a branch that never touched `child` at all can still
    tie on the exact same merge-base VALUE as the real parent, if that value
    is the real parent's own tip and the other branch was independently
    spawned off that same tip. true_ancestors is what tells the two apart —
    found by running the real board through reconcile, not invented up front
    (feat/lt-live-photo-timer ties feat/live-photo-output against three
    unrelated cousins spawned off the same commit)."""

    def test_a_genuine_ancestor_survives(self):
        survivors = wb.true_ancestors(
            "feat/child", ["feat/head"],
            merge_base=lambda cand, child: "HEAD_SHA",
            self_sha=lambda b: "HEAD_SHA",
        )
        self.assertEqual(survivors, ["feat/head"])

    def test_a_cousin_sharing_the_real_parents_own_tip_is_excluded(self):
        # feat/head is genuinely upstream of the child — its OWN tip is the
        # merge-base. feat/cousin was independently spawned off feat/head's
        # tip (not off the child, and the child is not spawned off it
        # either), so feat/cousin's merge-base with the child is ALSO
        # feat/head's tip — identical value — even though feat/cousin's own
        # resolved commit is something else entirely (its own extra work).
        # Only feat/head is a true ancestor of the child.
        bases = {"feat/head": "HEAD_SHA", "feat/cousin": "HEAD_SHA"}
        selves = {"feat/head": "HEAD_SHA", "feat/cousin": "COUSIN_SHA"}
        survivors = wb.true_ancestors(
            "feat/child", ["feat/cousin", "feat/head"],  # cousin listed FIRST
            merge_base=lambda cand, child: bases[cand],
            self_sha=lambda b: selves[b],
        )
        self.assertEqual(survivors, ["feat/head"])

    def test_an_unresolvable_merge_base_is_excluded(self):
        survivors = wb.true_ancestors(
            "feat/child", ["feat/gone"],
            merge_base=lambda cand, child: None,
            self_sha=lambda b: "GONE_SHA",
        )
        self.assertEqual(survivors, [])

    def test_no_candidates_means_no_survivors(self):
        survivors = wb.true_ancestors(
            "feat/child", [],
            merge_base=lambda cand, child: "X",
            self_sha=lambda b: "X",
        )
        self.assertEqual(survivors, [])

    def test_combined_with_pick_parent_the_tie_resolves_regardless_of_list_order(self):
        # The full real-board bug shape: THREE cousins plus the real parent
        # all tie on merge-base value and commit time. pick_parent alone,
        # handed the unfiltered list, resolves ties by whichever candidate
        # comes first — fragile, board-order-dependent (the exact class of
        # bug Task 7 found in drift_verdict). Pre-filtering through
        # true_ancestors removes the cousins outright, so pick_parent never
        # has a tie left to (mis)resolve — the cousins are listed BEFORE the
        # real parent here specifically to prove order no longer matters.
        bases = {
            "feat/cousin_z": "HEAD_SHA",
            "feat/cousin_a": "HEAD_SHA",
            "feat/head": "HEAD_SHA",
        }
        selves = {
            "feat/cousin_z": "Z_SHA",
            "feat/cousin_a": "A_SHA",
            "feat/head": "HEAD_SHA",
        }
        times = {"HEAD_SHA": 100}
        candidates = ["feat/cousin_z", "feat/cousin_a", "feat/head"]

        survivors = wb.true_ancestors(
            "feat/child", candidates,
            merge_base=lambda cand, child: bases[cand],
            self_sha=lambda b: selves[b],
        )
        parent = wb.pick_parent(
            "feat/child", survivors,
            merge_base=lambda cand, child: bases[cand],
            integ_base="INTEG_SHA",
            commit_time=lambda sha: times[sha],
        )
        self.assertEqual(parent, "feat/head")

    def test_a_true_ancestor_must_not_be_excluded_for_also_matching_integ_base(self):
        # A second, distinct real-board bug (feat/ortu-stream-baseline-attempt):
        # the closest true parent (Q) is ALSO the most recently merged row
        # into integ at the moment the child was cut, so
        # merge_base(integ, child) lands on exactly Q's own tip too --
        # indistinguishable, in the commit graph, from "shares nothing with Q
        # beyond integ". pick_parent's own filter treats that coincidence as
        # a reason to exclude Q, handing the row to a more distant,
        # genuinely-wrong ancestor (K) instead. Once true_ancestors has
        # already proven Q is a real ancestor, matching integ_base is not a
        # reason to throw it out -- being the newest merged row is exactly
        # why it SHOULD win. This is why cmd_reconcile calls pick_parent with
        # integ_base=None: true_ancestors already did the (stronger)
        # discrimination job pick_parent's own integ_base proxy exists for.
        bases = {"feat/k": "K_SHA", "feat/q": "Q_SHA"}
        selves = {"feat/k": "K_SHA", "feat/q": "Q_SHA"}
        times = {"K_SHA": 100, "Q_SHA": 200}
        survivors = wb.true_ancestors(
            "feat/child", ["feat/k", "feat/q"],
            merge_base=lambda cand, child: bases[cand],
            self_sha=lambda b: selves[b],
        )
        self.assertEqual(set(survivors), {"feat/k", "feat/q"})  # both genuine

        # Passing the real integ_base (Q's tip, since Q merged in last)
        # reproduces the bug: Q gets wrongly excluded, K wins by default.
        buggy = wb.pick_parent(
            "feat/child", survivors,
            merge_base=lambda cand, child: bases[cand],
            integ_base="Q_SHA",
            commit_time=lambda sha: times[sha],
        )
        self.assertEqual(buggy, "feat/k")

        # cmd_reconcile's actual call shape (integ_base=None) lets the
        # newest genuine ancestor win, as it should.
        fixed = wb.pick_parent(
            "feat/child", survivors,
            merge_base=lambda cand, child: bases[cand],
            integ_base=None,
            commit_time=lambda sha: times[sha],
        )
        self.assertEqual(fixed, "feat/q")


class OwnedBranchesTest(unittest.TestCase):
    """reconcile must never treat a branch it already owns as an unowned
    child looking for a parent."""

    def test_row_members_are_owned(self):
        board = _board([{"label": "A", "featureBranch": "feat/a"}])
        self.assertIn("feat/a", wb.owned_branches(board))

    def test_a_spawned_members_branch_is_owned_too(self):
        row = {
            "label": "U",
            "featureBranch": "feat/head",
            "branches": [
                {"branch": "feat/head", "role": "head",
                 "mergeTarget": "integ/wave", "status": "open"},
                {"branch": "feat/child", "role": "spawn",
                 "mergeTarget": "feat/head", "status": "open"},
            ],
        }
        owned = wb.owned_branches(_board([row]))
        self.assertIn("feat/head", owned)
        self.assertIn("feat/child", owned)

    def test_the_waves_own_integration_branch_is_owned_even_with_no_rows(self):
        # A fresh standing lane with zero rows still owns its trunk — nothing
        # depends on a row existing first.
        board = {
            "waves": [{"id": "w", "integrationBranch": "integ/wave", "rows": []}]
        }
        self.assertIn("integ/wave", wb.owned_branches(board))

    def test_the_integration_branch_is_owned_even_though_merged_rows_are_true_ancestors_of_it(self):
        # The exact real-board shape: most merged rows really ARE
        # git-ancestors of the integration branch's own tip (that is what
        # "merged in" means), so true_ancestors alone cannot keep the trunk
        # out of the scan — it must be excluded up front, unconditionally.
        board = _board([
            {"label": "A", "featureBranch": "feat/a"},
            {"label": "B", "featureBranch": "feat/b"},
        ])
        owned = wb.owned_branches(board)
        self.assertIn("integ/wave", owned)
        self.assertIn("feat/a", owned)
        self.assertIn("feat/b", owned)


class ResolveRefTest(unittest.TestCase):
    """`_merge_base`/`_commit_time` used to hand board-recorded branch names
    straight to git: `git merge-base feat/app-notifications-foundation
    chore/decompose-344-p1` dies outright ("fatal: Not a valid object name")
    because that branch exists in this repo ONLY as
    `origin/feat/app-notifications-foundation` — never checked out locally,
    the shape most row-head branches on the live board are in. The caller
    read that failure as "no shared history" rather than "could not check",
    silently misattributing the child to a more distant ancestor that
    happened to resolve bare — measured at 31 of 103 live reconcile
    proposals wrong. resolve_ref is the fix, pulled out as a pure function
    precisely so it is testable without a repo: the pre-existing reconcile
    tests all use injected fakes and never exercised the real,
    git-backed _merge_base/_commit_time, which is why this shipped
    unnoticed."""

    def test_a_bare_name_that_resolves_is_returned_unchanged(self):
        ref = wb.resolve_ref("feat/local", exists=lambda r: r == "feat/local")
        self.assertEqual(ref, "feat/local")

    def test_falls_back_to_origin_prefixed_when_bare_does_not_resolve(self):
        # The real-board shape: feat/app-notifications-foundation is never
        # checked out locally, only origin/feat/app-notifications-foundation
        # exists.
        ref = wb.resolve_ref(
            "feat/app-notifications-foundation",
            exists=lambda r: r == "origin/feat/app-notifications-foundation",
        )
        self.assertEqual(ref, "origin/feat/app-notifications-foundation")

    def test_neither_form_resolving_returns_none(self):
        # A deleted or never-fetched branch is genuinely unresolvable, a
        # different fact from "shares no history with the child" — the
        # caller must be able to tell the two apart rather than reading a
        # None here as proof of "unrelated".
        ref = wb.resolve_ref("feat/gone", exists=lambda r: False)
        self.assertIsNone(ref)

    def test_bare_is_preferred_over_origin_when_both_resolve(self):
        ref = wb.resolve_ref("feat/local", exists=lambda r: True)
        self.assertEqual(ref, "feat/local")

    def test_does_not_probe_origin_once_bare_already_resolved(self):
        # Pins the "bare, then origin — not both" contract: reconcile scans
        # hundreds of branches, so a resolver that always probed both forms
        # would double a git subprocess call it does not need.
        probed = []

        def exists(ref):
            probed.append(ref)
            return ref == "feat/local"

        wb.resolve_ref("feat/local", exists=exists)
        self.assertEqual(probed, ["feat/local"])


class ResolveRefOrderTest(unittest.TestCase):
    """Finding I7: resolve_ref is now the ONE ref-resolution helper for all
    three call sites that used to hand-roll their own order (one of them,
    cmd_status._descends' `parent`, unconditionally and with no fallback at
    all — see resolve_ref's own docstring). `order` is the one axis callers
    legitimately disagree on."""

    def test_default_order_is_unchanged_bare_first(self):
        ref = wb.resolve_ref("feat/x", exists=lambda r: True)
        self.assertEqual(ref, "feat/x")

    def test_origin_first_order_prefers_origin_when_both_resolve(self):
        # _member_states' order: a merge verdict trusts the shared remote
        # over a possibly-stale local ref when both exist.
        ref = wb.resolve_ref("feat/x", exists=lambda r: True, order=("origin", "bare"))
        self.assertEqual(ref, "origin/feat/x")

    def test_origin_first_order_still_falls_back_to_bare(self):
        ref = wb.resolve_ref(
            "feat/x", exists=lambda r: r == "feat/x", order=("origin", "bare"),
        )
        self.assertEqual(ref, "feat/x")

    def test_origin_first_order_resolving_nowhere_is_none(self):
        ref = wb.resolve_ref("feat/gone", exists=lambda r: False, order=("origin", "bare"))
        self.assertIsNone(ref)

    def test_finding_i7_a_local_only_unpushed_row_member_now_resolves(self):
        # The concrete failure this finding closes: cmd_status._descends
        # resolved a row member branch (its `parent` argument) as
        # f"origin/{parent}" UNCONDITIONALLY, no bare fallback at all. A
        # spawn cut straight off an unpushed workline branch (the parent
        # exists only as a local ref, shared across this repo's worktrees,
        # never pushed) silently failed to resolve, and drift_verdict
        # reported "drift: false" -- missing exactly the branch most at
        # risk of being lost. `_descends` now resolves `parent` through
        # resolve_ref's default (bare-then-origin) order, so the bare local
        # ref is found instead of silently discarded.
        ref = wb.resolve_ref(
            "feat/unpushed-workline", exists=lambda r: r == "feat/unpushed-workline",
        )
        self.assertEqual(ref, "feat/unpushed-workline")


class ResolveRefWithFetchTest(unittest.TestCase):
    """cmd_status._descends' `child` side: resolve_ref plus ONE retry via a
    fetch when neither form resolves — layered on top of resolve_ref rather
    than a fourth hand-rolled order (Finding I7)."""

    def test_an_already_resolvable_name_never_triggers_a_fetch(self):
        fetched = []
        ref = wb.resolve_ref_with_fetch(
            "feat/x", exists=lambda r: r == "feat/x", fetch=fetched.append,
        )
        self.assertEqual(ref, "feat/x")
        self.assertEqual(fetched, [])

    def test_an_unresolved_name_is_retried_once_after_fetching(self):
        # Simulates the real shape: before the fetch, neither form is known;
        # this fake "fetches" by revealing origin/<name> afterward.
        known = {"feat/x": False, "origin/feat/x": False}

        def exists(ref):
            return known.get(ref, False)

        def fetch(name):
            known[f"origin/{name}"] = True

        ref = wb.resolve_ref_with_fetch("feat/x", exists=exists, fetch=fetch)
        self.assertEqual(ref, "origin/feat/x")

    def test_a_name_that_resolves_nowhere_even_after_fetching_is_none(self):
        fetch_calls = []
        ref = wb.resolve_ref_with_fetch(
            "feat/gone", exists=lambda r: False, fetch=fetch_calls.append,
        )
        self.assertIsNone(ref)
        self.assertEqual(fetch_calls, ["feat/gone"])  # the retry did happen


class StaleProposalsTest(unittest.TestCase):
    """A proposal computed against the board reconcile read at the START of
    its multi-minute scan can go stale by the time --adopt actually writes:
    apply_write re-fetches a FRESH board immediately before each write
    attempt, and a concurrent session can register the same branch as its
    own row in between. Not hypothetical — it happened mid-development of
    this feature (fix/admin-rekey-member was registered as row AM by another
    session between two live reconcile runs)."""

    def test_a_branch_already_claimed_by_a_row_is_stale(self):
        board = _board([{"label": "AM", "featureBranch": "fix/admin-rekey-member"}])
        proposals = [
            {"branch": "fix/admin-rekey-member", "parent": "feat/x", "label": "AF"},
        ]
        self.assertEqual(
            wb.stale_proposals(board, proposals), ["fix/admin-rekey-member"]
        )

    def test_a_branch_still_unclaimed_is_not_stale(self):
        board = _board([{"label": "A", "featureBranch": "feat/a"}])
        proposals = [{"branch": "feat/unclaimed", "parent": "feat/a", "label": "A"}]
        self.assertEqual(wb.stale_proposals(board, proposals), [])

    def test_only_the_claimed_ones_are_reported_from_a_mixed_batch(self):
        board = _board([{"label": "AM", "featureBranch": "fix/admin-rekey-member"}])
        proposals = [
            {"branch": "fix/admin-rekey-member", "parent": "feat/x", "label": "AF"},
            {"branch": "feat/still-free", "parent": "feat/x", "label": "AF"},
        ]
        self.assertEqual(
            wb.stale_proposals(board, proposals), ["fix/admin-rekey-member"]
        )

    def test_a_branch_claimed_only_as_a_spawn_member_is_also_stale(self):
        # find_row checks every member, not just featureBranch — a proposal
        # racing against a branch-add on some OTHER row (not just a fresh
        # register) must be caught too.
        row = {
            "label": "U",
            "featureBranch": "feat/head",
            "branches": [
                {"branch": "feat/head", "role": "head",
                 "mergeTarget": "integ/wave", "status": "open"},
                {"branch": "feat/spawned-elsewhere", "role": "spawn",
                 "mergeTarget": "feat/head", "status": "open"},
            ],
        }
        board = _board([row])
        proposals = [
            {"branch": "feat/spawned-elsewhere", "parent": "feat/other", "label": "Z"},
        ]
        self.assertEqual(
            wb.stale_proposals(board, proposals), ["feat/spawned-elsewhere"]
        )


class AdoptProposalTest(unittest.TestCase):
    """Finding I8: adoption used to resolve a proposal's row by LABEL
    (find_row(board, label=...)), which next_label_for_wave hands out
    independently PER wave/lane -- a fresh standing lane's row "A" and an
    integration wave's own row "A" are two different rows that happen to
    share a label. find_row(label=...) returns the first match across ALL
    waves, so a lane row could silently receive spawns that belonged to the
    wave's row "A", or vice versa. Resolving by the proposal's parent BRANCH
    (unique board-wide, same as everywhere else find_row(branch=...) is
    used) removes the ambiguity."""

    def test_adopts_onto_the_row_that_actually_owns_the_parent_branch(self):
        # Two waves, each with an unrelated row confusingly ALSO labelled
        # "A" -- the exact shape next_label_for_wave produces for real
        # (each wave/lane starts its own lettering from scratch).
        board = {
            "waves": [
                {"id": "wave", "integrationBranch": "integ/wave",
                 "rows": [{"label": "A", "featureBranch": "feat/wave-a"}]},
                {"id": "staging", "kind": "lane", "integrationBranch": "staging",
                 "rows": [{"label": "A", "featureBranch": "feat/lane-a"}]},
            ]
        }
        proposal = {
            "branch": "feat/child", "parent": "feat/lane-a", "label": "A",
            "state": "open", "role": "spawn",
        }
        applied = wb.adopt_proposal(board, proposal)
        self.assertTrue(applied)
        wave_row = board["waves"][0]["rows"][0]
        lane_row = board["waves"][1]["rows"][0]
        # The wave's row "A" -- which a label-keyed lookup could easily have
        # hit first -- must be completely untouched.
        self.assertNotIn("branches", wave_row)
        self.assertEqual(
            [m["branch"] for m in lane_row["branches"]],
            ["feat/lane-a", "feat/child"],
        )

    def test_an_unresolvable_parent_is_reported_not_applied(self):
        board = _board([{"label": "A", "featureBranch": "feat/a"}])
        proposal = {
            "branch": "feat/child", "parent": "feat/gone", "label": "A",
            "state": "open", "role": "spawn",
        }
        self.assertFalse(wb.adopt_proposal(board, proposal))

    def test_a_merged_state_also_sets_the_new_members_status(self):
        board = _board([{"label": "A", "featureBranch": "feat/a"}])
        proposal = {
            "branch": "feat/child", "parent": "feat/a", "label": "A",
            "state": "merged", "role": "spawn",
        }
        wb.adopt_proposal(board, proposal)
        _, row = wb.find_row(board, branch="feat/child")
        self.assertEqual(row["branches"][1]["status"], "merged")

    def test_an_open_state_leaves_the_new_members_status_as_open(self):
        board = _board([{"label": "A", "featureBranch": "feat/a"}])
        proposal = {
            "branch": "feat/child", "parent": "feat/a", "label": "A",
            "state": "open", "role": "spawn",
        }
        wb.adopt_proposal(board, proposal)
        _, row = wb.find_row(board, branch="feat/child")
        self.assertEqual(row["branches"][1]["status"], "open")


class BoardBranchMapTest(unittest.TestCase):
    """cmd_sweep's ownership map must cover every member, not just the head —
    the same shape of gap Task 3 found in find_row (matching only
    `featureBranch` misses every spawned/probe branch), this time in the
    worktree sweep: before this fix, a worktree standing on a spawned or
    probe branch read as unrecorded and could be swept as
    merged/stale/orphan instead of kept. `owned_branches` (Task 8) already
    walks `row_members()` for the same reason; this map now matches it."""

    def test_a_legacy_rows_head_is_mapped(self):
        board = _board(
            [{"label": "A", "featureBranch": "feat/a", "mergeTarget": "integ/wave"}]
        )
        self.assertEqual(wb.board_branch_map(board)["feat/a"], "integ/wave")

    def test_a_spawned_members_branch_is_mapped_too(self):
        row = {
            "label": "U",
            "featureBranch": "feat/head",
            "branches": [
                {"branch": "feat/head", "role": "head",
                 "mergeTarget": "integ/wave", "status": "open"},
                {"branch": "feat/child", "role": "spawn",
                 "mergeTarget": "feat/head", "status": "open"},
            ],
        }
        branch_map = wb.board_branch_map(_board([row]))
        self.assertIn("feat/head", branch_map)
        self.assertIn("feat/child", branch_map)
        self.assertEqual(branch_map["feat/child"], "feat/head")

    def test_a_probes_branch_is_mapped_even_with_no_merge_target_of_its_own(self):
        # `cmd_sweep` only ever checks MEMBERSHIP (`branch in board_branches`),
        # never the value — so a probe's fallback-to-trunk value is harmless.
        # The key being present is the one thing that actually matters: it is
        # what used to be missing and let a probe's worktree slip past the
        # "live workline on board" keep guard.
        row = {
            "label": "U",
            "featureBranch": "feat/head",
            "branches": [
                {"branch": "feat/head", "role": "head",
                 "mergeTarget": "integ/wave", "status": "open"},
                {"branch": "feat/spike", "role": "probe",
                 "mergeTarget": None, "status": "open"},
            ],
        }
        branch_map = wb.board_branch_map(_board([row]))
        self.assertIn("feat/spike", branch_map)

    def test_the_waves_own_integration_branch_is_not_included(self):
        # Deliberately narrower than owned_branches: this map never held the
        # trunk itself, only row members — cmd_sweep's PROTECTED_BRANCHES
        # check and its other guards already handle the trunk separately.
        board = _board([{"label": "A", "featureBranch": "feat/a"}])
        self.assertNotIn("integ/wave", wb.board_branch_map(board))

    def test_a_row_with_no_branch_contributes_nothing(self):
        board = _board([{"label": "S", "featureBranch": None}])
        self.assertEqual(wb.board_branch_map(board), {})


def _row_update_args(**overrides):
    """A no-op update-row args object; only the given fields are set.

    _apply_row_updates reads every one of these attributes unconditionally
    (most via `args.x is not None`), so a stand-in needs all of them present
    even when a given test only cares about one.
    """
    base = dict(
        status=None, notes=None, pr=None, build=None, merge_target=None,
        handover=None, worktree=None, stack_count=None, stack_building=None,
        test=None, test_text=None, test_remove=None,
    )
    base.update(overrides)
    return types.SimpleNamespace(**base)


class ApplyRowUpdatesMergeTargetTest(unittest.TestCase):
    """Finding I6: on a row with a materialised branches[], update-row
    --merge-target used to write ONLY row["mergeTarget"]. row_members() (and
    everything built on it -- the close gate, `branches`) reads the HEAD
    member's own mergeTarget instead and never consulted the row-level
    field, so the two silently and permanently diverged the first time
    --merge-target was called on a row that already had branches[]."""

    def test_merge_target_updates_the_row_level_field(self):
        row = {"label": "A", "featureBranch": "feat/a", "mergeTarget": "integ/old"}
        wb._apply_row_updates(row, _row_update_args(merge_target="integ/new"))
        self.assertEqual(row["mergeTarget"], "integ/new")

    def test_merge_target_also_updates_the_materialised_heads_own_value(self):
        row = {
            "label": "U", "featureBranch": "feat/head",
            "mergeTarget": "integ/old",
            "branches": [
                {"branch": "feat/head", "role": "head",
                 "mergeTarget": "integ/old", "status": "open"},
                {"branch": "feat/child", "role": "spawn",
                 "mergeTarget": "feat/head", "status": "open"},
            ],
        }
        wb._apply_row_updates(row, _row_update_args(merge_target="integ/new"))
        self.assertEqual(row["mergeTarget"], "integ/new")
        self.assertEqual(row["branches"][0]["mergeTarget"], "integ/new")
        # The spawn merges into the head, not the wave -- a row-level
        # mergeTarget update must not touch it.
        self.assertEqual(row["branches"][1]["mergeTarget"], "feat/head")

    def test_a_legacy_row_with_no_materialised_branches_gets_no_branches_key(self):
        # Nothing to synchronise: row_members() synthesises the implicit
        # head FROM row["mergeTarget"] on every read for a legacy row, so
        # the two cannot diverge until branches[] actually exists -- and
        # this update must not be what MATERIALISES it.
        row = {"label": "A", "featureBranch": "feat/a", "mergeTarget": "integ/old"}
        wb._apply_row_updates(row, _row_update_args(merge_target="integ/new"))
        self.assertNotIn("branches", row)

    def test_merge_target_absent_leaves_everything_untouched(self):
        row = {
            "label": "U", "featureBranch": "feat/head",
            "mergeTarget": "integ/old",
            "branches": [
                {"branch": "feat/head", "role": "head",
                 "mergeTarget": "integ/old", "status": "open"},
            ],
        }
        wb._apply_row_updates(row, _row_update_args(status="Blocked"))
        self.assertEqual(row["mergeTarget"], "integ/old")
        self.assertEqual(row["branches"][0]["mergeTarget"], "integ/old")

    def test_a_materialised_row_with_no_head_member_is_left_alone(self):
        # An all-probe row has no head to synchronise -- must not raise and
        # must not invent one.
        row = {
            "label": "S", "featureBranch": None,
            "mergeTarget": None,
            "branches": [
                {"branch": "spike/x", "role": "probe",
                 "mergeTarget": None, "status": "open"},
            ],
        }
        wb._apply_row_updates(row, _row_update_args(merge_target="staging"))
        self.assertEqual(row["mergeTarget"], "staging")
        self.assertIsNone(row["branches"][0]["mergeTarget"])


class _FakeGitState:
    """A tiny fake git backend keyed by branch name, swapped in over the
    module's ref_exists/is_ancestor/git_ok/branch_confirmed_absent_on_remote
    via mock.patch.multiple (see `_patched_git` below). Used by
    MemberStatesTest and PruneLaneRowsTest (Finding I9) to test
    `_member_states`/`_prune_lane_rows` without a real repo, real network,
    or the real board.

    Each branch in `branches` maps to one of:
      - "merged": exists on origin, is_ancestor into any target is True.
      - "open":   exists on origin, is_ancestor into any target is False.
      - "gone":   exists nowhere -- neither origin nor a local checkout --
                  fetching it fails, AND a direct remote probe (the
                  ls-remote-backed `branch_confirmed_absent_on_remote`)
                  POSITIVELY confirms it absent from a reachable origin --
                  same as a genuinely deleted, merged-and-cleaned-up branch.
      - "unreachable": bit-identical to "gone" in every way ref_exists and
                  git_ok can observe (resolves nowhere, fetch fails) -- the
                  whole point being that those two signals alone cannot
                  tell it apart from "gone" -- EXCEPT the direct remote
                  probe, which reports None: the remote itself could not be
                  reached, so absence is unproven (the Critical fail-open
                  regression this state exists to pin: this must NOT
                  resolve the same as "gone").
      - "local-only": exists ONLY as a bare local ref, never pushed; judged
                  against the remote target via that local ref.
    A name absent from `branches` (typically a mergeTarget like
    "integ/wave") is treated as always-existing and always-fetchable, since
    none of these tests exercise a broken mergeTarget.
    """

    def __init__(self, branches, fetch_fail=()):
        self.branches = branches
        self.fetch_fail = set(fetch_fail)

    def _name(self, ref):
        return ref[len("origin/"):] if ref.startswith("origin/") else ref

    def ref_exists(self, ref, *, root=None):
        state = self.branches.get(self._name(ref))
        if state is None:
            return True
        if state in ("gone", "unreachable"):
            return False
        if state == "local-only":
            return not ref.startswith("origin/")
        return True

    def is_ancestor(self, ancestor, descendant, *, root=None):
        state = self.branches.get(self._name(ancestor))
        if state == "merged":
            return True
        if state in ("open", "local-only"):
            return False
        return None

    def git_ok(self, args, *, cwd=None):
        if args and args[0] == "fetch" and len(args) >= 3:
            name = args[2]
            if name in self.fetch_fail:
                return False
            state = self.branches.get(name)
            if state is None:
                return True
            return state in ("merged", "open")
        return True

    def branch_confirmed_absent_on_remote(self, branch, *, root=None):
        state = self.branches.get(branch)
        if state == "gone":
            return True
        if state == "unreachable":
            return None
        return False


def _patched_git(branches, fetch_fail=()):
    fake = _FakeGitState(branches, fetch_fail=fetch_fail)
    return mock.patch.multiple(
        wb, ref_exists=fake.ref_exists, is_ancestor=fake.is_ancestor,
        git_ok=fake.git_ok,
        branch_confirmed_absent_on_remote=fake.branch_confirmed_absent_on_remote,
    )


class MemberStatesTest(unittest.TestCase):
    """Finding I9: _member_states produces every state the close gate
    classifies, and had zero dedicated tests. Mutation testing found "a
    branch found nowhere reads as merged" survives the suite green -- a
    mutation entirely in this function's own WIRING (which ref/branch maps
    to which git call), not in member_state's classification, so no
    member_state-level test catches it."""

    def setUp(self):
        self.wave = {"id": "w", "integrationBranch": "integ/wave"}

    def test_a_probe_never_touches_git(self):
        def _boom(*a, **k):
            raise AssertionError("a probe must not need a live git verdict")

        row = {
            "label": "S", "featureBranch": None,
            "branches": [{"branch": "spike/x", "role": "probe",
                          "mergeTarget": None, "status": "open"}],
        }
        with mock.patch.multiple(wb, ref_exists=_boom, is_ancestor=_boom, git_ok=_boom):
            states = wb._member_states(row, self.wave, Path("/unused"))
        self.assertEqual(states[0]["state"], "probe")

    def test_a_merged_head_and_an_open_spawn_are_classified_independently(self):
        row = {
            "label": "U", "featureBranch": "feat/head",
            "branches": [
                {"branch": "feat/head", "role": "head",
                 "mergeTarget": "integ/wave", "status": "open"},
                {"branch": "feat/child", "role": "spawn",
                 "mergeTarget": "feat/head", "status": "open"},
            ],
        }
        with _patched_git({"feat/head": "merged", "feat/child": "open"}):
            states = wb._member_states(row, self.wave, Path("/unused"))
        by_branch = {s["branch"]: s["state"] for s in states}
        self.assertEqual(by_branch["feat/head"], "merged")
        self.assertEqual(by_branch["feat/child"], "open")

    def test_a_branch_found_nowhere_with_no_stored_status_reads_unknown_not_merged(self):
        # The realistic shape: a genuinely gone branch also fails to fetch
        # (git cannot fetch a named ref that does not exist on the
        # remote), so Finding 1's OWN fetch_ok guard happens to be a second
        # line of defence here too. See the next test for a version that
        # isolates the "nowhere -> not merged" wiring from that guard.
        row = {
            "label": "U", "featureBranch": "feat/head",
            "branches": [{"branch": "feat/head", "role": "head",
                          "mergeTarget": "integ/wave", "status": "open"}],
        }
        with _patched_git({"feat/head": "gone"}):
            states = wb._member_states(row, self.wave, Path("/unused"))
        self.assertEqual(states[0]["state"], "unknown")

    def test_a_branch_found_nowhere_reads_unknown_even_if_its_fetch_reported_ok(self):
        # Pins the mutation "a branch found nowhere reads as merged" in
        # ISOLATION from Finding 1's fetch_ok guard. The sibling test above
        # is the realistic shape (a truly gone branch also fails to
        # fetch), but that means a mutation changing _member_states'
        # `merged = None` to `merged = True` in its "nowhere at all" branch
        # would be MASKED there: fetch_ok would also be False, and
        # member_state's OWN "merged is True and not fetch_ok -> unknown"
        # clause would swallow the mutation for an unrelated reason,
        # letting it hide behind a real test that still happens to pass.
        # Forcing the fetch to report success while both ref forms still
        # resolve to nothing proves it is _member_states' "nowhere -> not
        # merged" assignment doing the work, not a downstream accident.
        row = {
            "label": "U", "featureBranch": "feat/head",
            "branches": [{"branch": "feat/head", "role": "head",
                          "mergeTarget": "integ/wave", "status": "open"}],
        }

        def _is_ancestor_must_not_be_called(a, b, root=None):
            raise AssertionError(
                "is_ancestor must not be called when neither ref form resolved"
            )

        with mock.patch.multiple(
            wb,
            ref_exists=lambda ref, root=None: False,
            is_ancestor=_is_ancestor_must_not_be_called,
            git_ok=lambda args, cwd=None: True,
            # Confirmed-absent (True) here is irrelevant to this test's own
            # assertion -- status is "open", not "merged", so branch_gone
            # cannot change the outcome either way (member_state's
            # branch_gone clause only fires for a stored "merged"). Supplied
            # only so the added remote probe on the "nowhere" path has
            # something to call instead of hitting the real network.
            branch_confirmed_absent_on_remote=lambda branch, root=None: True,
        ):
            states = wb._member_states(row, self.wave, Path("/unused"))
        self.assertEqual(states[0]["state"], "unknown")

    def test_a_branch_found_nowhere_with_a_recorded_merged_status_reads_merged(self):
        # Finding I5's happy path, wired all the way through
        # _member_states: git has nothing left to check, but the recorded
        # disposition is trusted because there is nothing left for it to
        # hide.
        row = {
            "label": "U", "featureBranch": "feat/head",
            "branches": [{"branch": "feat/head", "role": "head",
                          "mergeTarget": "integ/wave", "status": "merged"}],
        }
        with _patched_git({"feat/head": "gone"}):
            states = wb._member_states(row, self.wave, Path("/unused"))
        self.assertEqual(states[0]["state"], "merged")

    def test_an_unreachable_remote_does_not_manufacture_a_merged_verdict(self):
        # The Critical fail-open regression this fix closes: a branch that
        # resolves nowhere LOOKS bit-identical whether it was genuinely
        # merged-and-deleted or is alive and unmerged on an origin we
        # simply could not reach -- ref_exists and git_ok alone cannot
        # tell the two apart (both leave merged=None, fetch_ok=False). The
        # attack: an unreachable remote plus a stale recorded "merged"
        # status must NOT be trusted the way the genuine "gone" case is
        # (see the sibling happy-path test right above) -- it must stay
        # unknown and keep blocking the close gate, exactly like any other
        # unproven verdict.
        row = {
            "label": "U", "featureBranch": "feat/head",
            "branches": [{"branch": "feat/head", "role": "head",
                          "mergeTarget": "integ/wave", "status": "merged"}],
        }
        with _patched_git({"feat/head": "unreachable"}):
            states = wb._member_states(row, self.wave, Path("/unused"))
        self.assertEqual(states[0]["state"], "unknown")

    def test_branch_gone_is_not_set_merely_because_merged_is_none_for_an_unrelated_reason(self):
        # Finding 2: mutation testing found that setting branch_gone = True
        # UNCONDITIONALLY inside _member_states (rather than only in the
        # "resolved nowhere at all" branch) survives the suite green. Here
        # the branch itself resolves FINE (ref_exists finds an origin ref),
        # but `merged` still comes back None for a totally different
        # reason -- an unresolvable mergeTarget, which is_ancestor reports
        # as None, same as git does for a ref it cannot find -- and the row
        # carries a stale "merged" status. branch_gone must stay False in
        # this shape, because _member_states never took the "nowhere"
        # branch at all: clean code blocks (unknown); a mutant that sets
        # branch_gone unconditionally wrongly clears (merged). An empty
        # `branches` map makes both the branch and the mergeTarget resolve
        # as "always exists" to the fake (see _FakeGitState), so
        # is_ancestor falls through to its own None default -- the
        # "target does not exist" shape -- while ref_exists still finds the
        # branch.
        row = {
            "label": "U", "featureBranch": "feat/head",
            "branches": [{"branch": "feat/head", "role": "head",
                          "mergeTarget": "integ/wave", "status": "merged"}],
        }
        with _patched_git({}):
            states = wb._member_states(row, self.wave, Path("/unused"))
        self.assertEqual(states[0]["state"], "unknown")

    def test_a_local_only_unpushed_branch_is_judged_against_the_remote_target(self):
        # Never pushed at all -- must be judged, not treated as merged nor
        # as gone (the old head-only code read "no origin ref" as landed).
        row = {
            "label": "U", "featureBranch": "feat/head",
            "branches": [{"branch": "feat/head", "role": "head",
                          "mergeTarget": "integ/wave", "status": "open"}],
        }
        with _patched_git({"feat/head": "local-only"}):
            states = wb._member_states(row, self.wave, Path("/unused"))
        self.assertEqual(states[0]["state"], "open")

    def test_a_failed_fetch_downgrades_a_positive_verdict_to_unknown(self):
        # Finding 1, wired all the way through _member_states: a fetch
        # failure must forfeit a positive verdict, not just at the
        # member_state unit level.
        row = {
            "label": "U", "featureBranch": "feat/head",
            "branches": [{"branch": "feat/head", "role": "head",
                          "mergeTarget": "integ/wave", "status": "open"}],
        }
        with _patched_git({"feat/head": "merged"}, fetch_fail={"feat/head"}):
            states = wb._member_states(row, self.wave, Path("/unused"))
        self.assertEqual(states[0]["state"], "unknown")


class PruneLaneRowsTest(unittest.TestCase):
    """Finding I9: _prune_lane_rows is the only function in this file that
    DELETES rows, and had zero dedicated tests. Mutation testing found
    several semantic mutations survive the suite green, including "never
    skip integration waves" (prune deletes wave rows), "worktree-gone drops
    the row even with unresolved members," and "a branch found nowhere
    reads as merged." Each test below is written to fail against its named
    mutation; see the fix report for confirmation each one does."""

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)
        # A real, existing directory for the "worktree present" case, and a
        # path guaranteed never to have been created for "worktree gone" --
        # Path.exists() against real paths rather than mocking pathlib.
        self.existing_worktree = self.tmp.name
        self.gone_worktree = str(Path(self.tmp.name) / "never-created")

    @staticmethod
    def _board(wave):
        return {"meta": {}, "waves": [wave]}

    def test_integration_wave_rows_are_never_touched(self):
        # A row that would otherwise plainly qualify for dropping (a single
        # merged head, worktree gone) but sits in a wave with NO
        # "kind": "lane" -- a real integration wave, confirmed against the
        # live board: light-table-wave-july carries no "kind" key at all --
        # must survive completely untouched. Pins "never skip integration
        # waves."
        wave = {
            "id": "wave", "integrationBranch": "integ/wave",
            "rows": [{
                "label": "A", "featureBranch": "feat/a",
                "worktree": self.gone_worktree,
                "branches": [{"branch": "feat/a", "role": "head",
                              "mergeTarget": "integ/wave", "status": "open"}],
            }],
        }
        board = self._board(wave)
        with _patched_git({"feat/a": "merged"}):
            changed = wb._prune_lane_rows(board, Path("/unused"))
        self.assertFalse(changed)
        self.assertEqual(len(wave["rows"]), 1)

    def test_a_row_with_an_unresolved_member_is_kept_even_when_the_worktree_is_gone(self):
        # Pins "worktree-gone drops the row even with unresolved members."
        wave = {
            "id": "staging", "kind": "lane", "integrationBranch": "staging",
            "rows": [{
                "label": "A", "featureBranch": "feat/a",
                "worktree": self.gone_worktree,
                "branches": [
                    {"branch": "feat/a", "role": "head",
                     "mergeTarget": "staging", "status": "open"},
                    {"branch": "feat/spawn", "role": "spawn",
                     "mergeTarget": "feat/a", "status": "open"},
                ],
            }],
        }
        board = self._board(wave)
        with _patched_git({"feat/a": "merged", "feat/spawn": "open"}):
            changed = wb._prune_lane_rows(board, Path("/unused"))
        self.assertFalse(changed)
        self.assertEqual(len(wave["rows"]), 1)

    def test_all_members_resolved_drops_the_row(self):
        wave = {
            "id": "staging", "kind": "lane", "integrationBranch": "staging",
            "rows": [{
                "label": "A", "featureBranch": "feat/a",
                "worktree": self.existing_worktree,
                "branches": [
                    {"branch": "feat/a", "role": "head",
                     "mergeTarget": "staging", "status": "open"},
                    {"branch": "feat/spawn", "role": "spawn",
                     "mergeTarget": "feat/a", "status": "open"},
                ],
            }],
        }
        board = self._board(wave)
        with _patched_git({"feat/a": "merged", "feat/spawn": "merged"}):
            changed = wb._prune_lane_rows(board, Path("/unused"))
        self.assertTrue(changed)
        self.assertEqual(wave["rows"], [])

    def test_a_branch_found_nowhere_with_no_record_blocks_the_prune(self):
        # Pins "a branch found nowhere reads as merged" at the full
        # prune-decision layer: a gone, never-dispositioned branch must not
        # look "cleaned up." Realistic shape (a truly gone branch also
        # fails to fetch) -- see the next test for a version isolated from
        # that fetch_ok side channel, same caveat as MemberStatesTest's
        # sibling pair.
        wave = {
            "id": "staging", "kind": "lane", "integrationBranch": "staging",
            "rows": [{
                "label": "A", "featureBranch": "feat/a",
                "worktree": self.existing_worktree,
                "branches": [{"branch": "feat/a", "role": "head",
                              "mergeTarget": "staging", "status": "open"}],
            }],
        }
        board = self._board(wave)
        with _patched_git({"feat/a": "gone"}):
            changed = wb._prune_lane_rows(board, Path("/unused"))
        self.assertFalse(changed)
        self.assertEqual(len(wave["rows"]), 1)

    def test_a_branch_found_nowhere_blocks_the_prune_even_if_its_fetch_reported_ok(self):
        # Same isolation as MemberStatesTest's
        # test_a_branch_found_nowhere_reads_unknown_even_if_its_fetch_reported_ok,
        # one layer up: with the fetch_ok side channel neutralised (forced
        # to report success), this proves the prune decision itself -- not
        # an unrelated guard -- is what keeps an unrecorded, gone branch
        # from being pruned.
        wave = {
            "id": "staging", "kind": "lane", "integrationBranch": "staging",
            "rows": [{
                "label": "A", "featureBranch": "feat/a",
                "worktree": self.existing_worktree,
                "branches": [{"branch": "feat/a", "role": "head",
                              "mergeTarget": "staging", "status": "open"}],
            }],
        }
        board = self._board(wave)
        with mock.patch.multiple(
            wb,
            ref_exists=lambda ref, root=None: False,
            is_ancestor=lambda a, b, root=None: (_ for _ in ()).throw(
                AssertionError("is_ancestor must not be called when nothing resolved")
            ),
            git_ok=lambda args, cwd=None: True,
            # See the sibling MemberStatesTest for why the return value
            # here is inert: status is "open", so branch_gone cannot swing
            # the verdict. Supplied so the added remote probe has a fake to
            # call instead of the real network.
            branch_confirmed_absent_on_remote=lambda branch, root=None: True,
        ):
            changed = wb._prune_lane_rows(board, Path("/unused"))
        self.assertFalse(changed)
        self.assertEqual(len(wave["rows"]), 1)

    def test_finding_i5_happy_path_a_merged_and_deleted_branch_prunes(self):
        # The ordinary, correct flow this finding unblocks: merge the PR,
        # delete the branch, remove the worktree, and record it
        # (--status merged) before the branch disappeared.
        wave = {
            "id": "staging", "kind": "lane", "integrationBranch": "staging",
            "rows": [{
                "label": "A", "featureBranch": "feat/a",
                "worktree": self.gone_worktree,
                "branches": [{"branch": "feat/a", "role": "head",
                              "mergeTarget": "staging", "status": "merged"}],
            }],
        }
        board = self._board(wave)
        with _patched_git({"feat/a": "gone"}):
            changed = wb._prune_lane_rows(board, Path("/unused"))
        self.assertTrue(changed)
        self.assertEqual(wave["rows"], [])

    def test_an_unreachable_remote_blocks_the_prune_despite_a_recorded_merged_status(self):
        # The attack, wired all the way through to the actual row-deletion
        # decision: same shape as the happy path directly above (a stored
        # "merged" status, worktree already gone) but the branch is alive
        # and unmerged on an origin this run could not reach, not
        # genuinely deleted. Must NOT prune -- an unreachable remote is not
        # proof of anything, and trusting it here is exactly how a live,
        # unmerged branch gets silently orphaned (the harm this whole gate
        # exists to prevent).
        wave = {
            "id": "staging", "kind": "lane", "integrationBranch": "staging",
            "rows": [{
                "label": "A", "featureBranch": "feat/a",
                "worktree": self.gone_worktree,
                "branches": [{"branch": "feat/a", "role": "head",
                              "mergeTarget": "staging", "status": "merged"}],
            }],
        }
        board = self._board(wave)
        with _patched_git({"feat/a": "unreachable"}):
            changed = wb._prune_lane_rows(board, Path("/unused"))
        self.assertFalse(changed)
        self.assertEqual(len(wave["rows"]), 1)

    def test_a_row_with_no_members_and_a_gone_worktree_still_drops(self):
        # The pre-existing legacy fallback: row S on the live board carries
        # featureBranch: null and no branches[] -- no members to resolve at
        # all -- so pruning still keys off the worktree alone, same as
        # before the member-gating existed.
        wave = {
            "id": "staging", "kind": "lane", "integrationBranch": "staging",
            "rows": [{"label": "S", "featureBranch": None,
                      "worktree": self.gone_worktree}],
        }
        board = self._board(wave)
        with _patched_git({}):
            changed = wb._prune_lane_rows(board, Path("/unused"))
        self.assertTrue(changed)
        self.assertEqual(wave["rows"], [])

    def test_a_row_with_no_members_and_an_existing_worktree_is_kept(self):
        wave = {
            "id": "staging", "kind": "lane", "integrationBranch": "staging",
            "rows": [{"label": "S", "featureBranch": None,
                      "worktree": self.existing_worktree}],
        }
        board = self._board(wave)
        with _patched_git({}):
            changed = wb._prune_lane_rows(board, Path("/unused"))
        self.assertFalse(changed)
        self.assertEqual(len(wave["rows"]), 1)


class CreateIntegrationWaveTest(unittest.TestCase):
    """`create_integration_wave` is the sanctioned way to open a wave --
    before it existed, `register --target <new-id>` died with "integration
    waves must already exist" and the board's only wave had been
    hand-authored, which the protocol forbids.

    Tested as a pure function over a plain dict, matching every other class
    in this file: `cmd_wave_create` is thin glue over this plus
    `apply_write`, and nothing here touches git, the network, or the real
    board.
    """

    @staticmethod
    def _board_with_lanes():
        # Mirrors the live board's shape: an integration wave carrying NO
        # "kind" key, then the two standing lanes at the bottom.
        return {
            "meta": {"updatedAt": "2026-01-01"},
            "waves": [
                {
                    "id": "light-table-wave-july",
                    "integrationBranch": "integ/light-table-wave-july",
                    "waveStatus": "On device test",
                    "rows": [{"label": "A", "featureBranch": "feat/a"}],
                },
                {
                    "id": "staging", "kind": "lane", "integrationBranch": "staging",
                    "waveStatus": "Standing lane", "rows": [],
                },
                {
                    "id": "main", "kind": "lane", "integrationBranch": "main",
                    "waveStatus": "Standing lane", "rows": [],
                },
            ],
        }

    def test_a_fresh_wave_carries_the_expected_fields_and_no_kind_key(self):
        # The absence of "kind" is the ONLY thing distinguishing an
        # integration wave from a standing lane -- is_lane reads exactly
        # that, and _prune_lane_rows skips every wave for which it is
        # false. Writing "kind": "lane" here by mistake would make every
        # feature row in the new wave silently auto-prunable the moment its
        # head merged. Pinned explicitly rather than left implied by a
        # whole-dict comparison, so the failure names the cause.
        board = self._board_with_lanes()
        wave = wb.create_integration_wave(
            board,
            wave_id="post-2217-wave",
            integration_branch="integ/post-2217-wave",
            wave_status="In progress",
            staging_base="a6835a63",
        )
        self.assertNotIn("kind", wave)
        self.assertFalse(wb.is_lane(wave))
        self.assertEqual(
            wave,
            {
                "id": "post-2217-wave",
                "integrationBranch": "integ/post-2217-wave",
                "waveStatus": "In progress",
                "stagingBase": "a6835a63",
                "rows": [],
            },
        )
        # tip and deviceBuild are stamped by build-wave-board.py from live
        # git on every regeneration; hand-writing them here would bake in a
        # sha that is stale the moment the integ branch moves.
        self.assertNotIn("tip", wave)
        self.assertNotIn("deviceBuild", wave)

    def test_the_new_wave_is_inserted_before_the_first_lane(self):
        # A plain append would file the wave BELOW staging/main, and the
        # viewer renders waves[] in order.
        board = self._board_with_lanes()
        wb.create_integration_wave(
            board,
            wave_id="post-2217-wave",
            integration_branch="integ/post-2217-wave",
        )
        self.assertEqual(
            [w["id"] for w in board["waves"]],
            ["light-table-wave-july", "post-2217-wave", "staging", "main"],
        )
        self.assertIsNotNone(wb.find_wave_by_id(board, "post-2217-wave"))

    def test_a_board_with_no_lanes_at_all_appends(self):
        board = {"meta": {}, "waves": []}
        wb.create_integration_wave(
            board, wave_id="first-wave", integration_branch="integ/first-wave"
        )
        self.assertEqual([w["id"] for w in board["waves"]], ["first-wave"])

    def test_the_fresh_wave_is_immediately_registrable(self):
        # The two things cmd_register asks of a target: find_wave_by_id
        # resolves it (so register's "no wave or lane with id" die branch is
        # unreachable), and next_label_for_wave hands out A for the first row.
        board = self._board_with_lanes()
        wave = wb.create_integration_wave(
            board,
            wave_id="post-2217-wave",
            integration_branch="integ/post-2217-wave",
        )
        self.assertIsNotNone(wb.find_wave_by_id(board, "post-2217-wave"))
        self.assertEqual(wb.next_label_for_wave(wave), "A")

    def test_calling_twice_with_identical_arguments_is_a_no_op(self):
        # apply_write's retry loop re-applies the mutation from scratch
        # against a freshly fetched board on every attempt, so a second
        # identical apply must neither duplicate the wave nor raise.
        board = self._board_with_lanes()
        kwargs = {
            "wave_id": "post-2217-wave",
            "integration_branch": "integ/post-2217-wave",
            "wave_status": "In progress",
            "staging_base": "a6835a63",
        }
        first = wb.create_integration_wave(board, **kwargs)
        snapshot = copy.deepcopy(board)
        second = wb.create_integration_wave(board, **kwargs)
        self.assertIs(first, second)
        self.assertEqual(board, snapshot)
        self.assertEqual(
            [w["id"] for w in board["waves"]].count("post-2217-wave"), 1
        )

    def test_an_existing_id_that_is_a_lane_fails_loud(self):
        board = self._board_with_lanes()
        with self.assertRaises(wb.WaveboardError):
            wb.create_integration_wave(
                board, wave_id="staging", integration_branch="integ/staging"
            )

    def test_an_existing_wave_with_a_different_branch_fails_loud(self):
        # Silently repointing a live wave would strand every row already
        # registered against the old branch -- the same class of quiet
        # overwrite _apply_register_update exists to prevent.
        board = self._board_with_lanes()
        with self.assertRaises(wb.WaveboardError):
            wb.create_integration_wave(
                board,
                wave_id="light-table-wave-july",
                integration_branch="integ/something-else",
            )
        self.assertEqual(
            board["waves"][0]["integrationBranch"], "integ/light-table-wave-july"
        )

    def test_the_reserved_lane_ids_are_refused(self):
        # Refused on the id alone, before any lane of that name exists:
        # ensure_standing_lane owns "staging"/"main" outright.
        for reserved in ("staging", "main"):
            with self.subTest(reserved=reserved):
                board = {"meta": {}, "waves": []}
                with self.assertRaises(wb.WaveboardError):
                    wb.create_integration_wave(
                        board,
                        wave_id=reserved,
                        integration_branch=f"integ/{reserved}",
                    )
                self.assertEqual(board["waves"], [])

    def test_an_integration_branch_without_the_integ_prefix_is_refused(self):
        board = {"meta": {}, "waves": []}
        for branch in ("staging", "feat/thing", "integration/wave"):
            with self.subTest(branch=branch):
                with self.assertRaises(wb.WaveboardError):
                    wb.create_integration_wave(
                        board, wave_id="some-wave", integration_branch=branch
                    )
        self.assertEqual(board["waves"], [])

    def test_prune_leaves_the_new_waves_rows_alone(self):
        # The whole point of writing no "kind" key: a row in the new wave
        # that would plainly qualify for dropping in a LANE (merged head,
        # worktree gone) must survive untouched, because integration-wave
        # rows belong to the wave-close flow, not to prune. Mirrors
        # PruneLaneRowsTest.test_integration_wave_rows_are_never_touched,
        # but against a wave this function actually built.
        board = self._board_with_lanes()
        wave = wb.create_integration_wave(
            board,
            wave_id="post-2217-wave",
            integration_branch="integ/post-2217-wave",
        )
        wave["rows"].append({
            "label": "A", "featureBranch": "feat/a",
            "worktree": "/definitely/not/a/real/path/never-created",
            "branches": [{"branch": "feat/a", "role": "head",
                          "mergeTarget": "integ/post-2217-wave", "status": "open"}],
        })
        snapshot = copy.deepcopy(wave)
        with _patched_git({"feat/a": "merged"}):
            changed = wb._prune_lane_rows(board, Path("/unused"))
        self.assertFalse(changed)
        self.assertEqual(wave, snapshot)


if __name__ == "__main__":
    unittest.main()
