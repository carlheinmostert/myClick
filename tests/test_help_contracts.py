from __future__ import annotations

import copy
import importlib.util
import json
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch


MODULE_PATH = Path(__file__).resolve().parents[1] / "scripts" / "help_contracts.py"
SPEC = importlib.util.spec_from_file_location("help_contracts", MODULE_PATH)
help_contracts = importlib.util.module_from_spec(SPEC)
assert SPEC.loader
SPEC.loader.exec_module(help_contracts)


def sample_contract(contract_id: str = "example") -> dict:
    return {
        "schema_version": 1,
        "id": contract_id,
        "title": "Example",
        "wave": 1,
        "owns": ["feature/**/*.swift"],
        "implemented": {
            "since_build": "100",
            "purpose": "Explain a current behavior.",
            "mental_model": "One current behavior.",
            "why_it_works_this_way": "It is observable.",
            "facts": [{
                "id": "current-fact",
                "statement": "The current behavior is visible.",
                "load_bearing": True,
                "roles": ["member"],
                "screens": ["home"],
                "evidence": {"code": ["feature/View.swift"], "tests": ["tests/ViewTests.swift"]},
            }],
            "honest_limits": ["One honest limit."],
            "failures": ["One loud failure."],
        },
        "planned": {"status": "proposed", "references": ["internal future design"]},
        "help": {"atoms": ["example-atom"], "concepts": ["example"], "icons": []},
    }


