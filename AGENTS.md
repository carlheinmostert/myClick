# AGENTS.md

Operating notes for automated agents working in this repository. Project-wide
product, brand, and engineering conventions live in [CLAUDE.md](CLAUDE.md) — read
that first. This file only adds environment/runtime notes that CLAUDE.md does not
cover.

## Table of contents

1. [Cursor Cloud specific instructions](#cursor-cloud-specific-instructions)

## Cursor Cloud specific instructions

This repo is a private founding monorepo. The **shipping product is the native
iOS app** (`ios/`), which requires macOS + Xcode and therefore **cannot be built
or run in the Linux Cloud VM**. The following components are also macOS-only and
cannot run here: `ios/RecognitionKit/` (SwiftPM, Vision/CoreML), the Swift test
bench / Verdict server (`ios/testbench/runner/`, pinned `platforms: [.macOS(.v14)]`),
`ios/fastlane`, and `scripts/sync-bench-roster.sh` (uses `xcrun devicectl`). The
iOS CI (`.github/workflows/ios-ci.yml`) runs on a self-hosted macOS runner. A full
product end-to-end test is not possible in the cloud environment.

### What DOES run on Linux (and how)

The base image already provides `node`, `npm`, `pnpm`, `python3`, and
`google-chrome`. There are **no dependency manifests** anywhere (no
`package.json`, `requirements.txt`, `Gemfile`, etc.): the Python doc tooling uses
only the stdlib, and the Node scripts self-bootstrap via `npx -y` (needs network
on first use). So there is nothing to `install`; the startup update script is a
no-op by design.

- **Marketing + invite site** (`web/`): fully static, no build step. Serve with
  `python3 -m http.server 8000 --directory web`. The core user-facing surface is
  the Click-invite universal-link landing page at `/join/`; it decodes the invite
  entirely client-side from the URL (`code`, base64url `c` = Click name,
  base64url `i` = inviter). Example:
  `/join/?code=INV7QF2&c=<b64url>&i=<b64url>` renders
  "`<inviter>` invited you to join `<Click>` on myClick." A link with no `code`
  renders "This invite link looks incomplete." See `web/README.md`.
- **Document Library** (`docs/library/`): regenerate with
  `python3 scripts/build-library.py` (from repo root), then serve
  `docs/library/` over http. `library.json` is the source of truth for grouping;
  the generator is deterministic (regenerating produces no git diff if the
  manifest is unchanged). See CLAUDE.md "Every document has a home in the Library".
- **Wave-status / bug board** (`docs/wave-status/`): `viewer.html` reads
  `wave-status.json` directly (no build). Serve per the workspace rule:
  `python3 -m http.server 8791 --directory docs/wave-status` then open
  `viewer.html`. The separate integration board under `docs/engineering/` is
  regenerated with `python3 scripts/build-wave-board.py` (this rewrites
  `integration-wave-board.json` + `wave-board-viewer.html` — treat those as
  generated output, do not hand-edit).

### Known caveats

- **Diagram builder is broken as committed.** `node scripts/build-diagrams.mjs`
  passes `-p <tmp>/puppeteer.json` to `@mermaid-js/mermaid-cli` but never writes
  that file, so it fails immediately ("puppeteer.json doesn't exist"). Chrome in
  the container would also need `--no-sandbox`. The committed
  `docs/data-model-diagrams.html` is the pre-rendered output; do not expect the
  builder to run cleanly in the cloud VM without a code fix.
- **Supabase backend** (`supabase/`) is not runnable out of the box: a local
  stack needs the Supabase CLI + Docker + Deno (none preinstalled), and per
  `supabase/README.md` the project is normally managed via the dashboard/branches,
  not a full local stack. The SQL/pgTAP test gate is blocked on Docker.
- **No lint/test suite runs on Linux.** iOS tests are XCTest (macOS); the only
  backend tests are pgTAP (`supabase/tests/*.test.sql`) which need Docker/psql.
