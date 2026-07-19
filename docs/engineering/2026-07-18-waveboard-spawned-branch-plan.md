# Wave board spawned-branch management — implementation plan

> **For agentic workers:** REQUIRED SUB-SKILL: use `superpowers:subagent-driven-development`
> (recommended) or `superpowers:executing-plans` to implement this plan
> task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** make a workline's spawned branches first-class members of its wave
board row, so they are visible, addressable, and impossible to lose at merge or
close.

**Architecture:** each row keeps `featureBranch` as its head and gains an
additive `branches[]` list. Row lookup matches any member. Close becomes a
fail-closed gate. A `reconcile` command adopts already-orphaned branches. The
logic is written as **pure functions over plain dicts with git facts injected**,
so it is unit-testable without a repo — the helper's existing code mixes git I/O
into every function, which is why none of it is tested today.

**Tech stack:** Python 3 stdlib only (`argparse`, `json`, `subprocess`,
`pathlib`), `unittest` for tests, JSON board, generated HTML viewer, Markdown
skills.

**Spec:** [2026-07-18-waveboard-spawned-branch-management.md](2026-07-18-waveboard-spawned-branch-management.md)

## Global Constraints

- **`scripts/waveboard.py` must stay a single, stdlib-only file.** Every skill
  invokes it as `python3 <(git show origin/main:scripts/waveboard.py)` — a
  process substitution with no importable siblings. A local `import` of a helper
  module breaks every wb-\* skill in every session instantly. Never split it.
- **`main` is production for this tool.** Every live session runs the copy on
  `origin/main`. Any commit that lands there must leave the helper fully working
  and backward-compatible. Develop on a branch; land only with the suite green.
- **Additive schema only.** A row without `branches[]` reads as a single implicit
  head. Nothing rewrites the 39 live rows.
- **The helper is the board's only writer.** Never hand-edit
  `docs/engineering/integration-wave-board.json`.
- **Board writes are serial.** Concurrent `update-row` clobbers silently and
  exits 0. Batch adoption applies as one mutation, never a loop of writes.
- **Nothing merges on a close instruction.** The gate blocks; it never merges.
- **No emojis** in code, docs, or commit messages.
- **Real board data includes `featureBranch: null`** (row S). Every function that
  reads a branch name must tolerate `None`.
- **Git verdicts are tri-state.** `is_ancestor` returns `True`, `False`, or
  `None` (unknown ref). `None` must never be treated as `False` — unknown fails
  closed.

## Table of contents

