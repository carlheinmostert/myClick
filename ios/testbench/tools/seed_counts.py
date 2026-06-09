#!/usr/bin/env python3
"""Seed counts-based ground truth from a run's post-shutter detections.

For each photo in a run, derive the (unconfirmed) expected counts directly from
the pipeline's post-shutter output:

  - recognised  = sorted unique `name` of faces with decision == "recognised"
  - stranger_count = number of faces with decision == "stranger"

These land in ground-truth/<test_case>.json under "expected_counts" with
"confirmed": false. A record that already carries a *confirmed* expected_counts
is left untouched (a human verdict outranks a machine guess).

Usage:
    seed_counts.py <run_ts>

<run_ts> is the timestamp folder name under ios/testbench/runs/.
Paths are resolved relative to the testbench root (the parent of tools/).
Stdlib only.
"""

import json
import os
import sys


def testbench_root():
    # tools/ lives directly under the testbench root.
    return os.path.dirname(os.path.dirname(os.path.abspath(__file__)))


def detected_counts(faces):
    """(sorted unique recognised names, stranger count) from a face list."""
    recognised = sorted({
        f["name"]
        for f in faces
        if f.get("decision") == "recognised" and f.get("name")
    })
    stranger_count = sum(1 for f in faces if f.get("decision") == "stranger")
    return recognised, stranger_count


def main(argv):
    if len(argv) != 2:
        print("usage: seed_counts.py <run_ts>", file=sys.stderr)
        return 2

    run_ts = argv[1]
    root = testbench_root()
    run_dir = os.path.join(root, "runs", run_ts)
    gt_dir = os.path.join(root, "ground-truth")

    manifest_path = os.path.join(run_dir, "manifest.json")
    if not os.path.isfile(manifest_path):
        print(f"error: no manifest at {manifest_path}", file=sys.stderr)
        return 1

    with open(manifest_path, "r", encoding="utf-8") as fh:
        manifest = json.load(fh)

    os.makedirs(gt_dir, exist_ok=True)

    entries = manifest.get("entries", [])
    seeded = 0
    kept = 0
    for entry in entries:
        test_case = entry.get("testCase")
        sidecar_path = entry.get("sidecarPath")
        if test_case is None or not sidecar_path:
            print(f"  skip {entry.get('photo', '?')}: missing testCase/sidecarPath")
            continue

        sidecar_full = os.path.join(run_dir, sidecar_path)
        try:
            with open(sidecar_full, "r", encoding="utf-8") as fh:
                sidecar = json.load(fh)
        except OSError as err:
            print(f"  skip case {test_case}: cannot read sidecar ({err})")
            continue

        post = sidecar.get("postshutter", [])
        recognised, stranger_count = detected_counts(post)

        gt_path = os.path.join(gt_dir, f"{test_case}.json")
        if os.path.isfile(gt_path):
            with open(gt_path, "r", encoding="utf-8") as fh:
                record = json.load(fh)
        else:
            record = {
                "test_case": test_case,
                "hash": sidecar.get("hash", ""),
                "photo": sidecar.get("photo", entry.get("photo", "")),
                "faces": [],
            }

        existing = record.get("expected_counts")
        if existing and existing.get("confirmed") is True:
            kept += 1
            print(f"  case {test_case} ({record.get('photo', '?')}): kept confirmed "
                  f"(recognised={existing.get('recognised', [])}, "
                  f"strangers={existing.get('stranger_count', 0)})")
            continue

        record["expected_counts"] = {
            "recognised": recognised,
            "stranger_count": stranger_count,
            "confirmed": False,
        }

        with open(gt_path, "w", encoding="utf-8") as fh:
            json.dump(record, fh, indent=2, sort_keys=True)
            fh.write("\n")

        seeded += 1
        print(f"  case {test_case} ({record.get('photo', '?')}): seeded "
              f"recognised={recognised}, strangers={stranger_count}")

    print(f"\nseeded {seeded} case(s), kept {kept} confirmed, "
          f"{len(entries)} entr(ies) in run {run_ts}")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
