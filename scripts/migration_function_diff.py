#!/usr/bin/env python3
"""Surface what a migration REMOVED when it redefines an existing database function.

THE PROBLEM
-----------
Migrations are append-only: every change is a NEW file. A git diff of a migration
PR is therefore all ADDED lines. Git can never show what was deleted, because from
git's point of view nothing was deleted -- a file was added. The deletion happens
inside the database at apply time, where no reviewer is looking.

A developer changing a function copies its body from somewhere, edits it, and saves
it with CREATE OR REPLACE -- which overwrites whatever is live with exactly what it
is handed. Copy a STALE version and every change made since silently vanishes. No
error, no conflict, no diff.

This has bitten at least three times in this repo. The reference case is join_click:
migration 0055 added a receive_scope category rule; 0063 rebuilt the body from a
PRE-0055 base to add notifications, so the notifications landed and the receive_scope
rule silently vanished; 0066 correctly based itself on 0063 and faithfully inherited
the omission. It was fixed only in 0088.

WHAT THIS DOES
--------------
For every function DEFINED in an incoming (added) migration, reconstruct the PRIOR
true-latest definition of that same signature from the pre-existing migrations, diff
the two bodies, and report what the new one REMOVED.

Pure static analysis of the .sql files. No Docker, no live database.

THE HARD PART: RESOLVING THE TRUE LATEST
----------------------------------------
A function is DEFINED by some migrations and merely MENTIONED by others -- in prose,
in a `comment on function`, in a `grant execute on function`, in a `perform` call
inside another function's body. For join_click, migrations 0007/0016/0017/0055/0063/
0066/0088 define it while 0027/0086 only mention it. Resolving a mention as a definition
would make this tool lie in exactly the way the bug does.

So the resolver:
  * lexes SQL properly -- line comments, block comments, single-quoted strings,
    E-strings, dollar-quoted bodies -- and only ever matches keywords in real code.
    A `create or replace function` sitting inside a comment or inside another
    function's dollar-quoted body is not a definition site.
  * splits into top-level statements and anchors on the statement's LEADING
    keywords, so `comment on function f(text)` and `revoke execute on function
    f(text)` can never be mistaken for `create function f(text)`.
  * keys functions by NAME + normalised ARGUMENT TYPE LIST, because Postgres does.
    create_person(text, boolean, age_band) and create_person(uuid, text, boolean,
    age_band) are different functions and must not be diffed against each other.
  * tracks `drop function` as well as `create function`, so a dropped-and-recreated
    function resolves to the right prior -- and so the ACL variant of the same bug
    can be reported (that is the second of the three known incidents). A DROP
    discards the function's ACL and CREATE restores Postgres' default of EXECUTE TO
    PUBLIC, so what a drop-and-recreate silently loses is the REVOKE. Losing a
    revoke fails OPEN, which is why it survives unnoticed; losing a grant would
    fail closed and be caught within minutes.

WHAT GATES, AND WHY IT IS NOT EVERYTHING
----------------------------------------
Two tiers, because the two signals are qualitatively different:

  * An identifier that existed in the prior body and appears NOWHERE in the new one
    means a named thing was dropped rather than rewritten. That is the shape of the
    join_click bug and it FAILS the build, unless the migration carries an
    `-- INTENTIONAL-REMOVAL:` marker naming what is going and why.
  * Code that changed while every identifier survived is an ordinary rewrite. It is
    reported loudly but does not gate.

Measured on this repo's history, the identifier gate fires on 20% of
function-defining migrations; gating every removed line would fire on 47%. A check
that cries wolf gets switched off, and a switched-off check misses everything. Use
`--gate any` to gate on any removed line, `--gate none` to report without gating.

The acknowledgement marker lives in the MIGRATION FILE, not the PR body: the
migration is the durable record. The next person to copy this body will read the
file and will never see the PR description.

Usage
-----
  # what a PR adds, resolved against its merge base
  migration_function_diff.py --base origin/main --head HEAD

  # ask the same question of history: what did this already-committed migration remove?
  migration_function_diff.py --as-if 0063

  # retrospective audit of the whole tree
  migration_function_diff.py --all --gate none

  # the acceptance tests, including the join_click 0063 regression
  migration_function_diff.py --self-test

Exit codes: 0 = nothing gating, 1 = a gating removal, 2 = tool/usage error.
"""

from __future__ import annotations

import argparse
import difflib
import os
import re
import subprocess
import sys
from dataclasses import dataclass, field
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
MIGRATION_DIR = ROOT / "supabase" / "migrations"

# A migration filename is NNNN_slug.sql. The ordinal orders the apply sequence;
# the filename breaks ties so that an ordinal collision (two 0065_* files exist
# today) still yields a deterministic order.
MIGRATION_NAME_RE = re.compile(r"^(\d+)_.*\.sql$")

# An acknowledgement marker in the NEW migration names what is being dropped and why.
# It is deliberately required in the MIGRATION FILE and not in the PR body: the
# migration is the durable record, the PR body is not. The next person to copy this
# body needs to see the note; they will never see the PR description.
ACK_MARKER_RE = re.compile(r"--\s*INTENTIONAL-REMOVAL:\s*(\S.*)$", re.IGNORECASE)

MAX_REMOVED_LINES_SHOWN = 60
MAX_FUNCTIONS_IN_COMMENT = 25


# ---------------------------------------------------------------------------
# SQL lexing
# ---------------------------------------------------------------------------

# Span kinds. Only CODE spans are searched for keywords; everything else is inert.
CODE = "code"
LINE_COMMENT = "line_comment"
BLOCK_COMMENT = "block_comment"
STRING = "string"
QUOTED_IDENT = "quoted_ident"
DOLLAR = "dollar"


@dataclass(frozen=True)
class Span:
    kind: str
    start: int
    end: int
    # For DOLLAR spans: offsets of the content between the delimiters. Lets us pull a
    # function body out without re-parsing the tag.
    inner_start: int = -1
    inner_end: int = -1


DOLLAR_TAG_RE = re.compile(r"\$([A-Za-z_][A-Za-z0-9_]*)?\$")


