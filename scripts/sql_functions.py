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

`verify` ANSWERS A HISTORICAL QUESTION AND IS NOT THE APPLY GATE. It resolves definitions out
of supabase/migrations/ -- it never reads supabase/schema/functions/. That was right during the
extraction, but since ADR-0050 the canonical files are edited IN PLACE and have legitimately
diverged from the migrations they came from, so `verify` now reports drift on functions that
are perfectly correct. It is kept because it still documents the extraction. The apply path
uses `plan`, which compares the FILES THAT ARE ABOUT TO BE APPLIED against the target.

THE APPLY PATH
    lint                refuse DROP / transaction control / psql meta-commands in a
                        canonical file. Statement-aware, so a DROP discussed in a header
                        comment is not a hit.
    migration-plan      name the migrations the target is missing, in apply order, on stdout,
                        and refuse a set that is not a contiguous tail of the sorted files.
    pending-migrations  refuse to move while any migration in git is missing from the target.
    plan                classify every canonical file against the target, with a canary that
                        must be caught so a blind comparison cannot pass as a clean one.

`migration-plan` drives scripts/apply-migrations.sh; the other three drive
scripts/apply-schema-functions.sh. The pair runs in that order inside one deploy, so
`pending-migrations` is no longer only a refusal -- it is the POST-CONDITION that proves the
migration applier did its job before a single function is allowed to land.

USAGE
    python3 scripts/sql_functions.py extract
    python3 scripts/sql_functions.py verify --live <staging-manifest.txt>
    python3 scripts/sql_functions.py manifest-sql
    python3 scripts/sql_functions.py apply-order
    python3 scripts/sql_functions.py lint
    python3 scripts/sql_functions.py migration-plan --ledger <ledger.txt>
    python3 scripts/sql_functions.py pending-migrations --ledger <ledger.txt>
    python3 scripts/sql_functions.py plan --live <manifest.txt> [--require-clean] [--canary]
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


# --------------------------------------------------------------------------------------
# The apply path: lint, plan, pending-migrations
# --------------------------------------------------------------------------------------
#
# `verify` above answers "does the migration history resolve to what is live?". Since
# ADR-0050 that question is the WRONG one for the apply path: the canonical files are now
# edited IN PLACE and have legitimately diverged from the migrations they were extracted
# from, so `verify` reports drift on functions that are perfectly correct. It is left alone
# (it still documents the extraction) and the apply path gets its own comparison, rooted in
# supabase/schema/functions/ -- the files that are actually about to be applied.


def canonical_definitions():
    """{(schema, name): {"path", "file", "body"}} for every canonical file.

    Fails loud on a file that does not hold exactly one CREATE FUNCTION, or whose body
    cannot be parsed. Silently skipping such a file would drop it from the plan while the
    apply still ships it -- a plan that does not cover what the apply does is worse than no
    plan, because it is believed.
    """
    out, problems = {}, []
    for name in sorted(os.listdir(FUNCTIONS)):
        if not name.endswith(".sql"):
            continue
        path = os.path.join(FUNCTIONS, name)
        with open(path, encoding="utf-8") as fh:
            text = fh.read()
        creates = []
        for stmt, _ in split_statements(text):
            kind, schema, fn = classify(stmt)
            if kind == "create":
                creates.append((stmt, schema, fn))
        if len(creates) != 1:
            problems.append("{}: expected exactly one CREATE FUNCTION, found {}".format(
                name, len(creates)))
            continue
        stmt, schema, fn = creates[0]
        body = body_of(stmt)
        if body is None:
            problems.append("{}: could not parse the dollar-quoted body".format(name))
            continue
        key = (schema, fn)
        if key in out:
            problems.append("{}: {}.{} is also defined by {}".format(
                name, schema, fn, out[key]["file"]))
            continue
        out[key] = {"path": path, "file": name, "body": body}
    if problems:
        raise RuntimeError("canonical set is not parseable:\n  " + "\n  ".join(problems))
    return out


def parse_manifest(path):
    """Read a manifest produced by `manifest-sql` into {(schema, name): digests}."""
    live = {}
    with open(path, encoding="utf-8") as fh:
        for lineno, line in enumerate(fh, 1):
            line = line.strip()
            if not line:
                continue
            parts = line.split("/")
            if len(parts) != 5:
                raise RuntimeError(
                    "{}:{}: expected 5 '/'-separated fields, got {}".format(
                        path, lineno, len(parts)))
            schema, name, raw, canon, tok = parts
            live[(schema, name)] = {"raw": raw, "canon": canon, "tok": tok}
    return live


def tier_for(body, entry):
    """Classify one canonical body against one live manifest entry.

    Evaluated strongest-first, so a function only falls to a weaker tier when the stronger
    one genuinely does not hold:

      EXACT          byte-identical prosrc. The file IS what the target runs.
      COSMETIC       identical after folding Unicode punctuation to ASCII, stripping trailing
                     whitespace and dropping blank lines. Same text, reflowed in transit.
      COMMENTS-ONLY  identical once line comments are stripped and whitespace collapsed. The
                     executable code matches; the prose did not survive the trip in.
      DRIFT          the executable code differs. Never silently accepted.

    COMMENTS-ONLY strips '--' to end of line, which would also strip a '--' inside a string
    literal, so that tier is diagnostic rather than proof. EXACT and COSMETIC are proof.
    """
    if _md5(body) == entry["raw"]:
        return "EXACT"
    if _md5(canonical_form(body)) == entry["canon"]:
        return "COSMETIC"
    if _md5(token_form(body)) == entry["tok"]:
        return "COMMENTS-ONLY"
    return "DRIFT"


# The canary is a synthetic pair that the comparison MUST report as DRIFT: a "live" entry
# whose digests are those of one body, and a "canonical" body that is a different one.
#
# It exists because the dangerous failure of a comparison is not a wrong answer, it is NO
# answer. A manifest that parsed to zero rows, a key format that stopped lining up, a tier
# function short-circuiting -- each of those makes the comparison stop looking at anything,
# and every one of them reports a clean plan and exits 0. Clean and blind are indistinguishable
# from the outside unless something known-bad is fed through the same code path and is caught.
CANARY_KEY = ("public", "__apply_canary_never_a_real_function__")
CANARY_LIVE_BODY = "\n  select 1;\n"
CANARY_FILE_BODY = "\n  select 2;  -- deliberately different from the live body\n"


