#!/usr/bin/env python3
"""waveboard.py — the private helper that mutates the integration wave board.

This is the ONLY thing that writes `docs/engineering/integration-wave-board.json`.
The wb-* session skills call it; they orchestrate, this does the mechanics.

Design contract (locked — see docs/engineering/integration-wave-board.md):

- The canonical board is `docs/engineering/integration-wave-board.json` on
  **origin/main**. We NEVER read or write the working-tree copy on a feature
  branch — that copy drifts and is not the registry. Reads use `git show
  origin/main:<path>`; writes happen in a throwaway detached worktree checked
  out at origin/main, then push to main.

- The board's `waves[]` array holds two kinds of entry:
    * integration WAVES (the original meaning — one `integ/*` branch with
      feature-branch rows merging into it), and
    * standing LANES, tagged `"kind": "lane"`, one per long-lived target
      branch: id "staging" (integrationBranch "staging") and id "main"
      (integrationBranch "main"). Docs and bench work both target main and
      share the "main" lane.

- Every ROW carries explicit `base` and `mergeTarget` branch names. Usually
  they equal the parent wave/lane's target branch, but either can be
  overridden per row.

- The registry is LIVE. `prune` drops a STANDING-LANE row once its branch is
  merged into its mergeTarget, or its worktree path is gone. Integration-wave
  rows are pruned by the wave-close flow (myclick-ci), never here.

- Local, per-session scratch (the stack and the copied handover docs) lives
  under ~/.claude/projects/-Users-chm-dev-myClick/ and NEVER touches git.

Everything fails loud: a load-bearing step that cannot complete raises with an
actionable message rather than degrading silently.

Stdlib only (argparse, json, re, subprocess, pathlib, os, sys, string, datetime).
"""

from __future__ import annotations

import argparse
import json
import os
import re
import subprocess
import sys
from datetime import datetime, timezone
from pathlib import Path

# --- Locations --------------------------------------------------------------

BOARD_PATH = "docs/engineering/integration-wave-board.json"
BUILD_SCRIPT = "scripts/build-wave-board.py"

# Local scratch base (per-project, per the memory convention). Never committed.
SCRATCH_BASE = Path.home() / ".claude" / "projects" / "-Users-chm-dev-myClick"
HANDOVERS_DIR = SCRATCH_BASE / "handovers"
STACKS_DIR = SCRATCH_BASE / "stacks"

WRITE_RETRIES = 5


# --- Fail-loud helper -------------------------------------------------------


class WaveboardError(RuntimeError):
    """A load-bearing step could not complete. Message is user-actionable."""


def die(msg: str) -> "None":
    raise WaveboardError(msg)


# --- git plumbing -----------------------------------------------------------


def repo_root() -> Path:
    """The top of the git working tree this script is invoked from."""
    out = subprocess.run(
        ["git", "rev-parse", "--show-toplevel"],
        capture_output=True,
        text=True,
        check=False,
    )
    if out.returncode != 0:
        die("not inside a git repository (git rev-parse --show-toplevel failed)")
    return Path(out.stdout.strip())


def git(args: list[str], *, cwd: Path | None = None, check: bool = True) -> str:
    """Run a git command; return stdout. On failure with check, fail loud."""
    proc = subprocess.run(
        ["git", *args],
        cwd=str(cwd) if cwd else None,
        capture_output=True,
        text=True,
        check=False,
    )
    if check and proc.returncode != 0:
        die(
            "git "
            + " ".join(args)
            + f" failed (exit {proc.returncode}):\n{proc.stderr.strip() or proc.stdout.strip()}"
        )
    return proc.stdout


def git_ok(args: list[str], *, cwd: Path | None = None) -> bool:
    """Run a git command; True on exit 0, False otherwise (no raise)."""
    proc = subprocess.run(
        ["git", *args],
        cwd=str(cwd) if cwd else None,
        capture_output=True,
        text=True,
        check=False,
    )
    return proc.returncode == 0


def fetch_main(root: Path) -> None:
    git(["fetch", "origin", "main"], cwd=root)


def is_ancestor(ancestor: str, descendant: str, *, root: Path) -> bool | None:
    """True if ancestor is contained in descendant. None if a ref is unknown."""
    proc = subprocess.run(
        ["git", "merge-base", "--is-ancestor", ancestor, descendant],
        cwd=str(root),
        capture_output=True,
        text=True,
        check=False,
    )
    if proc.returncode == 0:
        return True
    if proc.returncode == 1:
        return False
    return None  # 128 etc — a ref does not exist


def ref_exists(ref: str, *, root: Path) -> bool:
    return git_ok(["rev-parse", "--verify", "--quiet", ref], cwd=root)


def branch_confirmed_absent_on_remote(branch: str, *, root: Path) -> bool | None:
    """POSITIVE proof, or its absence, that `branch` is gone from origin.

    Exists to give `_member_states` a way to tell "checked and found
    nothing" apart from "could not check" — the same conflation
    `resolve_ref`'s docstring warns against, previously committed one
    function away by `_member_states`' old `branch_gone` (a Critical
    regression: a branch absent from local refs because the fetch behind
    it FAILED — unreachable remote, offline, transient — is bit-identical
    to a branch absent because it was genuinely merged and deleted; both
    produce `merged=None`, `fetch_ok=False`). `git fetch <name>` cannot
    distinguish the two: it exits non-zero either way. `git ls-remote
    --exit-code` can, because it talks to the remote directly and reports
    ITS OWN reachability in the exit code, not just the named ref's:

    - exit 2  — the remote was reached and does not have this ref. This is
      the ONLY case that returns True. `--heads` scopes the query to
      branches so a same-named tag can't produce a false match.
    - exit 0  — the remote was reached and still has it. Not gone.
    - anything else (128 typically) — the remote could not be reached at
      all (DNS, network, auth). Absence of evidence, not evidence of
      absence: returns None, and callers must not treat that as "gone".

    Verified against this repo's real origin: a genuinely absent branch on
    a reachable remote exits 2; an unreachable remote (bad host, refused
    connection) exits 128 in both failure modes tested. Only fired by
    `_member_states` on the path that already found no local or cached-origin
    ref at all, so this is one extra network call per unresolved member, not
    per member.
    """
    proc = subprocess.run(
        ["git", "ls-remote", "--exit-code", "--heads", "origin", branch],
        cwd=str(root),
        capture_output=True,
        text=True,
        check=False,
    )
    if proc.returncode == 2:
        return True
    if proc.returncode == 0:
        return False
    return None


# --- Board read (always from origin/main) -----------------------------------


def read_board(root: Path, *, fetch: bool = True) -> dict:
    """Load the canonical board JSON from origin/main. Never the working tree."""
    if fetch:
        fetch_main(root)
    proc = subprocess.run(
        ["git", "show", f"origin/main:{BOARD_PATH}"],
        cwd=str(root),
        capture_output=True,
        text=True,
        check=False,
    )
    if proc.returncode != 0:
        die(
            f"could not read {BOARD_PATH} from origin/main "
            f"(git show failed): {proc.stderr.strip()}"
        )
    try:
        return json.loads(proc.stdout)
    except json.JSONDecodeError as exc:
        die(f"canonical board JSON on origin/main is invalid: {exc}")
    return {}  # unreachable


# --- Board write (serialized, via a throwaway detached worktree) ------------


def _tmp_worktree_dir(root: Path) -> Path:
    stamp = datetime.now(timezone.utc).strftime("%Y%m%d-%H%M%S-%f")
    return root / ".claude" / "worktrees" / f"wb-write-{os.getpid()}-{stamp}"


def apply_write(root: Path, mutate, commit_msg: str, *, dry_run: bool) -> dict:
    """Apply `mutate(board) -> board` to the canonical board and push to main.

    Serialized-with-retry: each attempt starts from a fresh detached worktree at
    origin/main, RE-APPLIES the mutation from scratch (so a concurrent push does
    not clobber), regenerates the embedded viewer, commits, and pushes. On a
    non-fast-forward rejection it retries up to WRITE_RETRIES times.

    Returns the mutated board (the in-memory result of the last apply). With
    dry_run=True it does everything except commit/push and prints the board.
    """
    if dry_run:
        board = read_board(root)
        result = mutate(board)
        print(json.dumps(result, indent=2, ensure_ascii=False))
        return result

    last_err = ""
    for attempt in range(1, WRITE_RETRIES + 1):
        fetch_main(root)
        tmp = _tmp_worktree_dir(root)
        tmp.parent.mkdir(parents=True, exist_ok=True)
        created = False
        try:
            git(["worktree", "add", "--detach", str(tmp), "origin/main"], cwd=root)
            created = True

            board_file = tmp / BOARD_PATH
            board = json.loads(board_file.read_text(encoding="utf-8"))
            result = mutate(board)
            board_file.write_text(
                json.dumps(result, indent=2, ensure_ascii=False) + "\n",
                encoding="utf-8",
            )

            # Regenerate the embedded viewer snapshot from the freshly-written JSON.
            build = subprocess.run(
                [sys.executable, BUILD_SCRIPT],
                cwd=str(tmp),
                capture_output=True,
                text=True,
                check=False,
            )
            if build.returncode != 0:
                die(
                    "build-wave-board.py failed while regenerating the viewer:\n"
                    + (build.stderr.strip() or build.stdout.strip())
                )

            git(
                [
                    "add",
                    BOARD_PATH,
                    "docs/engineering/wave-board-viewer.html",
                ],
                cwd=tmp,
            )
            # Nothing staged means the mutation was a no-op — skip the commit.
            if git_ok(["diff", "--cached", "--quiet"], cwd=tmp):
                return result

            git(["commit", "-m", commit_msg], cwd=tmp)

            push = subprocess.run(
                ["git", "push", "origin", "HEAD:main"],
                cwd=str(tmp),
                capture_output=True,
                text=True,
                check=False,
            )
            if push.returncode == 0:
                return result

            last_err = push.stderr.strip() or push.stdout.strip()
            # Non-fast-forward / rejected: loop and re-apply from the new tip.
            if "fast-forward" in last_err or "rejected" in last_err or "fetch first" in last_err:
                continue
            die(f"git push to main failed:\n{last_err}")
        finally:
            if created:
                subprocess.run(
                    ["git", "worktree", "remove", "--force", str(tmp)],
                    cwd=str(root),
                    capture_output=True,
                    text=True,
                    check=False,
                )
    die(
        f"could not push board update after {WRITE_RETRIES} attempts "
        f"(last error: {last_err or 'unknown'})"
    )
    return {}  # unreachable


# --- Board queries ----------------------------------------------------------


def all_waves(board: dict) -> list[dict]:
    return board.get("waves", []) or []


def find_row(board: dict, *, branch: str | None = None, label: str | None = None):
    """Return (wave, row) for the first row matching branch or label, or (None, None).

    Branch matching covers EVERY member, not just `featureBranch`. A session that
    moves onto a spawned branch would otherwise fall off its own row: every
    `update-row --branch "$(git rev-parse --abbrev-ref HEAD)"` would die with
    "no row found", the row would stop tracking reality, and merge and close
    would both act on a stale branch name.
    """
    for wave in all_waves(board):
        for row in wave.get("rows", []) or []:
            if branch is not None:
                if row.get("featureBranch") == branch:
                    return wave, row
                if any(m.get("branch") == branch for m in row_members(row, wave)):
                    return wave, row
            if label is not None and row.get("label") == label:
                return wave, row
    return None, None


def find_wave_by_id(board: dict, wave_id: str):
    for wave in all_waves(board):
        if wave.get("id") == wave_id:
            return wave
    return None


def is_lane(wave: dict) -> bool:
    return wave.get("kind") == "lane"


# --- Branch members ---------------------------------------------------------
#
# A row owns a SET of branches, not one: when a stacked item graduates it is
# often built on its own branch off the workline's branch. `featureBranch` stays
# the head (every existing reader depends on it); `branches[]` is additive.

MEMBER_ROLES = ("head", "spawn", "probe")
MEMBER_STATUSES = ("open", "merged", "abandoned")


def row_members(row: dict, wave: dict | None = None) -> list[dict]:
    """The row's branch members, synthesising a legacy row's implicit head.

    A row written before `branches[]` existed has exactly one branch —
    `featureBranch` — and that is its head. Synthesising it on read (rather than
    migrating the 39 live rows) is what keeps the schema change additive: a row
    is only rewritten once it actually gains a member.
    """
    stored = row.get("branches")
    if stored:
        return stored
    head = row.get("featureBranch")
    if not head:
        # Row S carries featureBranch: null. A row with no branch has no members.
        return []
    target = row.get("mergeTarget") or (wave or {}).get("integrationBranch")
    return [
        {"branch": head, "role": "head", "mergeTarget": target, "status": "open"}
    ]


def _has_members(row: dict, wave: dict | None) -> bool:
    """Whether `row` has ANY branch members at all (Finding 4).

    A memberless row is real, not hypothetical: the live board's row S
    (`featureBranch: null`, no `branches[]`) is one, and a row freshly
    registered by wb-session-start but not yet `register`ed/`branch-add`ed
    is transiently another. `unresolved_members` returns `[]` for one just
    as it would for a row where every member happens to be resolved — the
    two shapes are indistinguishable from that return value alone. Named
    here explicitly, and used by both `cmd_close_check` and
    `_prune_lane_rows`, so neither has to re-derive "did this row ever have
    anything to check" its own way (`_prune_lane_rows` used to infer it
    indirectly from whether its own local `states` dict came back
    non-empty — correct, but only by coincidence of that dict's
    construction, not because it named the actual question it was asking).
    """
    return bool(row_members(row, wave))


def _head_branch(members: list[dict], row: dict) -> str | None:
    for m in members:
        if m.get("role") == "head":
            return m.get("branch")
    return row.get("featureBranch")


def _require_head(row: dict, head: str | None, *, branch: str, hint: str) -> str:
    """Return `head`, or fail loud if it is None.

    Both add_member and set_member fall back to the row's head as a non-probe
    member's default mergeTarget. Row S on the live board carries
    `featureBranch: null`, so that head can genuinely be unresolvable — and
    writing `mergeTarget: None` in that case would read exactly like a probe.
    That is a silent fallback on a load-bearing field, so both callers fail
    loud here instead.
    """
    if head is None:
        die(
            f"row {row.get('label')} has no resolvable head branch; cannot "
            f"set a mergeTarget for {branch!r}. {hint}"
        )
    return head