def scan(sql: str) -> list[Span]:
    """Classify every byte of a SQL file as code, comment, string or dollar-quoted body.

    This is the foundation the whole tool stands on. Getting it wrong means matching
    `create or replace function` inside a comment or inside another function's body,
    which produces phantom definition sites and a lying report.
    """
    spans: list[Span] = []
    i = 0
    n = len(sql)
    code_start = 0

    def close_code(upto: int) -> None:
        if upto > code_start:
            spans.append(Span(CODE, code_start, upto))

    while i < n:
        ch = sql[i]

        # -- line comment
        if ch == "-" and sql.startswith("--", i):
            close_code(i)
            end = sql.find("\n", i)
            end = n if end == -1 else end
            spans.append(Span(LINE_COMMENT, i, end))
            i = end
            code_start = i
            continue

        # /* block comment */ -- Postgres nests these, so track depth.
        if ch == "/" and sql.startswith("/*", i):
            close_code(i)
            depth = 1
            j = i + 2
            while j < n and depth > 0:
                if sql.startswith("/*", j):
                    depth += 1
                    j += 2
                elif sql.startswith("*/", j):
                    depth -= 1
                    j += 2
                else:
                    j += 1
            spans.append(Span(BLOCK_COMMENT, i, j))
            i = j
            code_start = i
            continue

        # $tag$ dollar-quoted body $tag$ -- note this correctly ignores $1 positional
        # parameters, because the regex demands a closing '$' right after the tag.
        if ch == "$":
            m = DOLLAR_TAG_RE.match(sql, i)
            if m:
                close_code(i)
                delim = m.group(0)
                body_start = m.end()
                end = sql.find(delim, body_start)
                if end == -1:
                    # Unterminated body. Fail loud rather than silently swallowing the
                    # rest of the file as a string -- a truncated body would produce a
                    # wrong diff, which is worse than no diff.
                    raise ToolError(
                        f"unterminated dollar-quoted body opened with {delim} "
                        f"at offset {i}"
                    )
                spans.append(
                    Span(DOLLAR, i, end + len(delim), body_start, end)
                )
                i = end + len(delim)
                code_start = i
                continue

        # 'single quoted string', with '' escape. E'...' also honours backslash escapes.
        if ch == "'":
            close_code(i)
            escaped = i > 0 and sql[i - 1] in "eE" and (
                i < 2 or not (sql[i - 2].isalnum() or sql[i - 2] == "_")
            )
            j = i + 1
            while j < n:
                if escaped and sql[j] == "\\":
                    j += 2
                    continue
                if sql[j] == "'":
                    if j + 1 < n and sql[j + 1] == "'":
                        j += 2
                        continue
                    j += 1
                    break
                j += 1
            spans.append(Span(STRING, i, j))
            i = j
            code_start = i
            continue

        # "quoted identifier" -- inert for keyword matching but must not be scanned
        # for quotes/comments either.
        if ch == '"':
            close_code(i)
            j = i + 1
            while j < n:
                if sql[j] == '"':
                    if j + 1 < n and sql[j + 1] == '"':
                        j += 2
                        continue
                    j += 1
                    break
                j += 1
            spans.append(Span(QUOTED_IDENT, i, j))
            i = j
            code_start = i
            continue

        i += 1

    close_code(n)
    return spans


def code_mask(sql: str, spans: list[Span]) -> str:
    """A same-length projection of the file with every non-code byte blanked.

    Offsets and line numbers are preserved (newlines survive), so a match in the mask
    can be sliced straight out of the original text. Searching the mask instead of the
    raw SQL is what makes keyword matching immune to comments and string contents.
    """
    out = bytearray(b" " * len(sql))
    raw = sql.encode("utf-8", "surrogatepass") if False else None  # offsets are chars
    chars = list(" " * len(sql))
    for span in spans:
        if span.kind == CODE:
            chars[span.start : span.end] = list(sql[span.start : span.end])
        else:
            # Keep newlines so line numbers computed from the mask stay truthful.
            for k in range(span.start, span.end):
                if sql[k] == "\n":
                    chars[k] = "\n"
    del out, raw
    return "".join(chars)


# ---------------------------------------------------------------------------
# Statements
# ---------------------------------------------------------------------------


@dataclass
class Statement:
    start: int
    end: int
    raw: str      # original text, comments and all -- used for reporting
    masked: str   # code-only projection -- used for all keyword matching
    line: int     # 1-based line of the first code character


def split_statements(sql: str, mask: str, spans: list[Span]) -> list[Statement]:
    """Split on top-level semicolons found in CODE spans only.

    A semicolon inside a dollar-quoted plpgsql body (there are many) or inside a
    comment does not end a statement.
    """
    statements: list[Statement] = []
    start = 0
    for idx, ch in enumerate(mask):
        if ch == ";":
            statements.append(_make_statement(sql, mask, start, idx + 1))
            start = idx + 1
    if sql[start:].strip():
        statements.append(_make_statement(sql, mask, start, len(sql)))
    return [s for s in statements if s.masked.strip()]


def _make_statement(sql: str, mask: str, start: int, end: int) -> Statement:
    raw = sql[start:end]
    masked = mask[start:end]
    offset = len(masked) - len(masked.lstrip())
    line = sql.count("\n", 0, start + offset) + 1
    return Statement(start=start, end=end, raw=raw, masked=masked, line=line)


# ---------------------------------------------------------------------------
# Signatures
# ---------------------------------------------------------------------------

# Postgres identifies a function by name + the types of its IN/INOUT parameters.
# Parameter NAMES, DEFAULTs, OUT parameters and type modifiers are all excluded from
# identity, so they are stripped before comparison.
TYPE_ALIASES = {
    "int": "integer",
    "int2": "smallint",
    "int4": "integer",
    "int8": "bigint",
    "bool": "boolean",
    "varchar": "character varying",
    "char": "character",
    "timestamptz": "timestamp with time zone",
    "timestamp": "timestamp without time zone",
    "timetz": "time with time zone",
    "time": "time without time zone",
    "decimal": "numeric",
    "float4": "real",
    "float8": "double precision",
}

ARG_MODES = {"in", "out", "inout", "variadic"}

QNAME = r'(?:"[^"]+"|[A-Za-z_][A-Za-z0-9_$]*)'
QUALIFIED_NAME_RE = re.compile(rf"({QNAME})(?:\s*\.\s*({QNAME}))?")