1. [File structure](#file-structure)
2. [Task 1: Reconcile the duplicated skills](#task-1-reconcile-the-duplicated-skills)
3. [Task 2: Test harness and `row_members`](#task-2-test-harness-and-row_members)
4. [Task 3: `find_row` matches any member](#task-3-find_row-matches-any-member)
5. [Task 4: `branch-add` and `branch-set`](#task-4-branch-add-and-branch-set)
6. [Task 5: Live merge state and the `branches` command](#task-5-live-merge-state-and-the-branches-command)
7. [Task 6: The close gate](#task-6-the-close-gate)
8. [Task 7: Drift detection in `status`](#task-7-drift-detection-in-status)
9. [Task 8: `reconcile`](#task-8-reconcile)
10. [Task 9: The viewer renders members](#task-9-the-viewer-renders-members)
11. [Task 10: The skills](#task-10-the-skills)
12. [Landing to main](#landing-to-main)

## File structure

| File | Responsibility |
| --- | --- |
| `scripts/waveboard.py` (modify) | All helper logic. Stays one stdlib-only file. New pure functions go in a clearly marked section above the `cmd_*` functions. |
| `scripts/tests/test_waveboard.py` (create) | The first Python test suite in the repo. Loads the helper by path via `importlib`, tests pure functions against in-memory dicts. No git, no network, no board writes. |
| `docs/engineering/wave-board-viewer.html` (modify) | Renders members beneath their row. Hand-maintained JS/CSS; `build-wave-board.py` only swaps the embedded JSON payload, so no Python change is needed. |
| `.claude/skills/wb-session-*/SKILL.md` (modify) | The session skills. Already in the repo but duplicated in `~/.claude`; reconciled in Task 1, edited in Task 10. |
| `.claude/skills/{myclick-ci,wb-worktree-sweep}/SKILL.md` (modify) | The two downstream skills that also retire rows or remove worktrees. |

**Working branch:** `chore/waveboard-spawned-branches`, cut off `main` (this is
tooling that lives on `main`, not app code that flows through staging).

```bash
git fetch origin main
git worktree add -b chore/waveboard-spawned-branches \
  /Users/chm/dev/myclick-waveboard-spawned origin/main
```

**Running the tests:**

```bash
python3 -m unittest discover -s scripts/tests -t . -v
```

**Testing the helper by hand during development** — invoke your branch copy
directly. Do **not** use the `git show origin/main:` idiom, which would run the
old version from main:

```bash
python3 scripts/waveboard.py branches --branch feat/live-photo-output
```

---

### Task 1: Reconcile the duplicated skills

The `wb-session-*` skills exist **twice**: in the repo at `.claude/skills/` (on
`main`, alongside `myclick-ci`, `myclick-diagram`, `myclick-workbench`,
`manage-issues*` and `wb-worktree-sweep`) **and** at `~/.claude/skills/` as plain
directories. Three of the six have already drifted apart, and in every case the
user copy is the newer one. Measured 2026-07-18:

| Skill | repo (`main`) | `~/.claude` | Verdict |
| --- | --- | --- | --- |
| `wb-session-start` | 144 lines | 172 lines | drifted, user ahead |
| `wb-session-update` | 60 | 60 | in sync |
| `wb-session-stack` | 282 | 282 | in sync |
| `wb-session-handover` | 60 | 99 | drifted, user ahead |
| `wb-session-close` | 64 | 64 | in sync |
| `wb-session-continue` | 77 | 86 | drifted, user ahead |

The user copies carry rules the repo copies never received: the
"Workspace = workline" hard rule, the new-worktree isolation hard rule, and the
`move_agent_to_root` guidance. Every later task edits these files, so the
duplicate is collapsed to one copy first — otherwise an edit lands on whichever
copy the agent happened to open, and the drift widens.

> **DECIDED (Carl, 2026-07-18): keep `EnterWorktree`.** The newer user copy of
> `wb-session-continue` replaces `EnterWorktree` with `move_agent_to_root` (the
> cursor-app-control MCP). Take the user copy's **rules** — the
> "Workspace = workline" hard rule and the isolation rules — but keep the repo
> copy's `EnterWorktree` call and its surrounding wording. `EnterWorktree` is
> available in every harness; `move_agent_to_root` is Cursor-specific and absent
> from some sessions, so a skill that calls it fails there outright.
>
> Concretely, in `wb-session-continue`, keep:
>
> ```markdown
> Use the **EnterWorktree** tool with that path. If the path is **gone**, offer to
> recreate the worktree from the branch:
> ```
>
> and do **not** take the user copy's replacement of that sentence. The same
> applies anywhere else `move_agent_to_root` appears in the three drifted
> skills: keep the rule, restate the action as `EnterWorktree`. Where the user
> copy pairs the move with a `rename_chat`, keep the rename instruction as prose
> ("rename the chat to `<worktree-folder> - <branch>`") rather than as a named
> MCP call.

**Files:**
- Modify: `.claude/skills/wb-session-{start,handover,continue}/SKILL.md`
- Modify: `~/.claude/skills/wb-session-*` (replaced by symlinks)

- [ ] **Step 1: Confirm the drift is still exactly as measured**

```bash
cd /Users/chm/dev/myclick-waveboard-spawned
for s in start update stack handover close continue; do
  if diff -q ".claude/skills/wb-session-$s/SKILL.md" \
             "$HOME/.claude/skills/wb-session-$s/SKILL.md" >/dev/null; then
    echo "  wb-session-$s  in sync"
  else
    echo "  wb-session-$s  DRIFTED"
  fi
done
```

Expected: `start`, `handover`, `continue` drifted; the other three in sync. **If
a different set is drifted**, re-diff before copying — someone has edited one of
the copies since this plan was written, and blind copying would lose that edit.

- [ ] **Step 2: Take the newer user copy for the three drifted skills**

Apply the decision recorded above: take the user copy, then restore `EnterWorktree` wherever it names `move_agent_to_root`.

```bash
for s in start handover continue; do
  cp "$HOME/.claude/skills/wb-session-$s/SKILL.md" \
     ".claude/skills/wb-session-$s/SKILL.md"
done
git diff --stat .claude/skills/
```

Expected: three files changed, all additions-heavy.

- [ ] **Step 3: Commit the reconciliation on its own**

A separate commit keeps this drift-repair readable rather than tangled with the
spawned-branch edits in Task 10.

```bash
git add .claude/skills/
git commit -m "chore(skills): reconcile wb-session-* against the ~/.claude copies

The skills existed twice — in the repo and in ~/.claude as plain directories —
and start, handover and continue had drifted, with the user copies carrying
the Workspace = workline and worktree-isolation rules the repo copies never
received. Repo now matches; the duplicates become symlinks."
```

- [ ] **Step 4: Land Task 1 to main before symlinking**

The symlinks will point at the primary checkout, so the files must be on `main`
for them to resolve.

```bash
git push origin HEAD:main
```

- [ ] **Step 5: Replace the user copies with symlinks**

```bash
for s in start update stack handover close continue; do
  rm -rf "$HOME/.claude/skills/wb-session-$s"
  ln -s "/Users/chm/dev/myClick/.claude/skills/wb-session-$s" \
        "$HOME/.claude/skills/wb-session-$s"
done
ls -la "$HOME/.claude/skills/" | grep wb-session
```

Expected: six symlink lines pointing into `/Users/chm/dev/myClick`.

- [ ] **Step 6: Verify the symlinks resolve**

```bash
head -3 "$HOME/.claude/skills/wb-session-close/SKILL.md"
```

Expected: the skill's YAML front matter. **If this errors**, the primary
checkout is on a branch that predates the skills — check out `main` there, or
restore the copies from git before continuing.

- [ ] **Step 7: Do the same for `myclick-ci`**

It is duplicated too, though currently in sync — so it is a straight symlink
with no reconciliation needed.

```bash
diff -q ".claude/skills/myclick-ci/SKILL.md" \
        "$HOME/.claude/skills/myclick-ci/SKILL.md" && \
  rm -rf "$HOME/.claude/skills/myclick-ci" && \
  ln -s "/Users/chm/dev/myClick/.claude/skills/myclick-ci" \
        "$HOME/.claude/skills/myclick-ci"
```

Expected: no diff output, then the symlink is created. **If `diff` reports a
difference**, stop and reconcile it the way Steps 1-3 handled the others.

---

### Task 2: Test harness and `row_members`

**Files:**
- Create: `scripts/tests/test_waveboard.py`
- Modify: `scripts/waveboard.py`

**Interfaces:**
- Produces: `MEMBER_ROLES`, `MEMBER_STATUSES`, `row_members(row, wave=None) -> list[dict]`

- [ ] **Step 1: Write the failing test**

Create `scripts/tests/test_waveboard.py`:

```python
"""Unit tests for scripts/waveboard.py.

The helper is a single stdlib-only file invoked as
`python3 <(git show origin/main:scripts/waveboard.py)`, so it cannot import a
sibling module and cannot be imported as a package. It is loaded here by path.

Everything tested here is a PURE function over plain dicts with git facts
injected. Nothing in this file touches git, the network, or the real board.
"""

import importlib.util
import unittest
from pathlib import Path

HELPER = Path(__file__).resolve().parents[1] / "waveboard.py"
_spec = importlib.util.spec_from_file_location("waveboard", HELPER)
wb = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(wb)


class RowMembersTest(unittest.TestCase):
    def test_legacy_row_synthesises_an_implicit_head(self):
        row = {
            "label": "A",
            "featureBranch": "feat/thing",
            "mergeTarget": "integ/wave",
        }
        self.assertEqual(
            wb.row_members(row),
            [
                {
                    "branch": "feat/thing",
                    "role": "head",
                    "mergeTarget": "integ/wave",
                    "status": "open",
                }
            ],
        )

    def test_legacy_row_falls_back_to_the_wave_integration_branch(self):
        row = {"label": "A", "featureBranch": "feat/thing"}
        wave = {"id": "w", "integrationBranch": "integ/wave"}
        self.assertEqual(wb.row_members(row, wave)[0]["mergeTarget"], "integ/wave")

    def test_stored_members_are_returned_as_they_are(self):
        members = [
            {"branch": "feat/head", "role": "head",
             "mergeTarget": "integ/wave", "status": "open"},
            {"branch": "feat/child", "role": "spawn",
             "mergeTarget": "feat/head", "status": "open"},
        ]
        row = {"label": "A", "featureBranch": "feat/head", "branches": members}
        self.assertEqual(wb.row_members(row), members)

    def test_a_row_with_no_branch_at_all_has_no_members(self):
        # Row S on the live board really does carry featureBranch: null.
        self.assertEqual(wb.row_members({"label": "S", "featureBranch": None}), [])


if __name__ == "__main__":
    unittest.main()
```

- [ ] **Step 2: Run it to verify it fails**

```bash
python3 -m unittest discover -s scripts/tests -t . -v
```

Expected: FAIL — `AttributeError: module 'waveboard' has no attribute 'row_members'`.

- [ ] **Step 3: Implement `row_members`**

In `scripts/waveboard.py`, immediately after the `find_wave_by_id` /
`is_lane` helpers (around line 300), add a clearly marked section:

```python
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
```

- [ ] **Step 4: Run the tests to verify they pass**

```bash
python3 -m unittest discover -s scripts/tests -t . -v
```

Expected: PASS, 4 tests.

- [ ] **Step 5: Commit**

```bash
git add scripts/tests/test_waveboard.py scripts/waveboard.py
git commit -m "test(waveboard): add the first Python suite; introduce row_members

The helper had no tests because every function mixes git I/O into its logic.
row_members is the first pure one: it materialises a legacy row's implicit
head so the branches[] change stays additive and nothing rewrites the 39
live rows."
```

---

### Task 3: `find_row` matches any member

The single highest-leverage change. Today a session standing on a spawned branch
gets `no row found for '<branch>' — register it first` from every `update-row`,
which is exactly how rows T and U came to point at branches their worktrees had
left.

**Files:**
- Modify: `scripts/waveboard.py:280-288` (`find_row`)
- Test: `scripts/tests/test_waveboard.py`

**Interfaces:**
- Consumes: `row_members` (Task 2)
- Produces: `find_row(board, *, branch=None, label=None) -> tuple[dict|None, dict|None]` (unchanged signature)

- [ ] **Step 1: Write the failing test**

Append to `scripts/tests/test_waveboard.py`:

```python
def _board(rows):
    return {
        "meta": {},
        "waves": [{"id": "w", "integrationBranch": "integ/wave", "rows": rows}],
    }


class FindRowTest(unittest.TestCase):
    def setUp(self):
        self.spawned = {
            "label": "U",
            "featureBranch": "feat/head",
            "branches": [
                {"branch": "feat/head", "role": "head",
                 "mergeTarget": "integ/wave", "status": "open"},
                {"branch": "feat/child", "role": "spawn",
                 "mergeTarget": "feat/head", "status": "open"},
            ],
        }
        self.legacy = {"label": "A", "featureBranch": "feat/legacy"}
        self.board = _board([self.spawned, self.legacy])

    def test_a_spawned_branch_finds_its_row(self):
        _, row = wb.find_row(self.board, branch="feat/child")
        self.assertIsNotNone(row)
        self.assertEqual(row["label"], "U")

    def test_the_head_still_finds_its_row(self):
        _, row = wb.find_row(self.board, branch="feat/head")
        self.assertEqual(row["label"], "U")

    def test_a_legacy_row_is_still_found_by_its_feature_branch(self):
        _, row = wb.find_row(self.board, branch="feat/legacy")
        self.assertEqual(row["label"], "A")

    def test_lookup_by_label_is_unchanged(self):
        _, row = wb.find_row(self.board, label="A")
        self.assertEqual(row["label"], "A")

    def test_an_unknown_branch_finds_nothing(self):
        wave, row = wb.find_row(self.board, branch="feat/nope")
        self.assertIsNone(wave)
        self.assertIsNone(row)

    def test_the_wave_is_returned_alongside_the_row(self):
        wave, _ = wb.find_row(self.board, branch="feat/child")
        self.assertEqual(wave["id"], "w")
```

- [ ] **Step 2: Run to verify it fails**

```bash
python3 -m unittest discover -s scripts/tests -t . -v
```

Expected: FAIL on `test_a_spawned_branch_finds_its_row` — returns `None`.

- [ ] **Step 3: Implement**

Replace `find_row` in `scripts/waveboard.py`:

```python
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
```

- [ ] **Step 4: Run to verify pass**

```bash
python3 -m unittest discover -s scripts/tests -t . -v
```

Expected: PASS, 10 tests.

- [ ] **Step 5: Commit**

```bash
git add scripts/waveboard.py scripts/tests/test_waveboard.py
git commit -m "fix(waveboard): find_row matches any member branch, not just the head

A session that moved onto a spawned branch fell off its own row: update-row
died with 'no row found', so the row silently stopped tracking reality. This
is how rows T and U came to name branches their worktrees had left."
```

---

### Task 4: `branch-add` and `branch-set`

**Files:**
- Modify: `scripts/waveboard.py`
- Test: `scripts/tests/test_waveboard.py`

**Interfaces:**
- Consumes: `row_members`, `MEMBER_ROLES`, `MEMBER_STATUSES` (Task 2)
- Produces:
  - `add_member(row, wave, *, branch, role="spawn", merge_target=None, stack_id=None) -> dict`
  - `set_member(row, wave, *, branch, role=None, status=None) -> dict`
  - CLI: `branch-add`, `branch-set`

- [ ] **Step 1: Write the failing test**

Append to `scripts/tests/test_waveboard.py`:

```python
class AddMemberTest(unittest.TestCase):
    def setUp(self):
        self.wave = {"id": "w", "integrationBranch": "integ/wave"}
        self.row = {"label": "U", "featureBranch": "feat/head",
                    "mergeTarget": "integ/wave"}

    def test_a_spawn_defaults_to_merging_into_the_head(self):
        wb.add_member(self.row, self.wave, branch="feat/child")
        child = self.row["branches"][1]
        self.assertEqual(child["branch"], "feat/child")
        self.assertEqual(child["role"], "spawn")
        self.assertEqual(child["mergeTarget"], "feat/head")
        self.assertEqual(child["status"], "open")

    def test_adding_a_member_materialises_the_implicit_head(self):
        wb.add_member(self.row, self.wave, branch="feat/child")
        self.assertEqual(self.row["branches"][0]["branch"], "feat/head")
        self.assertEqual(self.row["branches"][0]["role"], "head")

    def test_a_probe_has_no_merge_target(self):
        wb.add_member(self.row, self.wave, branch="spike/x", role="probe")
        self.assertIsNone(self.row["branches"][1]["mergeTarget"])

    def test_an_explicit_merge_target_wins(self):
        wb.add_member(self.row, self.wave, branch="feat/child",
                      merge_target="integ/wave")
        self.assertEqual(self.row["branches"][1]["mergeTarget"], "integ/wave")

    def test_the_stack_id_is_recorded_when_given(self):
        wb.add_member(self.row, self.wave, branch="feat/child", stack_id="U7")
        self.assertEqual(self.row["branches"][1]["stackId"], "U7")

    def test_re_adding_the_same_branch_updates_rather_than_duplicates(self):
        wb.add_member(self.row, self.wave, branch="feat/child")
        wb.add_member(self.row, self.wave, branch="feat/child", stack_id="U9")
        self.assertEqual(len(self.row["branches"]), 2)
        self.assertEqual(self.row["branches"][1]["stackId"], "U9")

    def test_a_second_head_is_refused(self):
        with self.assertRaises(wb.WaveboardError):
            wb.add_member(self.row, self.wave, branch="feat/other", role="head")

    def test_an_unknown_role_is_refused(self):
        with self.assertRaises(wb.WaveboardError):
            wb.add_member(self.row, self.wave, branch="feat/child", role="banana")


class SetMemberTest(unittest.TestCase):
    def setUp(self):
        self.wave = {"id": "w", "integrationBranch": "integ/wave"}
        self.row = {"label": "U", "featureBranch": "feat/head",
                    "mergeTarget": "integ/wave"}
        wb.add_member(self.row, self.wave, branch="feat/child")

    def test_a_member_can_be_abandoned(self):
        wb.set_member(self.row, self.wave, branch="feat/child", status="abandoned")
        self.assertEqual(self.row["branches"][1]["status"], "abandoned")

    def test_a_member_can_be_reclassified_as_a_probe(self):
        wb.set_member(self.row, self.wave, branch="feat/child", role="probe")
        self.assertEqual(self.row["branches"][1]["role"], "probe")

    def test_an_unknown_branch_is_refused(self):
        with self.assertRaises(wb.WaveboardError):
            wb.set_member(self.row, self.wave, branch="feat/nope", status="merged")

    def test_an_unknown_status_is_refused(self):
        with self.assertRaises(wb.WaveboardError):
            wb.set_member(self.row, self.wave, branch="feat/child", status="fine")

    def test_setting_nothing_is_refused(self):
        with self.assertRaises(wb.WaveboardError):
            wb.set_member(self.row, self.wave, branch="feat/child")
```

- [ ] **Step 2: Run to verify it fails**

Expected: FAIL — `module 'waveboard' has no attribute 'add_member'`.

- [ ] **Step 3: Implement the pure mutators**

Add to the branch-members section of `scripts/waveboard.py`:

```python
def _head_branch(members: list[dict], row: dict) -> str | None:
    for m in members:
        if m.get("role") == "head":
            return m.get("branch")
    return row.get("featureBranch")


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
    default and `merge_target` always wins.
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
        target = merge_target if merge_target is not None else (
            None if role == "probe" else head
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
    """Change a member's role or status. At least one must be given."""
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
        target["role"] = role
    if status is not None:
        target["status"] = status
    row["branches"] = members
    return row
```

- [ ] **Step 4: Run to verify pass**

Expected: PASS, 23 tests.

- [ ] **Step 5: Wire up the CLI**

Add the two command functions next to `cmd_update_row`:

```python
def cmd_branch_add(args) -> int:
    root = repo_root()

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
```

And register them in `build_parser()`, after the `update-row` parser:

```python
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
```

- [ ] **Step 6: Verify the CLI end-to-end without writing to main**

```bash
python3 scripts/waveboard.py --dry-run branch-add \
  --branch feat/live-photo-output --spawn feat/lt-live-photo-layout --stack-id U7
```

Expected: the full board JSON printed, row U carrying a `branches` list with
`feat/live-photo-output` as head and `feat/lt-live-photo-layout` as a spawn
whose `mergeTarget` is `feat/live-photo-output`. Nothing pushed.

- [ ] **Step 7: Commit**

```bash
git add scripts/waveboard.py scripts/tests/test_waveboard.py
git commit -m "feat(waveboard): add branch-add and branch-set

A row can now record the branches spawned from it, each with its own role,
merge target and status. Idempotent on branch; a second head is refused."
```

> **`register` deliberately needs no change.** The spec (§4) says registration
> "writes the head member into `branches[]`". Do **not** implement that — it
> contradicts the lazy-materialisation rule two paragraphs above it in the same
> spec. `row_members` already synthesises the head on read, so writing it
> eagerly would rewrite every newly registered row to store a value that is
> derivable, for no behavioural gain. The head materialises for real the first
> time `add_member` runs, which is the first moment the row genuinely has
> something that cannot be derived. The spec has been corrected to match.

---

### Task 5: Live merge state and the `branches` command

**Files:**
- Modify: `scripts/waveboard.py`
- Test: `scripts/tests/test_waveboard.py`

**Interfaces:**
- Consumes: `row_members` (Task 2)
- Produces: `member_state(member, *, merged) -> str` returning one of
  `"probe" | "abandoned" | "merged" | "unknown" | "open"`; CLI `branches`

- [ ] **Step 1: Write the failing test**

```python
class MemberStateTest(unittest.TestCase):
    def test_a_probe_is_a_probe_whatever_git_says(self):
        m = {"branch": "spike/x", "role": "probe", "status": "open"}
        self.assertEqual(wb.member_state(m, merged=False), "probe")

    def test_an_abandoned_member_reads_abandoned(self):
        m = {"branch": "feat/x", "role": "spawn", "status": "abandoned"}
        self.assertEqual(wb.member_state(m, merged=False), "abandoned")

    def test_git_wins_over_a_stale_stored_status(self):
        # Stored "open", but git says it is merged. Git is authoritative.
        m = {"branch": "feat/x", "role": "spawn", "status": "open"}
        self.assertEqual(wb.member_state(m, merged=True), "merged")

    def test_a_stored_merged_is_not_trusted_over_git(self):
        m = {"branch": "feat/x", "role": "spawn", "status": "merged"}
        self.assertEqual(wb.member_state(m, merged=False), "open")

    def test_an_unknown_ref_is_unknown_not_open(self):
        # is_ancestor returns None for a ref git cannot resolve. Treating that
        # as False would silently claim an unmerged verdict we never proved.
        m = {"branch": "feat/x", "role": "spawn", "status": "open"}
        self.assertEqual(wb.member_state(m, merged=None), "unknown")

    def test_an_open_member_is_open(self):
        m = {"branch": "feat/x", "role": "spawn", "status": "open"}
        self.assertEqual(wb.member_state(m, merged=False), "open")
```

- [ ] **Step 2: Run to verify it fails**

Expected: FAIL — no attribute `member_state`.

- [ ] **Step 3: Implement**

```python
def member_state(member: dict, *, merged: bool | None) -> str:
    """Classify a member for gating. `merged` is git's verdict: True/False/None.

    Precedence matters. A probe is a probe regardless of git — that is the point
    of the role. `abandoned` is intent git cannot know, so it is read from the
    stored status. Everything else defers to git, including a stored "merged"
    that git does not confirm: a stale status must never let an unmerged branch
    slip through the close gate.
    """
    if member.get("role") == "probe":
        return "probe"
    if member.get("status") == "abandoned":
        return "abandoned"
    if merged is True:
        return "merged"
    if merged is None:
        return "unknown"
    return "open"
```

- [ ] **Step 4: Run to verify pass**

Expected: PASS, 29 tests.

- [ ] **Step 5: Add the `branches` command**

```python
def _member_states(row: dict, wave: dict | None, root: Path) -> list[dict]:
    """Members annotated with git's live merge verdict."""
    out = []
    for member in row_members(row, wave):
        branch = member.get("branch")
        target = member.get("mergeTarget")
        merged = None
        if branch and target:
            git(["fetch", "origin", branch], cwd=root, check=False)
            git(["fetch", "origin", target], cwd=root, check=False)
            if ref_exists(f"origin/{branch}", root=root):
                merged = is_ancestor(
                    f"origin/{branch}", f"origin/{target}", root=root
                )
            elif ref_exists(branch, root=root):
                # Never pushed. Judge the LOCAL ref against the remote target
                # rather than calling it merged: a spawn that exists only on
                # this machine is the most losable branch there is, and the old
                # head-only code read "no origin ref" as landed.
                merged = is_ancestor(branch, f"origin/{target}", root=root)
            else:
                # Nowhere at all. Unknown, not merged — member_state maps this
                # to "unknown", which blocks. Fail-closed: a branch we cannot
                # find is not a branch we can prove was merged.
                merged = None
        out.append({**member, "state": member_state(member, merged=merged)})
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
```

Register it:

```python
    sp = sub.add_parser("branches", help="list a row's members with live merge state")
    sp.add_argument("--branch", default=None)
    sp.add_argument("--label", default=None)
    sp.set_defaults(func=cmd_branches)
```

- [ ] **Step 6: Verify against the real repo**

```bash
python3 scripts/waveboard.py branches --label AF
```

Expected: workline AF's head listed with a real `state`. Read-only; nothing written.

- [ ] **Step 7: Commit**

```bash
git add scripts/waveboard.py scripts/tests/test_waveboard.py
git commit -m "feat(waveboard): live member merge state and the branches command

Git is authoritative for merged; the stored status is authoritative only for
abandoned. An unresolvable ref reads 'unknown', never 'open' — an unproven
verdict must not read as a proven one."
```

---

### Task 6: The close gate

**Files:**
- Modify: `scripts/waveboard.py` (`_prune_lane_rows`, new `cmd_close_check`)
- Test: `scripts/tests/test_waveboard.py`

**Interfaces:**
- Consumes: `row_members` (Task 2), `member_state` (Task 5)
- Produces: `unresolved_members(row, wave, states) -> list[dict]`; CLI `close-check`

- [ ] **Step 1: Write the failing test**

```python
class UnresolvedMembersTest(unittest.TestCase):
    def setUp(self):
        self.wave = {"id": "w", "integrationBranch": "integ/wave"}
        self.row = {
            "label": "U",
            "featureBranch": "feat/head",
            "branches": [
                {"branch": "feat/head", "role": "head",
                 "mergeTarget": "integ/wave", "status": "open"},
                {"branch": "feat/child", "role": "spawn",
                 "mergeTarget": "feat/head", "status": "open"},
                {"branch": "spike/x", "role": "probe",
                 "mergeTarget": None, "status": "open"},
            ],
        }

    def test_an_open_spawn_blocks_the_close(self):
        states = {"feat/head": "merged", "feat/child": "open", "spike/x": "probe"}
        blocked = wb.unresolved_members(self.row, self.wave, states)
        self.assertEqual([m["branch"] for m in blocked], ["feat/child"])

    def test_a_probe_never_blocks(self):
        states = {"feat/head": "merged", "feat/child": "merged", "spike/x": "probe"}
        self.assertEqual(wb.unresolved_members(self.row, self.wave, states), [])

    def test_an_abandoned_member_never_blocks(self):
        states = {"feat/head": "merged", "feat/child": "abandoned", "spike/x": "probe"}
        self.assertEqual(wb.unresolved_members(self.row, self.wave, states), [])

    def test_an_unknown_state_blocks(self):
        # Fail-closed: a verdict we could not prove must not retire the row.
        states = {"feat/head": "merged", "feat/child": "unknown", "spike/x": "probe"}
        blocked = wb.unresolved_members(self.row, self.wave, states)
        self.assertEqual([m["branch"] for m in blocked], ["feat/child"])

    def test_a_missing_state_blocks(self):
        blocked = wb.unresolved_members(self.row, self.wave, {})
        self.assertEqual(
            [m["branch"] for m in blocked], ["feat/head", "feat/child"]
        )

    def test_the_blocking_member_carries_its_state(self):
        states = {"feat/head": "merged", "feat/child": "open", "spike/x": "probe"}
        blocked = wb.unresolved_members(self.row, self.wave, states)
        self.assertEqual(blocked[0]["state"], "open")

    def test_a_fully_merged_row_is_clear(self):
        states = {"feat/head": "merged", "feat/child": "merged", "spike/x": "probe"}
        self.assertEqual(wb.unresolved_members(self.row, self.wave, states), [])
```

- [ ] **Step 2: Run to verify it fails**

Expected: FAIL — no attribute `unresolved_members`.

- [ ] **Step 3: Implement**

```python
RESOLVED_STATES = ("merged", "abandoned", "probe")


def unresolved_members(row: dict, wave: dict | None, states: dict) -> list[dict]:
    """Members that block a close: not merged, not abandoned, not a probe.

    Fail-closed. A member with no state, or one git could not resolve, blocks —
    retiring a row on an unproven verdict is the exact failure this gate exists
    to stop, because the row is the only pointer to its spawned branches.
    """
    blocked = []
    for member in row_members(row, wave):
        state = states.get(member.get("branch")) or "unknown"
        if state in RESOLVED_STATES:
            continue
        blocked.append({**member, "state": state})
    return blocked
```

- [ ] **Step 4: Run to verify pass**

Expected: PASS, 36 tests.

- [ ] **Step 5: Add `close-check` and make `prune` all-members**

```python
def cmd_close_check(args) -> int:
    root = repo_root()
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
```

Register it:

```python
    sp = sub.add_parser(
        "close-check", help="members blocking a close (exit 1 if any)"
    )
    sp.add_argument("--branch", default=None)
    sp.add_argument("--label", default=None)
    sp.set_defaults(func=cmd_close_check)
```

Then in `_prune_lane_rows`, replace the head-only merge test. The existing body
computes `branch`/`merge_target` from the row and tests that one pair; change it
to test every member. Inside the `for row in wave.get("rows", []) or []:` loop,
replace the block from `branch = row.get("featureBranch")` through the
`if anc is True:` clause with:

```python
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
            if not blocked and states:
                drop = True
                reason = "all members merged or dispositioned"
```

Leave the worktree-gone branch of the logic exactly as it is, but gate it on the
same check so a live spawn survives a removed worktree:

```python
            if not drop and worktree and not Path(worktree).exists():
                if blocked:
                    reason = (
                        f"worktree gone but {len(blocked)} member(s) unresolved — kept"
                    )
                else:
                    drop, reason = True, "worktree gone"
```

- [ ] **Step 6: Verify against the real repo**

```bash
python3 scripts/waveboard.py close-check --label AF; echo "exit=$?"
python3 scripts/waveboard.py --dry-run prune | head -40
```

Expected: `close-check` prints a members list and exits 0 or 1 honestly. The
dry-run prune prints a board and pushes nothing.

- [ ] **Step 7: Commit**

```bash
git add scripts/waveboard.py scripts/tests/test_waveboard.py
git commit -m "feat(waveboard): close-check gate; prune requires every member resolved

A row whose head merged while a spawn is still open used to prune away, taking
the only record of that spawn with it. Now every member must be merged,
abandoned or a probe. Unknown blocks — fail-closed."
```

---

### Task 7: Drift detection in `status`

**Files:**
- Modify: `scripts/waveboard.py` (`cmd_status`)
- Test: `scripts/tests/test_waveboard.py`

**Interfaces:**
- Consumes: `find_row` (Task 3), `row_members` (Task 2)
- Produces: `drift_verdict(board, branch, *, descends_from) -> dict` with keys
  `drift`, `parent`, `label`

- [ ] **Step 1: Write the failing test**

```python
class DriftVerdictTest(unittest.TestCase):
    def setUp(self):
        self.board = _board([
            {"label": "U", "featureBranch": "feat/head",
             "branches": [
                 {"branch": "feat/head", "role": "head",
                  "mergeTarget": "integ/wave", "status": "open"},
             ]},
        ])

    def test_a_recorded_branch_is_not_drift(self):
        v = wb.drift_verdict(
            self.board, "feat/head", descends_from=lambda a, b: True
        )
        self.assertFalse(v["drift"])

    def test_an_unrecorded_descendant_is_drift(self):
        v = wb.drift_verdict(
            self.board, "feat/child",
            descends_from=lambda parent, child: parent == "feat/head",
        )
        self.assertTrue(v["drift"])
        self.assertEqual(v["parent"], "feat/head")
        self.assertEqual(v["label"], "U")

    def test_an_unrelated_branch_is_not_drift(self):
        v = wb.drift_verdict(
            self.board, "chore/unrelated", descends_from=lambda a, b: False
        )
        self.assertFalse(v["drift"])
        self.assertIsNone(v["parent"])
```

- [ ] **Step 2: Run to verify it fails**

Expected: FAIL — no attribute `drift_verdict`.

- [ ] **Step 3: Implement**

```python
def drift_verdict(board: dict, branch: str, *, descends_from) -> dict:
    """Is `branch` an UNRECORDED branch that descends from some row's member?

    This is the alarm that catches a spawn at the moment you are standing on it,
    rather than at close time when the row is about to be retired.
    `descends_from(parent, child)` is injected so the logic is testable without
    a repo.
    """
    _, row = find_row(board, branch=branch)
    if row is not None:
        return {"drift": False, "parent": None, "label": row.get("label")}
    for wave in all_waves(board):
        for candidate in wave.get("rows", []) or []:
            for member in row_members(candidate, wave):
                parent = member.get("branch")
                if parent and descends_from(parent, branch):
                    return {
                        "drift": True,
                        "parent": parent,
                        "label": candidate.get("label"),
                    }
    return {"drift": False, "parent": None, "label": None}
```

- [ ] **Step 4: Run to verify pass**

Expected: PASS, 39 tests.

- [ ] **Step 5: Wire it into `cmd_status`**

In `cmd_status`, extend the result dict with three keys and populate them. Add
`"member": None, "memberRole": None, "drift": False, "driftParent": None` to the
initial `result`, then after the existing `if row is not None:` block:

```python
    if row is not None:
        wave, _ = find_row(board, branch=branch)
        member = next(
            (m for m in row_members(row, wave) if m.get("branch") == branch), None
        )
        if member is not None:
            result["member"] = member.get("branch")
            result["memberRole"] = member.get("role")
    else:
        # Not on the board at all — is this a spawn nobody recorded?
        def _descends(parent: str, child: str) -> bool:
            git(["fetch", "origin", parent], cwd=root, check=False)
            return is_ancestor(f"origin/{parent}", child, root=root) is True

        verdict = drift_verdict(board, branch, descends_from=_descends)
        result["drift"] = verdict["drift"]
        result["driftParent"] = verdict["parent"]
        if verdict["drift"]:
            result["workline"] = verdict["label"]
```

- [ ] **Step 6: Verify against the real repo**

```bash
python3 scripts/waveboard.py status --worktree "$PWD" --branch feat/lt-live-photo-timer
```

Expected: `"registered": false`, `"drift": true`,
`"driftParent": "feat/live-photo-output"`, `"workline": "U"` — the live case
this whole change exists for.

- [ ] **Step 7: Commit**

```bash
git add scripts/waveboard.py scripts/tests/test_waveboard.py
git commit -m "feat(waveboard): status reports which member you are on, and drift

Standing on an unrecorded branch that descends from a row's member now reports
drift and names the parent workline, instead of a bare 'registered: false'."
```

---

### Task 8: `reconcile`

The highest-risk logic in the plan: it decides which of 20+ existing branches
belong to which row.

**Files:**
- Modify: `scripts/waveboard.py`
- Test: `scripts/tests/test_waveboard.py`

**Interfaces:**
- Consumes: `row_members` (Task 2), `add_member` (Task 4)
- Produces: `pick_parent(child, candidates, *, merge_base, integ_base, commit_time) -> str | None`;
  CLI `reconcile [--adopt]`

- [ ] **Step 1: Write the failing test**

```python
class PickParentTest(unittest.TestCase):
    """The discriminator: does the child share commits with a candidate BEYOND
    their common integration point? An ancestor test alone claims almost every
    row, because every branch cut off integ has dozens of ancestors."""

    def test_a_branch_sharing_only_integ_has_no_parent(self):
        # The chore/help-review-* case: cut off integ, related to nothing.
        parent = wb.pick_parent(
            "chore/help",
            ["feat/head"],
            merge_base=lambda a, b: "INTEG_SHA",
            integ_base="INTEG_SHA",
            commit_time=lambda sha: 100,
        )
        self.assertIsNone(parent)

    def test_a_true_descendant_finds_its_parent(self):
        parent = wb.pick_parent(
            "feat/child",
            ["feat/head"],
            merge_base=lambda a, b: "HEAD_SHA",
            integ_base="INTEG_SHA",
            commit_time=lambda sha: 100,
        )
        self.assertEqual(parent, "feat/head")

    def test_the_closest_parent_wins_when_several_qualify(self):
        # feat/outer is an ancestor of feat/inner, which is an ancestor of the
        # child. The child belongs to feat/inner — the NEWEST merge-base.
        bases = {"feat/outer": "OLD_SHA", "feat/inner": "NEW_SHA"}
        times = {"OLD_SHA": 100, "NEW_SHA": 200}
        parent = wb.pick_parent(
            "feat/child",
            ["feat/outer", "feat/inner"],
            merge_base=lambda cand, child: bases[cand],
            integ_base="INTEG_SHA",
            commit_time=lambda sha: times[sha],
        )
        self.assertEqual(parent, "feat/inner")

    def test_an_unresolvable_candidate_is_skipped_not_claimed(self):
        parent = wb.pick_parent(
            "feat/child",
            ["feat/gone", "feat/head"],
            merge_base=lambda cand, child: (
                None if cand == "feat/gone" else "HEAD_SHA"
            ),
            integ_base="INTEG_SHA",
            commit_time=lambda sha: 100,
        )
        self.assertEqual(parent, "feat/head")

    def test_no_candidates_means_no_parent(self):
        self.assertIsNone(
            wb.pick_parent(
                "feat/child", [],
                merge_base=lambda a, b: "X",
                integ_base="INTEG_SHA",
                commit_time=lambda sha: 1,
            )
        )

    def test_a_branch_is_never_its_own_parent(self):
        parent = wb.pick_parent(
            "feat/head",
            ["feat/head"],
            merge_base=lambda a, b: "HEAD_SHA",
            integ_base="INTEG_SHA",
            commit_time=lambda sha: 100,
        )
        self.assertIsNone(parent)
```

- [ ] **Step 2: Run to verify it fails**

Expected: FAIL — no attribute `pick_parent`.

- [ ] **Step 3: Implement**

```python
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
```

- [ ] **Step 4: Run to verify pass**

Expected: PASS, 45 tests.

- [ ] **Step 5: Add the `reconcile` command**

```python
def _merge_base(a: str, b: str, root: Path) -> str | None:
    out = git(["merge-base", a, b], cwd=root, check=False).strip()
    return out or None


def _commit_time(sha: str, root: Path) -> int | None:
    out = git(["show", "-s", "--format=%ct", sha], cwd=root, check=False).strip()
    return int(out) if out.isdigit() else None


def cmd_reconcile(args) -> int:
    root = repo_root()
    board = read_board(root)

    owned = set()
    candidates: list[tuple[str, dict, dict]] = []  # (branch, row, wave)
    for wave in all_waves(board):
        for row in wave.get("rows", []) or []:
            for member in row_members(row, wave):
                if member.get("branch"):
                    owned.add(member["branch"])
                    candidates.append((member["branch"], row, wave))

    local = [
        b.strip()
        for b in git(
            ["branch", "--format=%(refname:short)"], cwd=root
        ).splitlines()
        if b.strip() and b.strip() not in PROTECTED_BRANCHES
    ]

    proposals = []
    for child in local:
        if child in owned:
            continue
        # Compare each wave's candidates against THAT wave's integration base.
        # A single shared integ_base would be wrong the moment two waves have
        # different integration branches: a child would be measured against a
        # baseline it never descended from, and the discriminator would pass
        # for candidates it should reject.
        best_parent = None
        best_when = None
        for wave in all_waves(board):
            integ = wave.get("integrationBranch")
            if not integ:
                continue
            integ_base = _merge_base(integ, child, root)
            wave_candidates = [
                m["branch"]
                for row in (wave.get("rows") or [])
                for m in row_members(row, wave)
                if m.get("branch")
            ]
            parent = pick_parent(
                child,
                wave_candidates,
                merge_base=lambda cand, ch: _merge_base(cand, ch, root),
                integ_base=integ_base,
                commit_time=lambda sha: _commit_time(sha, root),
            )
            if parent is None:
                continue
            base = _merge_base(parent, child, root)
            when = _commit_time(base, root) if base else None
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

    print(json.dumps({"proposals": proposals}, indent=2, ensure_ascii=False))

    if not args.adopt:
        return 0

    # Adopt as ONE mutation. A write per branch would race: concurrent
    # update-row clobbers silently and exits 0.
    def mutate(b: dict) -> dict:
        for p in proposals:
            _, row = find_row(b, label=p["label"])
            if row is None:
                continue
            wave, _ = find_row(b, label=p["label"])
            add_member(row, wave, branch=p["branch"], role=p["role"])
            if p["state"] == "merged":
                set_member(row, wave, branch=p["branch"], status="merged")
        touch_meta(b)
        return b

    apply_write(
        root, mutate,
        f"docs(wave-board): adopt {len(proposals)} spawned branches",
        dry_run=args.dry_run,
    )
    return 0
```

Register it:

```python
    sp = sub.add_parser("reconcile", help="map unowned branches to their parent row")
    sp.add_argument(
        "--adopt",
        action="store_true",
        help="apply the proposals (one board write). Without it, prints only.",
    )
    sp.set_defaults(func=cmd_reconcile)
```

- [ ] **Step 6: Verify precision against the real repo — read-only**

```bash
python3 scripts/waveboard.py reconcile | python3 -m json.tool
```

Expected, from the live measurements in the spec:

- `feat/lt-live-photo-timer` proposed under the row whose head is
  `feat/live-photo-output`
- `feat/lt-attention-rollup-sync` proposed under the
  `feat/light-table-attention-badge` row
- `af/af70-build` proposed under the `feat/gdpr-popi-wave-1` row
- **no** `chore/help-review-*-preview` branch proposed anywhere

If a `chore/help-review-*` branch appears, the integ-base discriminator is
wrong — **stop and fix it before adopting**. A false adoption writes a wrong
parent onto the board on `main`.

- [ ] **Step 7: Commit**

```bash
git add scripts/waveboard.py scripts/tests/test_waveboard.py
git commit -m "feat(waveboard): reconcile maps unowned branches to their parent row

Parentage is decided by whether a child shares commits with a candidate beyond
their common integration point, not by a bare ancestor test, which would claim
almost every row. Adoption is one board write, never a loop."
```

---

### Task 9: The viewer renders members

Without this the board still looks single-branch where Carl actually reads it.

**This is a JavaScript change, not a Python one.** `build-wave-board.py` only
embeds the JSON payload into the HTML between two markers (`embed_html`, a
regex substitution); the rows are rendered client-side by JS inside
`wave-board-viewer.html`. That file is hand-maintained and checked in — edit it
directly. `normalizeRow` spreads `...r`, so `branches` already survives to the
renderer untouched.

**Files:**
- Modify: `docs/engineering/wave-board-viewer.html` (the `renderWave` row map, and the CSS block)

- [ ] **Step 1: Add the member styles**

In the `<style>` block, alongside the existing `status-*` rules:

```css
    ul.members { margin: 4px 0 0 0; padding-left: 14px; list-style: none; }
    ul.members li { font-size: 0.85em; opacity: 0.85; line-height: 1.5; }
    ul.members li::before { content: "\21B3"; margin-right: 4px; opacity: 0.6; }
    .member-role { opacity: 0.6; }
    .member-merged { opacity: 0.55; }
    .member-open .member-role { color: var(--warn, #d08770); }
```

Monochrome by default; the only emphasis is on an **open** member, because an
unmerged spawn is the one thing this row has to shout about.

- [ ] **Step 2: Render the members in the branch cell**

In `renderWave`, replace this single line (currently around line 2418):

```js
        const fb = r.featureBranch ? `<code>${esc(r.featureBranch)}</code>` : '<em>(whole stack)</em>';
```

with:

```js
        // A row owns a SET of branches. Everything except the head is rendered
        // beneath it, because a spawned branch that is invisible here is a
        // branch that gets merged by nobody.
        const head = r.featureBranch
          ? `<code>${esc(r.featureBranch)}</code>`
          : '<em>(whole stack)</em>';
        const spawns = (r.branches || []).filter(m => m.role !== 'head');
        const members = spawns.length
          ? '<ul class="members">' + spawns.map(m => {
              const state = m.role === 'probe' ? 'probe' : (m.status || 'open');
              return `<li class="member-${esc(state)}">`
                + `<code>${esc(m.branch)}</code> `
                + `<span class="member-role">${esc(m.role)}`
                + (state === 'open' ? '' : ` · ${esc(state)}`)
                + `</span></li>`;
            }).join('') + '</ul>'
          : '';
        const fb = head + members;
```

- [ ] **Step 3: Regenerate and confirm the payload still embeds**

```bash
python3 scripts/build-wave-board.py
grep -c 'class="members"' docs/engineering/wave-board-viewer.html
```

Expected: `1` — the renderer source line. (Members only appear in the rendered
DOM, not in the file, because rendering happens in the browser.)

- [ ] **Step 4: Confirm the generator is idempotent**

```bash
python3 scripts/build-wave-board.py && git diff --stat docs/engineering/wave-board-viewer.html
```

Expected: only your JS/CSS edit in the diff, and no further change on a second
run. A generator whose output moves every run makes every helper write produce
a noisy commit.

- [ ] **Step 5: Eyeball it against a row that has members**

```bash
open docs/engineering/wave-board-viewer.html
```

Expected: rows render exactly as before, and any row carrying spawns shows them
indented beneath the branch with role and state. **If the page renders blank**,
the JS threw — open the console; an unescaped backtick or brace in the template
literal is the usual cause.

- [ ] **Step 6: Commit**

```bash
git add docs/engineering/wave-board-viewer.html
git commit -m "feat(wave-board): render branch members beneath their row

A row's spawned branches were invisible in the viewer, which is where the
board is actually read. Client-side render; normalizeRow already passes
branches[] through."
```

---

### Task 10: The skills

Only after the helper is on `main` — the skills invoke the `main` copy, so a
skill referencing `branch-add` before it lands there fails for every session.

**Files:**
- Modify: `.claude/skills/wb-session-stack/SKILL.md`
- Modify: `.claude/skills/wb-session-close/SKILL.md`
- Modify: `.claude/skills/wb-session-start/SKILL.md`
- Modify: `.claude/skills/wb-session-handover/SKILL.md`
- Modify: `.claude/skills/wb-session-continue/SKILL.md`

- [ ] **Step 1: `wb-session-stack` — record the branch at graduation**

In the "At or above 95% — build" section, after the test-authoring block, add:

````markdown
### The build's branch, if it gets its own

When a graduated item is built on its own branch rather than on the workline's
branch, record it against the row **as the branch is cut**, not later:

```bash
python3 <(git fetch origin main -q 2>/dev/null; git show origin/main:scripts/waveboard.py) branch-add \
  --branch "$(git rev-parse --abbrev-ref HEAD)" --spawn "<the new branch>" \
  --role spawn --stack-id "<the item id>"
```

Use `--role probe` for a throwaway: a spike, a bench run, a debug branch that
will never merge. A probe never blocks a close, which is what keeps the close
gate credible rather than noise to route around.

An unrecorded spawn is invisible to merge and close. Ten of the eleven
`feat/lt-*` branches were lost this way.
````

Leave the six-column stack table exactly as it is.

- [ ] **Step 2: `wb-session-close` — the gate**

Replace step 2 ("Drop the row") with a gate that runs first:

````markdown
## 2. Check every branch the workline owns

```bash
python3 <(git fetch origin main -q 2>/dev/null; git show origin/main:scripts/waveboard.py) close-check \
  --branch "$(git rev-parse --abbrev-ref HEAD)"
```

**ONLY exit 0 means clear** — every member merged, abandoned or a probe. Continue
to the prune on 0 and on nothing else. **Exit 1 means HALT**: show Carl the
blocked members and ask for a disposition on each. **Any other exit code (2 is
the helper's error code) is a script error, not a verdict** — surface it and
stop. Do not read "not 1" as permission to proceed: a mistyped label, an
unreadable board or a network failure all exit 2, and treating that as clear
retires the row and orphans every spawn it owns.

| Disposition | What to run |
| --- | --- |
| it is finished and should land | he merges it — this skill never merges |
| it is abandoned | `branch-set --spawn <branch> --status abandoned` |
| it was only ever a spike | `branch-set --spawn <branch> --role probe` |
| it is still live work | leave the row open; do not close the session |

Retire nothing while anything is blocked. The row is the only record that
these branches belong to this workline, so pruning it strands them.

Re-run `close-check` after the dispositions; continue only on exit 0.
````

- [ ] **Step 3: `wb-session-start` — mention the head member**

In step 5, after the `register` block, note that registration records the head
branch as the row's first member, and that any further branch cut during the
session must be recorded with `branch-add` (pointing at wb-session-stack).

- [ ] **Step 4: `wb-session-handover` — carry the members**

In step 1, instruct that the handoff doc include the output of:

```bash
python3 <(git fetch origin main -q 2>/dev/null; git show origin/main:scripts/waveboard.py) branches \
  --branch "$(git rev-parse --abbrev-ref HEAD)"
```

so the next session inherits the branch set rather than rediscovering it.

- [ ] **Step 5: `wb-session-continue` — report them on pickup**

After the registration guard, run the same `branches` command and show the
member table. If `status` reports `drift: true`, say so plainly and offer
`branch-add` before any other work.

- [ ] **Step 6: `myclick-ci` — the wave-close flow uses the same gate**

`.claude/skills/myclick-ci/SKILL.md` retires rows in its "Mode 1" wave-close
section, which currently says to run `prune` or `wb-session-close` per merged
feature branch. That is a head-only view. Amend it to run `close-check` per row
first:

````markdown
Before retiring any row, check every branch it owns — a row's head can be
merged while a spawned branch is still open:

```bash
python3 <(git fetch origin main -q 2>/dev/null; git show origin/main:scripts/waveboard.py) close-check --label "<row label>"
```

Only exit 0 clears a row for retirement. Exit 1 means it is not ready, whatever
its head says — route it through **wb-session-close**, which knows how to take a
disposition. Any other exit code is a script error rather than a verdict: surface
it and stop, never treat it as clear.
````

- [ ] **Step 7: `wb-worktree-sweep` — never sweep away a live member**

`.claude/skills/wb-worktree-sweep/SKILL.md` classifies worktrees for removal.
Add membership as an explicit keep reason, so the table says *why* a worktree
was spared:

````markdown
A worktree whose branch is an **unmerged member** of a live board row is always
a keep, and the table must say so. Removing it strands the branch: the worktree
path is a prune trigger, and pruning the row deletes the only record that the
branch belongs to that workline.

```bash
python3 <(git fetch origin main -q 2>/dev/null; git show origin/main:scripts/waveboard.py) status --worktree "<path>" --branch "<branch>"
```

`registered: true` — or `drift: true`, which means it is an unrecorded spawn —
is a keep. Offer `branch-add` for the drift case rather than removal.
````

- [ ] **Step 8: Verify every touched skill still reads correctly**

```bash
for s in wb-session-start wb-session-stack wb-session-close \
         wb-session-handover wb-session-continue myclick-ci wb-worktree-sweep; do
  echo "=== $s ==="; head -4 ".claude/skills/$s/SKILL.md"
done
```

Expected: intact YAML front matter on all seven.

- [ ] **Step 9: Commit**

```bash
git add .claude/skills/
git commit -m "docs(skills): teach the session skills about spawned branches

stack records a branch as it is cut; close refuses to retire a row while any
member is unresolved; handover carries the member set; continue reports it.
myclick-ci's wave-close uses the same gate, and the worktree sweep treats an
unmerged member as a keep."
```

---

## Landing to main

`main` is production for this tool — every live session runs the copy there.

- [ ] **Step 1: Full suite green**

```bash
python3 -m unittest discover -s scripts/tests -t . -v
```

Expected: PASS, 45 tests.

- [ ] **Step 2: Backward compatibility on real data**

```bash
python3 scripts/waveboard.py read > /tmp/board-before.json
python3 scripts/waveboard.py --dry-run branch-add \
  --label AF --spawn af/bean-drag > /tmp/board-after.json
python3 - <<'EOF'
import json
before = json.load(open("/tmp/board-before.json"))
after = json.load(open("/tmp/board-after.json"))
b = {r["label"]: r for w in before["waves"] for r in w.get("rows", [])}
a = {r["label"]: r for w in after["waves"] for r in w.get("rows", [])}
changed = [k for k in b if b[k] != a.get(k)]
print("rows changed:", changed)
assert changed == ["AF"], f"expected only AF to change, got {changed}"
print("OK — additive")
EOF
```

Expected: `rows changed: ['AF']` then `OK — additive`.

- [ ] **Step 3: Land**

```bash
git push -u origin chore/waveboard-spawned-branches
git fetch origin main
git rebase origin/main
python3 -m unittest discover -s scripts/tests -t . -v   # green after rebase
git push origin HEAD:main
```

- [ ] **Step 4: Confirm live sessions get the new helper**

```bash
python3 <(git fetch origin main -q; git show origin/main:scripts/waveboard.py) branches --label AF
```

Expected: the members list. **If this errors, every wb-\* skill in every live
session is broken** — revert `main` immediately and fix on the branch.

- [ ] **Step 5: Run reconcile for real**

Read-only first, confirm the proposals with Carl, then adopt:

```bash
python3 <(git fetch origin main -q; git show origin/main:scripts/waveboard.py) reconcile
# after Carl confirms the table:
python3 <(git fetch origin main -q; git show origin/main:scripts/waveboard.py) reconcile --adopt
```

- [ ] **Step 6: Confirm the batch adoption clobbered nothing**

Concurrent board writes clobber silently and exit 0, so a successful-looking
adoption proves nothing on its own. Verify the local result against what
actually landed on `main`, and that only the expected rows moved:

```bash
git fetch origin main -q
python3 - <<'EOF'
import json, subprocess
live = json.loads(subprocess.run(
    ["git", "show", "origin/main:docs/engineering/integration-wave-board.json"],
    capture_output=True, text=True, cwd="/Users/chm/dev/myClick").stdout)
rows = [r for w in live["waves"] for r in w.get("rows", [])]
adopted = [(r["label"], m["branch"])
           for r in rows for m in (r.get("branches") or [])
           if m.get("role") != "head"]
print(f"{len(adopted)} spawned members on main:")
for label, branch in sorted(adopted):
    print(f"  {label:<4} {branch}")
missing = [r["label"] for r in rows if not r.get("label")]
assert not missing, f"rows lost their label: {missing}"
print("OK — every row still has its label")
EOF
```

Expected: the adopted members listed, matching the table Carl confirmed, and
`OK`. **If a row you did not touch has changed, a concurrent write clobbered
it** — recover it from the previous commit of the board rather than
re-adopting on top.

- [ ] **Step 7: Register both documents in the Library**

The spec is already registered. Add this plan to `docs/library/library.json`
under **Specs & plans**, then:

```bash
python3 scripts/build-library.py
git add docs/library/library.json docs/library/index.html
git commit -m "docs(library): register the spawned-branch implementation plan"
git push origin HEAD:main
```
