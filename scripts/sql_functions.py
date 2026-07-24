#!/usr/bin/env python3
"""
Canonical SQL function files: extractor and drift verifier.

WHY THIS EXISTS
---------------
supabase/migrations/ is append-only. Every function change is a NEW file carrying
`create or replace function`, which overwrites whatever is live with exactly the text it is
handed. Copy a stale body, edit it, ship it, and every change made since silently disappears.
git shows only ADDED lines, so review never paints the removal red -- the loss happens inside
the database at apply time, where no reviewer looks. (Confirmed instances: join_click lost a
receive_scope rule across 0055 -> 0063 -> 0066, repaired only in 0088; several functions lost
restrictive EXECUTE grants the same way.)

The fix is one canonical file per function, edited in place, so git diffs it like source.
This script does two jobs:

  extract  -- resolve each function's TRUE-LATEST definition out of the migration history and
              write it to supabase/schema/functions/<name>.sql. Resolution is by apply order,
              honouring drop/recreate epochs, and carries the function's comment and its
              grant/revoke posture forward verbatim.

  verify   -- compare every canonical file against what is ACTUALLY LIVE on staging. Extraction
              is itself an instance of the bug being fixed: pick the wrong version and you revert
              the function. Nothing is trusted until it matches the database.

VERIFY IS THE GATE, NOT A FORMALITY. A file that does not match live is QUARANTINED and
reported, never silently accepted.

USAGE
    python3 scripts/sql_functions.py extract
    python3 scripts/sql_functions.py verify --live <staging-manifest.txt>
"""

import argparse
import hashlib
import json
import os
import re
import sys

REPO = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
MIGRATIONS = os.path.join(REPO, "supabase", "migrations")
FUNCTIONS = os.path.join(REPO, "supabase", "schema", "functions")


# --------------------------------------------------------------------------------------
# SQL statement splitting
# --------------------------------------------------------------------------------------
# A naive split on ';' is wrong here: every function body is a dollar-quoted string that is
# full of semicolons. This walks the text tracking which lexical construct we are inside, so
# semicolons inside comments, quoted literals and dollar-quoted bodies are ignored.

_DOLLAR_TAG = re.compile(r"\$[A-Za-z_][A-Za-z0-9_]*\$|\$\$")


def split_statements(sql):
    """Yield (statement_text, start_offset) for each top-level statement."""
    out = []
    i, n, start = 0, len(sql), 0
    while i < n:
        c = sql[i]
        # line comment
        if c == "-" and sql.startswith("--", i):
            j = sql.find("\n", i)
            i = n if j == -1 else j + 1
            continue
        # block comment (Postgres nests these)
        if c == "/" and sql.startswith("/*", i):
            depth, i = 1, i + 2
            while i < n and depth:
                if sql.startswith("/*", i):
                    depth, i = depth + 1, i + 2
                elif sql.startswith("*/", i):
                    depth, i = depth - 1, i + 2
                else:
                    i += 1
            continue
        # single-quoted literal ('' is an escaped quote)
        if c == "'":
            i += 1
            while i < n:
                if sql[i] == "'":
                    if i + 1 < n and sql[i + 1] == "'":
                        i += 2
                        continue
                    i += 1
                    break
                i += 1
            continue
        # double-quoted identifier
        if c == '"':
            i += 1
            while i < n and sql[i] != '"':
                i += 1
            i += 1
            continue
        # dollar-quoted string -- the function bodies live here
        if c == "$":
            m = _DOLLAR_TAG.match(sql, i)
            if m:
                tag = m.group(0)
                j = sql.find(tag, m.end())
                i = n if j == -1 else j + len(tag)
                continue
        if c == ";":
            stmt = sql[start:i + 1].strip()
            if stmt:
                out.append((stmt, start))
            start = i + 1
        i += 1
    tail = sql[start:].strip()
    if tail:
        out.append((tail, start))
    return out


# --------------------------------------------------------------------------------------
# Statement classification
# --------------------------------------------------------------------------------------