CREATE_FUNCTION_RE = re.compile(
    rf"^\s*create\s+(?:or\s+replace\s+)?function\s+({QNAME}(?:\s*\.\s*{QNAME})?)\s*\(",
    re.IGNORECASE,
)
DROP_FUNCTION_RE = re.compile(
    rf"^\s*drop\s+function\s+(?:if\s+exists\s+)?({QNAME}(?:\s*\.\s*{QNAME})?)\s*\(",
    re.IGNORECASE,
)
GRANT_EXECUTE_RE = re.compile(
    rf"^\s*grant\s+execute\s+on\s+function\s+({QNAME}(?:\s*\.\s*{QNAME})?)\s*\(",
    re.IGNORECASE,
)
REVOKE_EXECUTE_RE = re.compile(
    rf"^\s*revoke\s+execute\s+on\s+function\s+({QNAME}(?:\s*\.\s*{QNAME})?)\s*\(",
    re.IGNORECASE,
)
# A revoke only matters to this check when it strips the PUBLIC / anon default.
PUBLIC_ROLE_RE = re.compile(r"\bfrom\b.*\b(public|anon)\b", re.IGNORECASE | re.DOTALL)


def normalise_name(raw: str) -> str:
    """public.join_click / "join_click" / join_click -> public.join_click."""
    m = QUALIFIED_NAME_RE.match(raw.strip())
    if not m:
        raise ToolError(f"unparseable function name: {raw!r}")
    schema, name = (m.group(1), m.group(2)) if m.group(2) else ("public", m.group(1))
    return f"{_unquote(schema).lower()}.{_unquote(name).lower()}"


def _unquote(ident: str) -> str:
    ident = ident.strip()
    if ident.startswith('"') and ident.endswith('"') and len(ident) >= 2:
        return ident[1:-1].replace('""', '"')
    return ident


def split_top_level(text: str, sep: str = ",") -> list[str]:
    """Split on `sep` at paren depth zero -- so numeric(10,2) stays one argument."""
    parts: list[str] = []
    depth = 0
    current: list[str] = []
    for ch in text:
        if ch in "([":
            depth += 1
        elif ch in ")]":
            depth -= 1
        if ch == sep and depth == 0:
            parts.append("".join(current))
            current = []
        else:
            current.append(ch)
    parts.append("".join(current))
    return parts


def normalise_arg_types(arg_text: str) -> tuple[str, ...]:
    """Reduce a parameter list to the tuple of types that gives the function identity."""
    types: list[str] = []
    for chunk in split_top_level(arg_text):
        chunk = chunk.strip()
        if not chunk:
            continue

        tokens = chunk.split()
        mode = "in"
        if tokens and tokens[0].lower() in ARG_MODES:
            mode = tokens[0].lower()
            tokens = tokens[1:]
        # OUT parameters do not participate in a function's identity in Postgres.
        if mode == "out":
            continue

        rest = " ".join(tokens)
        # Strip DEFAULT <expr> / = <expr>; neither is part of the signature.
        rest = re.split(r"\bdefault\b", rest, maxsplit=1, flags=re.IGNORECASE)[0]
        rest = split_top_level(rest, "=")[0]
        rest = rest.strip()
        if not rest:
            continue

        tokens = rest.split()
        # A parameter may be `name type` or a bare `type`. Multi-word types
        # (timestamp with time zone) and qualified types (public.age_band) mean we
        # cannot just take the last token, so probe: if dropping the first token
        # still leaves something that parses as a type, the first token was a name.
        if len(tokens) >= 2 and _looks_like_param_name(tokens[0], tokens[1:]):
            rest = " ".join(tokens[1:])

        types.append(canonical_type(rest))
    return tuple(types)


def _looks_like_param_name(first: str, remainder: list[str]) -> bool:
    """True when `first` is a parameter name rather than the head of a multi-word type."""
    head = first.lower().rstrip("[]")
    # Heads of the multi-word / qualified types Postgres actually has.
    type_heads = {
        "timestamp", "time", "character", "double", "bit", "interval", "numeric",
        "decimal", "national",
    }
    if head in type_heads:
        return False
    if "." in first:
        return False
    return bool(remainder)


def canonical_type(raw: str) -> str:
    """Canonicalise a type reference for comparison.

    Drops type modifiers (varchar(10) and varchar are the same function signature),
    unwraps the public schema (public.age_band and age_band resolve identically under
    this repo's search_path), lowercases, and folds Postgres' alias spellings.
    """
    text = raw.strip().lower()
    array_suffix = ""
    while text.endswith("[]"):
        array_suffix += "[]"
        text = text[:-2].strip()
    text = re.sub(r"\([^)]*\)", "", text).strip()
    text = re.sub(r"\s+", " ", text)
    if text.startswith("public."):
        text = text[len("public.") :]
    text = _unquote(text)
    text = TYPE_ALIASES.get(text, text)
    return text + array_suffix


def signature_string(name: str, types: tuple[str, ...]) -> str:
    return f"{name}({', '.join(types)})"


# ---------------------------------------------------------------------------
# Migration model
# ---------------------------------------------------------------------------


@dataclass
class Definition:
    signature: str
    name: str
    arg_types: tuple[str, ...]
    body: str
    statement: str
    migration: str
    line: int


@dataclass
class Migration:
    path: Path
    filename: str
    ordinal: int
    sql: str
    definitions: list[Definition] = field(default_factory=list)
    drops: list[str] = field(default_factory=list)             # signatures dropped
    execute_grants: set[str] = field(default_factory=set)      # signatures re-granted
    public_revokes: set[str] = field(default_factory=set)      # EXECUTE revoked from public/anon
    ack_markers: list[str] = field(default_factory=list)

    @property
    def sort_key(self) -> tuple[int, str]:
        return (self.ordinal, self.filename)


class ToolError(RuntimeError):
    """A condition the tool cannot analyse. Always fatal -- never a silent fallback."""


def parse_migration(path: Path) -> Migration:
    m = MIGRATION_NAME_RE.match(path.name)
    if not m:
        raise ToolError(f"migration filename does not match NNNN_slug.sql: {path.name}")
    sql = path.read_text(encoding="utf-8")
    spans = scan(sql)
    mask = code_mask(sql, spans)
    statements = split_statements(sql, mask, spans)

    migration = Migration(
        path=path, filename=path.name, ordinal=int(m.group(1)), sql=sql
    )

    for line in sql.splitlines():
        ack = ACK_MARKER_RE.search(line)
        if ack:
            migration.ack_markers.append(ack.group(1).strip())

    dollar_spans = [s for s in spans if s.kind == DOLLAR]

    for stmt in statements:
        create = CREATE_FUNCTION_RE.match(stmt.masked)
        if create:
            migration.definitions.append(
                _build_definition(migration, stmt, create, dollar_spans, sql)
            )
            continue

        drop = DROP_FUNCTION_RE.match(stmt.masked)
        if drop:
            sig = _signature_from_call(stmt.masked, drop)
            if sig:
                migration.drops.append(sig)
            continue

        grant = GRANT_EXECUTE_RE.match(stmt.masked)
        if grant:
            sig = _signature_from_call(stmt.masked, grant)
            if sig:
                migration.execute_grants.add(sig)
            continue

        revoke = REVOKE_EXECUTE_RE.match(stmt.masked)
        if revoke:
            sig = _signature_from_call(stmt.masked, revoke)
            if sig and PUBLIC_ROLE_RE.search(stmt.masked):
                migration.public_revokes.add(sig)

    return migration