def add_member(
    row: dict,
    wave: dict | None = None,
    *,
    branch: str,
    role: str = "spawn",
    merge_target: str | None = None,
    stack_id: str | None = None,
) -> dict:
    """Record a branch as a member of `row`. Idempotent on `branch`.

    A spawn merges into its head by default and a probe merges nowhere. Both
    patterns are already in the history — the af/* family merged straight to
    integ while workline V merged into feat/general2 — so the default is only a
    default and `merge_target` always wins. When neither an explicit target
    nor a head is available for a non-probe member, _require_head fails loud
    rather than defaulting to a silent `None`.
    """
    if role not in MEMBER_ROLES:
        die(f"bad role {role!r} — must be one of: {', '.join(MEMBER_ROLES)}")
    members = [dict(m) for m in row_members(row, wave)]
    head = _head_branch(members, row)
    if role == "head" and head is not None and head != branch:
        die(
            f"row {row.get('label')} already has head {head!r}; a row has exactly "
            f"one head. Add {branch!r} as a spawn, or move the head deliberately."
        )

    existing = next((m for m in members if m.get("branch") == branch), None)
    if existing is not None:
        existing["role"] = role
        if merge_target is not None:
            existing["mergeTarget"] = merge_target
        if stack_id is not None:
            existing["stackId"] = stack_id
    else:
        if merge_target is not None:
            target = merge_target
        elif role == "probe":
            target = None
        else:
            target = _require_head(
                row, head, branch=branch, hint="Pass --merge-target explicitly."
            )
        member = {
            "branch": branch,
            "role": role,
            "mergeTarget": target,
            "status": "open",
        }
        if stack_id is not None:
            member["stackId"] = stack_id
        members.append(member)

    row["branches"] = members
    return row


def set_member(
    row: dict,
    wave: dict | None = None,
    *,
    branch: str,
    role: str | None = None,
    status: str | None = None,
) -> dict:
    """Change a member's role or status. At least one must be given.

    A role change is guarded the same way add_member guards a brand-new head:
    a row has exactly one head, and `--role head` / `--role probe` are both
    reachable from the branch-set CLI just like any other role, so this must
    refuse both ways to break that invariant — promoting a second head while
    one already stands, and demoting the only head to anything else (which
    would leave the row with none). Because the second guard exists, a full
    head handoff can never be expressed as a single branch-set call in either
    order: demoting the old head first is refused (headless), promoting the
    new one first is refused (a second head). branch-set therefore does not
    support reassigning the head at all. That is not a gap `register` covers
    either: it either creates a brand-new row (losing the original row's
    tests, notes, stack, worktree and PR history) or, with a forced
    `--label`, appends a duplicate-labelled row — there is currently no CLI
    path that reassigns an existing row's head while preserving row identity.
    Changing a row's head today means a deliberate, by-hand edit to the board
    through this helper's existing commands, not a re-register.

    A role change also keeps mergeTarget honest: moving to probe clears it (a
    probe merges nowhere), and moving off probe back to spawn restores the
    head as the target — via the same _require_head fallback add_member uses,
    so a headless row fails loud here too instead of leaving a stale or
    silently-wrong target. Promoting to head (only reachable on a headless
    row — see above) points mergeTarget at the wave's integrationBranch
    instead of leaving behind whatever the member merged into before it was
    promoted, and leaves it untouched if no wave or integrationBranch is
    available. mergeTarget is left untouched whenever the role does not
    actually change, and always when only `status` is being set.
    """
    if role is None and status is None:
        die("branch-set needs --role or --status")
    if role is not None and role not in MEMBER_ROLES:
        die(f"bad role {role!r} — must be one of: {', '.join(MEMBER_ROLES)}")
    if status is not None and status not in MEMBER_STATUSES:
        die(f"bad status {status!r} — must be one of: {', '.join(MEMBER_STATUSES)}")

    members = [dict(m) for m in row_members(row, wave)]
    target = next((m for m in members if m.get("branch") == branch), None)
    if target is None:
        known = ", ".join(m.get("branch") or "?" for m in members) or "(none)"
        die(f"{branch!r} is not a member of row {row.get('label')}. Members: {known}")

    if role is not None:
        old_role = target.get("role")
        current_head = _head_branch(members, row)
        if role == "head" and current_head is not None and current_head != branch:
            die(
                f"row {row.get('label')} already has head {current_head!r}; a "
                f"row has exactly one head. branch-set does not support head "
                f"reassignment. Re-registering is not a substitute — it "
                f"creates a new row or duplicates the label rather than "
                f"reassigning this row's head; changing a row's head today "
                f"needs a deliberate, by-hand board edit."
            )
        if role != "head" and current_head == branch:
            die(
                f"{branch!r} is the only head of row {row.get('label')}; moving "
                f"it to {role!r} would leave the row with no head. A row has "
                f"exactly one head — branch-set does not support head "
                f"reassignment. Re-registering is not a substitute — it "
                f"creates a new row or duplicates the label rather than "
                f"reassigning this row's head; changing a row's head today "
                f"needs a deliberate, by-hand board edit."
            )
        if role != old_role:
            if role == "probe":
                target["mergeTarget"] = None
            elif old_role == "probe" and role == "spawn":
                target["mergeTarget"] = _require_head(
                    row, current_head, branch=branch,
                    hint="branch-set has no --merge-target flag; give the row "
                         "a head first, or re-add this branch via branch-add "
                         "with an explicit target.",
                )
            elif role == "head":
                # Only reachable on a genuinely headless row — the guard
                # above refuses this whenever a different head already
                # stands. A head merges into its wave's integration branch,
                # not into whatever this member merged into as a spawn, so a
                # stale sibling-branch target must not survive the promotion
                # (Finding 3). Fall back to leaving the existing value alone
                # when no wave or no integrationBranch is available — writing
                # None over a real target would be worse than doing nothing.
                new_target = (wave or {}).get("integrationBranch")
                if new_target:
                    target["mergeTarget"] = new_target
        target["role"] = role

    if status is not None:
        target["status"] = status
    row["branches"] = members
    return row


def member_state(
    member: dict, *, merged: bool | None, fetch_ok: bool = True, branch_gone: bool = False
) -> str:
    """Classify a member for gating. `merged` is git's verdict: True/False/None.

    Precedence matters. A probe is a probe regardless of git — that is the point
    of the role. `abandoned` is intent git cannot know, so it is read from the
    stored status. Everything else defers to git, including a stored "merged"
    that git does not confirm: a stale status must never let an unmerged branch
    slip through the close gate.

    `fetch_ok` reports whether the live fetch(es) behind `merged` actually
    succeeded (see `_member_states`). A cached `origin/<branch>` ref can go
    stale: if the branch is later force-pushed or rewritten so it is no
    longer merged, and the fetch that would have caught that FAILS (offline,
    auth, transient), the stale ref still says "merged" — precisely the
    failure class this feature exists to prevent. So a failed fetch forfeits
    the right to a positive verdict and downgrades it to "unknown" (which
    blocks), same as an unresolved ref. It never touches a negative verdict:
    False already blocks on its own merits, nothing to protect there. A None
    verdict mostly blocks too, with exactly one DELIBERATE exception —
    `branch_gone` just below — and this flag does not need to guard that
    exception: `fetch_ok` is the outcome of fetching `branch`/`target`
    themselves, a DIFFERENT check from the one `branch_gone` actually rests
    on (`branch_confirmed_absent_on_remote`'s own direct, positive-or-nothing
    proof that origin was reachable and lacks the ref — see that function's
    docstring). `branch_gone` is only ever True when that independent proof
    succeeded, so it can never be granted on the strength of a failed
    `branch`/`target` fetch — there is nothing left here for `fetch_ok` to
    additionally forfeit. And it is only consulted after the probe/abandoned
    precedence above, so a failed fetch can never turn a probe or an
    already-abandoned member into a blocker (Finding 1).

    `branch_gone` (Finding I5, corrected by `branch_confirmed_absent_on_remote`
    after a Critical fail-open review finding) marks the one circumstance
    where a STORED "merged" status IS trusted despite git having no verdict
    at all: `_member_states` positively confirmed, via a direct probe of a
    REACHABLE origin, that the branch is not there — NOT merely that it
    "resolved nowhere" in whatever was already fetched or cached locally,
    which an unreachable remote produces just as easily as a genuine
    merge-and-delete does (see `branch_confirmed_absent_on_remote`'s
    docstring for why the weaker check fails open, and why `fetch_ok` above
    cannot substitute for it either — both the legitimate and the attack
    case leave `fetch_ok=False`). That is deliberately narrower than plain
    "merged is None", which also covers unrelated failures (a bad or
    unresolvable mergeTarget, an origin that could not be reached at all, or
    the no-live-git-info fallback `unresolved_members` uses for a branch
    absent from `states`) — those must still read "unknown" and block,
    exactly as before. Only the specific, positively-proven absence of the
    branch itself unlocks the stored status, and only when `merged` is None
    to begin with (a live True/False verdict always wins first, above).

    This exists because the ordinary, correct flow — merge the PR, delete
    the branch, remove the worktree — makes it permanently impossible for
    git to ever re-prove the merge: there is no ref left to test ancestry
    against. Before this, that flow left the row blocked forever, with
    `branch-set --status abandoned` as the only documented escape — which
    would record a LIE about work that had actually landed, the same "no
    silent fallbacks" ethos this file follows elsewhere, just violated from
    the opposite direction. `branch-set --status merged` already existed as
    a legal value (`MEMBER_STATUSES`) with a working CLI path
    (`cmd_branch_set`); it was simply never trusted here.

    Trusting it now, but ONLY once `branch_gone` is proven — POSITIVELY,
    against a remote that answered — does not reopen the hole the blanket
    distrust (two paragraphs up) exists to close. That hole is "a stale
    status masks a branch that is STILL THERE and STILL UNMERGED" — a risk
    that can only exist while git can still check the branch, whether
    locally or by successfully asking origin. This path is reached only
    once origin itself has confirmed there is nothing left to check, so
    there is nothing left for a stale status to hide. An origin that never
    answers is not such a confirmation, no matter how long the silence.
    """
    if member.get("role") == "probe":
        return "probe"
    if member.get("status") == "abandoned":
        return "abandoned"
    if merged is True and not fetch_ok:
        return "unknown"
    if merged is True:
        return "merged"
    if merged is None:
        if branch_gone and member.get("status") == "merged":
            return "merged"
        return "unknown"
    return "open"


RESOLVED_STATES = ("merged", "abandoned", "probe")


def unresolved_members(row: dict, wave: dict | None, states: dict) -> list[dict]:
    """Members that block a close: not merged, not abandoned, not a probe.

    Fail-closed. A member with no state, or one git could not resolve, blocks —
    retiring a row on an unproven verdict is the exact failure this gate exists
    to stop, because the row is the only pointer to its spawned branches.

    `states` is keyed by branch and, on the live path, covers every member
    (populated by `_member_states`, which visits the whole row). A branch
    absent from `states` altogether falls back to `member_state` with an
    unresolved git verdict (`merged=None`) rather than a bare "unknown"
    literal — that still lets a probe or an already-abandoned member resolve
    without git's word, because `member_state` checks role and stored
    disposition before it ever looks at `merged`. A probe is a probe whether
    or not we have proof; only "no verdict AND no structural exemption"
    should block.

    A MEMBERLESS row (see `_has_members`) returns `[]` here vacuously — there
    is no member to iterate, so none can be unresolved. `cmd_close_check` and
    `_prune_lane_rows` are the two callers, and they read that same empty
    list differently ON PURPOSE: see each one's own docstring for why (in
    short: close-check has nothing it could be hiding an orphaned branch
    behind, so vacuous is a real "clear"; prune is destructive — it deletes
    the row — so it additionally requires `_has_members` before treating
    vacuous as drop-eligible).
    """
    blocked = []
    for member in row_members(row, wave):
        state = states.get(member.get("branch"))
        if state is None:
            state = member_state(member, merged=None)
        if state in RESOLVED_STATES:
            continue
        blocked.append({**member, "state": state})
    return blocked


# --- Drift detection ---------------------------------------------------------
#
# A row's members only grow by an explicit branch-add — but real work doesn't
# wait for that. A branch can be spawned off a row's head, and stood on, long
# before anyone records it. `drift_verdict` is the alarm: it answers whether
# an UNRECORDED branch descends from some row's member, so `status` can catch
# the spawn at the moment you are standing on it, instead of at close time
# when the row is about to be retired and the branch orphaned.


