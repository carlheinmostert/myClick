#!/usr/bin/env python3
"""Embed integration-wave-board.json into wave-board-viewer.html (offline-safe snapshot).

Also refreshes git-derived fields and computes per-row device-build status:
  - wave.tip from the integration branch (when available locally/remotely)
  - row.prs from gh pr list --head (when gh available); merges with manual prs[]
  - row.mergedAtSha from latest merged PR in prs (when gh is available)
  - row.onDeviceBuild by comparing mergedAtSha to deviceBuild.integTip
"""

from __future__ import annotations

import json
import re
import subprocess
import sys
from pathlib import Path
from typing import Any

ROOT = Path(__file__).resolve().parent.parent
JSON_PATH = ROOT / "docs/engineering/integration-wave-board.json"
HTML_PATH = ROOT / "docs/engineering/wave-board-viewer.html"

EMBED_START = "<!-- WAVE_BOARD_EMBED_START -->"
EMBED_END = "<!-- WAVE_BOARD_EMBED_END -->"


def run(cmd: list[str], *, cwd: Path | None = None) -> str | None:
    try:
        out = subprocess.run(
            cmd,
            cwd=cwd or ROOT,
            capture_output=True,
            text=True,
            check=False,
        )
    except OSError:
        return None
    if out.returncode != 0:
        return None
    return out.stdout.strip() or None


def git_short_sha(ref: str) -> str | None:
    raw = run(["git", "rev-parse", "--short=8", ref])
    return raw if raw else None


def git_is_ancestor(ancestor: str, descendant: str) -> bool | None:
    """True if ancestor is contained in descendant's history."""
    try:
        code = subprocess.run(
            ["git", "merge-base", "--is-ancestor", ancestor, descendant],
            cwd=ROOT,
            capture_output=True,
            check=False,
        ).returncode
    except OSError:
        return None
    if code == 0:
        return True
    if code == 1:
        return False
    return None


def resolve_ref(ref: str) -> str | None:
    for candidate in (ref, f"origin/{ref}"):
        full = run(["git", "rev-parse", candidate])
        if full:
            return full
    return None


def refresh_wave_tip(wave: dict[str, Any]) -> None:
    branch = wave.get("integrationBranch")
    if not branch:
        return
    # Prefer origin/* — local integ checkouts are often stale on docs branches.
    sha = git_short_sha(f"origin/{branch}") or git_short_sha(branch)
    if sha:
        wave["tip"] = sha


def row_prs(row: dict[str, Any]) -> list[int]:
    """All PR numbers for a row: prs[] if set, else [pr]. Ensures pr is included when both set."""
    nums: list[int] = []
    manual = row.get("prs")
    if isinstance(manual, list):
        for p in manual:
            if p is not None:
                nums.append(int(p))
    primary = row.get("pr")
    if primary is not None:
        p = int(primary)
        if p not in nums:
            nums.append(p)
    return sorted(set(nums))


def fetch_prs_for_branch(head: str, base: str) -> list[int]:
    # Use [.[].number] so jq emits a JSON array rather than newline-separated
    # integers; the latter breaks json.loads for multiple PRs and trips the
    # isinstance(data, list) guard for a single PR.
    raw = run(
        [
            "gh",
            "pr",
            "list",
            "--head",
            head,
            "--base",
            base,
            "--state",
            "all",
            "--json",
            "number",
            "-q",
            "[.[].number]",
        ]
    )
    if not raw:
        return []
    try:
        data = json.loads(raw)
    except json.JSONDecodeError:
        return []
    if not isinstance(data, list):
        return []
    return sorted({int(n) for n in data})


def sync_row_prs(row: dict[str, Any], integration_branch: str) -> None:
    """Merge manual prs[] with gh-discovered PRs for featureBranch head."""
    existing = row_prs(row)
    feature = row.get("featureBranch")
    discovered: list[int] = []
    if feature and integration_branch:
        discovered = fetch_prs_for_branch(feature, integration_branch)
    combined = sorted(set(existing) | set(discovered))
    if combined:
        row["prs"] = combined
        if not row.get("pr"):
            row["pr"] = combined[0]


def fetch_pr_merge_sha(pr: int) -> str | None:
    raw = run(["gh", "pr", "view", str(pr), "--json", "mergeCommit", "-q", ".mergeCommit.oid"])
    # jq outputs the literal string "null" when the PR has no mergeCommit (open/unmerged).
    if not raw or raw == "null":
        return None
    return git_short_sha(raw) or raw[:8]


def fetch_merged_at_sha(row: dict[str, Any]) -> str | None:
    if row.get("mergedAtSha"):
        return row["mergedAtSha"]
    prs = row_prs(row)
    if not prs:
        return None
    best_sha: str | None = None
    best_pr = -1
    for pr in prs:
        sha = fetch_pr_merge_sha(pr)
        if sha and pr > best_pr:
            best_pr = pr
            best_sha = sha
    return best_sha


def normalize_device_build(raw: Any) -> dict[str, Any] | None:
    if raw is None:
        return None
    if isinstance(raw, (int, str)):
        num = str(raw).strip()
        return {"number": num, "integTip": None, "installedAt": None} if num else None
    if isinstance(raw, dict):
        number = raw.get("number")
        integ_tip = raw.get("integTip")
        if number is None and not integ_tip:
            return None
        return {
            "number": str(number) if number is not None else None,
            "integTip": integ_tip,
            "installedAt": raw.get("installedAt"),
        }
    return None