def _matching_paren(text: str, open_index: int) -> int:
    """Index of the ')' closing the '(' at open_index, or -1. Operates on the mask."""
    depth = 0
    for i in range(open_index, len(text)):
        if text[i] == "(":
            depth += 1
        elif text[i] == ")":
            depth -= 1
            if depth == 0:
                return i
    return -1


def _signature_from_call(masked: str, match: re.Match[str]) -> str | None:
    """Signature for a `drop function f(...)` / `grant ... on function f(...)`."""
    open_paren = match.end() - 1
    close = _matching_paren(masked, open_paren)
    if close == -1:
        return None
    name = normalise_name(match.group(1))
    types = normalise_arg_types(masked[open_paren + 1 : close])
    return signature_string(name, types)


def _build_definition(
    migration: Migration,
    stmt: Statement,
    match: re.Match[str],
    dollar_spans: list[Span],
    sql: str,
) -> Definition:
    open_paren = match.end() - 1
    close = _matching_paren(stmt.masked, open_paren)
    if close == -1:
        raise ToolError(
            f"{migration.filename}:{stmt.line}: unbalanced parameter list in "
            f"create function"
        )
    name = normalise_name(match.group(1))
    arg_types = normalise_arg_types(stmt.masked[open_paren + 1 : close])

    # The body is the first dollar-quoted literal inside this statement. `set
    # search_path = ''` is an ordinary string span, so it cannot be mistaken for one.
    body = ""
    for span in dollar_spans:
        if stmt.start <= span.start < stmt.end:
            body = sql[span.inner_start : span.inner_end]
            break
    if not body.strip():
        # A SQL-language function may inline its body without dollar quoting. We do
        # not silently treat that as an empty body -- fall back to the statement text
        # after AS so the diff is still meaningful.
        after_as = re.split(r"\bas\b", stmt.raw, maxsplit=1, flags=re.IGNORECASE)
        body = after_as[1] if len(after_as) > 1 else stmt.raw

    return Definition(
        signature=signature_string(name, arg_types),
        name=name,
        arg_types=arg_types,
        body=body,
        statement=stmt.raw,
        migration=migration.filename,
        line=stmt.line,
    )


def load_migrations(directory: Path) -> list[Migration]:
    if not directory.is_dir():
        raise ToolError(f"migration directory not found: {directory}")
    migrations = [
        parse_migration(p)
        for p in sorted(directory.glob("*.sql"))
        if MIGRATION_NAME_RE.match(p.name)
    ]
    migrations.sort(key=lambda m: m.sort_key)
    return migrations


# ---------------------------------------------------------------------------
# Removal analysis
# ---------------------------------------------------------------------------

SQL_KEYWORDS = {
    "select", "from", "where", "insert", "into", "values", "update", "set", "delete",
    "returning", "on", "conflict", "do", "nothing", "and", "or", "not", "null", "is",
    "case", "when", "then", "else", "end", "if", "elsif", "elseif", "begin", "declare",
    "return", "returns", "raise", "exception", "perform", "loop", "for", "in", "exists",
    "as", "join", "left", "right", "inner", "outer", "full", "cross", "lateral", "using",
    "order", "by", "group", "having", "limit", "offset", "distinct", "union", "all",
    "with", "recursive", "create", "replace", "function", "language", "plpgsql", "sql",
    "security", "definer", "invoker", "stable", "volatile", "immutable", "strict",
    "default", "true", "false", "asc", "desc", "nulls", "first", "last", "cast",
    "coalesce", "count", "sum", "min", "max", "now", "true", "false", "table", "row",
    "constant", "alias", "found", "new", "old", "current_setting", "int", "integer",
    "text", "uuid", "boolean", "bool", "timestamptz", "jsonb", "json", "bytea",
    "smallint", "bigint", "numeric", "void", "record", "setof", "rowtype", "type",
    "of", "to", "grant", "revoke", "execute", "comment", "drop", "alter", "add",
    "column", "index", "unique", "primary", "key", "foreign", "references", "check",
    "between", "like", "ilike", "any", "some", "array", "unnest", "coalesce", "nullif",
    "greatest", "least", "extract", "interval", "public", "auth", "uid", "search_path",
}

IDENTIFIER_RE = re.compile(r"[A-Za-z_][A-Za-z0-9_]*")


def body_lines(body: str) -> list[str]:
    return body.strip("\n").splitlines()


def classify_line(line: str) -> str:
    stripped = line.strip()
    if not stripped:
        return "blank"
    if stripped.startswith("--"):
        return "comment"
    return "code"


def normalise_line(line: str) -> str:
    """Whitespace- and comment-insensitive form, for detecting moved (not removed) lines.

    A trailing comma is stripped: appending an item to a select list, a RETURNS TABLE
    column list or a declaration block puts a comma on the previously-last line, and
    reporting that line as "removed" is noise -- nothing left the function. Trailing
    semicolons are deliberately NOT stripped, because losing one means a statement was
    restructured, which is exactly the kind of change worth showing.
    """
    spans = scan(line)
    mask = code_mask(line, spans)
    # Strings are blanked by the mask; put a placeholder back so two different string
    # literals do not normalise to the same line.
    for span in spans:
        if span.kind in (STRING, DOLLAR):
            mask = mask[: span.start] + "'" + " " * (span.end - span.start - 1) + mask[span.end :]
    return re.sub(r"\s+", " ", mask).strip().lower().rstrip(",")


def code_identifiers(body: str) -> set[str]:
    """Identifiers appearing in real code -- comments and string contents excluded.

    Comparing these sets across two versions of a body gives the crispest possible
    signal: a name that was in the old body and appears NOWHERE in the new one is
    almost certainly a capability that was dropped.
    """
    spans = scan(body)
    mask = code_mask(body, spans)
    return {
        token.lower()
        for token in IDENTIFIER_RE.findall(mask)
        if token.lower() not in SQL_KEYWORDS
    }


@dataclass
class RemovedLine:
    text: str
    kind: str      # code | comment | blank
    moved: bool    # present elsewhere in the new body -- reformatted, not removed