def drift_verdict(board: dict, branch: str, *, descends_from, commit_time) -> dict:
    """Is `branch` an UNRECORDED branch that descends from some row's member?

    This is the alarm that catches a spawn at the moment you are standing on it,
    rather than at close time when the row is about to be retired.
    `descends_from(parent, child)` is injected so the logic is testable without
    a repo. `commit_time(branch)` returns an int (or None if unresolvable) and
    feeds the tiebreak below — injected the same way pick_parent takes its own
    `commit_time`.

    More than one row's member can be a genuine git-ancestor of the same
    unrecorded branch. In a stacked integration wave an earlier row's branch
    merges into the wave before a later row is even cut, so the earlier
    branch's tip sits in the later branch's history too — and, by
    transitivity, in every subsequent spawn's history. On the live board row
    A's branch is a real ancestor of row U's branch this way. Reporting the
    FIRST match found in board order would therefore name the oldest, most
    distant ancestor rather than the workline the spawn actually branched
    from. So every match is weighed against the current best candidate, and a
    new match displaces it once PROVEN (via descends_from) to be a descendant
    of it — the winner is the most specific ancestor found.

    That proof does not always exist. Two matches can both be proven ancestors
    of `branch` while being mutually incomparable WITH EACH OTHER — neither a
    descendant of the other, the shape a merge commit produces (`branch` merges
    two independent lines in; both are real ancestors, neither is downstream of
    the other). `descends_from` cannot order that pair, and previously the scan
    just kept whichever one it met first: board order [X, Y] named X, order
    [Y, X] named Y — an accident of array order, not the "never" the old
    docstring here claimed (Task 7). The tiebreak is `commit_time`, exactly
    pick_parent's own newest-wins rule: the candidate with the newer tip
    commit wins; a further tie (equal or unresolvable times) falls back to the
    lexicographically greater branch name, so the result never depends on
    iteration order.
    """
    _, row = find_row(board, branch=branch)
    if row is not None:
        return {"drift": False, "parent": None, "label": row.get("label")}
    best_label = None
    best_parent = None
    for wave in all_waves(board):
        for candidate in wave.get("rows", []) or []:
            for member in row_members(candidate, wave):
                parent = member.get("branch")
                if not parent or not descends_from(parent, branch):
                    continue
                if best_parent is None or parent == best_parent:
                    best_label, best_parent = candidate.get("label"), parent
                elif descends_from(best_parent, parent):
                    # parent is a PROVEN descendant of the current winner —
                    # strictly more specific, always displaces it.
                    best_label, best_parent = candidate.get("label"), parent
                elif descends_from(parent, best_parent):
                    # the current winner is already the proven descendant —
                    # keep it, no tiebreak needed.
                    continue
                else:
                    # Mutually incomparable: neither side is provably nearer,
                    # so fall back to the same deterministic tiebreak
                    # pick_parent uses instead of "whichever was scanned
                    # first" — newest commit time, then branch name.
                    challenger_time = commit_time(parent)
                    incumbent_time = commit_time(best_parent)
                    challenger_key = (
                        challenger_time if challenger_time is not None else -1,
                        parent,
                    )
                    incumbent_key = (
                        incumbent_time if incumbent_time is not None else -1,
                        best_parent,
                    )
                    if challenger_key > incumbent_key:
                        best_label, best_parent = candidate.get("label"), parent
    if best_parent is None:
        return {"drift": False, "parent": None, "label": None}
    return {"drift": True, "parent": best_parent, "label": best_label}


# --- Branch reconciliation ---------------------------------------------------
#
# `reconcile` maps an UNOWNED local branch to the row it was spawned from —
# the batch counterpart to drift_verdict's one-branch-at-a-time alarm.
# `pick_parent` is the per-wave discriminator: a plain ancestor test alone
# claims almost every row, because every branch cut off an integration branch
# has dozens of ancestors. `true_ancestors`, `owned_branches`, and
# `resolve_ref` close three more gaps found only by running the real board
# through this — see their docstrings.


def pick_parent(
    child: str,
    candidates: list[str],
    *,
    merge_base,
    integ_base: str | None,
    commit_time,
) -> str | None:
    """The closest true parent of `child` among `candidates`, or None.

    `merge_base(candidate, child)` returns a sha or None; `integ_base` is
    merge_base(integrationBranch, child); `commit_time(sha)` returns an int.
    All injected so the decision is testable without a repo.

    A plain ancestor test is useless here: every branch cut off an integration
    branch has dozens of ancestors, so it would claim almost every row as a
    parent. The discriminator is whether the child shares commits with the
    candidate BEYOND their common integration point. When the two merge-bases
    are equal, the child and the candidate merely share integ and are unrelated.
    Where several candidates survive, the NEWEST merge-base is the closest
    parent, not the most distant ancestor.
    """
    best = None
    best_time = None
    for candidate in candidates:
        if candidate == child:
            continue
        base = merge_base(candidate, child)
        if base is None or base == integ_base:
            continue
        when = commit_time(base)
        if when is None:
            continue
        if best_time is None or when > best_time:
            best, best_time = candidate, when
    return best


def true_ancestors(
    child: str,
    candidates: list[str],
    *,
    merge_base,
    self_sha,
) -> list[str]:
    """Narrow `candidates` to those that are GENUINE ancestors of `child`.

    Sharing a merge-base with `child` beyond the integration point — pick_parent's
    own discriminator — is necessary but not sufficient. In a stacked wave,
    several candidates can share the IDENTICAL merge-base value with `child`
    when that shared point is itself one candidate's own tip and the others
    are independent branches spawned off that SAME tip: cousins of `child`,
    not parents of it. Left to pick_parent alone, the newest-merge-base tie
    among cousins-plus-the-real-parent would resolve by whichever happens
    first in the candidate list — the exact board-order fragility Task 7
    found in drift_verdict, just one level further in.

    Confirmed on the real board: feat/lt-live-photo-timer ties
    feat/live-photo-output (row U, a genuine ancestor) against
    feat/show-anyway-video-loupe / feat/lt-embedded-video-loupe /
    feat/lt-show-anyway-scrub (rows Z / AD / AC — all independently spawned
    off row U's own tip, none of them themselves ancestors of the child) —
    all four report the IDENTICAL merge-base value and commit time against
    feat/lt-live-photo-timer. Only row U's branch is a true ancestor: its own
    resolved commit IS that shared merge-base value. The cousins' own resolved
    commits are each something later (their own extra commits), so they fail
    this check and never reach pick_parent's tie-break at all.

    `self_sha(branch)` returns the branch's own resolved commit (or None) —
    typically `merge_base(branch, branch)`, since a ref's merge-base with
    itself is exactly its own resolved commit.
    """
    survivors = []
    for candidate in candidates:
        base = merge_base(candidate, child)
        if base is not None and base == self_sha(candidate):
            survivors.append(candidate)
    return survivors


def owned_branches(board: dict) -> set[str]:
    """Every branch name `reconcile` must never treat as an unowned child.

    Covers every row's members (head plus any already-recorded spawns/probes)
    PLUS every wave/lane's own integration branch. The integration branch
    matters just as much as the members and for a related reason: in a
    stacked wave, most already-merged rows are true git-ancestors of the
    integration branch's own tip — that is what "merged in" means — so
    true_ancestors cannot filter this case out the way it filters cousins.
    Left unexcluded, the integration branch would be scanned as an unowned
    "child" and confidently proposed as a spawn of whichever row merged into
    it most recently. Confirmed on the real board: 31 of ~39 rows in
    light-table-wave-july are true ancestors of
    integ/light-table-wave-july's own tip.
    """
    owned: set[str] = set()
    for wave in all_waves(board):
        integ = wave.get("integrationBranch")
        if integ:
            owned.add(integ)
        for row in wave.get("rows", []) or []:
            for member in row_members(row, wave):
                if member.get("branch"):
                    owned.add(member["branch"])
    return owned


def resolve_ref(
    name: str, *, exists, order: tuple[str, str] = ("bare", "origin")
) -> str | None:
    """Resolve a board-recorded branch name to a ref git can actually use.

    THE single ref-resolution helper in this file (Finding I7). Before this,
    three call sites each hand-rolled their own bare-vs-origin preference,
    one of them unconditionally (no fallback at all), and nobody had
    written down that there even were three, let alone why they differed —
    which is how the unconditional one shipped as a bug (see below).

    `order` is the ONE axis those call sites legitimately disagree on —
    which form to trust FIRST when both might exist:

    - `("bare", "origin")` — the DEFAULT. "What does THIS repository's own
      state say, falling back to the shared remote only when there is no
      local answer." Correct whenever `name` might be a fresh, unpushed
      branch that a stale or simply-absent origin ref must not shadow:
      `_merge_base`/`_commit_time`'s CANDIDATE side (most board-row
      branches on the live board exist ONLY as `origin/<branch>`, never
      checked out locally, but an unpushed spawn must still resolve to its
      real local tip), and `cmd_status._descends` — both its `child`
      (usually the branch literally checked out right now) and, since this
      finding, its `parent` too. `_descends` used to resolve `parent` as
      `f"origin/{parent}"` UNCONDITIONALLY, no bare fallback at all: a row
      member is usually pushed, so that looked fine — until a spawn was cut
      straight off an unpushed workline branch, at which point `parent`
      resolved nowhere, `is_ancestor` came back None, and `drift_verdict`
      reported "drift: false" — silently missing exactly the branch most at
      risk of being lost. `parent` is the same KIND of name as
      `_merge_base`'s candidates (a row member branch), so it takes the
      same default order.
    - `("origin", "bare")` — the one deliberate exception, used by
      `_member_states`. Its question is not "what does this ref currently
      point at" but "has `branch` been MERGED, authoritatively" — and
      origin is the shared ground truth for that question. A stale or
      orphaned local ref (a rebased or abandoned copy sitting next to the
      real, pushed branch) must not shadow a live origin verdict when both
      happen to exist.

    Before this fix, `resolve_ref` itself only ever implemented the first
    order (reused by `_merge_base`/`_commit_time`'s candidate side, per its
    own now-folded-in history below); `_member_states` inlined the second
    order by hand; `_descends` inlined a third, broken one for `parent`.
    All three now go through this one function.

    Deliberately does NOT fetch as a fallback beyond `order`'s two forms:
    reconcile compares hundreds of local branches against dozens of
    candidates, so a fetch-on-miss here would make an already ~4-5-minute
    scan pay for a network round trip per unresolved name. A caller that CAN
    afford that (cmd_status resolves at most a handful of names per
    invocation) uses `resolve_ref_with_fetch` instead, layered on top of
    this rather than a fourth hand-rolled order.

    `exists(ref)` is injected (mirrors merge_base/self_sha/commit_time
    elsewhere in this file) so this is testable without a repo. Returns
    None — not a guess — when NEITHER form resolves; that is a genuinely
    different fact from "shares no history" and callers must not conflate
    the two: a name that resolves nowhere is unresolvable, not unrelated,
    and must be counted and reported as such rather than silently dropped
    (see `cmd_reconcile`'s `unresolved` tracking, and `_member_states`'
    `branch_gone`, Finding I5).

    (History: originally written only for `_merge_base`/`_commit_time`'s
    candidate side, to fix a real-board defect where `git merge-base
    feat/app-notifications-foundation chore/decompose-344-p1` died outright
    — "fatal: Not a valid object name" — because that branch exists in this
    repo ONLY as `origin/feat/app-notifications-foundation`, never checked
    out locally. The caller read that failure as "no shared history" rather
    than "could not check", silently misattributing the child to a more
    distant ancestor that happened to resolve bare — measured at 31 of 103
    live reconcile proposals wrong.)
    """
    first, second = (name, f"origin/{name}") if order[0] == "bare" else (f"origin/{name}", name)
    if exists(first):
        return first
    if exists(second):
        return second
    return None


def resolve_ref_with_fetch(
    name: str, *, exists, fetch, order: tuple[str, str] = ("bare", "origin")
) -> str | None:
    """`resolve_ref`, retried once via `fetch(name)` when neither form resolves.

    The one addition `cmd_status._descends` needs beyond `resolve_ref`
    itself: its `child` is usually the branch literally checked out right
    now (resolves bare, no network needed), but defensively may need an
    actual fetch attempt to pick up a same-name ref that only exists on
    origin. This is layered ON TOP of `resolve_ref` rather than becoming a
    fourth hand-rolled order — see `resolve_ref`'s own docstring (Finding
    I7).

    `fetch(name)` is expected to attempt `git fetch origin <name>` and
    swallow its own failure — a name that does not exist on origin at all
    is a miss here, not an error (mirrors `cmd_status`'s `_fetch_once`
    contract). Reserved for callers that can afford a per-name network
    round trip: `cmd_status` resolves at most a handful of names per
    invocation, unlike `reconcile`'s hundreds-of-comparisons scan, which is
    exactly why `resolve_ref` itself deliberately does not do this (see its
    docstring).
    """
    ref = resolve_ref(name, exists=exists, order=order)
    if ref is not None:
        return ref
    fetch(name)
    return resolve_ref(name, exists=exists, order=order)


def next_label_for_wave(wave: dict) -> str:
    """Next unused uppercase letter among a wave/lane's row labels."""
    used = {
        str(r.get("label", "")).upper()
        for r in wave.get("rows", []) or []
        if r.get("label")
    }
    for code in range(ord("A"), ord("Z") + 1):
        letter = chr(code)
        if letter not in used:
            return letter
    die("no free single-letter workline label remains in this wave/lane (A-Z exhausted)")
    return ""  # unreachable


def ensure_standing_lane(board: dict, lane_id: str) -> dict:
    """Return the standing lane with this id, creating it if absent."""
    if lane_id not in ("staging", "main"):
        die(f"standing lane id must be 'staging' or 'main', got '{lane_id}'")
    lane = find_wave_by_id(board, lane_id)
    if lane is not None:
        return lane
    lane = {
        "id": lane_id,
        "kind": "lane",
        "integrationBranch": lane_id,
        "waveStatus": "Standing lane",
        "rows": [],
    }
    board.setdefault("waves", []).append(lane)
    return lane


