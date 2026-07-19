"""Unit tests for scripts/waveboard.py.

The helper is a single stdlib-only file invoked as
`python3 <(git show origin/main:scripts/waveboard.py)`, so it cannot import a
sibling module and cannot be imported as a package. It is loaded here by path.

Everything tested here is a PURE function over plain dicts with git facts
injected. Nothing in this file touches git, the network, or the real board.
"""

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


if __name__ == "__main__":
    unittest.main()
