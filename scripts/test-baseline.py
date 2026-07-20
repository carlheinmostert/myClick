#!/usr/bin/env python3
"""Judge an xcodebuild log by the failing test SET, by name. Counts lie.

WHY THIS EXISTS
---------------
On 2026-07-20 a wave merge produced exactly 2 test failures. The baseline carried
forward in prose across sessions also said "2 failures". A count check would have
passed it. One of the two was a DIFFERENT test — `FloatingToolPillHitTests` had
started failing and `ViewfinderModelTests`' known flake had not appeared. The set
had changed while the count had not.

The baseline had been folklore: a sentence in a handover doc, re-typed session to
session, never re-measured. It was also wrong — it named two tests when three were
in play. This file replaces that sentence with a measurement.

Two further traps this encodes, both of which have burned this repo:

  * `xcodebuild ... | tail` reports exit 0 on a FAILED build — the pipe swallows the
    status. So `check` reads the `** TEST FAILED **` / `** BUILD FAILED **` marker
    out of the log rather than trusting anyone's exit code.
  * `CODE_SIGNING_ALLOWED=NO` runs ZERO tests while looking green. A run whose
    executed-count is 0, or wildly below the recorded total, is reported as
    SUSPECT rather than passed.

USAGE
-----
    xcodebuild test ... > run.log 2>&1        # redirect; never pipe to tail

    # after a run you have judged good, pin it:
    python3 scripts/test-baseline.py record --log run.log --commit "$(git rev-parse --short HEAD)"

    # on any later run:
    python3 scripts/test-baseline.py check --log run.log

`check` exits 0 when every failure is already in the baseline, 1 when any failure
is NEW. A test that stops failing is reported (the baseline is stale) but is not
an error — fixing something should never fail a check.

Consumed the way `waveboard.py` is, so a worktree on any branch reads one truth:

    python3 <(git show origin/main:scripts/test-baseline.py) check --log run.log
"""

import argparse
import json
import os
import re
import subprocess
import sys

# `Test Case '-[MyClickTests.SomeTests test_name]' failed (0.801 seconds).`
# XCTest only. A swift-testing suite would need a second pattern; none is in use
# here yet, and inventing one now would be untested code guarding nothing.
TEST_CASE = re.compile(r"^Test Case '-\[(\S+) (\S+)\]' (passed|failed)")

# `Executed 3131 tests, with 1 test skipped and 2 failures (0 unexpected) in 135.517 (136.620) seconds`
EXECUTED = re.compile(
    r"Executed (\d+) tests?, with (?:(\d+) tests? skipped and )?(\d+) failures?"
    r".*?in ([\d.]+)"
)

BASELINE_PATH = "docs/engineering/test-baseline.json"


def repo_root():
    """Walk up to the checkout root so the tool works from any subdirectory."""
    d = os.path.abspath(os.getcwd())
    while d != "/":
        if os.path.isdir(os.path.join(d, ".git")) or os.path.isfile(os.path.join(d, ".git")):
            return d
        d = os.path.dirname(d)
    return os.path.abspath(os.getcwd())


def parse(log_path):
    """Pull the failing SET, the totals, and the terminal marker out of a run log."""
    failed, passed = set(), set()
    executed = skipped = failures = None
    seconds = None
    marker = None

    with open(log_path, "r", errors="replace") as fh:
        for line in fh:
            m = TEST_CASE.match(line)
            if m:
                suite, name, verdict = m.group(1), m.group(2), m.group(3)
                (failed if verdict == "failed" else passed).add(f"{suite}.{name}")
                continue
            m = EXECUTED.search(line)
            if m:
                # The suite prints this once per target and again as a grand total;
                # the largest executed-count is the run as a whole.
                n = int(m.group(1))
                if executed is None or n > executed:
                    executed = n
                    skipped = int(m.group(2) or 0)
                    failures = int(m.group(3))
                    seconds = float(m.group(4))
                continue
            s = line.strip()
            if s.startswith("** TEST ") or s.startswith("** BUILD "):
                marker = s

    return {
        "failed": sorted(failed),
        "passed_count": len(passed),
        "executed": executed,
        "skipped": skipped,
        "failures": failures,
        "seconds": seconds,
        "marker": marker,
    }