class HelpContractTests(unittest.TestCase):
    def contract_path(self) -> Path:
        return help_contracts.ROOT / "feature/help-contract.yaml"

    def test_fact_hash_is_deterministic(self):
        contract = sample_contract()
        fact = contract["implemented"]["facts"][0]
        self.assertEqual(
            help_contracts.fact_hash("example", fact, "100"),
            help_contracts.fact_hash("example", copy.deepcopy(fact), "100"),
        )

    def test_fact_hash_changes_with_statement(self):
        contract = sample_contract()
        fact = contract["implemented"]["facts"][0]
        changed = copy.deepcopy(fact)
        changed["statement"] = "Changed."
        self.assertNotEqual(
            help_contracts.fact_hash("example", fact, "100"),
            help_contracts.fact_hash("example", changed, "100"),
        )

    def test_projection_excludes_planned_and_evidence(self):
        projection = help_contracts.build_projection([(Path("help-contract.yaml"), sample_contract())])
        text = json.dumps(projection)
        self.assertNotIn("internal future design", text)
        self.assertNotIn("View.swift", text)
        self.assertNotIn("ViewTests.swift", text)

    def test_projection_contains_acknowledgeable_hash(self):
        projection = help_contracts.build_projection([(Path("help-contract.yaml"), sample_contract())])
        value = projection["contracts"][0]["facts"][0]["hash"]
        self.assertRegex(value, r"^[0-9a-f]{64}$")

    def test_owns_star_does_not_cross_a_directory_separator(self):
        contract = sample_contract()
        contract["owns"] = ["ios/MyClick/*.swift"]
        contracts = [(self.contract_path(), contract)]
        owned = help_contracts.owner_for("ios/MyClick/Foo.swift", contracts)
        self.assertEqual([value["id"] for _, value in owned], ["example"])
        self.assertEqual(help_contracts.owner_for("ios/MyClick/Backend/ApiClient.swift", contracts), [])

    def test_owns_double_star_still_spans_directories(self):
        contract = sample_contract()
        contracts = [(self.contract_path(), contract)]
        for path in ("feature/View.swift", "feature/deep/nested/View.swift"):
            owned = help_contracts.owner_for(path, contracts)
            self.assertEqual([value["id"] for _, value in owned], ["example"], path)

    def test_owner_for_agrees_with_inventory_expansion(self):
        contracts = help_contracts.load_contracts()
        expected: dict[str, set[str]] = {}
        for _, contract in contracts:
            owned: set[str] = set()
            for pattern in contract["owns"]:
                owned |= help_contracts.expand_glob(pattern)
            expected[contract["id"]] = owned
        actual: dict[str, set[str]] = {contract["id"]: set() for _, contract in contracts}
        for path in set().union(*expected.values()):
            for _, contract in help_contracts.owner_for(path, contracts):
                actual[contract["id"]].add(path)
        self.assertEqual(actual, expected)

    def test_impact_requires_contract_touch(self):
        contract = sample_contract()
        with self.assertRaises(help_contracts.ContractError):
            help_contracts.validate_impact(
                [(self.contract_path(), contract)],
                {"feature/View.swift"},
                None,
                None,
            )

    def test_specific_exemption_allows_no_contract_touch(self):
        contract = sample_contract()
        help_contracts.validate_impact(
            [(self.contract_path(), contract)],
            {"feature/View.swift"},
            "Refactor only; rendered behavior and copy are unchanged.",
            None,
        )

    def test_short_exemption_is_rejected(self):
        contract = sample_contract()
        with self.assertRaises(help_contracts.ContractError):
            help_contracts.validate_impact(
                [(self.contract_path(), contract)],
                {"feature/View.swift"},
                "none",
                None,
            )

    def test_load_bearing_contract_change_requires_help_pr(self):
        contract = sample_contract()
        with self.assertRaises(help_contracts.ContractError):
            help_contracts.validate_impact(
                [(self.contract_path(), contract)],
                {"feature/View.swift", "feature/help-contract.yaml"},
                None,
                None,
            )

    def test_valid_help_pr_satisfies_link_gate(self):
        contract = sample_contract()
        help_contracts.validate_impact(
            [(self.contract_path(), contract)],
            {"feature/View.swift", "feature/help-contract.yaml"},
            None,
            "https://github.com/carlheinmostert/myclick-help/pull/123",
        )

    def test_wrong_repo_help_pr_is_rejected(self):
        contract = sample_contract()
        with self.assertRaises(help_contracts.ContractError):
            help_contracts.validate_impact(
                [(self.contract_path(), contract)],
                {"feature/View.swift", "feature/help-contract.yaml"},
                None,
                "https://github.com/example/other/pull/123",
            )

    def test_real_backfill_has_no_inventory_gaps(self):
        contracts = help_contracts.load_contracts()
        report = help_contracts.inventory_report(contracts)
        self.assertEqual(report["gaps"], 0)
        self.assertGreater(report["covered_files"], 250)

    def test_every_real_load_bearing_fact_has_existing_tests(self):
        for _, contract in help_contracts.load_contracts():
            for fact in contract["implemented"]["facts"]:
                if fact["load_bearing"]:
                    self.assertTrue(fact["evidence"]["tests"])
                    for path in fact["evidence"]["tests"]:
                        self.assertTrue((help_contracts.ROOT / path).is_file(), path)

    def test_decided_discrepancies_are_resolved_with_evidence(self):
        records = help_contracts.discrepancies()
        for discrepancy_id in (
            "mode-b-recognition-context-automatic-vs-manual",
            "normal-mode-help-vs-roadmap-only-code",
        ):
            record = next(item for item in records if item["id"] == discrepancy_id)
            self.assertEqual(record["state"], "resolved")
            self.assertTrue(record["resolution"]["decision"])
            self.assertTrue(record["resolution"]["linked_commit"])

    def test_resolved_discrepancy_requires_linked_commit(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            discrepancy_root = root / "discrepancies"
            discrepancy_root.mkdir()
            value = {
                "id": "resolved-without-proof",
                "contract": "example",
                "fact": "current-fact",
                "load_bearing": True,
                "state": "resolved",
                "summary": "A conflict.",
                "resolution": {"decision": "Choose code.", "linked_commit": None},
            }
            (discrepancy_root / "item.yaml").write_text(
                help_contracts.yaml.safe_dump(value), encoding="utf-8"
            )
            with patch.object(help_contracts, "DISCREPANCY_ROOT", discrepancy_root):
                with self.assertRaises(help_contracts.ContractError):
                    help_contracts.discrepancies()


if __name__ == "__main__":
    unittest.main()