@dataclass
class Finding:
    signature: str
    new_migration: str
    new_line: int
    prior_migration: str | None
    prior_line: int | None
    removed: list[RemovedLine] = field(default_factory=list)
    added_count: int = 0
    lost_identifiers: set[str] = field(default_factory=set)
    diff: list[str] = field(default_factory=list)
    kind: str = "redefinition"   # redefinition | new | new_overload | replacement
    acknowledged: bool = False
    ack_text: list[str] = field(default_factory=list)
    acl_reset: bool = False      # dropped + recreated without re-issuing the REVOKE

    @property
    def removed_code(self) -> list[RemovedLine]:
        return [r for r in self.removed if r.kind == "code" and not r.moved]

    @property
    def removed_comments(self) -> list[RemovedLine]:
        return [r for r in self.removed if r.kind == "comment" and not r.moved]

    @property
    def is_material(self) -> bool:
        """Worth putting in front of a reviewer: code disappeared, or an ACL reset."""
        return bool(self.removed_code) or self.acl_reset

    def is_gating(self, gate: str) -> bool:
        """Worth FAILING the build over.

        Two tiers, because the two signals are qualitatively different:

        * An identifier that existed in the old body and appears NOWHERE in the new
          one means a named thing -- a variable, a column, a called function -- was
          dropped, not rewritten. That is the shape of the join_click bug, and it is
          a strong enough signal to stop a merge.
        * Code lines that changed while every identifier survived is the shape of an
          ordinary rewrite. Reported loudly, but not gated, because gating it would
          fire on roughly half of all function-touching migrations and train people
          to paste the acknowledgement marker without reading it. A check that cries
          wolf gets switched off, and a switched-off check misses 100%.

        `--gate any` collapses both tiers for callers who want maximum strictness.
        """
        if gate == "none":
            return False
        if not self.is_material:
            return False
        if self.acknowledged:
            return False
        if gate == "any":
            return True
        return bool(self.lost_identifiers) or self.acl_reset


def analyse(
    prior: Definition | None,
    current: Definition,
    migration: Migration,
    kind: str = "redefinition",
) -> Finding:
    finding = Finding(
        signature=current.signature,
        new_migration=current.migration,
        new_line=current.line,
        prior_migration=prior.migration if prior else None,
        prior_line=prior.line if prior else None,
        kind=kind,
        ack_text=list(migration.ack_markers),
        acknowledged=bool(migration.ack_markers),
    )
    if prior is None:
        return finding

    old_lines = body_lines(prior.body)
    new_lines = body_lines(current.body)
    new_normalised = {normalise_line(line) for line in new_lines}

    for line in difflib.unified_diff(old_lines, new_lines, lineterm="", n=2):
        finding.diff.append(line)

    matcher = difflib.SequenceMatcher(None, old_lines, new_lines, autojunk=False)
    for tag, i1, i2, j1, j2 in matcher.get_opcodes():
        if tag in ("delete", "replace"):
            for line in old_lines[i1:i2]:
                kind_of_line = classify_line(line)
                if kind_of_line == "blank":
                    continue
                finding.removed.append(
                    RemovedLine(
                        text=line,
                        kind=kind_of_line,
                        moved=normalise_line(line) in new_normalised,
                    )
                )
        if tag in ("insert", "replace"):
            finding.added_count += j2 - j1

    finding.lost_identifiers = code_identifiers(prior.body) - code_identifiers(
        current.body
    )
    return finding


def resolve_findings(
    migrations: list[Migration], target_filenames: list[str]
) -> list[Finding]:
    """Walk the migration timeline and diff each target definition against its true prior.

    The timeline is replayed in apply order. `latest[signature]` holds the definition
    that would be live at that point -- updated by every create, removed by every drop.
    That replay is what makes the prior resolution correct: it sees only definition
    sites, never mentions, and it keys on the full signature so overloads stay distinct.
    """
    targets = set(target_filenames)
    latest: dict[str, Definition] = {}
    latest_by_name: dict[str, Definition] = {}
    findings: list[Finding] = []

    for migration in migrations:
        if migration.filename in targets:
            # Snapshot before applying this migration -- that is the "prior" state.
            for definition in migration.definitions:
                prior = latest.get(definition.signature)
                kind = "redefinition"
                if prior is None:
                    same_name = latest_by_name.get(definition.name)
                    dropped_here = [
                        sig
                        for sig in migration.drops
                        if sig.startswith(definition.name + "(")
                        and sig != definition.signature
                    ]
                    if same_name is not None and dropped_here:
                        # The migration drops one overload and creates another. The
                        # old body is the reviewer's real baseline even though the
                        # signatures differ, so diff it -- but label it advisory.
                        prior = same_name
                        kind = "replacement"
                    elif same_name is not None:
                        kind = "new_overload"
                    else:
                        kind = "new"

                finding = analyse(prior, definition, migration, kind)

                # A DROP discards the function's ACL. CREATE then remakes it with
                # Postgres' default, which is EXECUTE TO PUBLIC. So what a
                # drop-and-recreate silently loses is the REVOKE, not the GRANT --
                # and losing a revoke fails OPEN: the function becomes callable by
                # public/anon again. Losing a grant would fail closed and be noticed
                # within minutes; losing a revoke is invisible until someone audits.
                # This is the second of the three known incidents in this repo.
                if definition.signature in migration.drops:
                    revoked_before = any(
                        definition.signature in m.public_revokes
                        for m in migrations
                        if m.sort_key < migration.sort_key
                    )
                    if (
                        revoked_before
                        and definition.signature not in migration.public_revokes
                    ):
                        finding.acl_reset = True

                findings.append(finding)

        for definition in migration.definitions:
            latest[definition.signature] = definition
            latest_by_name[definition.name] = definition
        for dropped in migration.drops:
            # A drop that is followed by a create in the same migration is undone by
            # the loop above, which runs after. Order matters: definitions win.
            if dropped not in {d.signature for d in migration.definitions}:
                latest.pop(dropped, None)

    return findings


# ---------------------------------------------------------------------------
# Reporting
# ---------------------------------------------------------------------------


