#!/usr/bin/env python3
"""git_map.py — snapshot builder + inbox for wave-board Map mode.

Design contract: docs/engineering/wave-board-git-map.md

Performance notes (hundreds of branches / worktrees):
- Tip listing via for-each-ref (cheap).
- Merged-into-trunk via `git branch --merged` / `git branch -r --merged` (batched).
- Envelope walks only for Attention tips (+ trunks).
- Non-attention tips appear in tips[] and, in Show-all, as tip-only gutter/lane nodes.
- Worktree dirty checks are best-effort and skipped on missing paths.

Stdlib only. Inbox never touches git.
"""

from __future__ import annotations

import argparse
import json
import subprocess
import sys
from datetime import datetime, timezone
from pathlib import Path
from typing import Any

BOARD_PATH = "docs/engineering/integration-wave-board.json"
SCRATCH_BASE = Path.home() / ".claude" / "projects" / "-Users-chm-dev-myClick"
INBOX_PATH = SCRATCH_BASE / "git-map-inbox.json"

PROTECTED_TRUNKS = {"main", "staging"}
STALE_DAYS = 30
DEFAULT_DEPTH = 20
HALO_COLORS = [
    "#34d399",
    "#60a5fa",
    "#fbbf24",
    "#f472b6",
    "#a78bfa",
    "#2dd4bf",
    "#fb923c",
    "#e879f9",
]


class GitMapError(RuntimeError):
    pass


def die(msg: str) -> None:
    raise GitMapError(msg)


def repo_root() -> Path:
    out = subprocess.run(
        ["git", "rev-parse", "--show-toplevel"],
        capture_output=True,
        text=True,
        check=False,
    )
    if out.returncode != 0:
        die("not inside a git repository")
    return Path(out.stdout.strip())


def git(args: list[str], *, cwd: Path, check: bool = True) -> str:
    proc = subprocess.run(
        ["git", *args],
        cwd=str(cwd),
        capture_output=True,
        text=True,
        check=False,
    )
    if check and proc.returncode != 0:
        err = (proc.stderr or proc.stdout or "").strip()
        die(f"git {' '.join(args)} failed: {err or proc.returncode}")
    return (proc.stdout or "").strip()


def git_ok(args: list[str], *, cwd: Path) -> bool:
    return (
        subprocess.run(
            ["git", *args],
            cwd=str(cwd),
            capture_output=True,
            text=True,
            check=False,
        ).returncode
        == 0
    )


def run_optional(cmd: list[str], *, cwd: Path) -> str | None:
    try:
        proc = subprocess.run(
            cmd, cwd=str(cwd), capture_output=True, text=True, check=False
        )
    except OSError:
        return None
    if proc.returncode != 0:
        return None
    return (proc.stdout or "").strip() or None


def now_iso() -> str:
    return datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def is_protected_trunk(name: str) -> bool:
    return name in PROTECTED_TRUNKS or name.startswith("integ/")


def age_days(ts: int | None) -> int | None:
    if ts is None:
        return None
    return max(0, int((datetime.now(timezone.utc).timestamp() - ts) / 86400))


# --- Board ------------------------------------------------------------------


def read_board(cwd: Path) -> dict[str, Any]:
    raw = run_optional(["git", "show", f"origin/main:{BOARD_PATH}"], cwd=cwd)
    if not raw:
        path = cwd / BOARD_PATH
        if path.is_file():
            raw = path.read_text(encoding="utf-8")
        else:
            return {"waves": []}
    try:
        return json.loads(raw)
    except json.JSONDecodeError:
        die(f"board JSON corrupt ({BOARD_PATH})")


def board_rows_by_branch(board: dict[str, Any]) -> dict[str, dict[str, Any]]:
    out: dict[str, dict[str, Any]] = {}
    for wave in board.get("waves") or []:
        wave_id = wave.get("id")
        integ = wave.get("integrationBranch")
        for row in wave.get("rows") or []:
            fb = row.get("featureBranch")
            if not fb:
                continue
            out[fb] = {
                "label": row.get("label"),
                "handle": f"{row.get('label')}-{fb}" if row.get("label") else fb,
                "base": row.get("base") or integ,
                "mergeTarget": row.get("mergeTarget") or integ,
                "intoInteg": row.get("intoInteg"),
                "worktree": row.get("worktree"),
                "pr": row.get("pr"),
                "prs": row.get("prs") or ([row["pr"]] if row.get("pr") else []),
                "waveId": wave_id,
                "integrationBranch": integ,
            }
    return out