def plan(live_path, require_clean=False, canary=False, quiet=False):
    """Compare the canonical files against a target manifest and classify every one."""
    live = parse_manifest(live_path)
    files = canonical_definitions()

    canary_tier = None
    if canary:
        if CANARY_KEY in live or CANARY_KEY in files:
            raise RuntimeError("canary key collides with a real function; rename it")
        live[CANARY_KEY] = {"raw": _md5(CANARY_LIVE_BODY),
                            "canon": _md5(canonical_form(CANARY_LIVE_BODY)),
                            "tok": _md5(token_form(CANARY_LIVE_BODY))}
        files[CANARY_KEY] = {"path": "<canary>", "file": "<canary>",
                             "body": CANARY_FILE_BODY}

    tiers = {"EXACT": [], "COMMENTS-ONLY": [], "COSMETIC": [], "DRIFT": []}
    not_on_target, not_in_git = [], []

    for key in sorted(files):
        entry = live.get(key)
        if entry is None:
            not_on_target.append(key)
            continue
        t = tier_for(files[key]["body"], entry)
        if key == CANARY_KEY:
            canary_tier = t
            continue
        tiers[t].append((key, files[key]["file"]))

    for key in sorted(live):
        if key not in files and key != CANARY_KEY:
            not_in_git.append(key)

    if not quiet:
        print("PLAN  supabase/schema/functions/ -> target  ({} canonical files)".format(
            len([k for k in files if k != CANARY_KEY])))
        for t in ("EXACT", "COMMENTS-ONLY", "COSMETIC", "DRIFT"):
            print("  {:14s} {}".format(t, len(tiers[t])))
        print("  {:14s} {}".format("NOT-ON-TARGET", len(not_on_target)))
        print("  {:14s} {}  (live, no canonical file -- informational)".format(
            "NOT-IN-GIT", len(not_in_git)))
        for t in ("COMMENTS-ONLY", "DRIFT"):
            for (s, n), f in tiers[t]:
                print("    {} {}.{} [{}]".format(t, s, n, f))
        for s, n in not_on_target:
            print("    NOT-ON-TARGET {}.{}".format(s, n))
        for s, n in not_in_git:
            print("    NOT-IN-GIT {}.{}".format(s, n))

    rc = 0

    if canary:
        if canary_tier == "DRIFT":
            print("  canary: caught (reported DRIFT) -- the comparison is looking at bodies.")
        else:
            print("  canary: NOT CAUGHT (reported {}).".format(canary_tier or "nothing"))
            print("  The comparison is not seeing anything, so a clean result would be")
            print("  meaningless. Refusing to report this plan as trustworthy.")
            rc = 1

    if require_clean and (tiers["DRIFT"] or not_on_target):
        print("  NOT CLEAN: {} DRIFT, {} NOT-ON-TARGET.".format(
            len(tiers["DRIFT"]), len(not_on_target)))
        rc = 1

    return rc


# --------------------------------------------------------------------------------------
# lint -- what may never appear in a canonical file
# --------------------------------------------------------------------------------------

# EVERY spelling of transaction control, not the four that come to mind. `ABORT` is the SQL
# standard's synonym for ROLLBACK and Postgres accepts it, and leaving it out was not a
# cosmetic gap: a migration containing `abort;` ends the applier's `psql -1` transaction, so
# the DDL above it is DISCARDED, the statements after it run in autocommit, and the ledger
# INSERT at the end of the bundle then commits ON ITS OWN. The file is recorded as applied
# while none of it landed, permanently -- the next run sees the row and applies nothing. That
# is the precise outcome the one-transaction-per-file promise exists to make impossible, and
# all three proofs pass through it because h1/h2/h3 interrogate the LEDGER, not the schema.
RE_TXN = re.compile(
    r"^\s*(begin|start\s+transaction|commit|end|rollback|abort)\s*(;|\s|$)", re.I)


def lint_canonical():
    """Refuse the three things that make a canonical file unsafe to apply.

    1. A DROP statement. DROP discards the function's GRANTs and CREATE then re-applies
       Postgres's default ACL, which grants EXECUTE to PUBLIC. That is exactly how
       create_account -- the account-provisioning entry point -- sat executable by public and
       anon for fourteen migrations after 0018 dropped and recreated it without restating its
       grants, until 0032 found it. A signature change belongs in a migration that restates
       the grants; it must never be smuggled into a canonical file. The trap is specific and
       worth naming: CREATE OR REPLACE REFUSES to change a return type or a parameter name,
       and the natural response to that error is to paste a DROP in above it to silence it.

    2. Transaction control. The apply concatenates every file into ONE psql transaction so a
       failure halfway leaves nothing behind. A stray commit/rollback inside a file would
       break that atomicity open without any error being raised.

    3. A psql backslash meta-command. Same reason: the concatenated stream already carries
       its own `\\echo` markers, and a file-level meta-command can change psql's state
       (ON_ERROR_STOP, output redirection) for everything applied after it.

    Detection is statement-aware, not grep. Eleven canonical files discuss DROP in their
    header comments -- that is the lesson being recorded, not a statement -- so a naive
    `grep -i drop` reports eleven false positives and the tooth gets removed as noisy.
    """
    problems = []
    for name in sorted(os.listdir(FUNCTIONS)):
        if not name.endswith(".sql"):
            continue
        with open(os.path.join(FUNCTIONS, name), encoding="utf-8") as fh:
            text = fh.read()
        for stmt, _ in split_statements(text):
            kind, schema, fn = classify(stmt)
            if kind == "drop":
                problems.append("{}: DROP statement on {}.{} -- a DROP discards the "
                                "function's GRANTs (the 0018/0032 failure). Put the "
                                "signature change in a migration that restates them."
                                .format(name, schema, fn))
            head = strip_leading_comments(stmt)
            if RE_TXN.match(head):
                problems.append("{}: transaction control ({}) -- the apply is one "
                                "transaction; a file may not open or close it."
                                .format(name, head.split()[0].lower()))
        for i, line in enumerate(text.split("\n"), 1):
            if line.lstrip().startswith("\\"):
                problems.append("{}:{}: psql meta-command ({}) -- not allowed in a "
                                "concatenated apply.".format(name, i, line.strip()[:40]))
    return problems