def create_integration_wave(
    board: dict,
    *,
    wave_id: str,
    integration_branch: str,
    wave_status: str = "In progress",
    staging_base: str | None = None,
) -> dict:
    """Open a new INTEGRATION WAVE on the board. Idempotent on (id, branch).

    The counterpart to `ensure_standing_lane`, and deliberately not the same
    function: a lane is one of exactly two known ids that anything may
    conjure on demand, whereas a wave is a deliberate act with a real
    `integ/*` branch already pushed behind it. Before this existed the board
    had no sanctioned way to open a wave at all — `cmd_register` died with
    "integration waves must already exist" and the only wave on the board had
    been hand-authored, which the protocol forbids.

    Three things are load-bearing here.

    **The new wave carries NO `kind` key.** Absence of `kind` is the ONLY
    thing that makes an entry an integration wave rather than a lane;
    `is_lane` reads exactly that, and `_prune_lane_rows` skips every wave for
    which it is false. Writing `"kind": "lane"` on a wave by mistake would
    silently make every feature row in it auto-prunable the moment its head
    merged — the wave-close flow, not prune, owns integration-wave rows.

    **Insertion goes BEFORE the first lane**, not at the end. `staging` and
    `main` are standing entries that live at the bottom of the board; a plain
    append would file each new wave underneath them and the viewer renders
    `waves[]` in order.

    **A conflicting id fails loud.** Re-running with identical arguments is a
    no-op (so `apply_write`'s retry loop can re-apply this from a fresh fetch
    on every attempt), but an id that already names a LANE, or names a wave
    pointing at a DIFFERENT `integrationBranch`, is not silently repointed —
    that is the same class of quiet overwrite `_apply_register_update` exists
    to prevent.

    `tip` and `deviceBuild` are deliberately not written: `build-wave-board.py`
    stamps them from live git on every regeneration.
    """
    if wave_id in ("staging", "main"):
        die(
            f"'{wave_id}' is a reserved standing-lane id, not an integration "
            f"wave. Lanes are created on demand by register; pick a wave id "
            f"that is not 'staging' or 'main'."
        )
    if not integration_branch.startswith("integ/"):
        die(
            f"integration branch must start with 'integ/', got "
            f"'{integration_branch}'. An integration wave is defined by its "
            f"integ/* branch; a wave pointing anywhere else is a lane."
        )

    existing = find_wave_by_id(board, wave_id)
    if existing is not None:
        if is_lane(existing):
            die(
                f"'{wave_id}' already exists on the board as a standing LANE "
                f"(integrationBranch '{existing.get('integrationBranch')}'). "
                f"Refusing to convert a lane into an integration wave."
            )
        if existing.get("integrationBranch") != integration_branch:
            die(
                f"wave '{wave_id}' already exists and points at "
                f"'{existing.get('integrationBranch')}', not "
                f"'{integration_branch}'. Refusing to silently repoint a live "
                f"wave — its rows were registered against the existing branch."
            )
        return existing

    wave = {
        "id": wave_id,
        "integrationBranch": integration_branch,
        "waveStatus": wave_status,
        "stagingBase": staging_base,
        "rows": [],
    }
    waves = board.setdefault("waves", [])
    insert_at = len(waves)
    for index, entry in enumerate(waves):
        if is_lane(entry):
            insert_at = index
            break
    waves.insert(insert_at, wave)
    return wave


def touch_meta(board: dict) -> None:
    board.setdefault("meta", {})["updatedAt"] = datetime.now().strftime("%Y-%m-%d")


# --- Local scratch (stack + handover) --------------------------------------


def branch_slug(branch: str) -> str:
    return branch.replace("/", "_")


def stack_path(branch: str) -> Path:
    return STACKS_DIR / f"{branch_slug(branch)}.json"


def load_stack(branch: str) -> dict:
    path = stack_path(branch)
    if not path.exists():
        return {}
    try:
        return json.loads(path.read_text(encoding="utf-8"))
    except json.JSONDecodeError as exc:
        die(f"local stack file is corrupt ({path}): {exc}")
    return {}


def save_stack(stack: dict) -> None:
    STACKS_DIR.mkdir(parents=True, exist_ok=True)
    stack_path(stack["branch"]).write_text(
        json.dumps(stack, indent=2, ensure_ascii=False) + "\n", encoding="utf-8"
    )


# --- Subcommands ------------------------------------------------------------


def cmd_read(args) -> int:
    root = repo_root()
    board = read_board(root)
    print(json.dumps(board, indent=2, ensure_ascii=False))
    return 0


def cmd_status(args) -> int:
    root = repo_root()
    board = read_board(root)
    branch = args.branch
    wave, row = find_row(board, branch=branch)

    result = {
        "registered": row is not None,
        "workline": None,
        "target": None,
        "base": None,
        "mergeTarget": None,
        "rowStatus": None,
        "baseMismatch": False,
        "member": None,
        "memberRole": None,
        "drift": False,
        "driftParent": None,
    }
    if row is not None:
        result["workline"] = row.get("label")
        result["target"] = wave.get("id") if wave else None
        result["base"] = row.get("base")
        result["mergeTarget"] = row.get("mergeTarget")
        result["rowStatus"] = row.get("intoInteg")
        base = row.get("base")
        if base:
            # Fetch the base so the ancestry check is against the real tip.
            git(["fetch", "origin", base], cwd=root, check=False)
            anc = is_ancestor(f"origin/{base}", branch, root=root)
            # baseMismatch only when we can prove base is NOT an ancestor.
            result["baseMismatch"] = anc is False

        # Which member you're standing on — the row's head, or a recorded spawn/probe.
        member = next(
            (m for m in row_members(row, wave) if m.get("branch") == branch), None
        )
        if member is not None:
            result["member"] = member.get("branch")
            result["memberRole"] = member.get("role")
    else:
        # Not on the board at all — is this a spawn nobody recorded? Catch it
        # at the moment you're standing on it, instead of at close time when
        # the row is about to be retired and the branch orphaned.
        #
        # Memoized per invocation. drift_verdict's nearest-ancestor logic
        # calls `_descends` once per member as a match check, then AGAIN,
        # pairwise, whenever two matches have to be weighed against each
        # other — and its commit-time tiebreak (Task 7) calls `_commit_time_for`
        # on that same small set of branches. Fetching on every call (the old
        # behaviour) measured 50 fetches across 39 distinct targets on the
        # real board — one branch fetched 7 times — and has timed out in
        # practice. `_fetched` tracks what THIS invocation has already
        # fetched so each distinct branch is asked for at most once; it is
        # scoped to this one call, never a persistent cache (mirrors the
        # merge_base/commit_time memoization cmd_reconcile already does).
        _fetched: set[str] = set()

        def _fetch_once(ref: str) -> None:
            if ref in _fetched:
                return
            git(["fetch", "origin", ref], cwd=root, check=False)
            _fetched.add(ref)

        def _exists(ref: str) -> bool:
            return ref_exists(ref, root=root)

        def _descends(parent: str, child: str) -> bool:
            # Both sides now go through the ONE shared resolver
            # (Finding I7) instead of two independently hand-rolled orders.
            #
            # `parent` is a recorded row member's branch — the same KIND of
            # name `_merge_base`'s candidate side resolves — so it takes
            # resolve_ref's default bare-then-origin order: prefer whatever
            # already resolves before paying for a new fetch, but a bare
            # local ref must win when both exist (an unpushed workline a
            # spawn was just cut from is exactly the case this whole check
            # exists for). Pre-fix this was hardcoded to f"origin/{parent}"
            # UNCONDITIONALLY, no bare fallback at all: harmless while every
            # row member happened to be pushed, but a spawn cut straight off
            # an unpushed workline branch made `parent` resolve nowhere,
            # is_ancestor returned None, and drift_verdict silently reported
            # "drift: false" — missing exactly the branch most at risk.
            _fetch_once(parent)
            parent_ref = resolve_ref(parent, exists=_exists)

            # `child` is usually the branch under test — local-only and
            # never pushed, which is exactly the case this whole check
            # exists for, so a bare local ref must resolve here without a
            # fetch; drift_verdict also calls this to weigh two RECORDED
            # rows' branches against each other (see its own docstring), and
            # those usually exist only on origin. resolve_ref_with_fetch
            # keeps the one-retry-after-fetch behaviour this closure always
            # had for that case, without hand-rolling a third order.
            child_ref = resolve_ref_with_fetch(child, exists=_exists, fetch=_fetch_once)

            if parent_ref is None or child_ref is None:
                return False
            return is_ancestor(parent_ref, child_ref, root=root) is True

        def _commit_time_for(candidate: str) -> int | None:
            # Only reached when drift_verdict has two mutually-incomparable
            # matches to break a tie between (Task 7). Both branches were
            # already fetched above while proving they descend from
            # `branch`, so this hits the memoized set rather than the
            # network in the common case. `candidate` is a row member
            # branch, same kind of name as `_descends`' `parent` — same
            # default bare-then-origin order, through the same resolver
            # (Finding I7; pre-fix this was a third, independently
            # hand-rolled origin-then-bare order that agreed with
            # `_member_states`' order by coincidence, not because a
            # tiebreak candidate and a merge verdict ask the same question).
            _fetch_once(candidate)
            ref = resolve_ref(candidate, exists=_exists)
            if ref is None:
                return None
            return _commit_time(ref, root)

        verdict = drift_verdict(
            board, branch, descends_from=_descends, commit_time=_commit_time_for
        )
        result["drift"] = verdict["drift"]
        result["driftParent"] = verdict["parent"]
        if verdict["drift"]:
            result["workline"] = verdict["label"]
    print(json.dumps(result, indent=2, ensure_ascii=False))
    return 0


def cmd_next_label(args) -> int:
    root = repo_root()
    board = read_board(root)
    wave = find_wave_by_id(board, args.target)
    if wave is None:
        # A not-yet-created standing lane starts at A.
        if args.target in ("staging", "main"):
            print("A")
            return 0
        die(f"no wave or lane with id '{args.target}'")
    print(next_label_for_wave(wave))
    return 0


def _prune_lane_rows(board: dict, root: Path) -> bool:
    """Drop standing-lane rows whose members are all resolved.

    A row is dropped once every member is merged, abandoned, or a probe — not
    just the head. A row whose head merged cleanly while a spawn is still open
    must survive: the row is the only record that the spawn belongs to this
    workline, and pruning it orphans the spawn with nothing pointing at it. A
    row with no members at all falls back to the worktree-gone check, same as
    before this gate existed.

    Deliberately NOT the same read as `cmd_close_check` gives a memberless
    row (Finding 4). Both start from the same `unresolved_members` — which
    returns `[]` for a memberless row exactly as it would for one where
    every member happens to be resolved — but this function additionally
    requires `_has_members` before treating that as drop-eligible via the
    line below, where close-check does not. Deliberate, not an oversight:
    close-check only answers "is anything blocking," and a memberless row
    has nothing to block on, so vacuous really is clear there. This
    function DELETES the row, and a memberless row is not always vacuous —
    it can be one freshly created by wb-session-start that has not yet
    reached `register`/`branch-add`, i.e. a session actively in progress
    with real work sitting in its worktree and nothing recorded yet to
    protect it. For that shape, the worktree-gone fallback below is the
    ONLY thing standing between "no members" and silently deleting an
    in-progress session's row out from under it, so it must not be
    bypassed by treating an empty member list as self-evidently resolved.

    Returns True if anything changed. Integration-wave rows are never touched.
    """
    changed = False
    for wave in all_waves(board):
        if not is_lane(wave):
            continue
        kept = []
        for row in wave.get("rows", []) or []:
            worktree = row.get("worktree")
            drop = False
            reason = ""

            # Every member must be resolved, not just the head. A row whose head
            # merged cleanly while a spawn is still open is exactly the case that
            # loses work: prune removes the row, and the row is the only record
            # that the spawn belongs to this workline.
            annotated = _member_states(row, wave, root)
            states = {m["branch"]: m["state"] for m in annotated if m.get("branch")}
            blocked = unresolved_members(row, wave, states)
            if not blocked and _has_members(row, wave):
                drop = True
                reason = "all members merged or dispositioned"

            # Worktree path no longer on disk?
            if not drop and worktree and not Path(worktree).exists():
                if blocked:
                    reason = (
                        f"worktree gone but {len(blocked)} member(s) unresolved — kept"
                    )
                else:
                    drop, reason = True, "worktree gone"

            if drop:
                changed = True
            else:
                kept.append(row)
        wave["rows"] = kept
    return changed


def cmd_prune(args) -> int:
    root = repo_root()

    def mutate(board: dict) -> dict:
        if _prune_lane_rows(board, root):
            touch_meta(board)
        return board

    apply_write(
        root,
        mutate,
        "docs(wave-board): prune merged/dead worklines",
        dry_run=args.dry_run,
    )
    return 0


def _default_resolve(root: Path):
    """A plain, non-memoized resolver: bare name, then origin/<name>.

    `cmd_reconcile` always passes its own memoizing `resolve` (the same
    branch name is looked up against hundreds of children in one run — see
    its docstring), but `_merge_base`/`_commit_time` fall back to this so
    they still behave correctly called standalone, e.g. from a test or a
    future caller that has no cache to offer.
    """
    return lambda name: resolve_ref(name, exists=lambda ref: ref_exists(ref, root=root))


def _merge_base(a: str, b: str, root: Path, *, resolve=None) -> str | None:
    """merge-base of a and b, resolving each to a usable ref first.

    Board-recorded branch names frequently exist in this repo ONLY as
    `origin/<name>` — passing them to git bare fails outright ("fatal: Not a
    valid object name feat/..."), and unresolved used to read exactly like
    "no shared history" to every caller (true_ancestors, pick_parent),
    silently misattributing a branch to a more distant ancestor that
    happened to resolve locally. See `resolve_ref` for the resolution order
    and why it does not fetch.
    """
    do_resolve = resolve or _default_resolve(root)
    ref_a = do_resolve(a)
    ref_b = do_resolve(b)
    if ref_a is None or ref_b is None:
        return None
    out = git(["merge-base", ref_a, ref_b], cwd=root, check=False).strip()
    return out or None


def _commit_time(sha: str, root: Path, *, resolve=None) -> int | None:
    """Commit time of `sha`, resolving it to a usable ref first.

    In `cmd_reconcile`'s own call graph this only ever receives a real
    merge-base SHA — always a locally-present object once `_merge_base` has
    resolved both sides, so resolution is a no-op on that path — but the
    same resolution is applied here too rather than assuming every caller
    upholds that; `cmd_status`'s `_commit_time_for` closure already calls
    this directly with a bare or `origin/`-prefixed branch name, and both
    forms resolve correctly through `resolve_ref`.
    """
    do_resolve = resolve or _default_resolve(root)
    ref = do_resolve(sha)
    if ref is None:
        return None
    out = git(["show", "-s", "--format=%ct", ref], cwd=root, check=False).strip()
    return int(out) if out.isdigit() else None


def stale_proposals(board: dict, proposals: list[dict]) -> list[str]:
    """Which `proposals` name a branch ALREADY claimed by some row on `board`.

    `cmd_reconcile --adopt` computes `proposals` once, up front, against a
    board read at the start of a scan that can take several minutes.
    `apply_write` then re-fetches a FRESH board immediately before each write
    attempt (by design), but nothing previously re-checked whether a
    proposal's branch had since been claimed by a different row in the
    meantime — a concurrent session registering a new row mid-run is not
    hypothetical, it happened for real during this feature's own
    development. `find_row(board, branch=...)` already answers "is this
    branch on any row" (used exactly this way by `owned_branches`, just
    reused here as a per-proposal filter); this is a pure, board-shaped
    check with no git of its own, so it is testable without a repo.
    """
    return [
        p["branch"]
        for p in proposals
        if find_row(board, branch=p["branch"])[1] is not None
    ]