# --- Refs / worktrees -------------------------------------------------------


def list_worktrees(cwd: Path) -> list[dict[str, Any]]:
    raw = git(["worktree", "list", "--porcelain"], cwd=cwd)
    items: list[dict[str, Any]] = []
    cur: dict[str, Any] = {}
    for line in raw.splitlines():
        if not line.strip():
            if cur.get("path"):
                items.append(cur)
            cur = {}
            continue
        if line.startswith("worktree "):
            cur = {
                "path": line[len("worktree ") :],
                "bare": False,
                "detached": False,
            }
        elif line.startswith("HEAD "):
            cur["head"] = line[len("HEAD ") :]
        elif line.startswith("branch "):
            ref = line[len("branch ") :]
            cur["branch"] = (
                ref[11:] if ref.startswith("refs/heads/") else ref
            )
        elif line == "detached":
            cur["detached"] = True
        elif line == "bare":
            cur["bare"] = True
    if cur.get("path"):
        items.append(cur)

    for i, wt in enumerate(items):
        path = Path(wt["path"])
        wt["exists"] = path.exists()
        wt["dirty"] = False
        # Skip per-worktree status on snapshot — too expensive at ~100 worktrees.
        # Presence alone is enough for halos; dirty can be a later enrichment.
        wt["state"] = "missing" if not wt["exists"] else "present"
        wt["color"] = HALO_COLORS[i % len(HALO_COLORS)]
    return items


def list_tips(cwd: Path) -> list[dict[str, Any]]:
    tips: dict[str, dict[str, Any]] = {}

    def ingest(ref_prefix: str, kind: str) -> None:
        raw = git(
            [
                "for-each-ref",
                "--format=%(refname:short)\t%(objectname)\t%(committerdate:unix)\t%(subject)",
                ref_prefix,
            ],
            cwd=cwd,
        )
        for line in raw.splitlines():
            if not line.strip():
                continue
            parts = line.split("\t", 3)
            if len(parts) < 4:
                continue
            ref, sha, ts, subject = parts
            if kind == "remote":
                if ref in ("origin", "origin/HEAD") or ref.endswith("/HEAD"):
                    continue
                name = ref[7:] if ref.startswith("origin/") else ref
            else:
                name = ref
            entry = {
                "name": name,
                "kind": kind,
                "sha": sha,
                "shortSha": sha[:8],
                "commitTs": int(ts) if ts.isdigit() else None,
                "subject": subject[:100],
                "hasRemote": kind == "remote",
                "localOnly": kind == "local",
            }
            if name in tips:
                prev = tips[name]
                # Prefer remote tip object; keep localOnly false
                tips[name] = {
                    **entry,
                    "kind": "remote",
                    "hasRemote": True,
                    "localOnly": False,
                    "localSha": prev["sha"] if prev["kind"] == "local" else prev.get("localSha"),
                }
            else:
                tips[name] = entry

    ingest("refs/heads", "local")
    ingest("refs/remotes/origin", "remote")
    return sorted(tips.values(), key=lambda x: x["name"])


def trunk_names(tips: list[dict[str, Any]]) -> list[str]:
    names = [t["name"] for t in tips if is_protected_trunk(t["name"])]

    def key(n: str) -> tuple:
        if n == "main":
            return (0, n)
        if n == "staging":
            return (1, n)
        return (2, n)

    return sorted(set(names), key=key)


def resolve_ref(cwd: Path, name: str) -> str | None:
    for cand in (f"origin/{name}", name):
        if git_ok(["rev-parse", "--verify", f"{cand}^{{commit}}"], cwd=cwd):
            return git(["rev-parse", cand], cwd=cwd)
    return None


def branches_merged_into(cwd: Path, trunk: str) -> set[str]:
    """Return short branch names fully merged into trunk (local + origin)."""
    out: set[str] = set()
    for args in (
        ["branch", "--format=%(refname:short)", "--merged", trunk],
        ["branch", "--format=%(refname:short)", "--merged", f"origin/{trunk}"],
        ["branch", "-r", "--format=%(refname:short)", "--merged", f"origin/{trunk}"],
        ["branch", "-r", "--format=%(refname:short)", "--merged", trunk],
    ):
        raw = run_optional(["git", *args], cwd=cwd)
        if not raw:
            continue
        for line in raw.splitlines():
            name = line.strip()
            if not name or name == trunk:
                continue
            if name.startswith("origin/"):
                name = name[7:]
            if name in ("HEAD",):
                continue
            out.add(name)
    return out


