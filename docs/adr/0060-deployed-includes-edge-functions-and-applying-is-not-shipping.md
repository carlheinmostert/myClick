# ADR 0060 — "Deployed" includes the edge functions, and applying is not shipping

*Status: Accepted (2026-08-15). The word "deployed" had two holes in it, and both were paid for in the same week. **Hole one: edge functions were never deployed by anything.** There was no `supabase functions deploy` anywhere in [`.github/`](../../.github/) or [`scripts/`](../../scripts/) — only hand-typed commands sitting in handover docs. So a tag could apply every migration, apply every canonical function, sign a build and upload it to TestFlight, and the Deno functions on the other side of the same product would still be running whatever somebody last typed into a terminal by hand. That is exactly what happened to [PR #1171](https://github.com/carlheinmostert/myClick/pull/1171): it changed [`supabase/functions/_shared/email-core.mjs`](../../supabase/functions/_shared/email-core.mjs), the branch merged, the breaker deployed, and the invitation email kept sending the OLD copy, because "deployed" had never meant the functions. **Hole two: applying schema required shipping an app.** The `deploy-staging-*` tag was the only route to the staging database, so a console- or server-only change reached it by archiving, signing and uploading a build nobody had changed — the Organisation-portal breaker touched ZERO files under [`ios/`](../../ios/) and still shipped build 2589. **Decision: a third tag prefix, `apply-staging-*`, applies without shipping; and both applying prefixes deploy every edge function, verified by a live probe rather than a log line.** The coupling stays deliberately one-directional — shipping still forces the apply, because an app enforcing a licence against a database that never got the migration is broken in the field, while applying never forces a ship. The sharp edge is `verify_jwt`: 8 of the 13 `[functions.*]` blocks in [`supabase/config.toml`](../../supabase/config.toml) are `verify_jwt = false`, the CLI's only override is the blunt `--no-verify-jwt` that would flip all of them at once, and a redeploy defaulting to `true` 401s the cron drains — an outage that has already occurred, leaving invitations at `email_state = pending` forever while the console reported the invite as sent. So the job deploys from the repo root with `--project-ref` (the only way the CLI reads `config.toml`) and then PROVES the gates from outside, by calling each function with no `Authorization` header. Verified by hand on CLI 2.90.0 against staging before the job was written, including a negative control.*

## Table of contents

1. [Context](#1-context)
   - [1.1 The functions nobody deployed](#11-the-functions-nobody-deployed)
   - [1.2 The ship nobody wanted](#12-the-ship-nobody-wanted)
2. [Decision](#2-decision)
   - [2.1 Three prefixes: look, apply, ship](#21-three-prefixes-look-apply-ship)
   - [2.2 The coupling runs one way only](#22-the-coupling-runs-one-way-only)
   - [2.3 Deploy-all, enumerated from the directory](#23-deploy-all-enumerated-from-the-directory)
   - [2.4 verify_jwt is the sharp edge](#24-verify_jwt-is-the-sharp-edge)
   - [2.5 Proof by live probe, not by log line](#25-proof-by-live-probe-not-by-log-line)
   - [2.6 Why a function failure must not block the upload](#26-why-a-function-failure-must-not-block-the-upload)
3. [What the verification found](#3-what-the-verification-found)
4. [Alternatives considered and rejected](#4-alternatives-considered-and-rejected)
5. [Consequences](#5-consequences)
6. [Relates to](#6-relates-to)

## 1. Context

[ADR-0050](0050-canonical-function-files-one-file-per-function.md) made database functions canonical files and the deploy workflow automated getting them onto staging, in the only order that is safe: migrations, then canonical functions, then the app. That closed the gap between the repo and the database.

It left a gap between the repo and the **Deno runtime**, and a second one between "I need the schema applied" and "I want to ship an app".

### 1.1 The functions nobody deployed

myClick's edge functions are not incidental. They send every transactional email, drain the APNs dispatch queues, and shred R2 objects. Fourteen of them live under [`supabase/functions/`](../../supabase/functions/).

Nothing deployed them. A grep for `supabase functions deploy` across [`.github/`](../../.github/) and [`scripts/`](../../scripts/) returned nothing at all; the only occurrences in the repo were inside two handover documents, as commands for a human to type.

The failure mode this produces is silent, and it is not a mistake anyone can be blamed for — the pipeline simply did not model these artifacts. [PR #1171](https://github.com/carlheinmostert/myClick/pull/1171) changed the shared email module, CI went green, the breaker merged, the deploy tag ran and reported success. The invitation email kept sending the old copy for as long as nobody happened to remember. Every signal the pipeline emitted said "deployed".

`_shared/` makes it worse rather than better. It is imported by every function, so a one-line edit there changes the behaviour of all fourteen while touching none of their directories. There is no per-function change that a reader could notice.

### 1.2 The ship nobody wanted

The workflow header already reasoned carefully about coupling: the schema job is joined to the TestFlight job on purpose, so a failed apply blocks the upload rather than letting a build go out against a database that does not match it. That reasoning is correct and this ADR does not disturb it.

But it was implemented as a single tag prefix, which made the implication run both ways. `deploy-staging-*` applied schema **and** shipped, and it was the only prefix that applied anything, so any change needing the staging database had to buy a TestFlight build to get there.

`schema-check-*` already existed and had established the design language: a separate prefix makes "look" and "ship" different actions. It plans and applies nothing, so it could not help a change that needed to actually land.

The Organisation-portal breaker made the cost concrete. It touched zero files under [`ios/`](../../ios/). It shipped build 2589 — archived, signed, uploaded, and distributed to the test team — because applying its migrations left no other route. Every one of those minutes was spent on a binary identical in behaviour to the one before it.

## 2. Decision

### 2.1 Three prefixes: look, apply, ship

A third tag prefix, `apply-staging-*`, joins the two that exist. Each is strictly more than the one above it.

| Tag | Migrations + canonical functions | Edge functions | TestFlight |
|-----|----------------------------------|----------------|------------|
| `schema-check-*` | planned only | no | no |
| `apply-staging-*` | **applied** | **deployed** | no |
| `deploy-staging-*` | **applied** | **deployed** | **uploaded** |

`deploy-staging-*` and `schema-check-*` are unchanged in behaviour. The new prefix runs the existing schema job for real and is excluded from the TestFlight job by its own guard.

A practical consequence worth stating: only the TestFlight job runs on the self-hosted `chm-mac-mini`. The schema and edge-function jobs run on `ubuntu-latest`, so an `apply-staging-*` tag does not need Carl's desktop to be awake.

### 2.2 The coupling runs one way only

This is the part not to tidy up later.

**Shipping requires applying.** The hazard is real and unchanged: an app that enforces a licence against a database which never received the migration is broken in the field, for real accounts, at the shutter. So `deploy-staging-*` still applies first and still refuses to upload if the apply fails.

**Applying does not require shipping.** Schema can move ahead of the app safely, because migrations are additive and idempotent by house rule. There is no symmetric hazard to protect against.

So `apply-staging-*` is a strict subset of `deploy-staging-*`, never a parallel path with its own semantics. If the two ever need different schema behaviour, that is a signal something has gone wrong, not a feature.

The prefix tests are repeated literally in each `if:` rather than hoisted into one variable. This is forced, not lazy: **GitHub Actions does not expose the `env` context in a job-level `if:`**, so there is no variable to hoist them into. The in-step `case` re-asserts are kept, preserving the house pattern of checking the invariant where the action happens and not only in the gate above it.

### 2.3 Deploy-all, enumerated from the directory

The edge-function job deploys **every** function under [`supabase/functions/`](../../supabase/functions/), enumerated by the CLI from the directory itself.

Not a hand-list: it goes stale the first time somebody adds a function and forgets this file, and it goes stale silently, which is the same defect class [ADR-0050](0050-canonical-function-files-one-file-per-function.md) was written about.

Not a changed-files heuristic either, and this is the more interesting rejection. `_shared/` fans out across all fourteen functions, so "which functions changed?" is only answerable by walking the import graph. A heuristic that diffed directory names would have deployed nothing at all for PR #1171 — the exact change that motivated this work.

Deploy-all is idempotent. The CLI compares bundle hashes and prints `No change found in Function: <name>` for anything unchanged, skipping the upload. Being correct here costs seconds.

`--prune` is deliberately not passed. Pruning deletes functions that exist on the project but not locally, which converts a bad checkout into data loss.

### 2.4 verify_jwt is the sharp edge

Supabase puts a gateway in front of every edge function that, by default, rejects any request arriving without an `Authorization` header — before the function runs.

Eight of the thirteen `[functions.*]` blocks in [`supabase/config.toml`](../../supabase/config.toml) set `verify_jwt = false`, and they do so for sound reasons that are written down beside them: login runs while signed out, recovery-cancel travels by emailed link with no session, and the four dispatch drains are invoked by `pg_cron`/`pg_net` carrying a shared secret rather than a user JWT. Three of those blocks carry explicit warnings that a redeploy defaulting to `true` breaks them.

That warning is not theoretical. It has already caused an outage: `send-organisation-invitations` returning `UNAUTHORIZED_NO_AUTH_HEADER` left invitations at `email_state = pending` indefinitely while the console reported the invite as sent — a failure invisible from the product surface, because the console had no way to learn that the drain never ran.

The CLI's only per-deploy override is `--no-verify-jwt`, which is all-or-nothing and would flip every function in a deploy-all. So `config.toml` is not merely the tidy place to hold these flags — for a deploy-all it is the **only** place. And the CLI reads it only when invoked from the repo root with `--project-ref`, rather than against a linked project elsewhere. That invocation shape is therefore load-bearing, and the job says so where it is written.

The staging project ref is additionally asserted against a literal in the workflow. A repository variable is typed into a web form by a human and can be mistyped or repointed; a reviewed assertion cannot change without a diff somebody reads. Production `wmfunnzchykqkkeuqmev` is named explicitly and refused, so a grep for that ref finds the guard that keeps it unreachable.

### 2.5 Proof by live probe, not by log line

`Deployed Functions on project ...` proves the upload was accepted. It says nothing about the gate in front of the function, which is the property that has actually broken.

So after deploying, the job calls each function declared `verify_jwt = false` over the public URL with **no `Authorization` header**, and asserts the response does not carry the gateway's `sb-error-code: UNAUTHORIZED_NO_AUTH_HEADER`.

What counts as a pass is worth being explicit about, because the intuitive assertion is wrong. **A 401 or 403 from the function's own dispatch-secret check is the correct pass** — it means the request cleared the gateway and reached our code, which is the property under test. Asserting a 2xx would be demanding that these functions accept an unauthorised caller, which is the opposite of what they should do.

Both outcomes are HTTP 401, so the status code cannot discriminate between them. The discriminating signal is the `sb-error-code` header, which only the gateway sets:

- gateway rejected (**fail**): `401`, `sb-error-code: UNAUTHORIZED_NO_AUTH_HEADER`, body `{"code":"UNAUTHORIZED_NO_AUTH_HEADER",...}`
- function rejected (**pass**): `401`, no `sb-error-code`, body `{"error":"not authorized"}`

Both the expected gates and the probe targets are parsed out of `config.toml` — the same file the CLI read when deploying — so a function added tomorrow is covered with no edit to the workflow. Three ways the assertion refuses to pass vacuously: a transport failure fails, a `404` fails, and a parse yielding zero functions fails loudly rather than sailing through an empty loop.

The mirror assertion also runs. A function declared `verify_jwt = true` that answers an unauthenticated caller has quietly become public, and nothing else in CI would notice.

### 2.6 Why a function failure must not block the upload

The edge-function job fails loudly, and it is deliberately **not** in the TestFlight job's `needs:`.

The migration coupling exists for a specific reason: a shipped app can enforce a rule the database lacks, so a broken schema makes the **binary** wrong, and the binary is the thing that cannot be recalled once it reaches testers. An edge function is not on that path. It runs server-side, it is redeployable in seconds, and no property of the signed app depends on it having succeeded.

Blocking a signed build on a function deploy would trade a real and slow cost against a hazard that does not exist. The failure stays loud and is fixed on its own.

It does `needs:` the schema job, however, and that dependency is an ordering requirement rather than decoration: functions call RPCs, so a function must never arrive ahead of the migration that defines what it calls. This is the same argument [ADR-0050](0050-canonical-function-files-one-file-per-function.md) made one layer down.

## 3. What the verification found

Run by hand against staging (`gjwsgizrruxhviuffhqj`) on CLI **2.90.0** — the pinned version — before the job was written, because getting this wrong reproduces a known outage.

1. **The baseline contrast.** `passkey-list` (`verify_jwt = true`) with no auth header returns `401` with `sb-error-code: UNAUTHORIZED_NO_AUTH_HEADER`. `send-organisation-invitations` (`verify_jwt = false`) returns `401 {"error":"not authorized"}` with no `sb-error-code`. This contrast is what the assertion keys on, and it is why the status code alone is useless.
2. **A no-op deploy proves nothing.** The first redeploy printed `No change found in Function`, short-circuiting the upload — so it could not demonstrate anything about the metadata path. A bundle change was forced, producing a genuine `Deploying Function ... (script size: 770kB)`. The function still answered from its own body: **the CLI honoured `verify_jwt = false` from `config.toml` with no per-function argument.**
3. **Deploy-all enumerates correctly.** It bundled exactly the **14** function directories and skipped `_shared/` along with its three test files; those are pulled in only as dependencies where a function imports them. Afterwards, all 14 gates matched `config.toml` exactly — 8 `false`, 6 `true`.
4. **The probe passed on all 8** functions declared `verify_jwt = false`.
5. **A negative control failed as it should.** Pointed at a `verify_jwt = true` function, the probe reported the gateway rejection and exited non-zero — the assertion is not vacuous.

One correction to the record came out of this: the repo has **13** `[functions.*]` blocks with **8** at `verify_jwt = false`, not 12 and 7 as previously believed. `stream-blob-url` has no block at all and correctly inherits the `true` default.

## 4. Alternatives considered and rejected

**Reuse the main path's `ios/**`-changed gate on the tag path**, so a single tag decides for itself whether to ship. Rejected. On a tag push `github.event.before` is not meaningful, so the diff base would have to be the previous deploy tag — brittle, and it silently converts "ship it" into "maybe ship it", which is precisely the opposite of the principle that made `schema-check-*` a separate prefix. Two explicit prefixes beat one clever tag.

**Hoist the repeated prefix tests into one `env` variable.** Not available: GitHub Actions does not expose the `env` context in a job-level `if:`.

**Deploy only the functions whose files changed.** Rejected — see [2.3](#23-deploy-all-enumerated-from-the-directory). Correctness requires walking the import graph because of `_shared/`, and the heuristic would have missed the very change that motivated this ADR.

**Pass `--no-verify-jwt` per deploy.** Rejected: the flag is all-or-nothing and would flip all fourteen functions, including the six that must stay guarded.

**Trust the CLI's success line instead of probing.** Rejected. The line reports upload acceptance, not gate state, and gate state is what has actually broken in production before.

**Gate the TestFlight upload on the function deploy.** Rejected — see [2.6](#26-why-a-function-failure-must-not-block-the-upload).

**`--use-api` for server-side bundling.** Not adopted, though it is likely faster. The verification above was performed on the Docker bundling path, so CI runs the path that was actually verified. Revisit with a fresh probe if bundling time becomes a problem.

## 5. Consequences

- **"Deployed" now means schema and edge functions**, on both applying prefixes. The class of bug where merged function code silently never reaches the runtime is closed.
- **A server-only change no longer buys a TestFlight build.** `apply-staging-*` is the right tag for a migration, an RPC, an edge function, or email copy.
- **A red edge-function job is possible on a green ship.** Deliberate, per [2.6](#26-why-a-function-failure-must-not-block-the-upload) — check it separately after a deploy rather than assuming a green run covered it.
- **`config.toml` is now load-bearing for security, not merely for local dev.** A `verify_jwt` line added or removed there changes the live gate on the next apply. It should be reviewed with the same care as an `EXECUTE` grant.
- **The staging project ref is pinned in two places** — a repository variable and a literal in the workflow — and they must agree. This is intentional friction.
- **Deploy tags accumulate in a third flavour.** Clean up `apply-staging-*` tags as with the others.
- **Production is not covered.** This job targets staging only and refuses the production ref. A production function-deploy path is owed whenever the production lane is built out, and should not be bolted on by loosening this assertion.

## 6. Relates to

- [ADR-0050](0050-canonical-function-files-one-file-per-function.md) — canonical function files and the apply path this extends by one layer
- [ADR-0055](0055-organisation-commercial-entity-outside-the-encryption-boundary.md) — the account-notice drain, one of the `verify_jwt = false` functions
- [ADR-0056](0056-transactional-email-through-resend-a-named-sub-processor.md) — the email path whose copy went unshipped
- [ADR-0058](0058-addressed-invitations-and-per-photographer-flow.md) — the invitation drain whose `UNAUTHORIZED_NO_AUTH_HEADER` outage motivated the live probe
- [`.github/workflows/ios-deploy.yml`](../../.github/workflows/ios-deploy.yml) — the workflow
- [`supabase/config.toml`](../../supabase/config.toml) — the per-function `verify_jwt` declarations
- `.claude/skills/myclick-ci/SKILL.md` — the operator-facing description of the three prefixes