def _render_finding_text(finding: Finding, out: list[str]) -> None:
    out.append(f"  new      {finding.new_migration}:{finding.new_line}")
    out.append(f"  prior    {finding.prior_migration}:{finding.prior_line}")
    if finding.kind == "replacement":
        out.append(
            "  note     signature changed; the prior overload is dropped by this "
            "migration. Diff is advisory."
        )
    if finding.acl_reset:
        out.append(
            "  ACL      dropped and recreated WITHOUT re-issuing the REVOKE. A drop "
            "discards the ACL and"
        )
        out.append(
            "           CREATE restores Postgres' default of EXECUTE TO PUBLIC, so "
            "this function is now"
        )
        out.append("           callable by public/anon. Fails OPEN.")
    if finding.lost_identifiers:
        out.append("")
        out.append("  Identifiers present in the prior body and absent from the new one:")
        for ident in sorted(finding.lost_identifiers):
            out.append(f"    - {ident}")
    if finding.removed_code:
        out.append("")
        out.append(f"  Removed code lines ({len(finding.removed_code)}):")
        for removed in finding.removed_code[:MAX_REMOVED_LINES_SHOWN]:
            out.append(f"    - {removed.text}")
        if len(finding.removed_code) > MAX_REMOVED_LINES_SHOWN:
            out.append(
                f"    ... and {len(finding.removed_code) - MAX_REMOVED_LINES_SHOWN} more"
            )
    if finding.removed_comments:
        out.append("")
        out.append(f"  Removed comment lines ({len(finding.removed_comments)}):")
        for removed in finding.removed_comments[:MAX_REMOVED_LINES_SHOWN]:
            out.append(f"    - {removed.text}")
    if finding.acknowledged:
        out.append("")
        out.append("  ACKNOWLEDGED by INTENTIONAL-REMOVAL marker:")
        for text in finding.ack_text:
            out.append(f"    {text}")


def render_text(findings: list[Finding], gate: str) -> str:
    out: list[str] = []
    material = [f for f in findings if f.is_material]
    gating = [f for f in findings if f.is_gating(gate)]
    gating_ids = {id(f) for f in gating}
    reported = [f for f in material if id(f) not in gating_ids]
    informational = [f for f in findings if not f.is_material]

    out.append("=" * 78)
    out.append("MIGRATION FUNCTION REDEFINITION DIFF")
    out.append("=" * 78)
    if not findings:
        out.append("")
        out.append("No function definitions in the incoming migrations. Nothing to check.")
        return "\n".join(out)

    out.append("")
    out.append(
        f"{len(findings)} function definition(s) examined, "
        f"{len(material)} with material removals, {len(gating)} gating."
    )

    for finding in gating:
        out.append("")
        out.append("-" * 78)
        out.append(f"SOMETHING VANISHED  {finding.signature}")
        out.append("-" * 78)
        _render_finding_text(finding, out)

    for finding in reported:
        out.append("")
        out.append("-" * 78)
        out.append(f"REWRITTEN  {finding.signature}")
        out.append("-" * 78)
        out.append(
            "  Lines changed, but every identifier in the prior body still appears "
            "in the new one."
        )
        _render_finding_text(finding, out)

    if informational:
        out.append("")
        out.append("-" * 78)
        out.append("NO MATERIAL REMOVALS")
        out.append("-" * 78)
        for finding in informational:
            label = {
                "new": "new function",
                "new_overload": "new overload",
                "redefinition": "redefinition",
                "replacement": "replacement",
            }[finding.kind]
            detail = ""
            if finding.kind == "redefinition":
                detail = (
                    f" (prior {finding.prior_migration}, "
                    f"+{finding.added_count} lines, "
                    f"{len(finding.removed_comments)} comment lines removed)"
                )
            out.append(f"  {label:<14} {finding.signature}{detail}")

    out.append("")
    out.append("=" * 78)
    if not material:
        out.append("VERDICT: PASS -- no material removals.")
    elif not gating:
        out.append(
            f"VERDICT: PASS -- {len(reported)} rewritten function(s) reported, nothing "
            "vanished."
        )
    else:
        out.append(
            f"VERDICT: FAIL -- {len(gating)} function(s) lost something that appears "
            "nowhere in the new definition."
        )
        out.append("")
        out.append("If the removals above are intended, add a line to the new migration:")
        out.append("  -- INTENTIONAL-REMOVAL: <what is being dropped and why>")
        out.append("If they are NOT intended, you have copied a stale body. Rebase the")
        out.append("body on the prior migration named above and re-apply your change.")
    out.append("=" * 78)
    return "\n".join(out)


def _render_finding_markdown(finding: Finding, out: list[str], open_details: bool) -> None:
    out.append(f"### `{finding.signature}`")
    out.append("")
    out.append("| | |")
    out.append("|---|---|")
    out.append(f"| New definition | `{finding.new_migration}:{finding.new_line}` |")
    out.append(f"| Prior definition | `{finding.prior_migration}:{finding.prior_line}` |")
    out.append(f"| Removed code lines | {len(finding.removed_code)} |")
    out.append(f"| Added lines | {finding.added_count} |")
    out.append(f"| Acknowledged | {'yes' if finding.acknowledged else 'NO'} |")
    out.append("")
    if finding.kind == "replacement":
        out.append(
            "> Signature changed and the prior overload is dropped here. The diff "
            "below is against the dropped overload and is advisory."
        )
        out.append("")
    if finding.acl_reset:
        out.append(
            "> **EXECUTE revoke lost -- this fails OPEN.** The migration drops and "
            "recreates the function without re-issuing `REVOKE EXECUTE ... FROM "
            "public, anon`. A drop discards the ACL and `CREATE` restores Postgres' "
            "default of `EXECUTE TO PUBLIC`, so the function is callable by "
            "public/anon again."
        )
        out.append("")
    if finding.lost_identifiers:
        out.append("**Identifiers that vanished** (present before, absent now):")
        out.append("")
        out.append(", ".join(f"`{i}`" for i in sorted(finding.lost_identifiers)))
        out.append("")
    if finding.removed_code:
        marker = " open" if open_details else ""
        out.append(f"<details{marker}><summary>Removed code lines "
                   f"({len(finding.removed_code)})</summary>")
        out.append("")
        out.append("```diff")
        for removed in finding.removed_code[:MAX_REMOVED_LINES_SHOWN]:
            out.append(f"- {removed.text}")
        if len(finding.removed_code) > MAX_REMOVED_LINES_SHOWN:
            out.append(
                f"  ... and {len(finding.removed_code) - MAX_REMOVED_LINES_SHOWN} more"
            )
        out.append("```")
        out.append("")
        out.append("</details>")
        out.append("")
    if finding.removed_comments:
        out.append("<details><summary>Removed comment lines "
                   f"({len(finding.removed_comments)})</summary>")
        out.append("")
        out.append("```diff")
        for removed in finding.removed_comments[:MAX_REMOVED_LINES_SHOWN]:
            out.append(f"- {removed.text}")
        out.append("```")
        out.append("")
        out.append("</details>")
        out.append("")


