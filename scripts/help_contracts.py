#!/usr/bin/env python3
"""Validate myClick feature contracts and build the Help-safe projection."""

from __future__ import annotations

import argparse
import hashlib
import json
import os
import re
import subprocess
import sys
from collections import defaultdict
from functools import lru_cache
from pathlib import Path
from typing import Any

import yaml
from jsonschema import Draft202012Validator

ROOT = Path(__file__).resolve().parents[1]
CONTRACT_ROOT = ROOT / "help-contracts"
SCHEMA_PATH = CONTRACT_ROOT / "schema" / "v1.json"
INVENTORY_PATH = CONTRACT_ROOT / "inventory.yaml"
DISCREPANCY_ROOT = CONTRACT_ROOT / "discrepancies"
DEFAULT_PROJECTION = CONTRACT_ROOT / "generated" / "app-contracts.json"
CONTRACT_NAME = "help-contract.yaml"
HELP_PR_RE = re.compile(r"https://github\.com/carlheinmostert/myclick-help/pull/\d+")
PRIVATE_MARKERS = (
    "ios/", "web/", ".swift", ".py", "evidence", "observed_ref", "planned",
    "code_behavior_evidence", '"tests":', '"source":',
)


class ContractError(RuntimeError):
    pass


def load_yaml(path: Path) -> dict[str, Any]:
    try:
        value = yaml.safe_load(path.read_text(encoding="utf-8"))
    except yaml.YAMLError as exc:
        raise ContractError(f"{path.relative_to(ROOT)}: unsafe or invalid YAML: {exc}") from exc
    if not isinstance(value, dict):
        raise ContractError(f"{path.relative_to(ROOT)}: expected a YAML mapping")
    return value


def relative(path: Path) -> str:
    return path.relative_to(ROOT).as_posix()


def contract_paths() -> list[Path]:
    return sorted(path for path in ROOT.rglob(CONTRACT_NAME) if ".git" not in path.parts)


def load_contracts() -> list[tuple[Path, dict[str, Any]]]:
    schema = json.loads(SCHEMA_PATH.read_text(encoding="utf-8"))
    validator = Draft202012Validator(schema)
    loaded: list[tuple[Path, dict[str, Any]]] = []
    ids: set[str] = set()
    facts: set[str] = set()
    for path in contract_paths():
        contract = load_yaml(path)
        issues = sorted(validator.iter_errors(contract), key=lambda issue: list(issue.path))
        if issues:
            detail = "; ".join(
                f"{'.'.join(map(str, issue.path)) or '<root>'}: {issue.message}" for issue in issues
            )
            raise ContractError(f"{relative(path)}: schema errors: {detail}")
        cid = contract["id"]
        if cid in ids:
            raise ContractError(f"duplicate contract id: {cid}")
        ids.add(cid)
        for item in contract["implemented"]["facts"]:
            key = f"{cid}.{item['id']}"
            if key in facts:
                raise ContractError(f"duplicate fact id: {key}")
            facts.add(key)
            evidence = item["evidence"]
            if item["load_bearing"] and not evidence["tests"]:
                raise ContractError(f"{key}: load-bearing fact requires automated test evidence")
            for kind in ("code", "tests"):
                for value in evidence[kind]:
                    evidence_path = ROOT / value.split("#", 1)[0]
                    if not evidence_path.is_file():
                        raise ContractError(f"{key}: missing {kind} evidence path {value}")
        loaded.append((path, contract))
    if not loaded:
        raise ContractError("no help-contract.yaml files found")
    return loaded


_GLOB_TOKEN = re.compile(r"\*\*/|\*\*|\*|\?|\[!?]?[^]]*]")


@lru_cache(maxsize=None)
def _glob_regex(pattern: str) -> re.Pattern[str]:
    parts: list[str] = []
    index = 0
    for token in _GLOB_TOKEN.finditer(pattern):
        parts.append(re.escape(pattern[index:token.start()]))
        text = token.group()
        if text == "**/":
            parts.append(r"(?:[^/]+/)*")
        elif text == "**":
            parts.append(r".*")
        elif text == "*":
            parts.append(r"[^/]*")
        elif text == "?":
            parts.append(r"[^/]")
        else:
            body = text[1:-1]
            if body.startswith("!"):
                body = "^" + body[1:]
            parts.append("[" + body.replace("\\", "\\\\") + "]")
        index = token.end()
    parts.append(re.escape(pattern[index:]))
    return re.compile("".join(parts))


def glob_matches(pattern: str, path: str) -> bool:
    """Report whether `path` falls under `pattern`.

    This is the pure-path reading of the one glob dialect this tool uses, and it must
    stay identical to `expand_glob`, which enumerates the same globs with `Path.glob`:
    `*` and `?` stop at a `/`, and only `**/` spans directories. `owner_for` cannot call
    `expand_glob` because it has to answer for changed paths that no longer exist on
    disk, such as deletions; matching with `fnmatch` instead let `*` cross a `/`, so the
    root-level `ios/MyClick/*.swift` claim owned every nested module file and named
    app-shell on every app PR. `test_owner_for_agrees_with_inventory_expansion` pins the
    two readings together against the real contracts.
    """
    return _glob_regex(pattern).fullmatch(path) is not None