# --- Placement --------------------------------------------------------------


def place_branch(
    tip: dict[str, Any],
    trunks: list[str],
    board_row: dict[str, Any] | None,
    merged_into: dict[str, set[str]],
) -> dict[str, Any]:
    name = tip["name"]
    if name == "main":
        return {"lane": "main", "method": "trunk", "parent": None}
    if name == "staging":
        return {"lane": "staging", "method": "trunk", "parent": None}
    if name.startswith("integ/"):
        return {"lane": name, "method": "trunk", "parent": None}

    if board_row:
        parent = (
            board_row.get("mergeTarget")
            or board_row.get("base")
            or board_row.get("integrationBranch")
        )
        if parent:
            lane = (
                parent
                if parent.startswith("integ/") or parent in ("main", "staging")
                else "gutter"
            )
            return {"lane": lane, "method": "board", "parent": parent}

    # Prefer integ trunks this tip is merged into / named near
    for trunk in trunks:
        if trunk.startswith("integ/") and name in merged_into.get(trunk, set()):
            return {"lane": trunk, "method": "merged-into", "parent": trunk}

    for trunk in ("staging", "main"):
        if name in merged_into.get(trunk, set()):
            return {"lane": trunk, "method": "merged-into", "parent": trunk}

    # Name heuristic: feat under most recent integ if any
    integs = [t for t in trunks if t.startswith("integ/")]
    if integs and (
        name.startswith("feat/")
        or name.startswith("fix/")
        or name.startswith("fb2/")
        or name.startswith("chore/")
    ):
        # Without merge-base, park under first integ only if board-less attention;
        # otherwise gutter until envelope proves otherwise.
        return {"lane": "gutter", "method": "heuristic-pending", "parent": None}

    if name.startswith("docs/") or name.startswith("chore/"):
        return {"lane": "main", "method": "name", "parent": "main"}

    return {"lane": "gutter", "method": "orphan", "parent": None}


def refine_placement_merge_base(
    cwd: Path, tip: dict[str, Any], trunks: list[str], placement: dict[str, Any]
) -> dict[str, Any]:
    """For Attention tips still pending, pick nearest trunk by unique commit count."""
    if placement.get("method") not in ("heuristic-pending", "orphan"):
        return placement
    tip_sha = tip["sha"]
    best: tuple[int, int, str] | None = None  # unique, rank, trunk
    for trunk in trunks:
        tref = resolve_ref(cwd, trunk)
        if not tref:
            continue
        mb = run_optional(["git", "merge-base", tip_sha, tref], cwd=cwd)
        if not mb:
            continue
        count_raw = run_optional(
            ["git", "rev-list", "--count", f"{mb}..{tip_sha}"], cwd=cwd
        )
        unique = int(count_raw) if count_raw and count_raw.isdigit() else 10**9
        rank = 0 if trunk.startswith("integ/") else (1 if trunk == "staging" else 2)
        cand = (unique, rank, trunk)
        if best is None or cand < best:
            best = cand
    if best and best[0] < 8000:
        trunk = best[2]
        return {
            "lane": trunk
            if trunk.startswith("integ/") or trunk in ("main", "staging")
            else "gutter",
            "method": "merge-base",
            "parent": trunk,
        }
    return {**placement, "method": "orphan", "lane": "gutter", "parent": None}


# --- Envelope ---------------------------------------------------------------