RE_CREATE = re.compile(
    r"^\s*create\s+(?:or\s+replace\s+)?function\s+(?:(\w+)\.)?(\w+)\s*\(", re.I | re.S)
RE_DROP = re.compile(
    r"^\s*drop\s+function\s+(?:if\s+exists\s+)?(?:(\w+)\.)?(\w+)\s*\(?", re.I | re.S)
RE_GRANT = re.compile(
    r"^\s*(?:grant|revoke)\b.*?\bon\s+function\s+(?:(\w+)\.)?(\w+)\s*\(", re.I | re.S)
RE_COMMENT = re.compile(
    r"^\s*comment\s+on\s+function\s+(?:(\w+)\.)?(\w+)\s*\(", re.I | re.S)
RE_ALTER = re.compile(
    r"^\s*alter\s+function\s+(?:(\w+)\.)?(\w+)\s*\(", re.I | re.S)


def strip_leading_comments(stmt):
    """Drop leading whitespace and comment lines from a statement.

    The splitter starts each statement immediately after the previous ';', so the banner
    comments these migrations use so heavily are absorbed into the FOLLOWING statement. Without
    this the anchored classifiers below never match and redefinitions go uncounted -- which is
    exactly the kind of silent undercount this whole exercise exists to eliminate.
    """
    i, n = 0, len(stmt)
    while i < n:
        if stmt[i].isspace():
            i += 1
        elif stmt.startswith("--", i):
            j = stmt.find("\n", i)
            i = n if j == -1 else j + 1
        elif stmt.startswith("/*", i):
            depth, i = 1, i + 2
            while i < n and depth:
                if stmt.startswith("/*", i):
                    depth, i = depth + 1, i + 2
                elif stmt.startswith("*/", i):
                    depth, i = depth - 1, i + 2
                else:
                    i += 1
        else:
            break
    return stmt[i:]


def classify(stmt):
    """Return (kind, schema, name) or (None, None, None)."""
    head = strip_leading_comments(stmt)
    for kind, rx in (("create", RE_CREATE), ("drop", RE_DROP), ("grant", RE_GRANT),
                     ("comment", RE_COMMENT), ("alter", RE_ALTER)):
        m = rx.match(head)
        if m:
            return kind, (m.group(1) or "public").lower(), m.group(2).lower()
    return None, None, None


def body_of(stmt):
    """Extract the dollar-quoted body of a CREATE FUNCTION statement.

    Postgres stores prosrc byte-for-byte as supplied -- it normalises the header (argument
    rendering, keyword case, SET clauses) but never the body. So this text is directly
    comparable to pg_proc.prosrc, which is what makes the staging gate exact rather than
    approximate.
    """
    head = strip_leading_comments(stmt)
    m = _DOLLAR_TAG.search(head)
    if not m:
        return None
    tag = m.group(0)
    end = head.find(tag, m.end())
    if end == -1:
        return None
    return head[m.end():end]


def migration_order():
    """Migration files in the order a fresh replay applies them.

    The Supabase CLI derives a version from the LEADING DIGITS of the filename, so ordering is
    by that integer first. The repo currently ships two files at 0065 (a known, tracked
    collision -- see ADR-0043 §4); filename is the tiebreak so the order is at least stable
    and reproducible here.
    """
    files = [f for f in os.listdir(MIGRATIONS) if f.endswith(".sql")]
    def key(f):
        m = re.match(r"^(\d+)", f)
        return (int(m.group(1)) if m else 10 ** 9, f)
    return sorted(files, key=key)


def scan():
    """Walk every migration and index each function's statements in apply order."""
    fns = {}
    for fname in migration_order():
        with open(os.path.join(MIGRATIONS, fname), encoding="utf-8") as fh:
            sql = fh.read()
        for stmt, _ in split_statements(sql):
            kind, schema, name = classify(stmt)
            if not kind:
                continue
            fns.setdefault((schema, name), []).append(
                {"kind": kind, "file": fname, "sql": stmt})
    return fns


