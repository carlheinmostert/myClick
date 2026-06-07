#!/usr/bin/env bash
# Report whether the warm bench's recognition pipeline is behind origin/staging,
# i.e. whether there is NEW app code the bench hasn't been rebuilt on.
# Prints "NEW CODE" (+ the commit list) or "UP TO DATE". Read this before spinning,
# tell Carl what it says, and let him decide whether to --pull.
set -uo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
GIT_COMMON_DIR="$(git -C "$SCRIPT_DIR" rev-parse --path-format=absolute --git-common-dir)"
MAIN="$(dirname "$GIT_COMMON_DIR")"
WARM="$MAIN/.claude/worktrees/bench-warm"

[[ -d "$WARM" ]] || { echo "FATAL: warm bench worktree missing at $WARM" >&2; exit 1; }
git -C "$WARM" fetch -q origin 2>/dev/null || echo "WARN: could not fetch origin (offline?) — comparing against last-known origin/staging"

behind="$(git -C "$WARM" rev-list --count HEAD..origin/staging 2>/dev/null || echo 0)"
if [[ "${behind:-0}" -gt 0 ]]; then
  echo "NEW CODE: warm bench is $behind commit(s) behind origin/staging:"
  git -C "$WARM" log --oneline --no-decorate HEAD..origin/staging 2>/dev/null | sed 's/^/  /'
  echo "Run spin-workbench.sh --pull to rebuild on this pipeline (else it keeps the current code)."
else
  echo "UP TO DATE: warm bench matches origin/staging — no new recognition code."
fi