def walk_envelope(
    cwd: Path,
    tip_sha: str,
    trunk_shas: set[str],
    depth: int,
    commits: dict[str, dict[str, Any]],
) -> None:
    """Add commits tip→… using one `git log --parents` call (batched metadata)."""
    raw = run_optional(
        [
            "git",
            "log",
            "--parents",
            f"-n{depth}",
            "--format=%H %P%x09%ct%x09%s",
            tip_sha,
        ],
        cwd=cwd,
    )
    if not raw:
        return
    pending_trunk_parents: set[str] = set()
    for line in raw.splitlines():
        if not line.strip():
            continue
        head, _, rest = line.partition("\t")
        bits = head.split()
        if not bits:
            continue
        sha = bits[0]
        parents = bits[1:]
        ts_s, _, subject = rest.partition("\t")
        ts = int(ts_s) if ts_s.isdigit() else None
        on_trunk = sha in trunk_shas
        if sha not in commits:
            commits[sha] = {
                "sha": sha,
                "shortSha": sha[:8],
                "parents": parents,
                "subject": (subject or "")[:100],
                "commitTs": ts,
                "onTrunk": on_trunk,
            }
        else:
            commits[sha]["onTrunk"] = commits[sha]["onTrunk"] or on_trunk
            if not commits[sha].get("parents"):
                commits[sha]["parents"] = parents
        for p in parents:
            if p in trunk_shas:
                pending_trunk_parents.add(p)
        if on_trunk:
            break

    for p in pending_trunk_parents:
        if p in commits:
            continue
        meta = run_optional(
            ["git", "log", "-1", "--format=%ct\t%s", p], cwd=cwd
        )
        ts = None
        subject = ""
        if meta:
            tpart, _, subj = meta.partition("\t")
            if tpart.isdigit():
                ts = int(tpart)
            subject = subj[:100]
        commits[p] = {
            "sha": p,
            "shortSha": p[:8],
            "parents": [],
            "subject": subject,
            "commitTs": ts,
            "onTrunk": True,
        }


def ensure_tip_commit(
    cwd: Path, tip: dict[str, Any], commits: dict[str, dict[str, Any]]
) -> None:
    sha = tip["sha"]
    if sha in commits:
        return
    commits[sha] = {
        "sha": sha,
        "shortSha": tip["shortSha"],
        "parents": [],
        "subject": tip.get("subject") or "",
        "commitTs": tip.get("commitTs"),
        "onTrunk": is_protected_trunk(tip["name"]),
        "tipOnly": True,
    }


def assign_layout(
    commits: dict[str, dict[str, Any]],
    tips: list[dict[str, Any]],
    tip_meta: dict[str, dict[str, Any]],
) -> dict[str, int]:
    lane_cols: dict[str, int] = {"main": 0, "staging": 1}
    next_col = 2
    integ_lanes = sorted(
        {
            (tip_meta[t["name"]].get("placement") or {}).get("lane", "")
            for t in tips
            if (tip_meta[t["name"]].get("placement") or {}).get("lane", "").startswith(
                "integ/"
            )
        }
    )
    for lane in integ_lanes:
        if lane and lane not in lane_cols:
            lane_cols[lane] = next_col
            next_col += 1
    # Also columns for trunk tips themselves
    for t in tips:
        if t["name"].startswith("integ/") and t["name"] not in lane_cols:
            lane_cols[t["name"]] = next_col
            next_col += 1

    feature_base = next_col
    gutter_col = feature_base + 10
    lane_cols["gutter"] = gutter_col

    tip_col: dict[str, int] = {}
    feat_i = 0
    for t in tips:
        name = t["name"]
        place = (tip_meta.get(name) or {}).get("placement") or {"lane": "gutter"}
        lane = place.get("lane") or "gutter"
        if is_protected_trunk(name):
            tip_col[name] = lane_cols.get(name, 0)
        elif lane == "gutter":
            tip_col[name] = gutter_col
        else:
            tip_col[name] = feature_base + (feat_i % 10)
            feat_i += 1

    sha_col: dict[str, int] = {}
    for t in tips:
        sha = t["sha"]
        col = tip_col.get(t["name"], gutter_col)
        if sha not in commits:
            continue
        # Paint first-parent path until trunk
        cur = sha
        for _ in range(40):
            if cur not in commits:
                break
            c = commits[cur]
            if c.get("onTrunk") and cur != sha:
                sha_col.setdefault(cur, lane_cols.get(t["name"], 0) if is_protected_trunk(t["name"]) else sha_col.get(cur, 0))
                break
            sha_col.setdefault(cur, col if not c.get("onTrunk") else tip_col.get(t["name"], 0))
            parents = c.get("parents") or []
            if not parents:
                break
            cur = parents[0]

    for sha, c in commits.items():
        if c.get("onTrunk"):
            sha_col.setdefault(sha, 0)

    ordered = sorted(
        commits.values(),
        key=lambda c: (-(c.get("commitTs") or 0), c["sha"]),
    )
    for i, c in enumerate(ordered):
        c["row"] = i
        c["col"] = sha_col.get(c["sha"], gutter_col)

    return tip_col


def unique_halo_path(commits: dict[str, dict[str, Any]], tip_sha: str) -> list[str]:
    path: list[str] = []
    cur = tip_sha
    for _ in range(60):
        if cur not in commits:
            break
        path.append(cur)
        c = commits[cur]
        parents = c.get("parents") or []
        if not parents:
            break
        parent = parents[0]
        if parent in commits and commits[parent].get("onTrunk"):
            path.append(parent)
            break
        if c.get("onTrunk") and len(path) > 1:
            break
        cur = parent
    path.reverse()
    return path