def expand_glob(pattern: str) -> set[str]:
    return {relative(path) for path in ROOT.glob(pattern) if path.is_file()}


def inventory_report(contracts: list[tuple[Path, dict[str, Any]]]) -> dict[str, Any]:
    inventory = load_yaml(INVENTORY_PATH)
    included: set[str] = set()
    for pattern in inventory.get("include", []):
        included.update(expand_glob(pattern))
    exclusions: dict[str, str] = {}
    for exclusion in inventory.get("exclusions", []):
        reason = str(exclusion.get("reason", "")).strip()
        if len(reason) < 12:
            raise ContractError(f"inventory exclusion {exclusion.get('glob')!r} needs a specific reason")
        for path in expand_glob(str(exclusion["glob"])):
            exclusions[path] = reason
    owners: dict[str, list[str]] = defaultdict(list)
    dead_globs: list[str] = []
    for _, contract in contracts:
        for pattern in contract["owns"]:
            matches = expand_glob(pattern)
            if not matches:
                dead_globs.append(f"{contract['id']}:{pattern}")
            for path in matches:
                owners[path].append(contract["id"])
    overlaps = {path: values for path, values in owners.items() if len(values) > 1}
    gaps = sorted(path for path in included if path not in owners and path not in exclusions)
    excluded = sorted(path for path in included if path in exclusions and path not in owners)
    if dead_globs:
        raise ContractError("owns globs matched no files: " + ", ".join(dead_globs))
    if overlaps:
        detail = "; ".join(f"{path} -> {','.join(values)}" for path, values in sorted(overlaps.items()))
        raise ContractError(f"ownership overlap: {detail}")
    if gaps:
        raise ContractError("inventory gaps: " + ", ".join(gaps))
    return {
        "contracts": len(contracts),
        "facts": sum(len(contract["implemented"]["facts"]) for _, contract in contracts),
        "user_visible_files": len(included),
        "covered_files": len([path for path in included if path in owners]),
        "excluded_files": len(excluded),
        "gaps": 0,
        "excluded": [{"path": path, "reason": exclusions[path]} for path in excluded],
    }


def discrepancies() -> list[dict[str, Any]]:
    records: list[dict[str, Any]] = []
    seen: set[str] = set()
    for path in sorted(DISCREPANCY_ROOT.glob("*.yaml")):
        item = load_yaml(path)
        required = {"id", "contract", "fact", "load_bearing", "state", "summary", "resolution"}
        missing = required - item.keys()
        if missing:
            raise ContractError(f"{relative(path)}: missing discrepancy fields {sorted(missing)}")
        if item["id"] in seen:
            raise ContractError(f"duplicate discrepancy id: {item['id']}")
        seen.add(item["id"])
        if item["state"] not in {"open", "resolved"}:
            raise ContractError(f"{item['id']}: state must be open or resolved")
        if item["state"] == "resolved":
            resolution = item.get("resolution") or {}
            if not resolution.get("decision") or not resolution.get("linked_commit"):
                raise ContractError(f"{item['id']}: resolved discrepancy requires decision and linked_commit")
        for field in ("code_behavior_evidence", "tests"):
            for evidence in item.get(field, []):
                if not (ROOT / str(evidence).split("#", 1)[0]).is_file():
                    raise ContractError(f"{item['id']}: missing {field} path {evidence}")
        records.append(item)
    return records


def fact_hash(contract_id: str, fact: dict[str, Any], since_build: str) -> str:
    public = {
        "contract_id": contract_id,
        "fact_id": fact["id"],
        "statement": fact["statement"],
        "load_bearing": fact["load_bearing"],
        "roles": sorted(fact["roles"]),
        "screens": sorted(fact["screens"]),
        "since_build": since_build,
    }
    canonical = json.dumps(public, sort_keys=True, separators=(",", ":"), ensure_ascii=False)
    return hashlib.sha256(canonical.encode("utf-8")).hexdigest()


def build_projection(contracts: list[tuple[Path, dict[str, Any]]]) -> dict[str, Any]:
    projected = []
    for _, contract in sorted(contracts, key=lambda item: item[1]["id"]):
        implemented = contract["implemented"]
        projected.append({
            "id": contract["id"],
            "title": contract["title"],
            "wave": contract["wave"],
            "build": implemented["since_build"],
            "purpose": implemented["purpose"],
            "mental_model": implemented["mental_model"],
            "why_it_works_this_way": implemented["why_it_works_this_way"],
            "facts": [{
                "id": fact["id"],
                "statement": fact["statement"],
                "load_bearing": fact["load_bearing"],
                "roles": sorted(fact["roles"]),
                "screens": sorted(fact["screens"]),
                "hash": fact_hash(contract["id"], fact, implemented["since_build"]),
            } for fact in sorted(implemented["facts"], key=lambda value: value["id"])],
            "honest_limits": implemented["honest_limits"],
            "failures": implemented["failures"],
            "help": {
                "atoms": sorted(contract["help"]["atoms"]),
                "concepts": sorted(contract["help"]["concepts"]),
                "icons": sorted(contract["help"]["icons"]),
            },
        })
    projection = {"schema_version": 1, "generator": "myclick-help-contracts/v1", "contracts": projected}
    serialized = json.dumps(projection, sort_keys=True)
    for marker in PRIVATE_MARKERS:
        if marker in serialized:
            raise ContractError(f"safe projection leaked forbidden marker {marker!r}")
    return projection


