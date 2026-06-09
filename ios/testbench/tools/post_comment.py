#!/usr/bin/env python3
"""Post a case-level comment to the test bench without going through the server.

Usage:
    post_comment.py <case_number> <author> "<text>"

Resolves the testbench root as the parent of this tools/ directory, reads
testcases.json to map case_number -> hash + photo, then load-or-creates
comments/<n>.json and appends a comment item. Mirrors VerdictServer's
CommentRecord format exactly so the server and this script are interchangeable.
"""

import json
import sys
from datetime import datetime, timezone
from pathlib import Path


def main(argv):
    if len(argv) != 4:
        sys.stderr.write(
            'Usage: post_comment.py <case_number> <author> "<text>"\n'
        )
        return 2

    try:
        case_number = int(argv[1])
    except ValueError:
        sys.stderr.write("case_number must be an integer\n")
        return 2
    author = argv[2]
    text = argv[3]

    # testbench root is the parent of this tools/ directory.
    testbench_root = Path(__file__).resolve().parent.parent

    # Map case_number -> hash + photo via testcases.json.
    testcases_path = testbench_root / "testcases.json"
    try:
        testcases = json.loads(testcases_path.read_text())
    except OSError as exc:
        sys.stderr.write(f"could not read {testcases_path}: {exc}\n")
        return 1

    match = next(
        (c for c in testcases.get("cases", []) if c.get("number") == case_number),
        None,
    )
    if match is None:
        sys.stderr.write(
            f"case {case_number} not found in {testcases_path}\n"
        )
        return 1
    photo_hash = match.get("hash", "")
    photo = match.get("photo", "unknown")

    # Load-or-create comments/<n>.json.
    comments_dir = testbench_root / "comments"
    comments_dir.mkdir(parents=True, exist_ok=True)
    record_path = comments_dir / f"{case_number}.json"
    if record_path.exists():
        record = json.loads(record_path.read_text())
    else:
        record = {
            "test_case": case_number,
            "hash": photo_hash,
            "photo": photo,
            "items": [],
        }

    # A pre-existing file might be malformed / missing "items"; don't KeyError.
    record.setdefault("items", [])
    ts = datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    item = {
        "id": f"c{len(record['items']) + 1}-{ts}",
        "author": author,
        "text": text,
        "ts": ts,
        "resolved": False,
    }
    record["items"].append(item)

    record_path.write_text(
        json.dumps(record, indent=2, sort_keys=True) + "\n"
    )

    print(f"Added comment to case {case_number} ({photo}):")
    print(json.dumps(item, indent=2, sort_keys=True))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
