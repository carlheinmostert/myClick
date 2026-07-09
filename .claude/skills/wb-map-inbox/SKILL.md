---
name: wb-map-inbox
description: Waveboard git-map inbox — list, show, clear, or propose actions from Map-mode marks (cull/keep/investigate/note). Use when Carl says "map inbox", "read the git map marks", "act on culls", "wb-map-inbox", or after marking branches in the wave-board Map UI.
argument-hint: "[list|show|clear|act]"
---

# wb-map-inbox

Read and act on the **git-map inbox** — marks Carl sets in wave-board **Map**
mode (`cull` / `keep` / `investigate` / `note`). The inbox is local scratch
only (`~/.claude/projects/-Users-chm-dev-myClick/git-map-inbox.json`); it never
touches git. Design: `docs/engineering/wave-board-git-map.md`.

> **Helper idiom.** Prefer the copy on this branch when present; otherwise the
> canonical `main` copy:
>
> ```bash
> python3 scripts/git_map.py <subcommand> …
> # or, from any worktree:
> python3 <(git fetch origin main -q 2>/dev/null; git show origin/main:scripts/git_map.py) <subcommand> …
> ```

## Step 0 — registration guard (informational)

```bash
python3 <(git fetch origin main -q 2>/dev/null; git show origin/main:scripts/waveboard.py) status --worktree "$PWD" --branch "$(git rev-parse --abbrev-ref HEAD)"
```

Map inbox work does **not** require the current session to be registered. If
`registered: true`, note the handle; continue either way.

## Subcommands

### `list` (default)

```bash
python3 scripts/git_map.py inbox-list
```

Summarise counts by mark and show a short table of branch · mark · note.
Reflect the full list back to Carl.

### `show`

```bash
python3 scripts/git_map.py inbox-show
```

Full entries plus `tipMoved` warnings when the tip SHA changed since the mark.

### `clear`

Ask what to clear (one branch vs all). Then:

```bash
python3 scripts/git_map.py inbox-clear
# or
python3 scripts/git_map.py inbox-clear --branch "<name>" [--kind local|remote]
```

Confirm before clearing all.

### `act` — **propose only**

```bash
python3 scripts/git_map.py inbox-act
```

Print a plan of proposed git/board actions. **Do not run deletes** until Carl
confirms line-by-line or says go.

Rules baked into the helper:

- Protected trunks (`main`, `staging`, `integ/*`) → `refuse` even if marked `cull`
- `cull` → propose `git branch -d` / `git push origin --delete` (confirm required)
- `investigate` / `keep` / `note` → summarise only

After Carl confirms specific lines, run those commands yourself in the shell
(still never from the Map UI). Then offer `inbox-clear` for the completed marks.

## Opening the Map UI

```bash
./scripts/open-wave-board.sh
```

Map: `http://127.0.0.1:8792/wave-board-map.html#attention`