def strip_sql_comments(sql):
    """Return `sql` with comments removed, literals and dollar-quoted bodies left intact.

    lint_migrations below looks for tokens that these files DISCUSS at length in their
    headers -- 0060's header is a whole paragraph about CREATE INDEX CONCURRENTLY. A lint
    that reports a header comment as a statement is a lint somebody turns off, so the
    comments come out before anything is matched.
    """
    out = []
    i, n = 0, len(sql)
    while i < n:
        c = sql[i]
        if c == "-" and sql.startswith("--", i):
            j = sql.find("\n", i)
            i = n if j == -1 else j           # keep the newline; drop the comment
            continue
        if c == "/" and sql.startswith("/*", i):
            depth, i = 1, i + 2               # Postgres nests block comments
            while i < n and depth:
                if sql.startswith("/*", i):
                    depth, i = depth + 1, i + 2
                elif sql.startswith("*/", i):
                    depth, i = depth - 1, i + 2
                else:
                    i += 1
            out.append(" ")
            continue
        if c == "'":                          # single-quoted literal ('' escapes a quote)
            j = i + 1
            while j < n:
                if sql[j] == "'":
                    if j + 1 < n and sql[j + 1] == "'":
                        j += 2
                        continue
                    j += 1
                    break
                j += 1
            out.append(sql[i:j])
            i = j
            continue
        if c == '"':                          # double-quoted identifier
            j = i + 1
            while j < n and sql[j] != '"':
                j += 1
            out.append(sql[i:j + 1])
            i = j + 1
            continue
        if c == "$":                          # dollar-quoted body
            m = _DOLLAR_TAG.match(sql, i)
            if m:
                tag = m.group(0)
                j = sql.find(tag, m.end())
                j = n if j == -1 else j + len(tag)
                out.append(sql[i:j])
                i = j
                continue
        out.append(c)
        i += 1
    return "".join(out)


# Statements that CANNOT run inside a transaction block. Anchored at the start of the
# comment-stripped statement, so a header that talks about them is not a finding.
#
# REINDEX is the one with a shape rather than a keyword. `REINDEX TABLE t` is transaction-safe
# and must not be reported; `REINDEX DATABASE` and `REINDEX SYSTEM` cannot run in a transaction
# block at all (they touch more than one database object set), and `... CONCURRENTLY` cannot
# either. Only the concurrent form was matched, so two statements the comment above claims to
# cover would have reached a live database mid-deploy and aborted there.
RE_MIG_OUTSIDE_TXN = re.compile(
    r"^(?:"
    r"(?:create|drop)\s+(?:unique\s+)?index\s+concurrently\b"
    r"|reindex\s+(?:\w+\s+)?concurrently\b"
    r"|reindex\s+(?:database|system)\b"
    r"|vacuum\b"
    r"|alter\s+system\b"
    r"|(?:create|drop)\s+(?:database|tablespace)\b"
    r")", re.I)


def lint_migrations():
    """Refuse what would break the applier's one-transaction-per-file promise.

    scripts/apply-migrations.sh runs each migration with `psql -1` and ON_ERROR_STOP=1 and
    writes the ledger row inside that same transaction. Everything the deploy promises about
    failure -- "rolled back in full and NOT recorded", "the next run resumes at this file" --
    rests on that holding, and psql cannot enforce it.

    1. Transaction control. `-1` wraps the file in BEGIN/COMMIT; a `commit;` INSIDE the file
       ends that transaction early. psql says nothing. The statements before it are already
       committed, the rest of the file runs in autocommit, and a later failure leaves the file
       HALF APPLIED and unrecorded. Unrecorded means the next run replays it from the top and
       fails forever on the objects the first half created -- the pipeline wedges, while the
       log says "rolled back in full", which is by then a lie. This is the only one of the
       three that fails SILENTLY, which is what makes it worth a gate.

    2. Statements that cannot run in a transaction block at all (CREATE INDEX CONCURRENTLY,
       VACUUM, ALTER SYSTEM...). These abort loudly under `-1` and leave nothing behind, so
       they are safe -- but they abort mid-deploy against a live database when they could have
       been caught on the PR. 0060's header still advises CREATE INDEX CONCURRENTLY for the
       staging apply; that advice was written when the staging apply was a person at a psql
       prompt, and following it now would stop a ship.

    3. psql backslash meta-commands. The applier wraps each file in a bundle carrying its own
       `\\echo` markers and the ledger INSERT; a file-level meta-command can change psql's
       state (ON_ERROR_STOP, output) for what follows it.

    No DROP check, unlike lint_canonical: dropping things is what migrations are FOR.
    """
    problems = []
    for name in sorted(os.listdir(MIGRATIONS)):
        if not name.endswith(".sql"):
            continue
        with open(os.path.join(MIGRATIONS, name), encoding="utf-8") as fh:
            text = fh.read()
        for stmt, _ in split_statements(text):
            head = strip_leading_comments(stmt)
            if RE_TXN.match(head):
                problems.append("{}: transaction control ({}) -- the applier gives each file "
                                "ONE transaction; a file that opens or closes its own breaks "
                                "the rollback guarantee silently."
                                .format(name, head.split()[0].lower()))
            norm = " ".join(strip_sql_comments(stmt).split())
            m = RE_MIG_OUTSIDE_TXN.match(norm)
            if m:
                problems.append("{}: `{}` cannot run inside a transaction block, and the "
                                "applier runs every migration in one (psql -1). It would "
                                "abort the deploy.".format(name, m.group(0).strip()))
        for i, line in enumerate(text.split("\n"), 1):
            if line.lstrip().startswith("\\"):
                problems.append("{}:{}: psql meta-command ({}) -- the applier wraps this file "
                                "in a bundle with its own markers and the ledger INSERT."
                                .format(name, i, line.strip()[:40]))
    return problems