def adopt_proposal(board: dict, proposal: dict) -> bool:
    """Apply one reconcile proposal to `board`. Returns True if applied.

    Resolves the target row by the proposal's PARENT BRANCH NAME —
    `find_row(board, branch=proposal["parent"])` — never by its label
    (Finding I8). A label is only unique WITHIN one wave/lane:
    `next_label_for_wave` hands out "A" independently per wave, so a fresh
    standing lane's row "A" and an integration wave's own row "A" are two
    different rows that happen to share a label. `find_row(board,
    label=...)` returns the FIRST match across ALL waves — with `--adopt`
    able to record on the order of a hundred proposals from `reconcile
    --adopt` in one run, a lane row could silently receive spawns that
    belonged to the wave's row "A" instead, or vice versa.

    A branch name has no such collision: every member branch is recorded on
    exactly one row, board-wide — the exact invariant `owned_branches` and
    every other `find_row(branch=...)` call in this file already lean on.
    `proposal["parent"]` is never a guess here — it is `best_parent`, drawn
    straight from `row_members()` during `cmd_reconcile`'s own scan — so
    resolving by it is strictly as safe as resolving by branch anywhere
    else, and removes the label collision entirely.
    """
    wave, row = find_row(board, branch=proposal["parent"])
    if row is None:
        return False
    add_member(row, wave, branch=proposal["branch"], role=proposal["role"])
    if proposal["state"] == "merged":
        set_member(row, wave, branch=proposal["branch"], status="merged")
    return True


def cmd_reconcile(args) -> int:
    """Map every unowned local branch to its parent row. Read-only unless --adopt.

    Even with --adopt this writes the board exactly ONCE (see `mutate` below),
    never a write per branch — concurrent update-row clobbers silently and
    exits 0, so a loop of individual writes would lose proposals under any
    concurrent board activity. `mutate` also re-checks each proposal against
    the board it actually runs against — see its own comment for why
    `proposals`, computed once up front, can go stale by write time.
    """
    root = repo_root()
    board = read_board(root)

    owned = owned_branches(board)
    candidates: list[tuple[str, dict, dict]] = []  # (branch, row, wave)
    for wave in all_waves(board):
        for row in wave.get("rows", []) or []:
            for member in row_members(row, wave):
                if member.get("branch"):
                    candidates.append((member["branch"], row, wave))

    local = [
        b.strip()
        for b in git(
            ["branch", "--format=%(refname:short)"], cwd=root
        ).splitlines()
        if b.strip() and b.strip() not in PROTECTED_BRANCHES
    ]

    # Memoized git plumbing. merge_base/commit_time are deterministic over a
    # fixed commit graph mid-run, so caching changes no decision this command
    # makes — only how many times git is asked to make it. This is not just a
    # nicety: every (candidate, child) pair true_ancestors asks about is asked
    # again below by pick_parent, and again by the outer loop to recover the
    # winning base; `self_sha` re-resolves each of the ~40 board-row branches'
    # own tips on every single child. The real repo carries several hundred
    # local branches with no board row at all (agent-worktree scratch, old
    # spikes), so without caching this does not finish in practical time.
    #
    # `resolve` memoizes the name-to-ref lookup `_merge_base`/`_commit_time`
    # now do on every call (see resolve_ref) — without it, each of the ~40
    # candidate branch names would be re-resolved (up to 2 `git rev-parse`
    # calls apiece) against every one of the hundreds of unowned local
    # branches it gets compared to, purely redundant work on a fixed answer.
    # A name that resolves NOWHERE (neither bare nor origin/<name>) is
    # recorded into `unresolved` here rather than left for merge_base to
    # quietly read as "no shared history" — see resolve_ref's docstring for
    # the real-board defect this closes (measured at 31 of 103 live
    # proposals wrong before this fix).
    _mb_cache: dict[tuple[str, str], str | None] = {}
    _ct_cache: dict[str, int | None] = {}
    _resolve_cache: dict[str, str | None] = {}
    unresolved: set[str] = set()

    def resolve(name: str) -> str | None:
        if name not in _resolve_cache:
            ref = resolve_ref(name, exists=lambda r: ref_exists(r, root=root))
            _resolve_cache[name] = ref
            if ref is None:
                unresolved.add(name)
        return _resolve_cache[name]

    def merge_base(a: str, b: str) -> str | None:
        key = (a, b)
        if key not in _mb_cache:
            _mb_cache[key] = _merge_base(a, b, root, resolve=resolve)
        return _mb_cache[key]

    def commit_time(sha: str) -> int | None:
        if sha not in _ct_cache:
            _ct_cache[sha] = _commit_time(sha, root, resolve=resolve)
        return _ct_cache[sha]

    proposals = []
    for child in local:
        if child in owned:
            continue
        # Compare each wave's candidates against THAT wave's integration base
        # -- would matter the moment two waves have different integration
        # branches, so this stays scoped per-wave even though the live board
        # currently has just the one wave with any rows.
        best_parent = None
        best_when = None
        for wave in all_waves(board):
            integ = wave.get("integrationBranch")
            if not integ:
                continue
            all_candidates = [
                m["branch"]
                for row in (wave.get("rows") or [])
                for m in row_members(row, wave)
                if m.get("branch")
            ]
            if not all_candidates:
                continue  # nothing to compare

            # true_ancestors does ALL the discrimination: a candidate survives
            # only when it is a PROVEN ancestor of `child` (its own resolved
            # commit IS the merge-base), which is strictly stronger than
            # pick_parent's own "differs from integ_base" proxy for the same
            # idea. pick_parent is therefore called with integ_base=None here
            # -- deliberately NOT the real merge_base(integ, child) -- so it
            # only does its other job, picking the newest among survivors.
            #
            # This is not a redundant belt-and-suspenders choice: passing the
            # real integ_base actively breaks real cases. Confirmed on the
            # live board (feat/ortu-stream-baseline-attempt): its true,
            # newest parent is row Q, but Q was also the LAST row merged into
            # integ before this child was cut, so merge_base(integ, child)
            # lands on exactly Q's own tip too -- indistinguishable, in the
            # commit graph, from "shares nothing with Q beyond integ".
            # pick_parent's own filter would exclude Q for that coincidence
            # and hand the row to a more distant, genuinely-wrong ancestor
            # (row K) instead. Once true_ancestors has already proven Q is a
            # real ancestor, there is no case where also matching integ_base
            # is a reason to throw it out -- if anything, being the most
            # recently merged row is exactly why it should win.
            wave_candidates = true_ancestors(
                child, all_candidates,
                merge_base=merge_base,
                self_sha=lambda b: merge_base(b, b),
            )
            parent = pick_parent(
                child,
                wave_candidates,
                merge_base=merge_base,
                integ_base=None,
                commit_time=commit_time,
            )
            if parent is None:
                continue
            base = merge_base(parent, child)
            when = commit_time(base) if base else None
            if best_when is None or (when or 0) > best_when:
                best_parent, best_when = parent, (when or 0)

        if best_parent is None:
            continue
        row, wave = next((r, w) for b, r, w in candidates if b == best_parent)
        target = wave.get("integrationBranch")
        merged = is_ancestor(child, f"origin/{target}", root=root) if target else None
        proposals.append(
            {
                "branch": child,
                "parent": best_parent,
                "label": row.get("label"),
                "state": "merged" if merged is True else "open",
                "role": "spawn",
            }
        )

    if unresolved:
        # Visible and counted, never silently folded into "unrelated" — a
        # candidate branch that resolves nowhere (deleted, never fetched) is
        # a genuinely different fact from "shares no history with child",
        # and conflating the two is exactly how this shipped wrong (see
        # resolve_ref). Both a stderr note (for a human watching a 4-5
        # minute run) and the JSON field below (for anything scripting this)
        # carry it — nothing about the run fails because of it.
        print(
            f"waveboard: reconcile could not resolve {len(unresolved)} "
            "branch name(s) to a real ref (neither bare nor origin/<name>) "
            "-- excluded from comparison, not read as unrelated: "
            + ", ".join(sorted(unresolved)),
            file=sys.stderr,
        )
    print(
        json.dumps(
            {"proposals": proposals, "unresolved": sorted(unresolved)},
            indent=2,
            ensure_ascii=False,
        )
    )

    if not args.adopt:
        return 0

    # Adopt as ONE mutation. A write per branch would race: concurrent
    # update-row clobbers silently and exits 0.
    #
    # `mutate` runs against a FRESHLY-fetched board — apply_write re-fetches
    # origin/main immediately before every write attempt, by design — which
    # can differ from the `board` this command read minutes ago, before the
    # whole-repo scan above. A concurrent session can register one of these
    # branches as its own row in the meantime; this is not hypothetical, it
    # happened mid-development of this feature (fix/admin-rekey-member was
    # registered as row AM by another session between two live runs). Skip
    # any now-stale proposal (see stale_proposals) and report it, rather
    # than failing the whole adoption for one race, or writing that branch
    # onto a second row on top of whichever one just claimed it. `skipped`
    # is cleared on each call: apply_write can retry `mutate` from scratch
    # against a newer fetch on a non-fast-forward rejection, and only the
    # attempt that actually lands should be reported.
    skipped: list[str] = []

    def mutate(b: dict) -> dict:
        stale = set(stale_proposals(b, proposals))
        skipped.clear()
        skipped.extend(sorted(stale))
        for p in proposals:
            if p["branch"] in stale:
                continue
            adopt_proposal(b, p)
        touch_meta(b)
        return b

    apply_write(
        root, mutate,
        f"docs(wave-board): adopt {len(proposals)} spawned branches",
        dry_run=args.dry_run,
    )
    if skipped:
        print(
            f"waveboard: skipped {len(skipped)} stale proposal(s) already "
            "claimed by another row by write time: " + ", ".join(sorted(skipped)),
            file=sys.stderr,
        )
    return 0


# --- Worktree sweep (read-only classifier) ----------------------------------
#
# `sweep` is the brain behind the wb-worktree-sweep skill: it enumerates EVERY
# git worktree (session, agent, throwaway board-write scratch, and the sibling
# myclick-* dirs), classifies each one, and prints a JSON verdict. It NEVER
# removes anything and NEVER writes the board — the skill renders the table,
# takes Carl's confirmation, then does the removal + a `prune` to reconcile
# rows. Classification fails toward KEEP: anything uncertain is spared.

PROTECTED_BRANCHES = {"main", "staging", "prod", "production", "master", "develop"}

# Files EVERY built worktree shows as modified — auto-stamped by the build, never
# hand-edited (build number, provenance stamp, generated pending-changes list). A
# worktree whose only dirt is these holds no real work, so it is not "dirty" for
# classification. `git worktree remove --force` discards them; they regenerate.
IGNORABLE_DIRTY = {
    "ios/MyClick/BuildInfo.swift",
    "ios/MyClick/BuildNumber.xcconfig",
    "ios/MyClick/PendingChanges.swift",
}


def _real_dirt(path: Path) -> list[str]:
    """Porcelain lines excluding auto-stamped build files. Empty => no real work."""
    real = []
    for line in git(["status", "--porcelain"], cwd=path, check=False).splitlines():
        if not line.strip():
            continue
        entry = line[3:]
        if " -> " in entry:  # a rename: judge by its destination path
            entry = entry.split(" -> ", 1)[1]
        if entry.strip() in IGNORABLE_DIRTY:
            continue
        real.append(line)
    return real


def parse_worktrees(root: Path) -> list[dict]:
    """Parse `git worktree list --porcelain`. Entry 0 is the main worktree."""
    out = git(["worktree", "list", "--porcelain"], cwd=root)
    entries: list[dict] = []
    cur: dict = {}
    for line in out.splitlines():
        if line.startswith("worktree "):
            if cur:
                entries.append(cur)
            cur = {
                "path": line[len("worktree ") :],
                "head": None,
                "branch": None,
                "detached": False,
                "bare": False,
                "locked": False,
                "prunable": False,
            }
        elif line.startswith("HEAD "):
            cur["head"] = line[len("HEAD ") :]
        elif line.startswith("branch "):
            cur["branch"] = line[len("branch ") :].replace("refs/heads/", "", 1)
        elif line == "detached":
            cur["detached"] = True
        elif line == "bare":
            cur["bare"] = True
        elif line.startswith("locked"):
            cur["locked"] = True
        elif line.startswith("prunable"):
            cur["prunable"] = True
    if cur:
        entries.append(cur)
    return entries


def merged_pr_map(root: Path) -> tuple[dict, bool]:
    """headRefName -> PR number for merged PRs (best-effort via gh).

    Squash-merged branches are NOT ancestors of their target, so this is the
    load-bearing second signal beyond is-ancestor. Returns (map, gh_available):
    if gh is missing or errors we degrade to is-ancestor only and say so, rather
    than pretending nothing was squash-merged.
    """
    proc = subprocess.run(
        [
            "gh", "pr", "list", "--state", "merged", "--limit", "500",
            "--json", "number,headRefName",
        ],
        cwd=str(root),
        capture_output=True,
        text=True,
        check=False,
    )
    if proc.returncode != 0:
        return {}, False
    try:
        data = json.loads(proc.stdout or "[]")
    except json.JSONDecodeError:
        return {}, False
    m: dict = {}
    for pr in data:
        ref = pr.get("headRefName")
        if ref and ref not in m:
            m[ref] = pr.get("number")
    return m, True


def du_size_k(path: Path) -> int:
    """Disk usage in KiB (0 if it cannot be measured)."""
    proc = subprocess.run(
        ["du", "-sk", str(path)], capture_output=True, text=True, check=False
    )
    if proc.returncode != 0:
        return 0
    try:
        return int(proc.stdout.split()[0])
    except (ValueError, IndexError):
        return 0


def human_size_k(kib: int) -> str:
    if kib < 1024:
        return f"{kib}K"
    mib = kib / 1024
    if mib < 1024:
        return f"{mib:.0f}M"
    return f"{mib / 1024:.1f}G"


def _rel(p: str, primary: str | None) -> str:
    if not primary:
        return p
    try:
        return os.path.relpath(p, primary)
    except ValueError:
        return p