def arg_list(stmt):
    """Return the balanced parenthesised argument list of a function statement, or None."""
    head = strip_leading_comments(stmt)
    i = head.find("(")
    if i == -1:
        return None
    depth, j = 0, i
    while j < len(head):
        if head[j] == "(":
            depth += 1
        elif head[j] == ")":
            depth -= 1
            if depth == 0:
                return head[i + 1:j]
        j += 1
    return None


def arity(stmt):
    """Number of parameters, counting only top-level commas. None when unparseable.

    Used to tell a genuine DROP from the drop of a SUPERSEDED OVERLOAD. Migration 0042a drops
    the 7-argument rotate_group_key after 0049 created the 8-argument one; treating that as
    "the function was dropped" loses the live definition entirely. Arity is enough to separate
    the two cases and does not require resolving type names, which render differently in a
    CREATE (`p_x timestamptz`) than in a DROP (`timestamp with time zone`).
    """
    args = arg_list(stmt)
    if args is None:
        return None
    args = args.strip()
    if not args:
        return 0
    depth, n = 0, 1
    for ch in args:
        if ch in "([":
            depth += 1
        elif ch in ")]":
            depth -= 1
        elif ch == "," and depth == 0:
            n += 1
    return n


def resolve(events):
    """Reduce a function's statement history to its true-latest state.

    DROP starts a new epoch: CREATE OR REPLACE preserves privileges, but DROP + recreate does
    not, so any grant issued before the last DROP is void and must not be carried forward.
    Within the epoch the last CREATE wins, and every grant/revoke replays in order.

    A DROP whose ARITY differs from the surviving CREATE is an overload cleanup, not a removal,
    and must NOT reset the epoch -- see arity().
    """
    last_create_arity = None
    for e in events:
        if e["kind"] == "create":
            last_create_arity = arity(e["sql"])
    epoch = 0
    for i, e in enumerate(events):
        if e["kind"] != "drop":
            continue
        a = arity(e["sql"])
        if a is not None and last_create_arity is not None and a != last_create_arity:
            continue  # dropping a superseded overload; the live signature survives
        epoch = i + 1
    live = events[epoch:]
    creates = [e for e in live if e["kind"] == "create"]
    if not creates:
        # Two very different situations, and calling both "dropped" would hide the second.
        # NO create anywhere: the function is defined by dynamic SQL inside a DO/execute block
        # (0065 branches between two bodies at apply time), or it was created out-of-band and
        # only its grants live in git. Either way a canonical file cannot be derived mechanically
        # and a human has to author it -- so say so rather than guess a body.
        return {"unresolvable":
                "dropped" if any(e["kind"] == "create" for e in events)
                else "no CREATE in migrations (dynamic SQL or applied out-of-band)"}
    return {
        "definition": creates[-1],
        "comment": next((e for e in reversed(live) if e["kind"] == "comment"), None),
        "grants": [e for e in live if e["kind"] in ("grant", "alter")],
        "define_count": len([e for e in events if e["kind"] == "create"]),
        "files": sorted({e["file"] for e in events}),
    }


# --------------------------------------------------------------------------------------
# extract
# --------------------------------------------------------------------------------------

HEADER = """-- {schema}.{name}
--
-- CANONICAL DEFINITION. This file is the single source of truth for this function: edit it IN
-- PLACE and git will diff it like any other source file, so a dropped line shows up red in
-- review instead of vanishing inside the database at apply time (ADR-{adr}).
--
-- Do NOT add a new migration to change this function. Migrations own tables, columns, types,
-- indexes, policies and data backfills; functions live here.
--
-- Resolved from migration history: defined {count} time(s); history (definitions, grants, comments) across {files}.
-- True-latest definition taken from {src}.
"""


