#!/usr/bin/env python3
"""Fail when two migration files share one ordinal, or when a name breaks the scheme.

WHY THIS EXISTS
  supabase/migrations/ uses a 4-digit ordinal prefix, and the Supabase CLI turns that
  prefix into the migration's version -- the PRIMARY KEY of schema_migrations. Two files
  claiming one ordinal therefore kill `supabase db reset` on a duplicate key, which means
  a from-zero replay is impossible and any defect only a replay would surface stays
  hidden. That is not hypothetical: 0083 was cleared by hand in f0e48b7f, and 0065 is
  still colliding (#757 / #826) -- it masked the 0082 optin-default defect for three
  weeks because the replay died before reaching it.

  Since scripts/apply-migrations.sh landed, this gate carries a SECOND load that does not
  depend on the CLI at all. That script applies migrations in FILENAME BYTE ORDER, so the
  filenames are literally the deploy's apply order. A name that does not match the house
  scheme sorts somewhere nobody predicted, and a migration applied in the wrong position
  against a live database is a worse outcome than a `db reset` that will not start. The
  applier deliberately keys every decision on the FULL STEM rather than on the four digits,
  which is what lets the sanctioned 0065 pair stay as it is -- but "unique or explicitly
  allowlisted" is still the property that makes reading an ordinal meaningful at all.

  It recurs because parallel branches each take "the next free ordinal" and each is
  correct in isolation; the collision only exists in the merge. Nothing structural
  prevented a third, so this check is that structure.

WHAT IT CHECKS
  1. Every *.sql in supabase/migrations/ matches the house scheme: exactly four digits
     then an underscore. Anything else fails.
  2. No two conforming files share an ordinal.

  Check 1 is not decoration. The Supabase CLI derives the version from the LEADING
  DIGITS of the filename, so renaming a colliding 0065 file to `0065a_...` de-duplicates
  the name while the CLI SILENTLY SKIPS the migration entirely (supabase/README.md,
  "Pure-integer versions only"). That is the most tempting wrong fix for exactly the
  problem check 2 detects, so the two belong together.

  Filename inspection only -- no Docker, no database, no network. This check is valuable
  because it is pure filename inspection -- it needs no database at all, unlike the SQL test
  gate (supabase-sql-tests.yml), which boots a full local stack.

SCOPE
  supabase/migrations/ only, non-recursive: the CLI reads that directory flat, and the
  paired pgTAP tests in supabase/tests/ reuse their migration's ordinal by design (an
  0065 migration and its 0065 test are a matched pair, not a collision).

EXIT CODES
  0  every name conforms, and every ordinal is either unique or an ALLOWLIST exception
     (an allowed collision is still printed, and still named in the summary line)
  1  a violation was found, or the directory is missing/empty (see ALLOWLIST)
"""

from __future__ import annotations

import argparse
import re
import sys
from collections import defaultdict
from pathlib import Path
from typing import Any

ROOT = Path(__file__).resolve().parents[1]
MIGRATIONS_DIR = ROOT / "supabase/migrations"

# The house scheme: four digits, an underscore, then a descriptive snake_case name.
# Anchored on both the digit count and the underscore so a 14-digit CLI timestamp
# (20260721120000_foo.sql) and a letter-suffixed version (0065a_foo.sql) both fail
# rather than quietly parsing as "2026" and "0065".
#
# The WHOLE name is constrained, not just the prefix, and that is not tidiness. Since
# apply-migrations.sh landed, a migration's filename is data that reaches a database: the
# stem is written into schema_migrations.name and read back in the proof queries. Restricting
# it to [a-z0-9_] means no name can ever carry a quote, a backslash or whitespace into SQL,
# into a shell word, or into the ledger. All 122 files already conform; this stops the 123rd
# from being the first that does not.
ORDINAL_RE = re.compile(r"^(\d{4})_[a-z0-9_]+\.sql$")

# Known, accepted collisions -- one entry, for 0065.
#
# An entry here suppresses the build failure for ONE named collision. It never hides it:
# an allowlisted collision is still printed in full on every run. An entry is a dated,
# issue-linked exception, not a way to live with a duplicate ordinal.
#
# The escape hatch cannot outlive the defect. A stale entry is itself a hard failure --
# if the prefix stops colliding, or if the set of colliding files stops matching the set
# recorded here, this check goes red demanding the entry be removed or re-justified. So a
# third file joining an allowlisted prefix still fails, and a fixed collision forces the
# cleanup rather than leaving dead permission behind.
ALLOWLIST: dict[str, dict[str, Any]] = {
    "0065": {
        "issue": "#757",
        "added": "2026-07-21",
        "files": frozenset(
            {"0065_revoke_capture.sql", "0065_stream_notification_delivery.sql"}
        ),
        "reason": (
            "Renumbering is NOT currently believed to be the right fix -- allowlisted "
            "on evidence, not skipped. Established 2026-07-21 by a full from-zero "
            "replay of the whole 89-migration chain, applied explicitly via psql: "
            "(a) the duplicate ordinal breaks ONLY the Supabase CLI's schema_migrations "
            "ledger INSERT -- the existing filenames already sort into correct deployed "
            "order, so applying the chain explicitly works fine; (b) a from-zero "
            "`supabase db reset` cannot complete this chain regardless, for an unrelated "
            "reason -- it re-seeds cluster globals and wipes the supabase_auth_admin "
            "grant that 0072 needs, before any migration runs (that is #826, not this); "
            "and (c) renumbering either file to a free ordinal would move it AFTER "
            "migrations it originally ran before, changing deployed order to fix a "
            "problem that does not need fixing. The `00655_` style rename is worse "
            "still: it sorts BEFORE 0065_revoke_capture.sql and inverts deployed order. "
            "If #757 is ever actioned, supabase/tests/0065_stream_notification_delivery"
            ".test.sql moves with its migration and this entry must be deleted."
        ),
    },
}