def _contained_in_remote(
    sha: str, branch: str | None, tracking: set, remote_shas: set, root: Path
) -> bool:
    """True if sha lives on some remote (main, staging, or any origin head).

    If nothing contains it, the worktree holds commits that exist on no remote —
    real work we must never delete. `remote_shas` (live from `git ls-remote`)
    catches branches whose local remote-tracking ref was never fetched.
    """
    if sha in remote_shas:
        return True
    for ref in ("origin/main", "origin/staging"):
        if is_ancestor(sha, ref, root=root) is True:
            return True
    if branch:
        tref = f"origin/{branch}"
        if tref in tracking and is_ancestor(sha, tref, root=root) is True:
            return True
    return False


def _merged_verdict(sha: str, branch: str | None, merged_prs: dict, root: Path):
    """(merged_bool, reason, pr_number) — is this HEAD merged into main/staging?"""
    if branch and branch in merged_prs:
        return True, f"PR #{merged_prs[branch]} merged", merged_prs[branch]
    for ref, name in (("origin/main", "main"), ("origin/staging", "staging")):
        if is_ancestor(sha, ref, root=root) is True:
            return True, f"merged into {name}", None
    return False, "", None


def board_branch_map(board: dict) -> dict[str, str | None]:
    """Every row member's branch -> its effective merge target.

    `cmd_sweep` uses this to tell whether a worktree's branch still belongs to
    a live board row. It must walk `row_members()`, not just read
    `featureBranch` — a graduated stack item built on its own branch, or a
    probe, is recorded as a spawn/probe member and never touches
    `featureBranch` at all (see `add_member`). Reading only the head (this
    map's shape before Task 10) is blind to those: a worktree standing on a
    spawned, unmerged, fully-pushed branch would miss the "live workline on
    board" keep guard in `cmd_sweep` and fall straight through to being
    classified merged/stale/orphan like any unrecorded branch — offering to
    delete a worktree that is holding live, unmerged work, exactly the harm
    the whole spawned-branch feature exists to prevent.

    A pure function of the board dict — no git, so it is testable without a
    repo, the same shape as `owned_branches`. Deliberately narrower than
    `owned_branches`, though: this only maps row members, never a wave's own
    `integrationBranch` — that was never part of what `board_branches` meant
    here, and `cmd_sweep` already handles the trunk itself separately (via
    `PROTECTED_BRANCHES` and its other guards).
    """
    branches: dict[str, str | None] = {}
    for wave in all_waves(board):
        for row in wave.get("rows", []) or []:
            for member in row_members(row, wave):
                b = member.get("branch")
                if b:
                    branches[b] = member.get("mergeTarget") or wave.get("integrationBranch")
    return branches