def write_projection(projection: dict[str, Any], output: Path) -> None:
    output.parent.mkdir(parents=True, exist_ok=True)
    output.write_text(json.dumps(projection, indent=2, sort_keys=True, ensure_ascii=False) + "\n", encoding="utf-8")


def changed_files(base_ref: str) -> set[str]:
    result = subprocess.run(
        ["git", "diff", "--name-only", f"{base_ref}...HEAD"],
        cwd=ROOT, check=True, capture_output=True, text=True,
    )
    return {line.strip() for line in result.stdout.splitlines() if line.strip()}


def owner_for(path: str, contracts: list[tuple[Path, dict[str, Any]]]) -> list[tuple[Path, dict[str, Any]]]:
    return [
        (contract_path, contract)
        for contract_path, contract in contracts
        if any(glob_matches(pattern, path) for pattern in contract["owns"])
    ]


def validate_impact(
    contracts: list[tuple[Path, dict[str, Any]]],
    changed: set[str],
    exemption: str | None,
    help_pr: str | None,
) -> None:
    impacted: dict[str, tuple[Path, dict[str, Any]]] = {}
    for path in sorted(changed):
        for contract_path, contract in owner_for(path, contracts):
            impacted[contract["id"]] = (contract_path, contract)
    if not impacted:
        return
    changed_contracts = {path for path in changed if path.endswith(CONTRACT_NAME)}
    missing = [
        cid for cid, (path, _) in impacted.items()
        if relative(path) not in changed_contracts
    ]
    if missing:
        if not exemption or len(exemption.strip()) < 20:
            raise ContractError(
                "user-visible behavior changed without its contract: "
                + ", ".join(sorted(missing))
                + "; update the contract or provide `help-impact: none - <specific reason>`"
            )
        return
    load_bearing_changed = any(
        any(fact["load_bearing"] for fact in contract["implemented"]["facts"])
        for _, contract in impacted.values()
    )
    if load_bearing_changed and (not help_pr or not HELP_PR_RE.fullmatch(help_pr.strip())):
        raise ContractError("load-bearing contract change requires `help-pr: https://github.com/carlheinmostert/myclick-help/pull/N`")


def validate(enforce: bool = False) -> tuple[list[tuple[Path, dict[str, Any]]], dict[str, Any], list[dict[str, Any]]]:
    contracts = load_contracts()
    report = inventory_report(contracts)
    records = discrepancies()
    blockers = [item for item in records if item["state"] == "open" and item["load_bearing"]]
    if enforce and blockers:
        raise ContractError("enforcement blocked by unresolved load-bearing discrepancies: " + ", ".join(item["id"] for item in blockers))
    return contracts, report, records


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser()
    parser.add_argument("command", choices=("validate", "build", "check-deterministic", "impact", "activation-check", "report"))
    parser.add_argument("--output", type=Path, default=DEFAULT_PROJECTION)
    parser.add_argument("--base-ref", default="origin/main")
    parser.add_argument("--changed-file-list", type=Path)
    parser.add_argument("--exemption")
    parser.add_argument("--help-pr")
    return parser.parse_args()


def main() -> int:
    args = parse_args()
    try:
        enforce = args.command == "activation-check"
        contracts, report, records = validate(enforce=enforce)
        projection = build_projection(contracts)
        if args.command == "build":
            write_projection(projection, args.output)
        elif args.command == "check-deterministic":
            expected = json.dumps(projection, indent=2, sort_keys=True, ensure_ascii=False) + "\n"
            if not args.output.is_file() or args.output.read_text(encoding="utf-8") != expected:
                raise ContractError(f"{args.output}: stale or non-deterministic; run build")
        elif args.command == "impact":
            if args.changed_file_list:
                changed = {line.strip() for line in args.changed_file_list.read_text(encoding="utf-8").splitlines() if line.strip()}
            else:
                changed = changed_files(args.base_ref)
            validate_impact(contracts, changed, args.exemption, args.help_pr)
        elif args.command == "activation-check":
            if os.environ.get("HELP_PROJECTION_APP_ID", "").strip() == "" or os.environ.get("HELP_PROJECTION_PRIVATE_KEY", "").strip() == "":
                raise ContractError("enforcement activation requires HELP_PROJECTION_APP_ID and HELP_PROJECTION_PRIVATE_KEY")
        if args.command in {"validate", "report", "activation-check"}:
            blockers = [item["id"] for item in records if item["state"] == "open" and item["load_bearing"]]
            print(json.dumps({**report, "open_load_bearing_discrepancies": blockers}, indent=2, sort_keys=True))
        return 0
    except (ContractError, json.JSONDecodeError, OSError, subprocess.CalledProcessError) as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