def extract(adr="0050"):
    os.makedirs(FUNCTIONS, exist_ok=True)
    fns = scan()
    written, skipped = [], []
    for (schema, name), events in sorted(fns.items()):
        r = resolve(events)
        if "unresolvable" in r:
            skipped.append((schema, name, r["unresolvable"]))
            continue
        parts = [HEADER.format(schema=schema, name=name, adr=adr,
                               count=r["define_count"],
                               files=", ".join(r["files"]),
                               src=r["definition"]["file"])]
        parts.append("\n" + r["definition"]["sql"].strip() + "\n")
        if r["comment"]:
            parts.append("\n" + r["comment"]["sql"].strip() + "\n")
        if r["grants"]:
            parts.append(
                "\n-- EXECUTE posture, replayed in migration order. Never widen these.\n")
            for g in r["grants"]:
                parts.append(g["sql"].strip() + "\n")
        path = os.path.join(FUNCTIONS, "{}.{}.sql".format(schema, name)
                            if schema != "public" else "{}.sql".format(name))
        with open(path, "w", encoding="utf-8") as fh:
            fh.write("".join(parts))
        written.append((schema, name, os.path.basename(path)))
    print("extracted {} function file(s) to supabase/schema/functions/".format(len(written)))
    for s, n, why in skipped:
        print("  SKIPPED {}.{}: {}".format(s, n, why))
    return written, skipped


# --------------------------------------------------------------------------------------
# verify -- the mandatory staging gate
# --------------------------------------------------------------------------------------

# Typographic characters that the apply path rewrites to ASCII on the way into the database.
# Confirmed empirically: git's 0083 carries an em-dash inside a comment where staging's prosrc
# holds a plain hyphen, and the same substitution shows up across most of the RPC surface. The
# difference is cosmetic and confined to comments, but it must be NAMED rather than normalised
# away silently -- a definition that differs from its file at all is a definition nobody can
# diff with confidence, which is the whole failure this work exists to end.
TYPOGRAPHIC = {
    "—": "-", "–": "-",
    "‘": "'", "’": "'",
    "“": '"', "”": '"',
    " ": " ", "→": ">",
}


def ascii_fold(text):
    for src, dst in TYPOGRAPHIC.items():
        text = text.replace(src, dst)
    return text


def canonical_form(text):
    """Fold away every difference that cannot change behaviour.

    Typographic characters to ASCII, trailing whitespace stripped per line, blank lines
    dropped. What survives is the part of the body Postgres would actually execute plus the
    comment prose. Two definitions matching here are the same function; the residue is how the
    text was transported, not what it does.

    This MUST stay byte-identical to the SQL expression used to compute the staging side (see
    MANIFEST_SQL below and the manifest generator) or the comparison silently
    stops meaning anything.
    """
    lines = [ln.rstrip() for ln in ascii_fold(text).split("\n")]
    return "\n".join(ln for ln in lines if ln.strip())


_LINE_COMMENT = re.compile(r"\s*--.*$")


def token_form(text):
    """canonical_form with line comments removed and ALL whitespace runs collapsed.

    Collapsing whitespace is what makes this immune to re-wrapping: staging holds several
    statements laid out across a different number of lines than the git file, which a
    line-by-line comparison reports as a difference even though not one token changed. Three
    guardian RPCs looked like drift for exactly that reason and were not.

    DIAGNOSTIC ONLY -- never a certification. Stripping to end-of-line on '--' would also strip
    a '--' occurring inside a string literal, so a match here means "the executable code is
    almost certainly the same" and nothing stronger. Its job is to separate a function whose
    PROSE was lost in transit from one whose LOGIC actually differs; those are very different
    problems, and lumping them together hides the second behind the first.
    """
    lines = [_LINE_COMMENT.sub("", ln.rstrip()) for ln in ascii_fold(text).split("\n")]
    return re.sub(r"\s+", " ", "\n".join(ln for ln in lines if ln.strip())).strip()



# --------------------------------------------------------------------------------------
# The staging gate
# --------------------------------------------------------------------------------------