def cmd_sweep(args) -> int:
    root = repo_root()
    stale_days = args.stale_days
    self_path = os.path.realpath(args.self) if args.self else os.path.realpath(str(root))

    # One fetch feeds every ancestry check; board + merged-PR set read once.
    git(["fetch", "origin", "main", "staging"], cwd=root, check=False)
    board = read_board(root, fetch=False)
    board_branches = board_branch_map(board)
    merged_prs, gh_available = merged_pr_map(root)

    # Local remote-tracking refs, so we never fetch 90 branches one by one.
    tracking = {
        line.strip()
        for line in git(
            ["for-each-ref", "--format=%(refname:short)", "refs/remotes/origin"],
            cwd=root,
        ).splitlines()
        if line.strip()
    }
    # One live list of every remote head sha — catches branches whose local
    # tracking ref was never fetched (so their tip looks unpushed but isn't).
    remote_shas: set = set()
    ls = subprocess.run(
        ["git", "ls-remote", "--heads", "origin"],
        cwd=str(root),
        capture_output=True,
        text=True,
        check=False,
    )
    if ls.returncode == 0:
        for line in ls.stdout.splitlines():
            parts = line.split()
            if parts:
                remote_shas.add(parts[0])

    worktrees = parse_worktrees(root)
    primary = os.path.realpath(worktrees[0]["path"]) if worktrees else None
    now = datetime.now(timezone.utc)
    candidates: list[dict] = []
    kept: list[dict] = []

    for i, wt in enumerate(worktrees):
        path = wt["path"]
        rpath = os.path.realpath(path)
        branch = wt["branch"]
        head = wt["head"]
        base = os.path.basename(path.rstrip("/"))
        exists = os.path.isdir(path)

        def keep(reason: str) -> None:
            kept.append({"path": path, "rel": _rel(path, primary), "branch": branch, "reason": reason})

        def candidate(cls: str, reason: str, pr=None) -> None:
            size_k = du_size_k(Path(path)) if exists else 0
            candidates.append(
                {
                    "path": path,
                    "rel": _rel(path, primary),
                    "branch": branch,
                    "detached": wt["detached"],
                    "class": cls,
                    "reason": reason,
                    "ageDays": age,
                    "sizeK": size_k,
                    "sizeH": human_size_k(size_k),
                    "hasBoardRow": bool(branch and branch in board_branches),
                    "mergedPr": pr,
                }
            )

        age = None
        if exists and head:
            ct = git(["log", "-1", "--format=%ct", head], cwd=Path(path), check=False).strip()
            if ct.isdigit():
                age = int((now.timestamp() - int(ct)) // 86400)

        # --- keep guards (fail toward keep) ---
        if i == 0 or rpath == primary:
            keep("primary checkout"); continue
        if rpath == self_path:
            keep("current session"); continue
        if branch in PROTECTED_BRANCHES:
            keep(f"protected branch ({branch})"); continue
        if wt["locked"]:
            keep("locked worktree"); continue
        if not exists or wt["prunable"]:
            candidate("orphan", "worktree dir gone"); continue
        if _real_dirt(Path(path)):
            keep("uncommitted changes"); continue
        if head and not _contained_in_remote(head, branch, tracking, remote_shas, root):
            keep("unpushed commits"); continue

        merged, mreason, mpr = (
            _merged_verdict(head, branch, merged_prs, root) if head else (False, "", None)
        )
        # A registered, not-yet-merged workline is live/parked work — keep it.
        if branch in board_branches and not merged:
            keep("live workline on board"); continue
        # Throwaway board-write scratch reads as orphan, not "merged", even
        # though it sits at origin/main.
        if wt["detached"] and base.startswith("wb-write-"):
            candidate("orphan", "throwaway board-write scratch"); continue
        if merged:
            candidate("merged", mreason, mpr); continue
        if age is not None and age > stale_days:
            candidate("stale", f"untouched {age}d, fully pushed"); continue
        keep("active")

    total_k = sum(c["sizeK"] for c in candidates)
    print(
        json.dumps(
            {
                "generatedAt": now.isoformat(),
                "primary": primary,
                "self": self_path,
                "staleDays": stale_days,
                "ghAvailable": gh_available,
                "counts": {
                    "total": len(worktrees),
                    "kept": len(kept),
                    "candidates": len(candidates),
                },
                "candidateSizeK": total_k,
                "candidateSizeH": human_size_k(total_k),
                "candidates": candidates,
                "kept": kept,
            },
            indent=2,
            ensure_ascii=False,
        )
    )
    return 0


def _apply_register_update(
    row: dict,
    wave: dict | None,
    *,
    branch: str,
    base: str | None,
    merge_target: str | None,
    worktree: str | None,
) -> None:
    """Apply register's idempotent update to `row` — but ONLY when `branch`
    is the row's HEAD. Mutates `row` in place; fails loud otherwise.

    `find_row` matches ANY member — head, spawn, or probe — which is exactly
    right for a session standing on a spawned branch to still find its own
    row (see `find_row`'s docstring). But register's idempotent path predates
    that broadening: it was written when a branch match could only ever mean
    "this is the row's head" (the original design doc even says "register
    needs no change... row_members synthesises the head on read"). Once
    `find_row` started matching spawns and probes too, registering a branch
    that is already recorded as a NON-head member of some row silently
    overwrote THAT row's head-level base/mergeTarget/worktree with the
    values meant for the branch being registered, and reported the PARENT
    row's label back as this session's own (Finding C3) — corrupting the
    parent row and mislabelling the session in one step. `reconcile --adopt`
    can record on the order of a hundred spawns in a single run, so a branch
    landing here already-recorded-as-a-spawn is not a hairline case.

    Fail loud instead of guessing: a non-head match means this branch is
    already tracked, just not as its own workline. Do not silently create a
    second row either — die() prevents that by construction, since the
    caller never falls through to the "not present, create a fresh row"
    path below.
    """
    members = row_members(row, wave)
    head = _head_branch(members, row)
    if head != branch:
        member = next((m for m in members if m.get("branch") == branch), None)
        role = member.get("role") if member else "member"
        die(
            f"'{branch}' is already recorded as a {role} of row "
            f"{row.get('label')!r} (head: {head!r}). register only ever "
            f"idempotently updates a row's HEAD branch — doing that here "
            f"would silently overwrite row {row.get('label')!r}'s "
            f"base/mergeTarget/worktree with values meant for {branch!r}, "
            f"and report this session as {row.get('label')!r} instead of "
            f"its actual workline. If {branch!r} needs tracking as its own "
            f"row, that is a deliberate board edit; to manage it as a "
            f"member of row {row.get('label')!r} instead, use "
            f"branch-add/branch-set."
        )
    if base:
        row["base"] = base
    if merge_target:
        row["mergeTarget"] = merge_target
    if worktree:
        row["worktree"] = worktree


def cmd_register(args) -> int:
    root = repo_root()
    branch = args.branch

    def mutate(board: dict) -> dict:
        # Idempotent: if a row for this branch already exists anywhere,
        # update it — but ONLY via its head; see _apply_register_update
        # (Finding C3).
        wave, row = find_row(board, branch=branch)
        if row is not None:
            _apply_register_update(
                row,
                wave,
                branch=branch,
                base=args.base,
                merge_target=args.merge_target,
                worktree=args.worktree,
            )
            touch_meta(board)
            mutate.result_label = row.get("label")  # type: ignore[attr-defined]
            return board

        # Not present — prune standing lanes first, then append a fresh row.
        _prune_lane_rows(board, root)

        target = args.target
        wave = find_wave_by_id(board, target)
        if wave is None:
            if target in ("staging", "main"):
                wave = ensure_standing_lane(board, target)
            else:
                die(
                    f"no wave or lane with id '{target}'. Integration waves must "
                    f"already exist; only 'staging'/'main' lanes are auto-created. "
                    f"To open the wave first (its integ/* branch must already be "
                    f"pushed): waveboard.py wave-create --id {target}"
                )

        base = args.base or wave.get("integrationBranch")
        merge_target = args.merge_target or wave.get("integrationBranch")
        label = args.label or next_label_for_wave(wave)

        row = {
            "label": label,
            "featureBranch": branch,
            "base": base,
            "mergeTarget": merge_target,
            "intoInteg": "In progress",
            "worktree": args.worktree,
            "tests": [],
            "stack": {"count": 0, "building": 0},
            "notes": "",
        }
        wave.setdefault("rows", []).append(row)
        touch_meta(board)
        mutate.result_label = label  # type: ignore[attr-defined]
        return board

    mutate.result_label = None  # type: ignore[attr-defined]
    apply_write(
        root,
        mutate,
        f"docs(wave-board): register {branch}",
        dry_run=args.dry_run,
    )
    label = getattr(mutate, "result_label", None)
    if label is None:
        # dry-run path recomputes label from the printed board.
        board = read_board(root)
        _, row = find_row(board, branch=branch)
        label = row.get("label") if row else "?"
    handle = f"{label}-{branch}"
    print(json.dumps({"label": label, "handle": handle}, ensure_ascii=False))
    return 0


def cmd_wave_create(args) -> int:
    """Open an integration wave so `register --target <id>` can find it.

    The branch check is a real precondition, not a courtesy: a wave whose
    `integ/*` branch is not on origin is a wave nothing can merge into, and
    every row registered against it would carry a base that does not resolve.
    `branch_confirmed_absent_on_remote` is tri-state on purpose — see its
    docstring — so an UNREACHABLE origin is refused just as loudly as a
    genuinely missing branch. Treating "could not check" as "present" would
    be exactly the fail-open conflation that function exists to prevent.
    """
    root = repo_root()
    wave_id = args.id
    integration_branch = args.integration_branch or f"integ/{wave_id}"

    if not args.skip_branch_check:
        absent = branch_confirmed_absent_on_remote(integration_branch, root=root)
        if absent is True:
            die(
                f"branch '{integration_branch}' is not on origin. Create and "
                f"push it before opening the wave:\n"
                f"  git fetch origin staging\n"
                f"  git switch -c {integration_branch} origin/staging\n"
                f"  git push -u origin {integration_branch}\n"
                f"(or pass --skip-branch-check to open the wave anyway)."
            )
        if absent is None:
            die(
                f"could not reach origin to confirm '{integration_branch}' "
                f"exists (network, DNS, or auth). Not treating an unreachable "
                f"remote as proof the branch is there — retry when origin is "
                f"reachable, or pass --skip-branch-check."
            )

    staging_base = args.staging_base
    if staging_base is None:
        # Best-effort refresh so the merge-base is against the real tips.
        git_ok(["fetch", "origin", "staging", integration_branch], cwd=root)
        merge_base = subprocess.run(
            ["git", "merge-base", "origin/staging", f"origin/{integration_branch}"],
            cwd=str(root),
            capture_output=True,
            text=True,
            check=False,
        )
        if merge_base.returncode != 0:
            die(
                f"could not compute the staging base for "
                f"'{integration_branch}' (git merge-base origin/staging "
                f"origin/{integration_branch} failed): "
                f"{merge_base.stderr.strip() or merge_base.stdout.strip()}. "
                f"Pass --staging-base <sha> explicitly."
            )
        staging_base = git(
            ["rev-parse", "--short=8", merge_base.stdout.strip()], cwd=root
        ).strip()

    def mutate(board: dict) -> dict:
        # Recomputed on every apply_write attempt, not carried across them:
        # the retry loop re-applies this from a freshly fetched board, so a
        # concurrent push that opened the same wave must flip this to False.
        mutate.created = find_wave_by_id(board, wave_id) is None  # type: ignore[attr-defined]
        create_integration_wave(
            board,
            wave_id=wave_id,
            integration_branch=integration_branch,
            wave_status=args.status,
            staging_base=staging_base,
        )
        touch_meta(board)
        return board

    mutate.created = False  # type: ignore[attr-defined]
    apply_write(
        root,
        mutate,
        f"docs(wave-board): open wave {wave_id}",
        dry_run=args.dry_run,
    )
    print(
        json.dumps(
            {
                "id": wave_id,
                "integrationBranch": integration_branch,
                "created": bool(getattr(mutate, "created", False)),
            },
            ensure_ascii=False,
        )
    )
    return 0


TEST_ID_RE = re.compile(r"^[A-Za-z]{1,4}-T\d{1,3}$")

# The stack item lifecycle. `built` and `verified` are deliberately separate: `built` means the
# code landed, `verified` means Carl's board test actually passed. Collapsing them (the old
# `done`) let an item read as finished before he had touched it — and if its test then failed,
# `done` had been a lie. "Ready for testing" is exactly `built`, which is why it is a state and
# not something reconstructed by joining the stack to the board.
STACK_STATES = ("stacked", "graduated", "built", "verified", "dropped")

# Free-text states that predate the vocabulary. Readable, never writable. `done` is ambiguous by
# construction; `building` duplicates `graduated`; `superseded` is `dropped` with a reason.
LEGACY_STACK_STATES = {
    "done": "built (code landed) or verified (its test passed)",
    "building": "graduated",
    "superseded": "dropped",
}


def _check_stack_state(state: str) -> None:
    """Reject a state outside the vocabulary. Nothing validated this before, and it drifted:
    `superseded` and `building` are already sitting in live stacks, invented at the call site."""
    if state in STACK_STATES:
        return
    if state in LEGACY_STACK_STATES:
        die(
            f"'{state}' is legacy and no longer writable — use {LEGACY_STACK_STATES[state]}. "
            f"Existing '{state}' items still read fine; they are simply not re-labelled by guesswork."
        )
    die(f"bad state '{state}' — must be one of: {', '.join(STACK_STATES)}")


def _check_test_id(tid: str) -> None:
    """Reject anything that isn't `<label>-T<n>` (AF-T1).

    Two jobs. It keeps test ids out of the stack's `<label><n>` namespace, where `AF1` would
    name a test and a stack item at once. And it catches a shell that mangled the id before
    the value ever arrived: `"AF-T$i:Pending"` under zsh expands `$i:P` as the realpath
    MODIFIER, silently yielding ids like `AF-T/Users/.../1ending`. That mistake reached the
    board, and the board pushes to main, so a bad id is committed history before anyone sees
    it. Fail loud here rather than write it.
    """
    if not TEST_ID_RE.match(tid):
        die(
            f"bad test id {tid!r} — must be <label>-T<n>, e.g. AF-T1. "
            "(zsh eats `$i:P` as a modifier; use \"${i}\" or a literal id.)"
        )


def _apply_row_updates(row: dict, args) -> None:
    if args.status is not None:
        row["intoInteg"] = args.status
    if getattr(args, "notes", None) is not None:
        row["notes"] = args.notes
    if args.pr is not None:
        row["pr"] = args.pr
        prs = set(row.get("prs", []) or [])
        prs.add(args.pr)
        row["prs"] = sorted(prs)
    if args.build is not None:
        row["build"] = str(args.build)
    if args.merge_target is not None:
        row["mergeTarget"] = args.merge_target
        # Keep the row-level field and the HEAD member's own mergeTarget
        # from silently diverging once branches[] exists (Finding I6): the
        # close gate and `branches` read row_members()'s member value, while
        # `status` and the generated viewer read this row-level field.
        # Before this, update-row only ever touched the row-level one, so
        # the two told different stories forever after the first
        # --merge-target call on a row that had already gained a
        # branches[] key. A legacy row with no branches[] yet needs no
        # update here: row_members() synthesises its implicit head FROM
        # row["mergeTarget"] on every read, so the two are structurally
        # incapable of diverging until the row actually materialises one
        # (see row_members' own docstring).
        for member in row.get("branches") or []:
            if member.get("role") == "head":
                member["mergeTarget"] = args.merge_target
                break
    if args.handover is not None:
        row["handover"] = args.handover
    if args.worktree is not None:
        row["worktree"] = args.worktree
    if args.stack_count is not None or args.stack_building is not None:
        stack = row.get("stack") or {"count": 0, "building": 0}
        if args.stack_count is not None:
            stack["count"] = args.stack_count
        if args.stack_building is not None:
            stack["building"] = args.stack_building
        row["stack"] = stack
    if args.test is not None:
        # Format: "ID:STATUS:notes" (notes optional, may contain colons).
        parts = args.test.split(":", 2)
        if len(parts) < 2:
            die('--test must be "ID:STATUS[:notes]"')
        tid, status = parts[0].strip(), parts[1].strip()
        notes = parts[2] if len(parts) == 3 else None
        # Same gate as --test-text. It was on --test-text alone at first, and the very next
        # `--test "$t:Pending:..."` under zsh wrote two junk rows straight to main: `:P` is the
        # realpath modifier, so the id absorbed the status and the status absorbed the notes.
        # A validator on one of two write paths is not a validator.
        _check_test_id(tid)
        tests = row.setdefault("tests", [])
        existing = next((t for t in tests if t.get("id") == tid), None)
        if existing is None:
            existing = {"id": tid, "text": "", "status": status}
            tests.append(existing)
        existing["status"] = status
        if notes is not None:
            existing["notes"] = notes

    if args.test_text is not None:
        # Format: "ID:<the test's wording>" — the acceptance statement the confidence gate
        # authored, carried onto the board verbatim. `--test` can only ever set status/notes,
        # so without this there is no sanctioned way to give a test its words and they end up
        # hand-edited into the board JSON, which is exactly what the helper exists to prevent.
        tid, sep, text = args.test_text.partition(":")
        tid, text = tid.strip(), text.strip()
        if not sep or not tid or not text:
            die('--test-text must be "ID:<text>"')
        _check_test_id(tid)
        tests = row.setdefault("tests", [])
        existing = next((t for t in tests if t.get("id") == tid), None)
        if existing is None:
            # Pending, not Pass: a test with no verdict has not been run, and defaulting it to
            # anything else would silently assert a result Carl never gave.
            existing = {"id": tid, "text": text, "status": "Pending"}
            tests.append(existing)
        else:
            existing["text"] = text

    if args.test_remove is not None:
        tid = args.test_remove.strip()
        tests = row.setdefault("tests", [])
        before = len(tests)
        row["tests"] = [t for t in tests if t.get("id") != tid]
        if len(row["tests"]) == before:
            die(f"no test with id '{tid}' on this row")


def cmd_update_row(args) -> int:
    root = repo_root()
    if not args.branch and not args.label:
        die("update-row needs --branch or --label")

    def mutate(board: dict) -> dict:
        _, row = find_row(board, branch=args.branch, label=args.label)
        if row is None:
            key = args.branch or args.label
            die(f"no row found for '{key}' — register it first")
        _apply_row_updates(row, args)
        touch_meta(board)
        return board

    key = args.branch or args.label
    apply_write(
        root,
        mutate,
        f"docs(wave-board): update {key}",
        dry_run=args.dry_run,
    )
    if not args.dry_run:
        board = read_board(root)
        _, row = find_row(board, branch=args.branch, label=args.label)
        print(json.dumps(row, indent=2, ensure_ascii=False))
    return 0


def cmd_branch_add(args) -> int:
    root = repo_root()
    if not args.branch and not args.label:
        die("branch-add needs --branch or --label")

    def mutate(board: dict) -> dict:
        wave, row = find_row(board, branch=args.branch, label=args.label)
        if row is None:
            die(f"no row found for '{args.branch or args.label}' — register it first")
        add_member(
            row,
            wave,
            branch=args.spawn,
            role=args.role,
            merge_target=args.merge_target,
            stack_id=args.stack_id,
        )
        touch_meta(board)
        return board

    apply_write(
        root, mutate,
        f"docs(wave-board): record {args.spawn}",
        dry_run=args.dry_run,
    )
    if not args.dry_run:
        board = read_board(root)
        _, row = find_row(board, branch=args.spawn)
        print(json.dumps(row, indent=2, ensure_ascii=False))
    return 0


def cmd_branch_set(args) -> int:
    root = repo_root()

    def mutate(board: dict) -> dict:
        wave, row = find_row(board, branch=args.spawn)
        if row is None:
            die(f"'{args.spawn}' is not a member of any row")
        set_member(row, wave, branch=args.spawn, role=args.role, status=args.status)
        touch_meta(board)
        return board

    apply_write(
        root, mutate,
        f"docs(wave-board): set {args.spawn}",
        dry_run=args.dry_run,
    )
    if not args.dry_run:
        board = read_board(root)
        _, row = find_row(board, branch=args.spawn)
        print(json.dumps(row, indent=2, ensure_ascii=False))
    return 0


def _member_states(row: dict, wave: dict | None, root: Path) -> list[dict]:
    """Members annotated with git's live merge verdict.

    `branch_gone` (Finding I5, corrected after a Critical fail-open review
    finding) is set only when `branch` resolved NOWHERE locally or
    cached-from-origin AND `branch_confirmed_absent_on_remote` positively
    proved it absent from a REACHABLE origin — as distinct from every other
    reason `merged` can come back None (no `target` to check against, an
    unresolvable target, or an origin that could not be reached at all). It
    is the signal `member_state` needs to tell "gone because it merged and
    was cleaned up" apart from both "gone and unaccounted for" AND "we
    simply couldn't reach origin to check" — the latter must never be
    treated as the former (see `branch_confirmed_absent_on_remote`'s
    docstring for the exit-code contract this rests on, and member_state's
    own docstring for why trusting a stored "merged" status is safe ONLY in
    this specific, positively-proven circumstance).
    """
    out = []
    for member in row_members(row, wave):
        branch = member.get("branch")
        target = member.get("mergeTarget")
        merged = None
        fetch_ok = True
        branch_gone = False
        if branch and target:
            # git_ok, not the fail-loud `git`, so a fetch failure is a fact we
            # can act on instead of one that is silently swallowed. Both
            # fetches feed the SAME verdict below, so either one failing
            # taints it — a stale cached ref on either side can produce a
            # false "merged" (Finding 1).
            branch_fetch_ok = git_ok(["fetch", "origin", branch], cwd=root)
            target_fetch_ok = git_ok(["fetch", "origin", target], cwd=root)
            fetch_ok = branch_fetch_ok and target_fetch_ok
            # order=("origin","bare") — the one deliberate exception to
            # resolve_ref's default (Finding I7; see its docstring). This
            # asks "has `branch` been MERGED, authoritatively", and origin
            # is the shared ground truth for that question: a stale or
            # orphaned local ref must not shadow a live origin verdict when
            # both happen to exist. Never pushed at all (only the bare form
            # resolves)? Judge the LOCAL ref against the remote target
            # rather than calling it merged: a spawn that exists only on
            # this machine is the most losable branch there is, and the old
            # head-only code read "no origin ref" as landed.
            branch_ref = resolve_ref(
                branch, exists=lambda r: ref_exists(r, root=root),
                order=("origin", "bare"),
            )
            if branch_ref is not None:
                merged = is_ancestor(branch_ref, f"origin/{target}", root=root)
            else:
                # Nowhere in what we already have locally or cached from
                # origin. On its own this is ambiguous, not a verdict: a
                # branch that was merged and deleted looks IDENTICAL here to
                # a branch that is alive and unmerged on an origin we simply
                # failed to reach (offline, DNS, auth) — both leave no local
                # ref and no cached origin ref. Trusting a stored "merged"
                # on this alone was a Critical fail-open regression: it let
                # an unreachable remote silently clear a row that still
                # owned a live, unmerged branch. So ask origin directly and
                # require its OWN positive confirmation of absence —
                # `branch_confirmed_absent_on_remote` returns True only when
                # the remote was actually reached and does not have this
                # ref (see its docstring for the exit-code contract) — before
                # `branch_gone` may unlock the stored status below. An
                # unreachable remote leaves branch_gone False, merged stays
                # None, and member_state falls fail-closed to "unknown",
                # same as an unresolved ref.
                merged = None
                branch_gone = branch_confirmed_absent_on_remote(branch, root=root) is True
        out.append(
            {
                **member,
                "state": member_state(
                    member, merged=merged, fetch_ok=fetch_ok, branch_gone=branch_gone
                ),
            }
        )
    return out


def cmd_branches(args) -> int:
    root = repo_root()
    board = read_board(root)
    wave, row = find_row(board, branch=args.branch, label=args.label)
    if row is None:
        die(f"no row found for '{args.branch or args.label}'")
    print(
        json.dumps(
            {
                "label": row.get("label"),
                "wave": wave.get("id") if wave else None,
                "members": _member_states(row, wave, root),
            },
            indent=2,
            ensure_ascii=False,
        )
    )
    return 0


def cmd_close_check(args) -> int:
    """Read-only close gate.

    Exit 0 = clear: every member is merged, abandoned, or a probe. Proceed.
    Exit 1 = blocked: at least one member is unresolved. HALT.
    Any OTHER exit code — 2, raised by `die()` below (bad flags, board
    unreadable, git/network failure) via `main()`'s WaveboardError handler,
    or an uncaught crash — is a SCRIPT ERROR, not a verdict, and must never
    be read as "not 1, so proceed": that reading retires the row on an
    unproven answer and orphans every spawn it owns, exactly the harm this
    gate exists to prevent (Finding C2). Both consuming skills
    (wb-session-close, myclick-ci) are written to treat anything non-zero as
    HALT and to surface a non-{0,1} exit as an error to fix, never as a pass.

    Never calls apply_write and never pushes — this only answers the
    question "can this row's workline close", it does not act on the answer.

    A row with no members at all (`_has_members` false — the live board's
    row S, or a row not yet past its first `register`/`branch-add`) is
    "clear" here, EXIT 0, deliberately (Finding 4): `unresolved_members`
    returns `[]` because there is no member to be unresolved, and this gate
    only ever asks whether some member is blocking — a memberless row has
    nothing that could be an orphaned branch, so there is nothing to
    protect against. `_prune_lane_rows` reads the SAME empty `[]` from the
    same function and reaches a DIFFERENT, additionally worktree-gated
    verdict for a memberless row on purpose — it deletes the row outright,
    a strictly more destructive act than this read-only gate's answer, so
    it cannot afford the same vacuous reading (see its own docstring).
    """
    root = repo_root()
    if not args.branch and not args.label:
        die("close-check needs --branch or --label")
    board = read_board(root)
    wave, row = find_row(board, branch=args.branch, label=args.label)
    if row is None:
        die(f"no row found for '{args.branch or args.label}'")
    annotated = _member_states(row, wave, root)
    states = {m["branch"]: m["state"] for m in annotated if m.get("branch")}
    blocked = unresolved_members(row, wave, states)
    print(
        json.dumps(
            {
                "label": row.get("label"),
                "clear": not blocked,
                "blocked": blocked,
                "members": annotated,
            },
            indent=2,
            ensure_ascii=False,
        )
    )
    return 0 if not blocked else 1


def cmd_handover_store(args) -> int:
    root = repo_root()
    src = Path(args.from_path)
    if not src.is_file():
        die(f"handover source not found: {src}")
    HANDOVERS_DIR.mkdir(parents=True, exist_ok=True)
    dest = HANDOVERS_DIR / f"{branch_slug(args.branch)}.md"
    dest.write_text(src.read_text(encoding="utf-8"), encoding="utf-8")

    # Reflect on the board: mark this row Handover + record the pointer.
    def mutate(board: dict) -> dict:
        _, row = find_row(board, branch=args.branch)
        if row is None:
            die(f"no row for '{args.branch}' — register it first")
        row["intoInteg"] = "Handover"
        row["handover"] = str(dest)
        touch_meta(board)
        return board

    apply_write(
        root,
        mutate,
        f"docs(wave-board): update {args.branch}",
        dry_run=args.dry_run,
    )
    print(str(dest))
    return 0


def cmd_handover_get(args) -> int:
    root = repo_root()
    board = read_board(root)
    _, row = find_row(board, branch=args.branch)
    if row is None:
        die(f"no row for '{args.branch}'")
    print(
        json.dumps(
            {
                "handover": row.get("handover"),
                "rowStatus": row.get("intoInteg"),
                "worktree": row.get("worktree"),
                "label": row.get("label"),
            },
            indent=2,
            ensure_ascii=False,
        )
    )
    return 0


def _stack_id_number(sid, label: str):
    """The numeric tail of a '<label><n>' id, or None if it is not one of ours."""
    if not isinstance(sid, str) or not sid.startswith(label):
        return None
    tail = sid[len(label):]
    return int(tail) if tail.isdigit() else None


def _branch_stack_ids(root: Path, branch: str) -> list:
    """Every `stackId` already spoken for by this row's branch members."""
    board = read_board(root)
    _, row = find_row(board, branch=branch)
    if row is None:
        return []
    return [b.get("stackId") for b in row.get("branches", []) if b.get("stackId")]


def _resolve_label(root: Path, branch: str) -> str:
    """Resolve the workline label for a branch, failing loud if unregistered."""
    board = read_board(root)
    _, row = find_row(board, branch=branch)
    if row is None:
        die(
            f"'{branch}' is not registered on the wave board — run wb-session-start "
            f"(or waveboard.py register) first before stacking."
        )
    return row.get("label") or "?"


def cmd_stack_add(args) -> int:
    root = repo_root()
    branch = args.branch
    label = _resolve_label(root, branch)
    stack = load_stack(branch)
    if not stack:
        stack = {"workline": label, "branch": branch, "items": []}
    stack.setdefault("items", [])
    # One PAST the highest id ever issued, not one past the count. Position-based numbering
    # silently reissues an id the moment anything is renumbered, and a stack item that answers
    # to the same name as something else is worse than no id at all. Branch `stackId`s are
    # allocated out-of-band from the same <label><n> namespace, so the ceiling has to account
    # for them too or the two namespaces collide the moment the stack counter catches up.
    used = {_stack_id_number(it.get("id"), label) for it in stack["items"]}
    used |= {_stack_id_number(sid, label) for sid in _branch_stack_ids(root, branch)}
    n = max({i for i in used if i is not None} | {0}) + 1
    # `confidence` / `gap` seed as None and STAY None until an analysis fills them in at "go".
    # None means never analysed — it is not a synonym for zero, and it must never be guessed at:
    # the whole point of the gate is that an unmeasured item is visibly unmeasured.
    item = {
        "id": f"{label}{n}",
        "text": args.text,
        "type": args.type,
        "state": "stacked",
        "confidence": None,
        "gap": None,
        "link": None,
        "ts": datetime.now(timezone.utc).isoformat(),
    }
    stack["items"].append(item)
    save_stack(stack)
    print(json.dumps(item, indent=2, ensure_ascii=False))
    return 0


def cmd_stack_list(args) -> int:
    stack = load_stack(args.branch)
    if not stack:
        print(json.dumps({"workline": None, "branch": args.branch, "items": []}))
        return 0
    print(json.dumps(stack, indent=2, ensure_ascii=False))
    return 0


def cmd_stack_set(args) -> int:
    stack = load_stack(args.branch)
    if not stack:
        die(f"no local stack for '{args.branch}'")
    item = next((i for i in stack.get("items", []) if i.get("id") == args.id), None)
    if item is None:
        die(f"no stack item with id '{args.id}' on '{args.branch}'")
    if args.state is None and args.confidence is None and args.gap is None:
        die("stack-set needs at least one of --state / --confidence / --gap")
    if args.state is not None:
        _check_stack_state(args.state)
        item["state"] = args.state
    if args.confidence is not None:
        # "" / "none" resets to never-analysed. Load-bearing: reworking an item's text invalidates
        # its old score, and a score that can be set but never unset would outlive the analysis
        # that earned it — a stale 95% is exactly the lie the gate exists to prevent.
        if args.confidence.strip().lower() in ("", "none"):
            item["confidence"] = None
        else:
            try:
                score = int(args.confidence)
            except ValueError:
                die(f"--confidence must be 0-100 or none, got {args.confidence!r}")
            # Fail loud on a nonsense score rather than silently storing it — a bogus confidence
            # would clear the 95% gate on a lie.
            if not 0 <= score <= 100:
                die(f"--confidence must be 0-100, got {score}")
            item["confidence"] = score
    if args.gap is not None:
        # Empty string clears the gap (an item that reached 95% has nothing outstanding).
        item["gap"] = args.gap or None
    save_stack(stack)
    print(json.dumps(item, indent=2, ensure_ascii=False))
    return 0


# --- argparse wiring --------------------------------------------------------


def build_parser() -> argparse.ArgumentParser:
    p = argparse.ArgumentParser(
        prog="waveboard.py",
        description="Mutate the integration wave board (the workline registry).",
    )
    p.add_argument(
        "--dry-run",
        action="store_true",
        help="do everything except commit/push; print the resulting board JSON",
    )
    sub = p.add_subparsers(dest="cmd", required=True)

    sp = sub.add_parser("read", help="print the canonical board JSON (origin/main)")
    sp.set_defaults(func=cmd_read)

    sp = sub.add_parser("status", help="registration status of a branch/worktree")
    sp.add_argument("--worktree", required=True)
    sp.add_argument("--branch", required=True)
    sp.set_defaults(func=cmd_status)

    sp = sub.add_parser("next-label", help="next free workline letter for a wave/lane")
    sp.add_argument("--target", required=True)
    sp.set_defaults(func=cmd_next_label)

    sp = sub.add_parser(
        "wave-create", help="open an integration wave (its integ/* branch must be pushed)"
    )
    sp.add_argument("--id", required=True, help="wave id, e.g. post-2217-wave")
    sp.add_argument(
        "--integration-branch",
        dest="integration_branch",
        default=None,
        help="the integ/* branch (default: integ/<id>)",
    )
    sp.add_argument(
        "--status", default="In progress", help="waveStatus free text (default: In progress)"
    )
    sp.add_argument(
        "--staging-base",
        dest="staging_base",
        default=None,
        help="default: merge-base(origin/staging, origin/<integration branch>) short sha",
    )
    sp.add_argument(
        "--skip-branch-check",
        dest="skip_branch_check",
        action="store_true",
        help="open the wave without proving its branch is on origin",
    )
    sp.set_defaults(func=cmd_wave_create)

    sp = sub.add_parser("register", help="idempotently register a branch as a workline")
    sp.add_argument("--branch", required=True)
    sp.add_argument("--base", default=None)
    sp.add_argument("--merge-target", dest="merge_target", default=None)
    sp.add_argument("--target", required=True, help="wave/lane id (or staging/main)")
    sp.add_argument("--label", default=None)
    sp.add_argument("--worktree", default=None)
    sp.set_defaults(func=cmd_register)

    sp = sub.add_parser("update-row", help="mutate present fields on a workline row")
    sp.add_argument("--branch", default=None)
    sp.add_argument("--label", default=None)
    sp.add_argument("--status", default=None)
    sp.add_argument("--notes", default=None, help="row-level notes (free text)")
    sp.add_argument("--pr", type=int, default=None)
    sp.add_argument("--build", default=None)
    sp.add_argument("--merge-target", dest="merge_target", default=None)
    sp.add_argument("--handover", default=None)
    sp.add_argument("--stack-count", dest="stack_count", type=int, default=None)
    sp.add_argument("--stack-building", dest="stack_building", type=int, default=None)
    sp.add_argument("--test", default=None, help='"ID:STATUS[:notes]"')
    sp.add_argument(
        "--test-text",
        default=None,
        help='"ID:<text>" — the test\'s wording (the gate\'s acceptance statement). '
        "Creates the test as Pending if it does not exist yet.",
    )
    sp.add_argument(
        "--test-remove", default=None, help="remove a test by ID (for a mis-authored row)"
    )
    sp.add_argument("--worktree", default=None)
    sp.set_defaults(func=cmd_update_row)

    sp = sub.add_parser("branch-add", help="record a spawned branch on a row")
    sp.add_argument("--branch", default=None, help="any member branch of the target row")
    sp.add_argument("--label", default=None, help="or address the row by label")
    sp.add_argument("--spawn", required=True, help="the branch to record")
    sp.add_argument("--role", default="spawn", choices=list(MEMBER_ROLES))
    sp.add_argument("--merge-target", dest="merge_target", default=None)
    sp.add_argument("--stack-id", dest="stack_id", default=None)
    sp.set_defaults(func=cmd_branch_add)

    sp = sub.add_parser("branch-set", help="change a member's role or status")
    sp.add_argument("--spawn", required=True, help="the member branch to change")
    sp.add_argument("--role", default=None, choices=list(MEMBER_ROLES))
    sp.add_argument("--status", default=None, choices=list(MEMBER_STATUSES))
    sp.set_defaults(func=cmd_branch_set)

    sp = sub.add_parser("branches", help="list a row's members with live merge state")
    sp.add_argument("--branch", default=None)
    sp.add_argument("--label", default=None)
    sp.set_defaults(func=cmd_branches)

    sp = sub.add_parser(
        "close-check",
        help="members blocking a close (exit 0 = clear; nonzero = do not proceed)",
    )
    sp.add_argument("--branch", default=None)
    sp.add_argument("--label", default=None)
    sp.set_defaults(func=cmd_close_check)

    sp = sub.add_parser("prune", help="drop merged/dead standing-lane rows")
    sp.set_defaults(func=cmd_prune)

    sp = sub.add_parser("reconcile", help="map unowned branches to their parent row")
    sp.add_argument(
        "--adopt",
        action="store_true",
        help="apply the proposals (one board write). Without it, prints only.",
    )
    sp.set_defaults(func=cmd_reconcile)

    sp = sub.add_parser("sweep", help="classify every worktree for cleanup (read-only)")
    sp.add_argument(
        "--self",
        dest="self",
        default=None,
        help="path of the running session's worktree (never a candidate)",
    )
    sp.add_argument(
        "--stale-days",
        dest="stale_days",
        type=int,
        default=14,
        help="a fully-pushed worktree untouched longer than this is a stale candidate",
    )
    sp.set_defaults(func=cmd_sweep)

    sp = sub.add_parser("handover-store", help="store a handoff doc + mark row Handover")
    sp.add_argument("--branch", required=True)
    sp.add_argument("--from", dest="from_path", required=True)
    sp.set_defaults(func=cmd_handover_store)

    sp = sub.add_parser("handover-get", help="print stored handover path + row status")
    sp.add_argument("--branch", required=True)
    sp.set_defaults(func=cmd_handover_get)

    sp = sub.add_parser("stack-add", help="add a local stack item (no git write)")
    sp.add_argument("--branch", required=True)
    sp.add_argument("--text", required=True)
    sp.add_argument("--type", required=True)
    sp.set_defaults(func=cmd_stack_add)

    sp = sub.add_parser("stack-list", help="print the local stack (no git write)")
    sp.add_argument("--branch", required=True)
    sp.set_defaults(func=cmd_stack_list)

    sp = sub.add_parser(
        "stack-set", help="set a local stack item's state / confidence / gap (no git write)"
    )
    sp.add_argument("--branch", required=True)
    sp.add_argument("--id", required=True)
    sp.add_argument(
        "--state",
        help="one of: " + " | ".join(STACK_STATES) + " (built = code landed; verified = test passed)",
    )
    sp.add_argument(
        "--confidence",
        help="0-100: certainty of HOW TO ADDRESS the item. Pass none/\"\" to reset to "
        "never-analysed. Absent leaves it untouched.",
    )
    sp.add_argument(
        "--gap",
        help='what is short of 95%%, e.g. "intent: hidden Click - 0 or count?" / '
        '"empirical: needs device trace". Pass "" to clear.',
    )
    sp.set_defaults(func=cmd_stack_set)

    return p


def main(argv: list[str]) -> int:
    parser = build_parser()
    args = parser.parse_args(argv)
    try:
        return args.func(args)
    except WaveboardError as exc:
        print(f"waveboard: {exc}", file=sys.stderr)
        return 2


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
