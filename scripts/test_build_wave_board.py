#!/usr/bin/env python3
"""Unit tests for build-wave-board.py.

Tests cover the pure functions that have no external dependencies (git/gh):
  - row_prs
  - normalize_device_build
  - sync_linked_test_statuses
  - compute_on_device_build (with mocked git calls)
  - fetch_prs_for_branch parsing
  - fetch_pr_merge_sha "null" guard
"""

import importlib.util
import json
import sys
import unittest
from pathlib import Path
from unittest.mock import MagicMock, patch

# The module filename uses hyphens which prevent normal import; load by path.
_spec = importlib.util.spec_from_file_location(
    "build_wave_board", Path(__file__).parent / "build-wave-board.py"
)
bwb = importlib.util.module_from_spec(_spec)  # type: ignore[arg-type]
_spec.loader.exec_module(bwb)  # type: ignore[union-attr]


class TestRowPrs(unittest.TestCase):
    def test_empty_row_returns_empty(self):
        self.assertEqual(bwb.row_prs({}), [])

    def test_single_pr_field(self):
        self.assertEqual(bwb.row_prs({"pr": 5}), [5])

    def test_prs_list_only(self):
        self.assertEqual(bwb.row_prs({"prs": [3, 1, 2]}), [1, 2, 3])

    def test_prs_list_and_pr_deduped(self):
        # pr is already in prs — should not appear twice
        self.assertEqual(bwb.row_prs({"prs": [5, 6], "pr": 5}), [5, 6])

    def test_prs_list_and_pr_merged(self):
        # pr not in prs[] — must be included
        self.assertEqual(bwb.row_prs({"prs": [6], "pr": 7}), [6, 7])

    def test_prs_list_with_none_entries_ignored(self):
        self.assertEqual(bwb.row_prs({"prs": [None, 3, None]}), [3])

    def test_string_pr_numbers_coerced(self):
        self.assertEqual(bwb.row_prs({"pr": "12"}), [12])


class TestNormalizeDeviceBuild(unittest.TestCase):
    def test_none_returns_none(self):
        self.assertIsNone(bwb.normalize_device_build(None))

    def test_integer_becomes_dict(self):
        result = bwb.normalize_device_build(42)
        self.assertEqual(result, {"number": "42", "integTip": None, "installedAt": None})

    def test_string_becomes_dict(self):
        result = bwb.normalize_device_build("1131")
        self.assertEqual(result["number"], "1131")

    def test_empty_string_returns_none(self):
        self.assertIsNone(bwb.normalize_device_build(""))

    def test_dict_passthrough(self):
        raw = {"number": "5", "integTip": "abc12345", "installedAt": "2026-07-01"}
        result = bwb.normalize_device_build(raw)
        self.assertEqual(result["integTip"], "abc12345")
        self.assertEqual(result["installedAt"], "2026-07-01")

    def test_dict_missing_both_number_and_integ_tip_returns_none(self):
        self.assertIsNone(bwb.normalize_device_build({"number": None, "integTip": None}))

    def test_dict_with_only_integ_tip_kept(self):
        result = bwb.normalize_device_build({"integTip": "abc"})
        self.assertIsNotNone(result)
        self.assertEqual(result["integTip"], "abc")


class TestSyncLinkedTestStatuses(unittest.TestCase):
    def _make_wave(self, rows):
        return {"rows": rows}

    def test_linked_test_inherits_status(self):
        wave = self._make_wave([
            {"tests": [{"id": "T1", "status": "Pass"}]},
            {"tests": [{"linkedTestId": "T1", "status": "Pending"}]},
        ])
        bwb.sync_linked_test_statuses(wave)
        self.assertEqual(wave["rows"][1]["tests"][0]["status"], "Pass")

    def test_unknown_linked_id_unchanged(self):
        wave = self._make_wave([
            {"tests": [{"linkedTestId": "MISSING", "status": "Pending"}]},
        ])
        bwb.sync_linked_test_statuses(wave)
        # Should not raise; status unchanged.
        self.assertEqual(wave["rows"][0]["tests"][0]["status"], "Pending")

    def test_no_linked_id_unchanged(self):
        wave = self._make_wave([
            {"tests": [{"id": "T1", "status": "Pass"}]},
        ])
        bwb.sync_linked_test_statuses(wave)
        self.assertEqual(wave["rows"][0]["tests"][0]["status"], "Pass")

    def test_empty_wave_no_error(self):
        bwb.sync_linked_test_statuses({})