MANIFEST_SQL = r"""
-- Live-definition manifest for supabase/schema/functions verification.
-- READ-ONLY. Run against STAGING (gjwsgizrruxhviuffhqj), never production.
-- Save the single returned value to a file and pass it to: sql_functions.py verify --live <file>
select string_agg(
         n.nspname||'/'||p.proname||'/'||md5(p.prosrc)||'/'||d.canon||'/'||d.tok,
         E'\n' order by n.nspname, p.proname)
from pg_proc p
join pg_namespace n on n.oid = p.pronamespace
cross join lateral (
  select md5(string_agg(rtrim(l), E'\n' order by o))                                as canon,
         md5(btrim(regexp_replace(
               string_agg(regexp_replace(rtrim(l), '\s*--.*$', ''), E'\n' order by o),
               '\s+', ' ', 'g')))                                                   as tok
  from unnest(string_to_array(translate(p.prosrc, E'—–‘’“” →',
                                        '--''''"" >'), E'\n')) with ordinality as t(l,o)
  where btrim(l) <> ''
) d
where n.nspname in ('public','private') and p.prokind = 'f';
"""


def verify(live_path):
    """Compare every resolved definition against what is ACTUALLY LIVE on staging.

    Postgres stores prosrc byte-for-byte as supplied, so these comparisons are exact rather than
    approximate. Four tiers, in descending strength -- the tiering exists because "it does not
    match" lumps together four completely different problems, and only the last one is a defect
    in this conversion:

      EXACT     byte-identical prosrc. The file IS the deployed definition.
      COSMETIC  identical after folding Unicode punctuation to ASCII, stripping trailing
                whitespace and dropping blank lines. Same function; the text was reflowed in
                transit to the database.
      COMMENTS  identical once line comments are stripped and whitespace collapsed. The CODE is
                the same, the PROSE was lost on the way in. Safe to adopt the git text -- it is
                strictly richer -- but it proves the database is not carrying what git says.
      DRIFT     the executable code differs. Either the resolver picked the wrong migration, or
                staging diverged out-of-band. Never silently accepted.

    COMMENTS and DRIFT both strip '--' to end-of-line, which would also strip a '--' inside a
    string literal. That makes those two tiers diagnostic, not proof; EXACT and COSMETIC are
    proof. Anything landing in DRIFT is reported for a human, always.
    """
    live = {}
    with open(live_path, encoding="utf-8") as fh:
        for line in fh:
            line = line.strip()
            if not line:
                continue
            schema, name, raw, canon, tok = line.split("/")
            live[(schema, name)] = {"raw": raw, "canon": canon, "tok": tok}

    fns = scan()
    tiers = {"EXACT": [], "COSMETIC": [], "COMMENTS": [], "DRIFT": []}
    missing_live, missing_file, unresolved = [], [], []

    for key, events in sorted(fns.items()):
        r = resolve(events)
        if "unresolvable" in r:
            unresolved.append((key, r["unresolvable"]))
            continue
        src = r["definition"]["file"]
        if key not in live:
            missing_live.append((key, src))
            continue
        body = body_of(r["definition"]["sql"])
        if body is None:
            tiers["DRIFT"].append((key, src, "could not parse body"))
            continue
        L = live[key]
        if _md5(body) == L["raw"]:
            tiers["EXACT"].append((key, src, ""))
        elif _md5(canonical_form(body)) == L["canon"]:
            tiers["COSMETIC"].append((key, src, "reflowed in transit"))
        elif _md5(token_form(body)) == L["tok"]:
            tiers["COMMENTS"].append((key, src, "comments absent from live"))
        else:
            tiers["DRIFT"].append((key, src, "executable code differs"))

    for key in live:
        if key not in fns:
            missing_file.append(key)

    print("VERIFY against staging (gjwsgizrruxhviuffhqj, read-only)")
    for tier in ("EXACT", "COSMETIC", "COMMENTS", "DRIFT"):
        print("  {:9s} {}".format(tier, len(tiers[tier])))
    print("  in git, not on staging: {}".format(len(missing_live)))
    print("  on staging, not in git: {}".format(len(missing_file)))
    for (s_, n_), why in unresolved:
        live_note = "LIVE ON STAGING" if (s_, n_) in live else "not live"
        print("    UNRESOLVED {}.{} -- {} [{}]".format(s_, n_, why, live_note))
    for tier in ("COMMENTS", "DRIFT"):
        for (s, n), src, why in tiers[tier]:
            print("    {} {}.{} [{}] -- {}".format(tier, s, n, src, why))
    for (s, n), src in missing_live:
        print("    NOT-ON-STAGING {}.{} [{}]".format(s, n, src))
    for s, n in missing_file:
        print("    NOT-IN-GIT {}.{}".format(s, n))
    return 1 if tiers["DRIFT"] else 0