def fail(message: str) -> None:
    print(f"FAIL: {message}", file=sys.stderr)


def collect_sql_files(migrations_dir: Path) -> list[Path]:
    """Return the flat *.sql listing, or exit loudly if there is nothing to check.

    A missing or empty directory means this check is inspecting nothing while reporting
    success -- the exact silent pass that would let a collision through unseen. So it is
    an error, not a green run.
    """
    if not migrations_dir.is_dir():
        fail(f"migrations directory not found: {migrations_dir}")
        print(
            "        This check cannot verify anything. If the directory moved, update\n"
            "        MIGRATIONS_DIR in this script (or pass --migrations-dir).",
            file=sys.stderr,
        )
        sys.exit(1)

    sql_files = sorted(p for p in migrations_dir.glob("*.sql") if p.is_file())
    if not sql_files:
        fail(f"no .sql files found in {migrations_dir}")
        print(
            "        An empty migrations directory is treated as an error rather than a\n"
            "        pass, so a broken path can never be mistaken for a clean tree.",
            file=sys.stderr,
        )
        sys.exit(1)
    return sql_files


def report_malformed(malformed: list[Path]) -> None:
    fail(f"{len(malformed)} migration file(s) do not match the NNNN_name.sql scheme:")
    for path in malformed:
        print(f"        {path.name}", file=sys.stderr)
    print(
        "\n        Rename each to exactly four digits, an underscore, then a lowercase\n"
        "        snake_case name: NNNN_name.sql, with [a-z0-9_] only.\n"
        "        The Supabase CLI reads a migration's version from the leading digits of\n"
        "        the filename: a letter-suffixed version (0065a_...) is SILENTLY SKIPPED,\n"
        "        and a CLI timestamp prefix does not order against this repo's ordinals.\n"
        "        The character restriction matters because apply-migrations.sh writes the\n"
        "        stem into schema_migrations.name and reads it back in SQL.\n"
        "        See supabase/README.md, 'Pure-integer versions only'.",
        file=sys.stderr,
    )


def report_collision(prefix: str, names: list[str]) -> None:
    fail(f"ordinal {prefix} is claimed by {len(names)} migrations:")
    for name in names:
        print(f"        {name}", file=sys.stderr)


def report_stale_allowlist(prefix: str, entry: dict[str, Any], reason: str) -> None:
    fail(f"allowlist entry {prefix} ({entry.get('issue', 'no issue')}) is stale: {reason}")
    print(
        f"        Added {entry.get('added', 'unknown date')}. Remove it from ALLOWLIST in\n"
        f"        {Path(__file__).name}, or update it if the exception still applies.",
        file=sys.stderr,
    )


def check(migrations_dir: Path) -> int:
    sql_files = collect_sql_files(migrations_dir)

    by_prefix: dict[str, list[str]] = defaultdict(list)
    malformed: list[Path] = []
    for path in sql_files:
        match = ORDINAL_RE.match(path.name)
        if match is None:
            malformed.append(path)
            continue
        by_prefix[match.group(1)].append(path.name)

    failed = False
    allowed = 0

    if malformed:
        report_malformed(malformed)
        failed = True

    collisions = {p: sorted(n) for p, n in by_prefix.items() if len(n) > 1}

    for prefix in sorted(collisions):
        names = collisions[prefix]
        entry = ALLOWLIST.get(prefix)
        # An entry only covers the exact file set it was written against, so a third file
        # joining an allowlisted prefix is a new collision and still fails.
        if entry is not None and entry.get("files") == frozenset(names):
            print(
                f"ALLOWED: ordinal {prefix} collides ({', '.join(names)}) -- "
                f"known exception {entry.get('issue', 'no issue')}, "
                f"added {entry.get('added', 'unknown date')}.",
            )
            allowed += 1
            continue
        report_collision(prefix, names)
        failed = True

    for prefix in sorted(ALLOWLIST):
        entry = ALLOWLIST[prefix]
        if prefix not in collisions:
            report_stale_allowlist(prefix, entry, f"ordinal {prefix} no longer collides")
            failed = True
        elif entry.get("files") != frozenset(collisions[prefix]):
            report_stale_allowlist(
                prefix,
                entry,
                "the colliding files are not the ones this entry covers",
            )
            failed = True

    where = (
        migrations_dir.relative_to(ROOT)
        if migrations_dir.is_relative_to(ROOT)
        else migrations_dir
    )

    if failed:
        # Phrased as the gate's purpose, so it stays true whether the failure was a
        # collision, a malformed name, or a stale allowlist entry.
        print(
            f"\nChecked {len(sql_files)} migration file(s) in {where}.\n"
            "Why this gate exists: a duplicate ordinal breaks `supabase db reset` on the\n"
            "schema_migrations primary key, making a from-zero replay impossible.",
            file=sys.stderr,
        )
        return 1

    # Never report a clean tree when an exception was applied -- an allowed collision is
    # still a collision, and the summary line has to say so.
    summary = f"OK: {len(sql_files)} migration file(s) checked, {len(by_prefix)} unique ordinal(s)"
    print(f"{summary}, {allowed} allowed exception(s)." if allowed else f"{summary}, no duplicates.")
    return 0


def main() -> int:
    parser = argparse.ArgumentParser(
        description="Fail when two migration files share a 4-digit ordinal prefix.",
    )
    parser.add_argument(
        "--migrations-dir",
        type=Path,
        default=MIGRATIONS_DIR,
        help="directory to scan (default: supabase/migrations)",
    )
    args = parser.parse_args()
    return check(args.migrations_dir.resolve())


if __name__ == "__main__":
    sys.exit(main())