class TestFetchPrsForBranchParsing(unittest.TestCase):
    """Test the json-parsing logic in fetch_prs_for_branch."""

    def _call_with_raw(self, raw_output):
        with patch.object(bwb, "run", return_value=raw_output):
            return bwb.fetch_prs_for_branch("feat/x", "staging")

    def test_valid_json_array_parsed(self):
        self.assertEqual(self._call_with_raw("[3, 1, 2]"), [1, 2, 3])

    def test_none_returns_empty(self):
        self.assertEqual(self._call_with_raw(None), [])

    def test_newline_separated_integers_handled(self):
        # Old jq query .[].number emits "3\n1\n2" — invalid JSON, should return []
        # New query [.[].number] emits "[3,1,2]" — valid.
        # This test confirms the old broken format still returns [] (graceful fallback).
        self.assertEqual(self._call_with_raw("3\n1\n2"), [])

    def test_single_integer_not_a_list_returns_empty(self):
        # If jq emits a bare integer (not wrapped in []), isinstance(data, list) guard applies.
        self.assertEqual(self._call_with_raw("5"), [])

    def test_empty_array_returns_empty(self):
        self.assertEqual(self._call_with_raw("[]"), [])

    def test_not_a_list_returns_empty(self):
        self.assertEqual(self._call_with_raw('{"number": 5}'), [])


class TestFetchPrMergeSha(unittest.TestCase):
    """Test the 'null' guard in fetch_pr_merge_sha."""

    def _call_with_raw(self, raw_output, git_sha=None):
        with patch.object(bwb, "run", side_effect=[raw_output, git_sha]):
            return bwb.fetch_pr_merge_sha(1)

    def test_null_string_returns_none(self):
        # jq returns literal "null" for open/unmerged PRs — must not return "null"[:8]
        with patch.object(bwb, "run", return_value="null"):
            result = bwb.fetch_pr_merge_sha(1)
        self.assertIsNone(result)

    def test_none_returns_none(self):
        with patch.object(bwb, "run", return_value=None):
            result = bwb.fetch_pr_merge_sha(1)
        self.assertIsNone(result)

    def test_real_sha_returns_short_sha(self):
        full_sha = "abcdef1234567890" * 2
        with patch.object(bwb, "run", side_effect=[full_sha, "abcdef12"]):
            result = bwb.fetch_pr_merge_sha(1)
        self.assertEqual(result, "abcdef12")

    def test_short_sha_fallback_when_git_fails(self):
        # git rev-parse fails (returns None) — fallback to raw[:8]
        with patch.object(bwb, "run", side_effect=["abcdef12345678", None]):
            result = bwb.fetch_pr_merge_sha(1)
        self.assertEqual(result, "abcdef12")


class TestGitIsAncestorOSError(unittest.TestCase):
    """git_is_ancestor must not propagate OSError."""

    def test_os_error_returns_none(self):
        with patch("subprocess.run", side_effect=OSError("git not found")):
            result = bwb.git_is_ancestor("abc", "def")
        self.assertIsNone(result)

    def test_ancestor_returns_true(self):
        mock = MagicMock()
        mock.returncode = 0
        with patch("subprocess.run", return_value=mock):
            self.assertIs(bwb.git_is_ancestor("abc", "def"), True)

    def test_not_ancestor_returns_false(self):
        mock = MagicMock()
        mock.returncode = 1
        with patch("subprocess.run", return_value=mock):
            self.assertIs(bwb.git_is_ancestor("abc", "def"), False)

    def test_other_returncode_returns_none(self):
        mock = MagicMock()
        mock.returncode = 128
        with patch("subprocess.run", return_value=mock):
            self.assertIsNone(bwb.git_is_ancestor("abc", "def"))


class TestComputeOnDeviceBuildSmokeRow(unittest.TestCase):
    """Smoke-row (intoInteg is None/'') logic — verifies the dead-code fix."""

    def _row(self, into=None, merged_sha=None):
        r = {}
        if into is not None:
            r["intoInteg"] = into
        if merged_sha:
            r["mergedAtSha"] = merged_sha
        return r

    def _build(self, integ_tip):
        return {"integTip": integ_tip, "number": "1"}

    def test_no_device_build_returns_none(self):
        result = bwb.compute_on_device_build(
            self._row(), device_build=None, wave_tip="abc"
        )
        self.assertIsNone(result)

    def test_no_wave_tip_returns_unknown(self):
        result = bwb.compute_on_device_build(
            self._row(), device_build=self._build("abc"), wave_tip=None
        )
        self.assertEqual(result, "Unknown")

    def test_matching_tips_returns_on_phone(self):
        result = bwb.compute_on_device_build(
            self._row(), device_build=self._build("abc123"), wave_tip="abc123"
        )
        self.assertEqual(result, "On phone")

    def test_not_merged_row_returns_not_merged(self):
        result = bwb.compute_on_device_build(
            {"intoInteg": "In progress"},
            device_build=self._build("abc"),
            wave_tip="abc",
        )
        self.assertEqual(result, "Not merged")


class TestMainErrorHandling(unittest.TestCase):
    """main() must handle malformed JSON gracefully."""

    def test_malformed_json_returns_1(self):
        with (
            patch.object(Path, "is_file", return_value=True),
            patch.object(Path, "read_text", return_value="NOT JSON"),
        ):
            result = bwb.main()
        self.assertEqual(result, 1)

    def test_unicode_error_returns_1(self):
        with (
            patch.object(Path, "is_file", return_value=True),
            patch.object(Path, "read_text", side_effect=UnicodeDecodeError("utf-8", b"", 0, 1, "reason")),
        ):
            result = bwb.main()
        self.assertEqual(result, 1)


if __name__ == "__main__":
    unittest.main()