def _md5(text):
    return hashlib.md5(text.encode()).hexdigest()


# --------------------------------------------------------------------------------------
# Apply order
# --------------------------------------------------------------------------------------

def apply_order():
    """Return canonical files in an order that is safe to apply top to bottom.

    Two rules, and the second one is not optional:

      1. plpgsql bodies are NOT resolved at creation time (check_function_bodies syntax-checks
         them but does not resolve referenced relations or functions), so they may be created in
         any order. They go first, alphabetically.

      2. `language sql` bodies ARE fully parsed and resolved at creation time, so a SQL-language
         function whose callee does not exist yet fails outright. These are topologically sorted
         by the calls they make to other SQL-language functions.

    Alphabetical is demonstrably NOT sufficient for rule 2: fetch_rotation_reseal_inputs calls
    is_admin and sorts before it, so a naive alphabetical apply fails on a fresh database.
    """
    files, lang, calls = {}, {}, {}
    for name in sorted(os.listdir(FUNCTIONS)):
        if not name.endswith(".sql"):
            continue
        path = os.path.join(FUNCTIONS, name)
        text = open(path, encoding="utf-8").read()
        stem = name[:-4]
        files[stem] = "supabase/schema/functions/" + name
        body = text[text.lower().find("create or replace"):]
        lang[stem] = "sql" if re.search(r"^\s*language\s+sql\b", body, re.I | re.M) else "plpgsql"
        calls[stem] = {m for m in re.findall(r"public\.([a-z_][a-z0-9_]*)\s*\(", body)}

    plpgsql = sorted(s for s in files if lang[s] == "plpgsql")
    sqlfns = sorted(s for s in files if lang[s] == "sql")
    sqlset = set(sqlfns)

    ordered, seen, stack = [], set(), set()

    def visit(node):
        if node in seen:
            return
        if node in stack:
            # A cycle between SQL-language functions cannot be applied in any order. Fail loud
            # rather than emit an order that will break on a fresh database.
            raise RuntimeError("cycle in language-sql call graph at {}".format(node))
        stack.add(node)
        for dep in sorted(calls[node] & sqlset):
            if dep != node:
                visit(dep)
        stack.discard(node)
        seen.add(node)
        ordered.append(node)

    for s in sqlfns:
        visit(s)
    return [files[s] for s in plpgsql] + [files[s] for s in ordered]


def main():
    ap = argparse.ArgumentParser(description=__doc__,
                                 formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = ap.add_subparsers(dest="cmd", required=True)
    e = sub.add_parser("extract", help="write supabase/schema/functions/*.sql")
    e.add_argument("--adr", default="0050")
    v = sub.add_parser("verify", help="compare resolved definitions against a staging manifest")
    v.add_argument("--live", required=True)
    sub.add_parser("manifest-sql", help="print the read-only query that produces --live input")
    sub.add_parser("apply-order", help="print canonical files in safe apply order")
    sub.add_parser("scan", help="report how many functions and how many redefinitions")
    a = ap.parse_args()
    if a.cmd == "extract":
        extract(a.adr)
        return 0
    if a.cmd == "verify":
        return verify(a.live)
    if a.cmd == "manifest-sql":
        print(MANIFEST_SQL)
        return 0
    if a.cmd == "apply-order":
        for p in apply_order():
            print(p)
        return 0
    fns = scan()
    multi = {k: v for k, v in fns.items() if len([x for x in v if x["kind"] == "create"]) > 1}
    print("functions found: {} ({} redefined more than once)".format(len(fns), len(multi)))
    return 0


if __name__ == "__main__":
    sys.exit(main())