def load_baseline(root):
    """Read the baseline, falling back to origin/main when the worktree lacks it.

    The tool is meant to be run from ANY worktree — that is the whole point of
    consuming it the way `waveboard.py` is consumed. But the baseline JSON lives on
    `main`, and a code worktree cut from an integration branch does not carry it. The
    first agent to use this hit exactly that and reported the error as "no baseline",
    which reads as "nobody has recorded one" rather than "you are in the wrong
    directory" — so it looked like the tool's own data was missing.
    """
    path = os.path.join(root, BASELINE_PATH)
    if os.path.isfile(path):
        with open(path) as fh:
            return json.load(fh)

    # Not in this worktree — read it out of origin/main, which is where it lives.
    try:
        blob = subprocess.run(
            ["git", "show", f"origin/main:{BASELINE_PATH}"],
            cwd=root, capture_output=True, text=True, check=True,
        ).stdout
        return json.loads(blob)
    except (subprocess.CalledProcessError, json.JSONDecodeError, FileNotFoundError):
        sys.exit(
            f"no baseline: {BASELINE_PATH} is absent from this worktree AND from "
            f"origin/main.\n"
            f"  If you are in a code worktree this is expected — the file lives on main.\n"
            f"  Try: git fetch origin main, then re-run.\n"
            f"  If it genuinely has never been recorded, run `record` from a main checkout."
        )


def cmd_record(args):
    root = repo_root()
    run = parse(args.log)
    if run["executed"] is None:
        sys.exit("refusing to record: the log contains no 'Executed N tests' line")
    if run["executed"] == 0:
        sys.exit("refusing to record: ZERO tests executed (CODE_SIGNING_ALLOWED=NO?)")

    path = os.path.join(root, BASELINE_PATH)
    existing = {}
    if os.path.isfile(path):
        with open(path) as fh:
            existing = json.load(fh)

    doc = {
        "_comment": (
            "MEASURED, not remembered. Regenerate with scripts/test-baseline.py record. "
            "known_failing = fails every run at the recorded commit. known_flaky = "
            "load-sensitive, may or may not appear; never treat its absence as a fix."
        ),
        "recorded_at_commit": args.commit or existing.get("recorded_at_commit"),
        "executed": run["executed"],
        "skipped": run["skipped"],
        "seconds": run["seconds"],
        "known_failing": run["failed"],
        # Flakes are a human judgement — a single run cannot tell a flake from a
        # persistent failure — so `record` never invents them and never drops
        # what a previous record established.
        "known_flaky": existing.get("known_flaky", []),
        "note": args.note or existing.get("note", ""),
    }
    with open(path, "w") as fh:
        json.dump(doc, fh, indent=2)
        fh.write("\n")
    print(f"recorded {len(run['failed'])} known-failing test(s) at {doc['recorded_at_commit']}")
    for t in run["failed"]:
        print(f"  {t}")
    if doc["known_flaky"]:
        print(f"carried forward {len(doc['known_flaky'])} known flake(s)")
    return 0


def cmd_check(args):
    root = repo_root()
    base = load_baseline(root)
    run = parse(args.log)

    known = set(base.get("known_failing", [])) | set(base.get("known_flaky", []))
    actual = set(run["failed"])
    new = sorted(actual - known)
    fixed = sorted(set(base.get("known_failing", [])) - actual)

    print(f"marker:   {run['marker'] or '(none found — run may be truncated)'}")
    print(f"executed: {run['executed']}  skipped: {run['skipped']}  "
          f"failures: {run['failures']}  wall: {run['seconds']}s")
    print(f"baseline: {base.get('executed')} executed at {base.get('recorded_at_commit')}")

    # A run that executed nothing, or a small fraction of the baseline, is not a pass.
    if not run["executed"]:
        print("\nSUSPECT: no tests executed. Check for CODE_SIGNING_ALLOWED=NO or a build failure.")
        return 1
    if base.get("executed") and run["executed"] < base["executed"] * 0.5:
        print(f"\nSUSPECT: only {run['executed']} of ~{base['executed']} tests ran. "
              "Judge nothing from this run.")
        return 1

    if fixed:
        print(f"\nBASELINE STALE — {len(fixed)} recorded failure(s) now pass:")
        for t in fixed:
            print(f"  {t}")
        print("  (good news; re-run `record` to pin the new truth)")

    if new:
        print(f"\nFAIL — {len(new)} NEW failure(s) not in the baseline:")
        for t in new:
            print(f"  {t}")
        return 1

    print(f"\nPASS — every failure ({len(actual)}) is already in the baseline.")
    return 0


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    sub = ap.add_subparsers(dest="cmd", required=True)

    r = sub.add_parser("record", help="pin the failing set from a run you have judged good")
    r.add_argument("--log", required=True)
    r.add_argument("--commit", help="short SHA the run was measured at")
    r.add_argument("--note", help="one line on what this baseline is")
    r.set_defaults(fn=cmd_record)

    c = sub.add_parser("check", help="compare a run against the baseline, by name")
    c.add_argument("--log", required=True)
    c.set_defaults(fn=cmd_check)

    args = ap.parse_args()
    sys.exit(args.fn(args))


if __name__ == "__main__":
    main()