def render_markdown(findings: list[Finding], gate: str) -> str:
    material = [f for f in findings if f.is_material]
    gating = [f for f in findings if f.is_gating(gate)]
    gating_ids = {id(f) for f in gating}
    reported = [f for f in material if id(f) not in gating_ids]

    out: list[str] = ["## Migration function redefinition diff", ""]
    out.append(
        "Migrations are append-only, so a PR diff shows only added lines -- git can "
        "never show what a `CREATE OR REPLACE` deleted, because the deletion happens "
        "inside the database at apply time. This check reconstructs the **prior** "
        "definition of each redefined function and reports what the new one "
        "**removed**."
    )
    out.append("")

    if not findings:
        out.append("No function definitions in the incoming migrations. Nothing to check.")
        return "\n".join(out)

    if not material:
        out.append(f"No material removals across {len(findings)} function definition(s).")
    elif gating:
        out.append(
            f"**FAIL** -- {len(gating)} function(s) lost something that appears "
            "nowhere in the new definition."
        )
    else:
        out.append(
            f"**PASS** -- {len(reported)} function(s) were rewritten, but every "
            "identifier in the prior body survives in the new one."
        )
    out.append("")

    if gating:
        out.append("## Something vanished")
        out.append("")
        for finding in gating[:MAX_FUNCTIONS_IN_COMMENT]:
            _render_finding_markdown(finding, out, open_details=True)

    if reported:
        out.append("## Rewritten (reported, not gating)")
        out.append("")
        out.append(
            "Lines changed, but no identifier disappeared. Skim to confirm the "
            "rewrite was deliberate."
        )
        out.append("")
        for finding in reported[:MAX_FUNCTIONS_IN_COMMENT]:
            _render_finding_markdown(finding, out, open_details=False)

    if len(material) > MAX_FUNCTIONS_IN_COMMENT:
        out.append(
            f"_Output truncated. See the full job log for all {len(material)} "
            "function(s) with removals._"
        )
        out.append("")

    if gating:
        out.append("---")
        out.append("")
        out.append("**What to do**")
        out.append("")
        out.append(
            "1. If the removals are intended, add a line to the new migration naming "
            "what is dropped and why:"
        )
        out.append("")
        out.append("   ```sql")
        out.append("   -- INTENTIONAL-REMOVAL: <what is being dropped and why>")
        out.append("   ```")
        out.append("")
        out.append(
            "2. If they are **not** intended, the body was copied from a stale "
            "version. Rebase it on the prior migration named above and re-apply the "
            "change."
        )
        out.append("")
        out.append(
            "The marker belongs in the migration file, not the PR body -- the next "
            "person to copy this body will read the file and will never see the PR."
        )

    return "\n".join(out)


# ---------------------------------------------------------------------------
# Diff sourcing
# ---------------------------------------------------------------------------


def git(*args: str) -> str:
    result = subprocess.run(
        ["git", "-C", str(ROOT), *args],
        capture_output=True,
        text=True,
        check=False,
    )
    if result.returncode != 0:
        raise ToolError(f"git {' '.join(args)} failed: {result.stderr.strip()}")
    return result.stdout


def added_migrations_from_git(base: str, head: str) -> list[str]:
    """Migration files ADDED between base and head.

    Only additions count. A modified migration file is a different problem (migrations
    are supposed to be immutable once applied) and belongs to a different check.
    """
    rel = MIGRATION_DIR.relative_to(ROOT).as_posix()
    output = git("diff", "--name-status", "--diff-filter=A", f"{base}...{head}", "--", rel)
    names: list[str] = []
    for line in output.splitlines():
        parts = line.split("\t")
        if len(parts) < 2:
            continue
        path = Path(parts[-1])
        if MIGRATION_NAME_RE.match(path.name):
            names.append(path.name)
    return names


def resolve_as_if(migrations: list[Migration], token: str) -> str:
    """Map '0063', '0063_approval...', or a path onto a migration filename."""
    token = Path(token).name
    exact = [m for m in migrations if m.filename == token]
    if exact:
        return exact[0].filename
    prefix = [m for m in migrations if m.filename.startswith(token)]
    if len(prefix) == 1:
        return prefix[0].filename
    if len(prefix) > 1:
        raise ToolError(
            f"--as-if {token!r} is ambiguous: {', '.join(m.filename for m in prefix)}"
        )
    raise ToolError(f"--as-if {token!r} matched no migration")


# ---------------------------------------------------------------------------
# CLI
# ---------------------------------------------------------------------------


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        description=(
            "Report what a migration REMOVED when it redefines an existing function."
        )
    )
    source = parser.add_mutually_exclusive_group()
    source.add_argument(
        "--base", help="base ref; added migrations are resolved as base...head"
    )
    source.add_argument(
        "--as-if",
        metavar="MIGRATION",
        help="treat an already-committed migration as the incoming change "
             "(e.g. --as-if 0063)",
    )
    source.add_argument(
        "--all",
        action="store_true",
        help="retrospective audit: every migration checked against its predecessors",
    )
    source.add_argument(
        "--files",
        nargs="+",
        metavar="FILE",
        help="explicit list of incoming migration filenames",
    )
    parser.add_argument("--head", default="HEAD", help="head ref (default HEAD)")
    parser.add_argument(
        "--gate",
        choices=["identifiers", "any", "none"],
        default="identifiers",
        help="what fails the build. identifiers (default): an identifier vanished, "
             "or a revoke was lost to a drop-and-recreate. any: any removed code "
             "line. none: report only, always exit 0.",
    )
    parser.add_argument(
        "--markdown", metavar="PATH", help="write the markdown report to PATH"
    )
    parser.add_argument(
        "--github-summary",
        action="store_true",
        help="append the markdown report to $GITHUB_STEP_SUMMARY",
    )
    parser.add_argument(
        "--self-test",
        action="store_true",
        help="run the built-in acceptance tests (the join_click 0063 regression and "
             "the overload resolver) and exit",
    )
    args = parser.parse_args(argv)

    try:
        migrations = load_migrations(MIGRATION_DIR)

        if args.self_test:
            return run_self_test(migrations)

        if args.all:
            targets = [m.filename for m in migrations]
        elif args.as_if:
            targets = [resolve_as_if(migrations, args.as_if)]
        elif args.files:
            targets = [resolve_as_if(migrations, f) for f in args.files]
        elif args.base:
            targets = added_migrations_from_git(args.base, args.head)
        else:
            parser.error("one of --base, --as-if, --all, --files or --self-test is required")
            return 2

        findings = resolve_findings(migrations, targets)
        gate = args.gate

        print(render_text(findings, gate))

        markdown = render_markdown(findings, gate)
        if args.markdown:
            Path(args.markdown).write_text(markdown, encoding="utf-8")
        if args.github_summary:
            summary_path = os.environ.get("GITHUB_STEP_SUMMARY")
            if not summary_path:
                # No silent fallback: the caller asked for a summary and there is
                # nowhere to put it.
                raise ToolError(
                    "--github-summary requested but GITHUB_STEP_SUMMARY is unset"
                )
            with open(summary_path, "a", encoding="utf-8") as handle:
                handle.write(markdown + "\n")

        if gate != "none" and any(f.is_gating(gate) for f in findings):
            return 1
        return 0

    except ToolError as error:
        print(f"migration_function_diff: {error}", file=sys.stderr)
        return 2