# --- Stamps / attention -----------------------------------------------------


def compute_stamps(
    tip: dict[str, Any],
    meta: dict[str, Any],
    merged_into: dict[str, set[str]],
    *,
    prs_loaded: bool,
) -> list[str]:
    name = tip["name"]
    stamps: list[str] = []

    board = meta.get("board")
    wt = meta.get("worktree")

    if board and board.get("worktree") and not Path(board["worktree"]).exists():
        stamps.append("investigate")
    if wt and wt.get("state") == "missing":
        stamps.append("investigate")
    if meta.get("drift"):
        stamps.append("investigate")

    if is_protected_trunk(name):
        return stamps

    parent = (meta.get("placement") or {}).get("parent")
    merge_target = (board or {}).get("mergeTarget") or parent

    merged = False
    if merge_target and name in merged_into.get(merge_target, set()):
        merged = True
    elif board and board.get("intoInteg") in ("Merged", "merged"):
        merged = True
    else:
        # any trunk?
        for trunk, names in merged_into.items():
            if name in names and trunk != name:
                merged = True
                merge_target = merge_target or trunk
                break

    has_wt = bool(wt and wt.get("state") != "missing")
    if merged and not has_wt and "investigate" not in stamps:
        stamps.append("safe-cull")

    age = age_days(tip.get("commitTs"))
    if "safe-cull" not in stamps and age is not None and age >= STALE_DAYS and not board:
        if prs_loaded:
            if not (meta.get("openPrs") or []):
                stamps.append("probably-stale")
        else:
            stamps.append("probably-stale")
            meta["stalePrUnknown"] = True

    return stamps


def is_attention(meta: dict[str, Any], tip: dict[str, Any], *, prs_loaded: bool) -> bool:
    """Visible in Attention view (includes soft stale stamps)."""
    if is_protected_trunk(tip["name"]):
        return True
    if meta.get("board"):
        return True
    if meta.get("worktree"):
        return True
    if meta.get("stamps"):
        return True
    if meta.get("mark"):
        return True
    if tip.get("localOnly"):
        return True
    if prs_loaded and meta.get("openPrs"):
        return True
    return False


def is_hot_attention(meta: dict[str, Any], tip: dict[str, Any], *, prs_loaded: bool) -> bool:
    """Gets a full commit envelope (fork/merge story + halo path).

    Tip-only (no envelope): soft stale, safe-cull without worktree, bare local-only.
    """
    if is_protected_trunk(tip["name"]):
        return True
    if meta.get("worktree"):
        return True
    if meta.get("board") and meta.get("board").get("intoInteg") not in ("Merged", "merged"):
        return True
    if meta.get("mark") in ("keep", "investigate", "note"):
        return True
    if prs_loaded and meta.get("openPrs"):
        return True
    stamps = set(meta.get("stamps") or [])
    if "investigate" in stamps:
        return True
    return False


# --- Inbox ------------------------------------------------------------------


def load_inbox() -> dict[str, Any]:
    if not INBOX_PATH.is_file():
        return {"updatedAt": None, "entries": []}
    try:
        return json.loads(INBOX_PATH.read_text(encoding="utf-8"))
    except json.JSONDecodeError:
        die(f"inbox corrupt: {INBOX_PATH}")


def save_inbox(data: dict[str, Any]) -> None:
    SCRATCH_BASE.mkdir(parents=True, exist_ok=True)
    data["updatedAt"] = now_iso()
    INBOX_PATH.write_text(json.dumps(data, indent=2) + "\n", encoding="utf-8")


def upsert_mark(
    branch: str,
    kind: str,
    mark: str | None,
    note: str | None,
    tip_at_mark: str | None,
) -> dict[str, Any]:
    data = load_inbox()
    entries = [
        e
        for e in data.get("entries", [])
        if not (e["branch"] == branch and e["kind"] == kind)
    ]
    if mark:
        entries.append(
            {
                "branch": branch,
                "kind": kind,
                "tipAtMark": tip_at_mark,
                "mark": mark,
                "note": note or "",
                "markedAt": now_iso(),
            }
        )
    data["entries"] = entries
    save_inbox(data)
    return data


