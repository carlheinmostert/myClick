## Summary

<!-- What changed, and why. Plain English — one or two sentences is fine. -->

## Base branch

<!-- Delete the line that does not apply. -->

- [ ] **Tier 1 — feature into integration:** this PR merges `feat/*` (or `fix/*`) into an `integ/*` branch. CI does not run on this tier yet; simulator tests are the author's job before marking ready.
- [ ] **Tier 2 — integration into staging:** this PR merges `integ/*` into `staging`. The **Build & test (iOS simulator)** check must go green before merge. Staging branch protection applies.

See [docs/engineering/git-pr-integration-workflow.md](../docs/engineering/git-pr-integration-workflow.md) for the full two-tier flow. Active stack + test status: [integration wave board](../docs/engineering/integration-wave-board.md).

## Stack (Tier 2 only)

<!-- Stack inventory + device test rows: docs/engineering/integration-wave-board.md (wave board).
     Link merged Tier-1 PRs here; update the wave board when tests pass/fail. -->

**Merged Tier-1 PRs in this wave:** <!-- e.g. #580, #581, #582 -->

**Open Tier-1 PRs not yet in this build:** <!-- optional backlog: #583 -->

## Device test checklist

<!-- Tier 1: list tests for this slice only (B1, B2…).
     Tier 2: link to each merged PR's checklist, or copy grouped sections below.
     On fail after merge: fix on feat branch, merge to integ again — see workflow doc §13. -->

**Build number:** <!-- e.g. 1128 from Settings > About, or the .dev install stamp -->

**Install branch:** <!-- e.g. integ/light-table-wave-july -->

### This slice / Feature <!-- name or PR # -->

- [ ] 1 — <!-- e.g. Light Table — five-band layout in portrait -->
- [ ] 2 — <!-- e.g. Peanut handles — icon + count readable on Camera edges -->

### Smoke (Tier 2 — whole build)

- [ ] App launches; no crash on Camera / Stream / Light Table

**Wave item (if any):** <!-- e.g. F14, LT-3 — link to handover row or issue -->

## CI and draft status

- [ ] **Draft** — work in progress; not asking for review or merge yet.
- [ ] **Ready for review** — simulator suite green locally (or CI green for Tier 2).
- [ ] **Docs-only** — no iOS build expected; CI will report green with no heavy build.

**Notes:** <!-- Optional: migrations pending, held for device feel-test, superseded by #NNN, etc. -->

## Issues

<!-- Use Refs #NNN (does not auto-close) unless merge should close the issue. -->

Refs #