# --------------------------------------------------------------------------------------
# pending-migrations -- the ordering guard
# --------------------------------------------------------------------------------------
#
# WHY THE FUNCTION APPLY REFUSES TO RUN AHEAD OF A MIGRATION
#
# Ordering is load-bearing, not tidy. 0111_signup_trial_reset_for_existing_accounts gives
# every existing account a fresh 30-day trial from 2026-09-01; the canonical functions
# publish_stream_blob and authorize_stream_upload start ENFORCING that trial. Land the
# functions on a database that has not had the migration and every account already outside
# the window is cut off from sending a photo. So the automated half refuses to move while any
# migration in git is missing from the target.
#
# WHY name AND NOT version
#
# supabase_migrations.schema_migrations.version is useless for this. Because these migrations
# were relayed by hand rather than pushed by the CLI, version holds a RELAY TIMESTAMP
# (20260730070529) rather than the filename's ordinal. Matching on version would report the
# entire history as missing.
#
# `name` is the usable column, but the ORDINAL INSIDE IT IS NOT. Three forms occur:
#   premises                              stem with the ordinal already stripped
#   0065_revoke_capture                   full filename stem, ordinal agreeing with git
#   0033_distribution_revocation_and_epoch  full stem whose ordinal DISAGREES with git
#                                           (git has 0040_distribution_revocation_and_epoch)
#
# That third form is not a typo, it is ADR-0043. The Slice-C/D streaming relay was applied
# out-of-band and later homed into the replay folder RENUMBERED into a reserved gap, so the
# ledger kept the original relay ordinal while git moved on -- fourteen migrations differ that
# way, including the whole 0039-0051 streaming block. Comparing ordinals in either direction
# therefore manufactures false "missing" rows for migrations that are demonstrably applied,
# and a guard that cries wolf on fourteen healthy migrations is a guard someone switches off.
#
# WHY THAT SECOND PASS IS A DECLARED TABLE AND NO LONGER A RULE
#
# The original pass 2 stripped the ordinal off BOTH sides and matched what was left. It fits
# the three forms above, and it has one failure that is worse than anything it fixes: the
# ordinal-stripped remainder is not an identity. A ledger row whose file was renamed or
# deleted becomes a DONOR, and it will vouch for ANY future file whose descriptive part
# happens to match -- so delete an applied `0004_delta.sql`, commit a genuinely new
# `0066_delta.sql`, and the new migration is reported as already applied. Exit 0, "nothing to
# apply ... this is a SUCCESS", functions land, and the migration never ran. Nothing catches
# it: contiguity sees an empty missing set, which is contiguous; the unaccounted-row refusal
# that should have caught the DELETION is HEALED by the new file rather than by a human; and
# proof h1 calls this same matcher, so it agrees with the bug.
#
# DECLARED_ORPHAN_LEDGER_ROWS already names that hazard and closes it for eight rows. The
# other 112 had it open. So the rule becomes a record: every ledger row that needs pass 2 is
# LISTED against the exact file stem it belongs to, below. History is finite and it stopped
# growing the day this pipeline started writing full stems -- there is nothing to infer.
#
# The failure direction is what makes this the right shape. A missing declaration cannot make
# a new file look applied; it makes an applied file look missing, which is a refusal a person
# reads. Guessing had the opposite bias.
#
# SCOPE, stated because a shared constant tempts nobody to check: this table (and
# DECLARED_ORPHAN_LEDGER_ROWS above it) records STAGING's hand-relay history, which is the
# only hosted ledger this tooling may touch -- production is refused unconditionally by
# scripts/apply-migrations.sh and migrations there remain a human act. A ledger built from
# zero locally needs no entry at all: every row carries the full file stem and pass 1 takes it.

RE_ORDINAL = re.compile(r"^\d+[a-z]?_")


