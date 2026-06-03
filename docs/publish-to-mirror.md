# Publishing to the public mirror (myClick/ios/ -> myclick-ios)

*Status: Design spec (2026-06-03). Implements the publish step of ADR-0003. Not yet built — built when the first release is cut.*

## Table of contents

1. [Purpose](#1-purpose)
2. [What gets published](#2-what-gets-published)
3. [Cadence](#3-cadence)
4. [The publish procedure](#4-the-publish-procedure)
5. [Secret-scan gate](#5-secret-scan-gate)
6. [Mirror repo settings](#6-mirror-repo-settings)
7. [Open decisions](#7-open-decisions)

## 1. Purpose

Per ADR-0003, `myClick` is the private working repo and `myclick-ios` is the public, auditable code mirror. This doc specifies how code flows from `myClick/ios/` to `myclick-ios` — one-directional, curated, and gated — so the privacy-critical code is publicly verifiable without ever exposing the private working history, issues, or business records.

## 2. What gets published

- The contents of `myClick/ios/` ONLY (the Xcode project: `MyClick/`, `MyClickTests/`, `RecognitionKit/`, `project.yml`, the iOS `.gitignore`).
- A `README` and `LICENSE` appropriate to the public repo (added at publish time).
- NOT published: anything outside `ios/` — `.claude/`, `docs/`, the founding brief, issues, board, business records, or any working-history commits.

## 3. Cadence

Published per App Store release (a shipped build), not per commit. The public mirror tracks "the code behind the binary you can install," which is the auditability promise.

## 4. The publish procedure

A scripted, one-directional snapshot (no working-history sync, per ADR-0003):

1. Tag the release in `myClick` (e.g. `ios-vX.Y.Z`).
2. Run the secret-scan gate (section 5) over `ios/` at that tag. Abort on any finding.
3. Export the tracked `ios/` tree at the tag (e.g. `git archive <tag>:ios`), overlay the public `README`/`LICENSE`.
4. Commit that snapshot to `myclick-ios` as a single release commit (message: the version + a link-free changelog), and tag it there.
5. Never push the private history; never open a path back from the mirror into `myClick`.

## 5. Secret-scan gate

Before any publish, scan the `ios/` snapshot for: hard-coded keys/tokens, signing material, real biometric test fixtures, internal URLs, and anything matching a secret-pattern set. Any hit aborts the publish. This is the one-directional safety gate that replaces the (forbidden) history surgery.

## 6. Mirror repo settings

- `myclick-ios` issues are disabled (development happens privately in `myClick`).
- No external write access; pull requests are not the contribution path for v1.
- Public visibility is flipped on at the chosen launch point (kept private until then).

## 7. Open decisions (settle at first publish)

- Whether `myclick-ios` starts its public life from a fresh, clean history (recommended) or retains its current early-build commits.
- The exact secret-scan tooling (e.g. gitleaks / trufflehog) and pattern set.
- README / LICENSE content for the public face (Apache-2.0 vs MPL-2.0 per CLAUDE.md).
- Whether the publish is run manually or via a script Carl triggers (no CI/CD on the private repo touches this).