# ---------------------------------------------------------------------------
# Acceptance tests
# ---------------------------------------------------------------------------


def run_self_test(migrations: list[Migration]) -> int:
    """Encode the bug that motivated this tool as a test it must keep catching.

    If migration 0063 stops being reported as removing the receive_scope category
    rule from join_click, the tool has regressed into lying and must not ship.
    """
    failures: list[str] = []

    def check(condition: bool, message: str) -> None:
        status = "PASS" if condition else "FAIL"
        print(f"  [{status}] {message}")
        if not condition:
            failures.append(message)

    print("Definition-vs-mention resolution")
    by_file = {m.filename: m for m in migrations}
    definers = {
        m.filename
        for m in migrations
        if any(d.name == "public.join_click" for d in m.definitions)
    }
    expected_definers = {
        "0007_clicks_membership_optin.sql",
        "0016_clicks_read_and_durable_invite.sql",
        "0017_membership_admit_and_pending.sql",
        "0055_receive_scope_category_default.sql",
        "0063_approval_notification_delivery.sql",
        "0066_member_request_inviter_notifications.sql",
        "0088_join_click_receive_scope_default.sql",
    }
    check(
        definers == expected_definers,
        f"join_click definition sites resolve to exactly {len(expected_definers)} "
        f"migrations (got {len(definers)})",
    )
    mentioners = {"0027_member_display_names.sql", "0086_membership_admitted_at_join_window.sql"}
    check(
        not (definers & mentioners),
        "migrations that only MENTION join_click are not treated as definition sites",
    )

    print("Overload resolution")
    create_person_sigs = {
        d.signature
        for m in migrations
        for d in m.definitions
        if d.name == "public.create_person"
    }
    check(
        len(create_person_sigs) >= 4,
        f"create_person overloads stay distinct by argument type "
        f"({len(create_person_sigs)} signatures)",
    )
    check(
        "public.create_person(text, boolean, age_band)" in create_person_sigs,
        "create_person(text, boolean, age_band) is its own signature",
    )
    check(
        "public.create_person(uuid, text, boolean, age_band)" in create_person_sigs,
        "create_person(uuid, text, boolean, age_band) is a distinct signature",
    )

    print("The join_click regression (migration 0063)")
    findings = resolve_findings(migrations, ["0063_approval_notification_delivery.sql"])
    join = [f for f in findings if f.signature == "public.join_click(text)"]
    check(len(join) == 1, "0063 yields exactly one join_click(text) finding")
    if join:
        finding = join[0]
        check(
            finding.prior_migration == "0055_receive_scope_category_default.sql",
            f"prior resolves to 0055, not an earlier definition or a mention "
            f"(got {finding.prior_migration})",
        )
        check(finding.is_material, "0063 is reported as a material removal")
        removed_text = "\n".join(r.text for r in finding.removed_code)
        check(
            "v_category" in removed_text and "click_category" in removed_text,
            "the v_category declaration is reported as removed",
        )
        check(
            "select c.category into v_category" in removed_text.lower(),
            "the category-resolving SELECT is reported as removed",
        )
        check(
            "receive_scope" in removed_text,
            "the receive_scope column in the INSERT is reported as removed",
        )
        check(
            "case when v_category" in removed_text.lower(),
            "the receive_scope CASE expression is reported as removed",
        )
        check(
            {"v_category", "receive_scope"} <= finding.lost_identifiers,
            "v_category and receive_scope are reported as vanished identifiers",
        )
        check(
            not finding.acknowledged,
            "0063 carries no INTENTIONAL-REMOVAL marker",
        )
        check(
            finding.is_gating("identifiers"),
            "0063 GATES the build under the default identifiers gate",
        )

    print("The fix (migration 0088)")
    fix = resolve_findings(migrations, ["0088_join_click_receive_scope_default.sql"])
    join_fix = [f for f in fix if f.signature == "public.join_click(text)"]
    check(len(join_fix) == 1, "0088 yields exactly one join_click(text) finding")
    if join_fix:
        finding = join_fix[0]
        check(
            finding.prior_migration == "0066_member_request_inviter_notifications.sql",
            f"0088's prior resolves to 0066, the true latest "
            f"(got {finding.prior_migration})",
        )
        check(
            not finding.lost_identifiers,
            f"0088 loses no identifiers -- it is a pure restoration "
            f"(lost: {sorted(finding.lost_identifiers)})",
        )
        check(
            finding.is_material and not finding.is_gating("identifiers"),
            "0088 is reported as a rewrite but does NOT gate -- a legitimate fix is "
            "not blocked",
        )
        check(
            finding.is_gating("any"),
            "0088 would gate under --gate any, which is why that is not the default",
        )

    print("EXECUTE revoke lost to a drop-and-recreate")
    audit = resolve_findings(migrations, [m.filename for m in migrations])
    acl = {f.new_migration: f.signature for f in audit if f.acl_reset}
    check(
        "0065_stream_notification_delivery.sql" in acl,
        "0065 dropping list_click_members without re-issuing the revoke is detected",
    )
    check(
        "0067_inviter_pending_visibility.sql" in acl,
        "0067 dropping list_pending_members without re-issuing the revoke is detected",
    )
    for name, sig in sorted(acl.items()):
        print(f"         {name} -> {sig}")

    del by_file
    print()
    if failures:
        print(f"SELF-TEST FAILED: {len(failures)} check(s) failed.")
        return 1
    print("SELF-TEST PASSED.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