# --------------------------------------------------------------------------------------
# The hand-relayed ledger rows whose NAME is not the file stem, and which file each one is
# --------------------------------------------------------------------------------------
#
# (file stem in git, name in supabase_migrations.schema_migrations on staging)
#
# Two shapes, both from the era before ADR-0050 and before this pipeline existed:
#
#   the ordinal was never written    `premises` for 0003_premises.sql. The MCP relay recorded
#                                    the descriptive part only.
#   the ordinal disagrees with git   `0033_distribution_revocation_and_epoch` for
#                                    0040_distribution_revocation_and_epoch.sql -- ADR-0043's
#                                    renumbering of the out-of-band streaming block.
#
# `premises` appears TWICE because two files reduce to it (0003 and 0008) and the ledger
# genuinely carries two rows. Both are declared; the match is a multiset, so one row is
# consumed per file and a half-applied pair still reports as half-applied.
#
# NOTHING IS EVER ADDED HERE. A new migration is matched by its full stem on pass 1. An entry
# is removed only when its migration is removed from git, and the row it names then becomes an
# undeclared leftover -- which is a refusal, and correctly so.
DECLARED_LEDGER_ALIASES = (
    ("0001_enums_and_core_entities",                             "enums_and_core_entities"),
    ("0002_crypto_artifact_storage",                             "crypto_artifact_storage"),
    ("0003_premises",                                            "premises"),
    ("0004_commercial",                                          "commercial"),
    ("0005_predicates",                                          "predicates"),
    ("0006_accounts_persons",                                    "accounts_persons"),
    ("0007_clicks_membership_optin",                             "clicks_membership_optin"),
    ("0008_premises",                                            "premises"),
    ("0009_key_distribution",                                    "key_distribution"),
    ("0010_licences_billing",                                    "licences_billing"),
    ("0011_approvals_audit",                                     "approvals_audit"),
    ("0012_auth_wiring",                                         "auth_wiring"),
    ("0013_create_person_idempotent",                            "create_person_idempotent"),
    ("0014_widen_embedding_template_index_cap",                  "widen_embedding_template_index_cap"),
    ("0015_store_embedding_base64_decode",                       "store_embedding_base64_decode"),
    ("0016_clicks_read_and_durable_invite",                      "clicks_read_and_durable_invite"),
    ("0017_membership_admit_and_pending",                        "membership_admit_and_pending"),
    ("0019_my_people_click_exposure",                            "0018_my_people_click_exposure"),
    ("0020_pii_name_ciphertext",                                 "pii_name_ciphertext"),
    ("0021_list_my_premises",                                    "list_my_premises"),
    ("0022_approval_name_ciphertext",                            "approval_name_ciphertext"),
    ("0023_pii_click_name_ciphertext",                           "pii_click_name_ciphertext"),
    ("0024_click_name_no_plaintext_to_nonmembers",               "click_name_no_plaintext_to_nonmembers"),
    ("0026_capture_eligibility_by_acl",                          "capture_eligibility_by_acl"),
    ("0027_member_display_names",                                "member_display_names"),
    ("0028_list_click_recognised_people",                        "list_click_recognised_people"),
    ("0029_fetch_my_person_vault_wrap",                          "fetch_my_person_vault_wrap"),
    ("0030_guardian_proposal_two_sided_consent",                 "guardian_proposal_two_sided_consent"),
    ("0031_group_key_rotation_reseal_and_revoke",                "group_key_rotation_reseal_and_revoke"),
    ("0032_privacy_review_acl_and_consent_csv",                  "privacy_review_acl_and_consent_csv"),
    ("0033_remove_member_needs_rotation",                        "remove_member_needs_rotation"),
    ("0034_request_guardianship",                                "request_guardianship"),
    ("0035_update_event_window",                                 "update_event_window"),
    ("0036_enrol_person",                                        "enrol_person"),
    ("0037_webauthn_credentials",                                "webauthn_credentials"),
    ("0038_webauthn_recovery",                                   "webauthn_recovery"),
    ("0039_streaming_consent_dials",                             "0032_streaming_consent_dials"),
    ("0040_distribution_revocation_and_epoch",                   "0033_distribution_revocation_and_epoch"),
    ("0041_stream_blob_core",                                    "0034_stream_blob_core"),
    ("0042_stream_entitlement",                                  "0035_stream_entitlement"),
    ("0043_stream_blobs_storage_bucket",                         "0036_stream_blobs_storage_bucket"),
    ("0044_stream_publish_and_delivery_gate",                    "0037_stream_publish_and_delivery_gate"),
    ("0045_withdrawal_and_reblur_rpcs",                          "0038_withdrawal_and_reblur_rpcs"),
    ("0046_retract_and_admin_shred",                             "0039_retract_and_admin_shred"),
    ("0047_receive_scope_and_subscription",                      "0040_receive_scope_and_subscription"),
    ("0048_republish_deletes_predecessor_object",                "0041_republish_deletes_predecessor_object"),
    ("0049_rotation_reseal_stream_blobs",                        "0042_rotation_reseal_stream_blobs"),
    ("0050_ttl_shred_job",                                       "0043_ttl_shred_job"),
    ("0052_streaming_click_settings",                            "streaming_click_settings"),
    ("0053_immediate_optin_admin_remove",                        "immediate_optin_admin_remove"),
    ("0054_group_key_vault_escrow",                              "group_key_vault_escrow"),
    ("0055_receive_scope_category_default",                      "receive_scope_category_default"),
    ("0056_delete_person",                                       "delete_person"),
    ("0062_push_tokens_foundation",                              "push_tokens_foundation"),
    ("0063_approval_notification_delivery",                      "approval_notification_delivery"),
    ("0064_request_outcome_notifications",                       "request_outcome_notifications"),
    ("0065_stream_notification_delivery",                        "stream_notification_delivery"),
    ("0066_member_request_inviter_notifications",                "member_request_inviter_notifications"),
    ("0067_inviter_pending_visibility",                          "inviter_pending_visibility"),
    ("0071_live_activity_token_burst_hygiene",                   "live_activity_token_burst_hygiene"),
    ("0074_stream_blob_r2_deletion_queue",                       "stream_blob_r2_deletion_queue"),
    ("0075_shred_reroute_to_r2",                                 "shred_reroute_to_r2"),
    ("0076_flow_delivery_meter",                                 "flow_delivery_meter"),
    ("0077_publish_stream_blob_size_bytes",                      "publish_stream_blob_size_bytes"),
    ("0078_click_purpose_set",                                   "click_purpose_set"),
    ("0079_structured_person_name",                              "structured_person_name"),
    ("0080_biometric_verification_record",                       "biometric_verification_record"),
    ("0081_admin_member_verified_emails",                        "admin_member_verified_emails"),
    ("0082_optin_distribute_default_backfit",                    "optin_distribute_default_backfit"),
    ("0086_membership_admitted_at_join_window",                  "0083_membership_admitted_at_join_window"),
    ("0092_home_private_schema_and_cron_dispatchers",            "home_private_schema_and_cron_dispatchers"),
    ("0093_outbox_wrap_crypto_shred",                            "outbox_wrap_crypto_shred"),
    ("0094_tombstone_distribution_revocations_on_delete_person", "tombstone_distribution_revocations_on_delete_person"),
    ("0095_correct_admitted_at_join_window_self_references",     "correct_admitted_at_join_window_self_references"),
    ("0096_stream_subscription_owner_immutable",                 "stream_subscription_owner_immutable"),
    ("0097_publish_stream_blob_streaming_enabled_gate",          "publish_stream_blob_streaming_enabled_gate"),
    ("0098_optin_consent_marker_guard",                          "optin_consent_marker_guard"),
    ("0104_organisation_foundation",                             "organisation_foundation"),
    ("0105_organisation_invitation",                             "organisation_invitation"),
    ("0106_organisation_owned_seats",                            "organisation_owned_seats"),
    ("0107_organisation_flow_pool",                              "organisation_flow_pool"),
    ("0108_organisation_sponsored_receive",                      "organisation_sponsored_receive"),
    ("0109_salesperson_and_commission",                          "salesperson_and_commission"),
    ("0110_account_notice_drain_cron",                           "account_notice_drain_cron"),
)

# stem -> the ledger names declared for it, in declaration order.
LEDGER_ALIASES_BY_STEM = {}
for _stem, _row in DECLARED_LEDGER_ALIASES:
    LEDGER_ALIASES_BY_STEM.setdefault(_stem, []).append(_row)


def malformed_ledger_aliases():
    """Declared pairs that are not a renumbering or an ordinal-stripping of one another.

    The table is data, and data is where a typo lands silently -- pairing a stem with the
    WRONG row would make one migration look applied and strand another. Every legitimate entry
    has the same descriptive remainder on both sides, so that is asserted rather than trusted.
    Returned rather than raised, so the caller (a unit test) decides how loud to be.
    """
    bad = []
    for stem, row in DECLARED_LEDGER_ALIASES:
        if RE_ORDINAL.sub("", stem) != RE_ORDINAL.sub("", row):
            bad.append((stem, row))
    return bad