def compute_on_device_build(
    row: dict[str, Any],
    *,
    device_build: dict[str, Any] | None,
    wave_tip: str | None,
) -> str | None:
    into = row.get("intoInteg")

    if into not in ("Merged", "merged"):
        if into in (None, "", "—"):
            # Smoke / whole-stack row
            if not device_build or not device_build.get("integTip"):
                return None
            if not wave_tip:
                return "Unknown"
            build_tip = device_build["integTip"]
            if build_tip == wave_tip:
                return "On phone"
            build_full = resolve_ref(build_tip)
            wave_full = resolve_ref(wave_tip)
            if build_full and wave_full:
                if build_full == wave_full:
                    return "On phone"
                on_phone = git_is_ancestor(build_full, wave_full)
                # build is an ancestor of wave → build is behind wave → needs rebuild.
                # The second guard (on_phone is True) was unreachable: the first guard
                # fires whenever on_phone is True because wave_full != build_full is
                # already established by the build_full == wave_full early return above.
                if on_phone is True:
                    return "Needs rebuild"
            return "Needs rebuild" if build_tip != wave_tip else "On phone"
        return "Not merged"

    if not device_build or not device_build.get("integTip"):
        return None

    merged_sha = row.get("mergedAtSha")
    build_tip = device_build["integTip"]
    if not merged_sha:
        return "Unknown"

    if merged_sha == build_tip:
        return "On phone"

    merged_full = resolve_ref(merged_sha)
    build_full = resolve_ref(build_tip)
    if not merged_full or not build_full:
        return "Unknown"

    if merged_full == build_full:
        return "On phone"

    on_phone = git_is_ancestor(merged_full, build_full)
    if on_phone is True:
        return "On phone"
    if on_phone is False:
        needs = git_is_ancestor(build_full, merged_full)
        if needs is True:
            return "Needs rebuild"
        return "Unknown"

    return "Unknown"


def sync_linked_test_statuses(wave: dict[str, Any]) -> None:
    """Tests with linkedTestId inherit status from the linked test in the same wave."""
    by_id: dict[str, dict[str, Any]] = {}
    for row in wave.get("rows", []):
        for test in row.get("tests", []):
            tid = test.get("id")
            if tid:
                by_id[tid] = test

    for row in wave.get("rows", []):
        for test in row.get("tests", []):
            linked = test.get("linkedTestId")
            if not linked:
                continue
            source = by_id.get(linked)
            if source:
                test["status"] = source.get("status", "Pending")


def enrich_data(data: dict[str, Any]) -> dict[str, Any]:
    for wave in data.get("waves", []):
        sync_linked_test_statuses(wave)
        refresh_wave_tip(wave)
        device_build = normalize_device_build(wave.get("deviceBuild"))
        wave["deviceBuild"] = device_build
        wave_tip = wave.get("tip")

        integration_branch = wave.get("integrationBranch") or ""
        for row in wave.get("rows", []):
            sync_row_prs(row, integration_branch)
            if row.get("intoInteg") in ("Merged", "merged") and row_prs(row):
                merged = fetch_merged_at_sha(row)
                if merged:
                    row["mergedAtSha"] = merged
            row["onDeviceBuild"] = compute_on_device_build(
                row,
                device_build=device_build,
                wave_tip=wave_tip,
            )

    return data


def embed_html(data: dict[str, Any]) -> None:
    payload = json.dumps(data, indent=2, ensure_ascii=False)
    # Prevent </script> in JSON strings from terminating the HTML script block.
    payload = payload.replace("</", "<\\/")
    embed = (
        f"{EMBED_START}\n"
        f'<script type="application/json" id="wave-board-embedded">\n{payload}\n</script>\n'
        f"{EMBED_END}"
    )

    html = HTML_PATH.read_text(encoding="utf-8")
    pattern = re.compile(
        re.escape(EMBED_START) + r".*?" + re.escape(EMBED_END),
        re.DOTALL,
    )
    if not pattern.search(html):
        print("Embed markers not found in wave-board-viewer.html", file=sys.stderr)
        raise SystemExit(1)

    HTML_PATH.write_text(pattern.sub(embed, html, count=1), encoding="utf-8")


def main() -> int:
    if not JSON_PATH.is_file():
        print(f"Missing {JSON_PATH}", file=sys.stderr)
        return 1
    if not HTML_PATH.is_file():
        print(f"Missing {HTML_PATH}", file=sys.stderr)
        return 1

    try:
        data = json.loads(JSON_PATH.read_text(encoding="utf-8"))
    except (json.JSONDecodeError, UnicodeDecodeError) as exc:
        print(f"Cannot parse {JSON_PATH}: {exc}", file=sys.stderr)
        return 1
    data = enrich_data(data)
    JSON_PATH.write_text(json.dumps(data, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")
    try:
        embed_html(data)
    except (UnicodeDecodeError, OSError) as exc:
        print(f"Cannot read/write {HTML_PATH}: {exc}", file=sys.stderr)
        return 1
    print(f"Updated {JSON_PATH.name} and embedded into {HTML_PATH.name}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