def clear_marks(branch: str | None = None, kind: str | None = None) -> dict[str, Any]:
    data = load_inbox()
    if branch is None:
        data["entries"] = []
    else:
        data["entries"] = [
            e
            for e in data.get("entries", [])
            if not (e["branch"] == branch and (kind is None or e["kind"] == kind))
        ]
    save_inbox(data)
    return data


def propose_act(cwd: Path) -> list[dict[str, Any]]:
    data = load_inbox()
    tips = {t["name"]: t for t in list_tips(cwd)}
    proposals: list[dict[str, Any]] = []
    for e in data.get("entries") or []:
        branch = e["branch"]
        mark = e.get("mark")
        tip = tips.get(branch)
        tip_moved = False
        if tip and e.get("tipAtMark"):
            ta = e["tipAtMark"]
            tip_moved = tip["sha"] != ta and tip["sha"][:8] != ta[:8]
        if mark == "cull":
            if is_protected_trunk(branch):
                proposals.append(
                    {
                        "branch": branch,
                        "mark": mark,
                        "action": "refuse",
                        "reason": "protected trunk — act will not propose delete",
                        "tipMoved": tip_moved,
                    }
                )
            else:
                cmds = [f"git branch -d {branch}  # or -D if not fully merged"]
                if not tip or tip.get("hasRemote") or e.get("kind") == "remote":
                    cmds.append(f"git push origin --delete {branch}")
                proposals.append(
                    {
                        "branch": branch,
                        "mark": mark,
                        "action": "delete-branch",
                        "commands": cmds,
                        "note": e.get("note") or "",
                        "tipMoved": tip_moved,
                        "confirmRequired": True,
                    }
                )
        else:
            proposals.append(
                {
                    "branch": branch,
                    "mark": mark,
                    "action": mark,
                    "commands": [],
                    "note": e.get("note") or "",
                    "tipMoved": tip_moved,
                }
            )
    return proposals


def load_open_prs(cwd: Path) -> dict[str, list[dict[str, Any]]]:
    """Map head branch → open PRs with number + base (intended merge target)."""
    raw = run_optional(
        [
            "gh",
            "pr",
            "list",
            "--state",
            "open",
            "--limit",
            "200",
            "--json",
            "number,headRefName,baseRefName",
        ],
        cwd=cwd,
    )
    if not raw:
        return {}
    try:
        data = json.loads(raw)
    except json.JSONDecodeError:
        return {}
    out: dict[str, list[dict[str, Any]]] = {}
    for pr in data:
        head = pr.get("headRefName")
        num = pr.get("number")
        if head and num is not None:
            out.setdefault(head, []).append(
                {
                    "number": int(num),
                    "base": pr.get("baseRefName") or None,
                }
            )
    return out


# --- Snapshot ---------------------------------------------------------------


