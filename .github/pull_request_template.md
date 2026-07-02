## Summary

<!-- What changed, and why. Plain English — one or two sentences is fine. -->

## Base branch

<!-- Delete the line that does not apply. -->

- [ ] **Tier 1 — feature into integration:** this PR merges `feat/*` (or `fix/*`) into an `integ/*` branch. CI does not run on this tier yet; simulator tests are the author's job before marking ready.
- [ ] **Tier 2 — integration into staging:** this PR merges `integ/*` into `staging`. The **Build & test (iOS simulator)** check must go green before merge. Staging branch protection applies.

See [docs/engineering/git-pr-integration-workflow.md](../docs/engineering/git-pr-integration-workflow.md) for the full two-tier flow.

## Stacked in this build

<!-- **Tier 2 (`integ/*` → `staging`):** fill the table — one row per feature merged into this integration branch.
     **Tier 1 (`feat/*` → `integ/*`):** delete this table; put your feature in one row under "This PR adds" below instead.
     **Single feature straight to staging:** delete this entire section. -->

| Label | Feature | Branch | Draft PR | What to look for |
| --- | --- | --- | --- | --- |
| A | | `feat/` | # | |
| B | | `feat/` | # | |
| C | | `feat/` | # | |

**This PR adds (Tier 1 only):** <!-- e.g. Label B — matrix rain on Clicks rows. Links to integ PR #NNN. -->

## Device test checklist

<!-- Number tests by stack label (A1, A2, B1…) so a failure maps back to one feature branch.
     Tier 1: test only this slice. Tier 2: copy each feature's tests from its draft PR, grouped below. -->

**Build number:** <!-- e.g. 1128 from Settings > About, or the .dev install stamp -->

**Install branch:** <!-- e.g. integ/light-table-wave-july -->

### Feature A — <!-- short name -->

- [ ] A1 — <!-- e.g. Light Table — five-band layout in portrait -->
- [ ] A2 — <!-- e.g. Peanut handles — icon + count readable on Camera edges -->

### Feature B — <!-- short name -->

- [ ] B1 — <!-- e.g. Clicks list — matrix rain on streaming rows -->

### Smoke (whole build)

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
