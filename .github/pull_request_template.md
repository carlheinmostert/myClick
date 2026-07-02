## Summary

<!-- What changed, and why. Plain English — one or two sentences is fine. -->

## Base branch

<!-- Delete the line that does not apply. -->

- [ ] **Tier 1 — feature into integration:** this PR merges `feat/*` (or `fix/*`) into an `integ/*` branch. CI does not run on this tier yet; simulator tests are the author's job before marking ready.
- [ ] **Tier 2 — integration into staging:** this PR merges `integ/*` into `staging`. The **Build & test (iOS simulator)** check must go green before merge. Staging branch protection applies.

See [docs/engineering/git-pr-integration-workflow.md](../docs/engineering/git-pr-integration-workflow.md) for the full two-tier flow.

## Device test checklist

<!-- Fill in when this PR is ready for Carl's eyes. Skip for docs-only or Tier-1 stacking PRs. -->

**Build number:** <!-- e.g. 1128 from Settings > About, or the .dev install stamp -->

**Surfaces to hit:**

- [ ] <!-- e.g. Light Table — strip, loupe, publish drain -->
- [ ] <!-- e.g. Viewfinder — capture, post-shutter review -->
- [ ] <!-- e.g. Stream — feed scroll, timeline spine -->

**Wave item (if any):** <!-- e.g. F14, LT-3 — link to handover row or issue -->

## CI and draft status

- [ ] **Draft** — work in progress; not asking for review or merge yet.
- [ ] **Ready for review** — simulator suite green locally (or CI green for Tier 2).
- [ ] **Docs-only** — no iOS build expected; CI will report green with no heavy build.

**Notes:** <!-- Optional: migrations pending, held for device feel-test, superseded by #NNN, etc. -->

## Issues

<!-- Use Refs #NNN (does not auto-close) unless merge should close the issue. -->

Refs #