def build_snapshot(
    cwd: Path,
    *,
    view: str = "attention",
    depth: int = DEFAULT_DEPTH,
    fetch: bool = False,
    prs: bool = False,
) -> dict[str, Any]:
    if fetch:
        run_optional(["git", "fetch", "--prune", "origin"], cwd=cwd)

    board = read_board(cwd)
    rows = board_rows_by_branch(board)
    worktrees = [w for w in list_worktrees(cwd) if not w.get("bare")]
    tips = list_tips(cwd)
    trunks = trunk_names(tips)

    merged_into: dict[str, set[str]] = {}
    for trunk in trunks:
        merged_into[trunk] = branches_merged_into(cwd, trunk)

    open_prs = load_open_prs(cwd) if prs else {}
    wt_by_branch = {
        w["branch"]: w for w in worktrees if w.get("branch")
    }

    inbox = load_inbox()
    marks_by_branch = {e["branch"]: e for e in inbox.get("entries") or []}

    tip_meta: dict[str, dict[str, Any]] = {}
    for tip in tips:
        name = tip["name"]
        board_row = rows.get(name)
        placement = place_branch(tip, trunks, board_row, merged_into)
        meta: dict[str, Any] = {
            "placement": placement,
            "board": board_row,
            "worktree": (
                {
                    "path": wt_by_branch[name]["path"],
                    "state": wt_by_branch[name]["state"],
                    "head": wt_by_branch[name].get("head"),
                    "color": wt_by_branch[name]["color"],
                }
                if name in wt_by_branch
                else None
            ),
            "openPrs": open_prs.get(name) or [],
            "mark": marks_by_branch.get(name),
        }
        if board_row and board_row.get("worktree") and name in wt_by_branch:
            try:
                if Path(board_row["worktree"]).resolve() != Path(
                    wt_by_branch[name]["path"]
                ).resolve():
                    meta["drift"] = {
                        "boardWorktree": board_row["worktree"],
                        "actualWorktree": wt_by_branch[name]["path"],
                    }
            except OSError:
                pass
        meta["stamps"] = compute_stamps(tip, meta, merged_into, prs_loaded=prs)
        meta["attention"] = is_attention(meta, tip, prs_loaded=prs)
        meta["ageDays"] = age_days(tip.get("commitTs"))
        tip_meta[name] = meta

    attention_tips = [t for t in tips if tip_meta[t["name"]].get("attention")]
    hot_tips = [
        t
        for t in tips
        if is_hot_attention(tip_meta[t["name"]], t, prs_loaded=prs)
    ]

    # Merge-base refine only for worktree-backed tips still unplaced
    for tip in hot_tips:
        if not tip_meta[tip["name"]].get("worktree"):
            continue
        place = tip_meta[tip["name"]]["placement"]
        if place.get("method") in ("heuristic-pending", "orphan") and not is_protected_trunk(
            tip["name"]
        ):
            tip_meta[tip["name"]]["placement"] = refine_placement_merge_base(
                cwd, tip, trunks, place
            )

    # Graph tips
    if view == "all":
        graph_tips = tips
    else:
        names = {t["name"] for t in attention_tips}
        for t in tips:
            if is_protected_trunk(t["name"]):
                names.add(t["name"])
        graph_tips = [t for t in tips if t["name"] in names]

    trunk_shas: set[str] = set()
    for trunk in trunks:
        r = resolve_ref(cwd, trunk)
        if r:
            trunk_shas.add(r)

    commits: dict[str, dict[str, Any]] = {}
    # Full envelope only for hot attention (+ trunks)
    for t in hot_tips:
        walk_envelope(cwd, t["sha"], trunk_shas, depth, commits)

    # Tip-only nodes for remaining visible tips (stale / show-all)
    for t in graph_tips:
        if t["sha"] not in commits:
            ensure_tip_commit(cwd, t, commits)

    for t in tips:
        if t["sha"] in commits:
            c = commits[t["sha"]]
            c.setdefault("branches", []).append(t["name"])
            c["tip"] = True

    assign_layout(commits, graph_tips, tip_meta)

    halos = []
    for name, wt in wt_by_branch.items():
        tip = next((t for t in tips if t["name"] == name), None)
        if not tip or tip["sha"] not in commits:
            continue
        path = unique_halo_path(commits, tip["sha"])
        if len(path) >= 1:
            halos.append(
                {
                    "branch": name,
                    "color": wt["color"],
                    "path": [p[:8] for p in path],
                    "worktree": wt["path"],
                    "state": wt["state"],
                }
            )

    tip_out = []
    for t in tips:
        m = tip_meta[t["name"]]
        tip_out.append(
            {
                "name": t["name"],
                "kind": t["kind"],
                "sha": t["sha"],
                "shortSha": t["shortSha"],
                "subject": t.get("subject"),
                "localOnly": t.get("localOnly"),
                "hasRemote": t.get("hasRemote"),
                "commitTs": t.get("commitTs"),
                "ageDays": m.get("ageDays"),
                "placement": m.get("placement"),
                "board": m.get("board"),
                "worktree": m.get("worktree"),
                "stamps": m.get("stamps") or [],
                "attention": bool(m.get("attention")),
                "openPrs": [
                    (p["number"] if isinstance(p, dict) else p)
                    for p in (m.get("openPrs") or [])
                ],
                "openPrDetails": [
                    p for p in (m.get("openPrs") or []) if isinstance(p, dict)
                ],
                "mark": m.get("mark"),
                "drift": m.get("drift"),
                "stalePrUnknown": bool(m.get("stalePrUnknown")),
                "protected": is_protected_trunk(t["name"]),
                "inGraph": t["sha"] in commits,
            }
        )

    commit_out = [
        {
            "sha": c["sha"],
            "shortSha": c["shortSha"],
            "parents": c.get("parents") or [],
            "subject": c.get("subject") or "",
            "commitTs": c.get("commitTs"),
            "onTrunk": bool(c.get("onTrunk")),
            "tip": bool(c.get("tip")),
            "tipOnly": bool(c.get("tipOnly")),
            "branches": c.get("branches") or [],
            "row": c.get("row", 0),
            "col": c.get("col", 0),
        }
        for c in sorted(commits.values(), key=lambda x: (x.get("row", 0), x.get("col", 0)))
    ]

    return {
        "meta": {
            "builtAt": now_iso(),
            "view": view,
            "depth": depth,
            "fetched": fetch,
            "prsLoaded": prs,
            "tipCount": len(tips),
            "graphTipCount": len(graph_tips),
            "commitCount": len(commits),
            "worktreeCount": len(worktrees),
            "inboxPath": str(INBOX_PATH),
            "staleDays": STALE_DAYS,
        },
        "trunks": trunks,
        "worktrees": [
            {
                "path": w["path"],
                "branch": w.get("branch"),
                "head": w.get("head"),
                "state": w["state"],
                "detached": w.get("detached", False),
                "color": w.get("color"),
            }
            for w in worktrees
        ],
        "tips": tip_out,
        "commits": commit_out,
        "halos": halos,
        "inbox": inbox,
    }