# --------------------------------------------------------------------------------------
# The ledger rows that no file in supabase/migrations/ will ever match
# --------------------------------------------------------------------------------------
#
# Eight rows on staging have no git file. They are real applied migrations from the
# hand-relay era: small companions -- a follow-up REVOKE, a conflict fix, a single RPC --
# whose SQL was later folded into a parent migration or promoted to a canonical function
# file under ADR-0050. The migration ran; the file it ran from no longer exists by that name.
#
# WHY THEY HAVE TO BE NAMED HERE RATHER THAN LEFT TO SIT
#
# Two reasons, and the first one used to be the dangerous one. While pass 2 was a RULE that
# stripped the ordinal off both sides, any row pass 1 could not place became a DONOR that
# would vouch for a future file whose descriptive part happened to match it --
# `my_actionable_counts_rpc` is a live RPC name, so the day somebody committed
# 0123_my_actionable_counts_rpc.sql the plan would have come back empty and the migration
# would have been skipped in silence. Pass 2 is now a DECLARED TABLE
# (DECLARED_LEDGER_ALIASES), so no row donates to anything it was not written down against,
# and that hazard is closed for every row rather than for these eight.
#
# What remains is the second reason, and it is why this list still exists: match_ledger
# reports every leftover row as UNACCOUNTED and the plan REFUSES on it, because a row whose
# file vanished is how a rename or a deletion shows itself. These eight are real applied
# migrations whose files legitimately no longer exist, so without a declaration they would
# refuse every run forever. Declared means ACCOUNTED FOR, and nothing more than that.
#
# This list is not an allowlist that grows. It is a closed record of history that predates
# the applier -- every row this pipeline writes carries the FULL FILE STEM and is therefore
# matched on pass 1 forever. A NEW undeclared row appearing is a fact worth stopping for.
# It records STAGING's history; see the SCOPE note above DECLARED_LEDGER_ALIASES.
DECLARED_ORPHAN_LEDGER_ROWS = frozenset({
    "0038_withdrawal_and_reblur_rpcs_revoke_anon",   # folded into 0038's parent
    "0039a_shred_blob_object_storage_delete_bypass",  # folded into the 0039 retract/shred work
    "0042a_drop_old_rotate_group_key_overload",       # one-shot cleanup, no file kept
    "fetch_stream_blob_ciphertext_allows_own",        # now a canonical function file
    "key_distribution_conflict_fix",                  # folded into key_distribution
    "list_my_published_stream",                       # now a canonical function file
    "my_actionable_counts_rpc",                       # now a canonical function file
    "my_actionable_counts_rpc_revoke_anon",           # its companion REVOKE
})


def match_ledger(ledger_names, migration_files):
    """Match every git migration to a ledger row, BOTH ways.

    Returns (missing_files, unaccounted_ledger_rows):

      missing_files            in git, no ledger row -- the applier's work list.
      unaccounted_ledger_rows  in the ledger, no git file, and not declared above -- a
                               historical event git can no longer explain.

    Consumption is a two-pass MULTISET match, not a set-membership test, and the distinction
    is load-bearing. Two migrations carry the same descriptive name (0003_premises and
    0008_premises; the ledger indeed carries `premises` twice). A set test would let ONE
    ledger row vouch for BOTH files, so a half-applied pair would report as fully applied --
    the exact false all-clear this guard exists to prevent.

    Pass 1 consumes exact full-stem matches, which are unambiguous, and covers every row this
    pipeline has ever written. Pass 2 consumes the DECLARED aliases in
    DECLARED_LEDGER_ALIASES, which is a closed record of the hand-relay era: a stem is matched
    to a differently-named row only where somebody wrote that pairing down. It is deliberately
    not a rule about ordinals -- see the comment above the table for the silent skip that a
    rule produces and a declaration cannot.

    The SECOND return value is what makes the match honest in both directions. Reporting only
    `missing` cannot tell a new file from an applied file somebody renamed -- and when the
    rename is the NEWEST migration, the contiguity gate cannot tell either, because the
    missing set is still a contiguous tail. The renamed file then re-applies, replaying a
    one-shot backfill ADR-0050 says must never be re-run. The row it orphaned is the evidence,
    and it is only visible if leftovers are counted.
    """
    pool = {}
    for n in ledger_names:
        n = n.strip()
        if n:
            pool[n] = pool.get(n, 0) + 1

    stems = [(f, f[:-4] if f.endswith(".sql") else f) for f in sorted(migration_files)]

    unmatched = []
    for f, stem in stems:                             # pass 1: exact full-stem
        if pool.get(stem, 0) > 0:
            pool[stem] -= 1
        else:
            unmatched.append((f, stem))

    # Declared orphans are struck AFTER pass 1 and BEFORE pass 2. That order matters both
    # ways: an exact full-stem match still wins, so a declaration can never make a real file
    # look missing; and what remains can no longer be consumed by the second pass.
    for n in list(pool):
        if n in DECLARED_ORPHAN_LEDGER_ROWS:
            del pool[n]

    # Pass 2: the declared aliases, and nothing else. A file with no declaration and no exact
    # row is MISSING -- which is the safe answer, because it ends in an apply or a refusal
    # rather than in a silent skip.
    missing = []
    for f, stem in unmatched:
        for alias in LEDGER_ALIASES_BY_STEM.get(stem, ()):
            if pool.get(alias, 0) > 0:
                pool[alias] -= 1
                break
        else:
            missing.append(f)

    unaccounted = sorted(n for n, c in pool.items() for _ in range(c))
    return missing, unaccounted


def pending_migrations(ledger_names, migration_files):
    """The migration filenames present in git but absent from the target's ledger."""
    return match_ledger(ledger_names, migration_files)[0]


def ledger_rows(text):
    """Split a `psql -t -A` ledger read into ROWS, keeping a blank name visible.

    psql prints one row per line and terminates the last one, so the final element of the
    split is the file's terminator and not a row. Everything before it IS a row -- INCLUDING
    an empty one, which is a ledger row whose `name` is NULL or ''.

    Those must not be quietly dropped, which is what reading the file with a
    `if n.strip()` filter did. match_ledger cannot place a nameless row, so it can never be
    reported as UNACCOUNTED -- and unaccounted is the only gate that catches a migration whose
    file was renamed or deleted. If the nameless row were the NEWEST migration's, the file
    would read as a clean contiguous tail and re-apply, replaying whatever one-shot backfill it
    carries, with every gate passing. It is the one place in this matcher where a malformed
    ledger fails SILENTLY rather than loudly, so the row is counted here and refused by the
    callers below.

    Nothing writes such a row today: this pipeline always writes the full file stem, and the
    hand-relay era always wrote something. That is a reason to refuse on it rather than to
    tolerate it -- it can only mean the ledger has been edited by hand or damaged.
    """
    rows = text.split("\n")
    if rows and rows[-1] == "":
        rows.pop()
    return rows


def blank_ledger_rows(rows):
    """1-based positions of ledger rows whose name is empty or whitespace."""
    return [i for i, r in enumerate(rows, 1) if not r.strip()]


def _refuse_blank_ledger_rows(blanks, total, stream):
    print("  REFUSING: {} of {} ledger row(s) have an EMPTY name (row {} in version order)."
          .format(len(blanks), total, ", ".join(str(b) for b in blanks)), file=stream)
    print("  Every migration is matched to its ledger row by NAME, so a row without one cannot"
          " be matched", file=stream)
    print("  to anything -- and cannot be reported as unaccounted either, which is the gate"
          " that catches a", file=stream)
    print("  renamed or deleted migration. If such a row belongs to the newest migration, that"
          " file reads as", file=stream)
    print("  a clean tail and re-applies, replaying whatever one-shot backfill it carries."
          " Nothing this", file=stream)
    print("  pipeline writes can produce a nameless row, so this means the ledger was edited by"
          " hand or is", file=stream)
    print("  damaged. Fix the row (give it the file stem it was applied from) and re-run.",
          file=stream)