# --- CLI --------------------------------------------------------------------


def cmd_snapshot(args: argparse.Namespace) -> int:
    snap = build_snapshot(
        repo_root(),
        view=args.view,
        depth=args.depth,
        fetch=args.fetch,
        prs=args.prs,
    )
    print(json.dumps(snap))
    return 0


def cmd_inbox_list(_args: argparse.Namespace) -> int:
    data = load_inbox()
    counts: dict[str, int] = {}
    for e in data.get("entries") or []:
        counts[e.get("mark") or "?"] = counts.get(e.get("mark") or "?", 0) + 1
    print(json.dumps({"updatedAt": data.get("updatedAt"), "counts": counts, "entries": data.get("entries") or []}))
    return 0


def cmd_inbox_show(_args: argparse.Namespace) -> int:
    cwd = repo_root()
    data = load_inbox()
    tips = {t["name"]: t for t in list_tips(cwd)}
    enriched = []
    for e in data.get("entries") or []:
        tip = tips.get(e["branch"])
        tip_moved = False
        if tip and e.get("tipAtMark"):
            ta = e["tipAtMark"]
            tip_moved = tip["sha"] != ta and tip["sha"][:8] != ta[:8]
        enriched.append({**e, "tipMoved": tip_moved, "currentSha": tip["sha"] if tip else None})
    print(json.dumps({"updatedAt": data.get("updatedAt"), "entries": enriched}))
    return 0


def cmd_inbox_set(args: argparse.Namespace) -> int:
    mark = None if args.mark == "clear" else args.mark
    data = upsert_mark(args.branch, args.kind, mark, args.note, args.tip)
    print(json.dumps(data))
    return 0


def cmd_inbox_clear(args: argparse.Namespace) -> int:
    print(json.dumps(clear_marks(args.branch, args.kind)))
    return 0


def cmd_inbox_act(_args: argparse.Namespace) -> int:
    print(json.dumps({"proposeOnly": True, "proposals": propose_act(repo_root())}))
    return 0


def main() -> int:
    parser = argparse.ArgumentParser(description="Wave board git-map + inbox")
    sub = parser.add_subparsers(dest="cmd", required=True)

    p = sub.add_parser("snapshot")
    p.add_argument("--view", choices=["attention", "all"], default="attention")
    p.add_argument("--depth", type=int, default=DEFAULT_DEPTH)
    p.add_argument("--fetch", action="store_true")
    p.add_argument("--prs", action="store_true")
    p.set_defaults(func=cmd_snapshot)

    p = sub.add_parser("inbox-list")
    p.set_defaults(func=cmd_inbox_list)
    p = sub.add_parser("inbox-show")
    p.set_defaults(func=cmd_inbox_show)

    p = sub.add_parser("inbox-set")
    p.add_argument("--branch", required=True)
    p.add_argument("--kind", choices=["local", "remote"], default="remote")
    p.add_argument("--mark", required=True, choices=["cull", "keep", "investigate", "note", "clear"])
    p.add_argument("--note", default="")
    p.add_argument("--tip", default=None)
    p.set_defaults(func=cmd_inbox_set)

    p = sub.add_parser("inbox-clear")
    p.add_argument("--branch", default=None)
    p.add_argument("--kind", default=None)
    p.set_defaults(func=cmd_inbox_clear)

    p = sub.add_parser("inbox-act")
    p.set_defaults(func=cmd_inbox_act)

    args = parser.parse_args()
    try:
        return args.func(args)
    except GitMapError as e:
        print(f"error: {e}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