def pending_migrations_cmd(ledger_path):
    with open(ledger_path, encoding="utf-8") as fh:
        rows = ledger_rows(fh.read())
    names = [n for n in rows if n.strip()]
    if not names:
        # "No rows" is not "nothing missing". An empty ledger read means the query failed,
        # the credential pointed somewhere with no migration history, or the target is not
        # the database anyone thinks it is. Reporting a clean guard from it would be a lie.
        print("LEDGER IS EMPTY. Refusing to treat 'no rows' as 'nothing missing'.")
        return 1
    blanks = blank_ledger_rows(rows)
    if blanks:
        print("PENDING MIGRATIONS  {} ledger row(s)".format(len(rows)))
        _refuse_blank_ledger_rows(blanks, len(rows), sys.stdout)
        return 1
    files = [f for f in os.listdir(MIGRATIONS) if f.endswith(".sql")]
    missing, unaccounted = match_ledger(names, files)
    print("PENDING MIGRATIONS  {} ledger row(s) vs {} file(s) in supabase/migrations/".format(
        len([n for n in names if n.strip()]), len(files)))
    if missing:
        print("  {} migration(s) in git are NOT on the target:".format(len(missing)))
        for f in missing:
            print("    MISSING {}".format(f))
        print("  Apply these to the target BEFORE the canonical functions.")
    # Reported here too, not only in the plan. This is the gate the FUNCTION apply runs, and
    # it is also proof h1 -- an unexplained ledger row means the two sides have stopped
    # describing the same history, which is not a state to apply functions through.
    if unaccounted:
        print("  {} ledger row(s) have no migration file and are not declared:".format(
            len(unaccounted)))
        for n in unaccounted:
            print("    UNACCOUNTED {}".format(n))
        print("  A renamed or deleted migration file is the usual cause. Restore the name, or")
        print("  record the row in DECLARED_ORPHAN_LEDGER_ROWS in scripts/sql_functions.py.")
    if missing or unaccounted:
        return 1
    print("  none -- every migration in git is recorded on the target.")
    return 0


# --------------------------------------------------------------------------------------
# migration-plan -- the machine-readable half of the same question
# --------------------------------------------------------------------------------------
#
# pending-migrations answers "is anything missing?" for a HUMAN and for the function apply's
# refusal. migration-plan answers "exactly which files, in exactly what order, and is that
# set safe to apply unattended?" for scripts/apply-migrations.sh. Same matcher, same ledger
# input; what differs is the contract:
#
#   stdout  bare filenames, one per line, in filename byte order -- and NOTHING else, so a
#           shell can read it without parsing prose.
#   stderr  the narrative a human reads in the deploy log.
#   exit 0  the plan is valid (it may legitimately be empty -- that is the idempotent case).
#        1  the ledger is empty or unreadable. "No rows" is never "nothing missing".
#        2  the CONTIGUITY GATE refused (see below).
#
# THE CONTIGUITY GATE, and why an automated applier needs one
#
# The matcher tells us WHICH files have no ledger row. It cannot tell us WHY. Two causes
# produce a missing entry and only one of them is safe to act on:
#
#   safe    the file is new and has never been applied -- it sits at the END of the sorted
#           list, after everything already on the target.
#   unsafe  the file WAS applied, but under a name the matcher can no longer recognise --
#           somebody renamed its descriptive part (0113_foo -> 0113_bar), so neither the
#           full-stem pass nor the declared-alias pass finds its row. Re-applying it
#           replays a data backfill that ADR-0050 says must never be re-run blindly.
#
# The two are told apart by POSITION. New work only ever appends, so a healthy missing set is
# a contiguous SUFFIX of the sorted file list: everything from the first gap onward, and
# nothing before it. A renamed old file puts a gap in the middle with applied files after it.
# A migration a human applied out of band ahead of its predecessors leaves a hole at the end.
# Both are refused, by name, with the position printed.
#
# POSITION IS NOT ENOUGH ON ITS OWN, and the case it misses is the likeliest one. Rename the
# NEWEST migration -- the file somebody just wrote and is still fiddling with -- and the
# missing set is STILL a contiguous tail, because there is nothing after it to leave stranded.
# The gate above passes and the file re-applies. So there is a second gate, on the other side
# of the match: every LEDGER ROW must be explained too, either by a file or by an explicit
# declaration (DECLARED_ORPHAN_LEDGER_ROWS). A renamed tail migration leaves its old row
# behind with nothing pointing at it, and that is what catches it.
#
# There is deliberately no override flag on either. A flag that turns this off is a flag
# somebody sets at 23:00 during a ship, which is precisely when the check is worth the most.
# The resolutions are human ones and the refusals print them: apply the gap by hand, restore
# the filename, stop applying out of band, or declare the row.


def migration_plan(ledger_names, migration_files):
    """Return (missing, ordered_files, gate_error_or_None).

    `ordered_files` is every migration in filename byte order -- the same order
    `ls -1 supabase/migrations/*.sql | sort` produces, which is the order
    supabase-sql-tests.yml replays the chain in. Byte order, not parsed ordinal: it is what
    already sorts the sanctioned duplicate 0065 pair into deployed order
    (0065_revoke_capture.sql before 0065_stream_notification_delivery.sql) without anyone
    having to special-case the collision.
    """
    ordered = sorted(migration_files)
    missing, unaccounted = match_ledger(ledger_names, migration_files)

    gate = {}

    # (i) CONTIGUITY. Told apart by POSITION -- new work only ever appends.
    if missing:
        first = ordered.index(missing[0])
        suffix = ordered[first:]
        if missing != suffix:
            gate = {
                "first_missing": missing[0],
                "first_index": first,
                "total": len(ordered),
                "applied_after_the_gap": [f for f in suffix if f not in set(missing)],
            }

    # (ii) UNACCOUNTED ROWS. Position cannot catch a rename of the NEWEST migration: the
    # missing set is still a contiguous tail, so (i) passes and the file re-applies. The
    # orphaned ledger row is the only evidence that it is not new, so it is a refusal in its
    # own right -- and it also catches a migration deleted from git, which is the same class
    # of event and equally not something to apply through.
    if unaccounted:
        gate["unaccounted"] = unaccounted

    return missing, ordered, (gate or None)


def migration_plan_cmd(ledger_path):
    with open(ledger_path, encoding="utf-8") as fh:
        rows = ledger_rows(fh.read())
    live = [n for n in rows if n.strip()]
    if not live:
        print("LEDGER IS EMPTY. Refusing to treat 'no rows' as 'nothing missing'.",
              file=sys.stderr)
        return 1

    # Exit 2, the same as the contiguity and unaccounted gates: this is a ledger a human has to
    # look at, not a connection that failed. See ledger_rows() for why a nameless row is the
    # one malformation that fails in the silent direction.
    blanks = blank_ledger_rows(rows)
    if blanks:
        print("MIGRATION PLAN  {} ledger row(s)".format(len(rows)), file=sys.stderr)
        _refuse_blank_ledger_rows(blanks, len(rows), sys.stderr)
        return 2

    files = [f for f in os.listdir(MIGRATIONS) if f.endswith(".sql")]
    missing, ordered, gate = migration_plan(live, files)

    print("MIGRATION PLAN  {} ledger row(s) vs {} file(s) in supabase/migrations/".format(
        len(live), len(ordered)), file=sys.stderr)

    if gate is not None:
        if "first_missing" in gate:
            print("  REFUSING: the missing set is not a contiguous tail of the sorted files.",
                  file=sys.stderr)
            print("  first missing: {} (file {} of {})".format(
                gate["first_missing"], gate["first_index"] + 1, gate["total"]),
                file=sys.stderr)
            print("  but {} file(s) AFTER it are already on the target:".format(
                len(gate["applied_after_the_gap"])), file=sys.stderr)
            for f in gate["applied_after_the_gap"]:
                print("    APPLIED-AFTER-THE-GAP {}".format(f), file=sys.stderr)
            print("  A missing file with applied files after it means one of two things, and"
                  " neither is safe", file=sys.stderr)
            print("  to fix by applying: either an already-applied migration was RENAMED so"
                  " its ledger row", file=sys.stderr)
            print("  no longer matches it (re-applying would replay its data backfill), or a"
                  " later migration", file=sys.stderr)
            print("  was applied out of band ahead of this one (applying now would land them"
                  " out of order).", file=sys.stderr)
            print("  Resolve by hand -- apply the gap, or restore the name -- then re-run.",
                  file=sys.stderr)
        if "unaccounted" in gate:
            print("  REFUSING: {} ledger row(s) have no migration file and are not declared:"
                  .format(len(gate["unaccounted"])), file=sys.stderr)
            for n in gate["unaccounted"]:
                print("    UNACCOUNTED {}".format(n), file=sys.stderr)
            print("  The target recorded these migrations; git cannot say what they were."
                  " The usual", file=sys.stderr)
            print("  cause is an applied migration whose FILE WAS RENAMED OR DELETED -- and if"
                  " it was the", file=sys.stderr)
            print("  newest one, nothing else catches it: the missing set is still a"
                  " contiguous tail, so the", file=sys.stderr)
            print("  renamed file would re-apply and replay whatever one-shot backfill it"
                  " carries.", file=sys.stderr)
            print("  Resolve by hand -- restore the filename, or record the row in"
                  " DECLARED_ORPHAN_LEDGER_ROWS", file=sys.stderr)
            print("  in scripts/sql_functions.py with a note saying what it was -- then"
                  " re-run.", file=sys.stderr)
        return 2

    if not missing:
        print("  none -- every migration in git is recorded on the target.", file=sys.stderr)
        return 0

    print("  {} migration(s) to apply, in filename order (files {}-{} of {}):".format(
        len(missing), ordered.index(missing[0]) + 1, len(ordered), len(ordered)),
        file=sys.stderr)
    for f in missing:
        print("    APPLY {}".format(f), file=sys.stderr)
    for f in missing:
        print(f)
    return 0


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

    p = sub.add_parser("plan", help="classify every canonical file against a target manifest")
    p.add_argument("--live", required=True, help="manifest file produced by manifest-sql")
    p.add_argument("--require-clean", action="store_true",
                   help="exit non-zero unless DRIFT and NOT-ON-TARGET are both zero")
    p.add_argument("--canary", action="store_true",
                   help="inject a known-wrong entry and require it to be caught as DRIFT")
    p.add_argument("--quiet", action="store_true", help="verdict lines only")

    pm = sub.add_parser("pending-migrations",
                        help="assert every migration in git is on the target")
    pm.add_argument("--ledger", required=True,
                    help="file of schema_migrations.name values, one per line")

    mp = sub.add_parser("migration-plan",
                        help="print the migrations to apply, in order, on stdout")
    mp.add_argument("--ledger", required=True,
                    help="file of schema_migrations.name values, one per line")

    sub.add_parser("lint", help="refuse DROP / transaction control / psql meta-commands")
    sub.add_parser("lint-migrations",
                   help="refuse what breaks one-transaction-per-file in supabase/migrations")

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
        for p_ in apply_order():
            print(p_)
        return 0
    if a.cmd == "plan":
        return plan(a.live, a.require_clean, a.canary, a.quiet)
    if a.cmd == "pending-migrations":
        return pending_migrations_cmd(a.ledger)
    if a.cmd == "migration-plan":
        return migration_plan_cmd(a.ledger)
    if a.cmd == "lint":
        problems = lint_canonical()
        n = len([f for f in os.listdir(FUNCTIONS) if f.endswith(".sql")])
        print("LINT  supabase/schema/functions/  ({} file(s))".format(n))
        if not problems:
            print("  clean -- no DROP, no transaction control, no psql meta-commands.")
            return 0
        for why in problems:
            print("    REFUSED {}".format(why))
        return 1
    if a.cmd == "lint-migrations":
        problems = lint_migrations()
        n = len([f for f in os.listdir(MIGRATIONS) if f.endswith(".sql")])
        print("LINT  supabase/migrations/  ({} file(s))".format(n))
        if not problems:
            print("  clean -- every file is safe to apply as ONE transaction.")
            return 0
        for why in problems:
            print("    REFUSED {}".format(why))
        return 1
    fns = scan()
    multi = {k: v for k, v in fns.items() if len([x for x in v if x["kind"] == "create"]) > 1}
    print("functions found: {} ({} redefined more than once)".format(len(fns), len(multi)))
    return 0


if __name__ == "__main__":
    sys.exit(main())
