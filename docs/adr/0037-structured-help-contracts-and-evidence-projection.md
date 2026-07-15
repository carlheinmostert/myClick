# ADR 0037 — Structured Help contracts and evidence projection

## Table of contents

1. [Status](#status)
2. [Context](#context)
3. [Decision](#decision)
4. [Three-layer truth model](#three-layer-truth-model)
5. [Contract and evidence rules](#contract-and-evidence-rules)
6. [Help-safe projection](#help-safe-projection)
7. [PR and merge-gate lifecycle](#pr-and-merge-gate-lifecycle)
8. [Backfill and activation](#backfill-and-activation)
9. [Consequences](#consequences)
10. [Alternatives considered](#alternatives-considered)
11. [Amendment (2026-07-15) — Contract accuracy under agent authorship](#amendment-2026-07-15--contract-accuracy-under-agent-authorship)

## Status

Accepted, 2026-07-10. Carl locked the model in the structured Help-contract workshop. Enforcement may activate only after the complete user-facing backfill validates, load-bearing evidence exists, blocking discrepancies are resolved, and private cross-repo credentials are installed.

Amendment proposed 2026-07-15 (awaiting owner review) — see [Amendment (2026-07-15) — Contract accuracy under agent authorship](#amendment-2026-07-15--contract-accuracy-under-agent-authorship): a pre-projection accuracy stage that test-anchors load-bearing facts because contracts are authored by AI agents re-deriving behavior, not by the developer who wrote the code. It does not change the accepted decision until reviewed.

## Context

ADR-0036 separated human-authored product Help from the private app tree. That isolation is necessary, but it creates a drift problem: a user-visible behavior can change in code while the Help corpus continues to describe the old behavior. Letting Help read private implementation or internal decision documents would fix drift by breaking the privacy and authoring boundary. Generating Help prose from code would preserve neither founder voice nor honest explanation.

The product therefore needs a narrow, reviewable bridge from implementation to Help. It must distinguish shipped behavior from plans, carry evidence rather than finished prose, expose no private implementation detail, and block contradictions instead of silently choosing whichever source looks newest.

## Decision

Every user-facing feature or module has a small `help-contract.yaml` beside its implementation. The contract records current observable behavior, factual narrative seeds, honest limits, failure behavior, Help atom mappings and evidence. It is implementation evidence for Help authors; it is not the Help corpus.

The full contracts remain in the private app repository. A deterministic allowlisted projection enters `myclick-help` through a visible pull request. Human authors use the projected facts to review and edit Help atoms. The public Help pack never contains full contracts, evidence paths, discrepancy records or review metadata.

## Three-layer truth model

The system has three deliberately different layers:

1. **Implementation contract** — current observable behavior beside code, with test and code evidence. `implemented` describes what ships. `planned` is separate and never feeds live Help.
2. **Decision narrative** — protocol, ADRs, founding brief, UX decisions and other records explain intended guarantees and why choices were made.
3. **Help corpus** — human-authored user guidance in `myclick-help`, written in founder voice and published through Review Mode and the explicit publication gate.

No layer wins a conflict automatically. Code may contain a defect; a protocol may be stale; Help may overclaim; a brief may describe superseded behavior. A contradiction becomes a stable machine-readable discrepancy. A load-bearing discrepancy blocks enforcement or merge until a human records the decision and links the resolving commit.

## Contract and evidence rules

The canonical schema is versioned JSON Schema. Each module contract has:

- a stable contract id, title, wave and `owns` globs;
- `implemented.since_build`;
- factual seeds: purpose, mental model, why the behavior works this way, honest limits and failures;
- stable fact ids, statements, roles and screens;
- code and automated-test evidence;
- a separate `planned` object;
- Help atom, concept and icon mappings.

Every fact has evidence. Ordinary visible UI facts may cite implementation code. Privacy, security, recognition, permission, retention, destination and other load-bearing claims must cite at least one real automated test. Validators confirm evidence paths exist, ownership globs do not overlap, behavior-bearing inventory has no unexplained gaps, and exclusions carry specific reasons.

Changed-file impact checks map a user-visible implementation change to its owning contract. The app PR must update that contract or carry a specific `help-impact: none` explanation. A generic exemption is invalid.

## Help-safe projection

The projection allowlists only:

- stable contract and fact ids;
- current user-visible statements and factual narrative seeds;
- honest limits and user-safe failures;
- roles, screens, concepts, icons and Help atom ids;
- build identifiers and deterministic fact hashes.

It excludes code paths, test paths, planned behavior, discrepancy evidence, security-sensitive implementation detail and candid engineering notes. Leakage checks fail the build if an internal path or forbidden field crosses the boundary.

`myclick-help` records, per fact, the exact hash and atoms a human reviewed. When an app fact changes, automation may update only the projected evidence on a pull-request branch. The old acknowledgement no longer matches, so Help validation reports drift. It never guesses semantic edits and never writes directly to either repository's `main`.

## PR and merge-gate lifecycle

For an app feature:

1. The feature changes implementation, tests, its contract, and any triggered brand/protocol narrative in the same feature scope.
2. App CI validates schema, semantics, evidence, ownership, inventory, discrepancies, deterministic projection and changed-file impact.
3. A changed load-bearing fact requires a linked `myclick-help` PR.
4. Cross-repo automation uses a narrowly installed GitHub App to open or update a visible Help projection PR.
5. The app PR cannot merge while required Help evidence is absent, a load-bearing discrepancy is open, or the cross-repo credential is unavailable.

For Help:

1. Help CI validates the projection allowlist and atom ids.
2. Every projected fact must have a reviewed hash-to-atom acknowledgement.
3. Changed hashes create explicit drift requiring author review.
4. User-facing atom changes remain preview-first in Review Mode.
5. `/help-publish-approved` remains the explicit publication gate.

The merge gate's stable app check name is `Help contract`. Branch protection is enabled only after activation prerequisites pass; settings are not changed destructively by this implementation.

## Backfill and activation

Enforcement must not imply complete coverage while old features remain uncontracted. The initial backfill therefore covers all existing user-facing files before activation, in five review waves:

1. Navigation and app shell.
2. Capture, import and recognition.
3. Light Table, editing and destinations.
4. Clicks, roles, enrolment and premises.
5. Stream, notifications, Settings and Help.

The inventory validator must report zero ownership gaps and overlaps. Open load-bearing discrepancies or missing test evidence keep enforcement disabled, even if schema and projection CI are already installed. This is a fail-loud activation barrier, not a silent downgrade.

## Consequences

- Product Help remains human-authored while gaining implementation-backed drift detection.
- Feature agents must update a small local contract whenever user-visible behavior changes.
- Load-bearing claims become test obligations.
- Planned work cannot leak into live Help through the evidence path.
- Cross-repo work is visible as linked PRs, not bot commits to `main`.
- A real contradiction pauses delivery for a human decision instead of being papered over.
- The full backfill and ownership inventory add maintenance cost, but that cost makes coverage claims auditable.
- Private-repo projection automation requires one narrowly scoped GitHub App and two Actions secrets.

## Alternatives considered

- **Generate Help directly from code or contracts.** Rejected: factual seeds are not user-ready explanation, and generation would flatten founder voice and honest nuance.
- **Store full contracts in `myclick-help`.** Rejected: leaks private implementation structure and expands the future Assistant's reading boundary.
- **Treat protocol or code as automatically authoritative.** Rejected: either can be wrong or stale; silent precedence would bless defects.
- **Enable enforcement after a partial pilot.** Rejected: it would advertise completeness while legacy behavior remained invisible.
- **Allow automation to update Help `main`.** Rejected: removes review, hides semantic drift and violates the visible-PR publication model.
- **Use PR labels without module contracts.** Rejected: labels express intent but cannot provide stable facts, evidence, ownership or deterministic drift hashes.

## Amendment (2026-07-15) — Contract accuracy under agent authorship

Proposed 2026-07-15, awaiting owner review. This amendment does not change the accepted decision above; it closes a trust-root gap the original model left implicit.

**Gap — authorship is not authority.** The decision treats a `help-contract.yaml` as implementation evidence and treats the fact of contract authorship as adequate grounding for a projected fact. That implicitly assumes the contract is a faithful self-report by the developer who wrote the code, someone with first-hand knowledge of what the code does. In practice the author is an AI agent re-deriving behavior by reading the code — the same act that produces a Help atom, and wrong in the same ways. Authorship therefore confers no authority: the agent stating the fact has no more ground truth than the agent that would write the Help.

The existing controls do not catch this. A confidently wrong fact still carries a stable id, a well-formed statement, a citable evidence path and a valid deterministic hash; it projects clean and a human may acknowledge it. The drift hash only detects *change* — an acknowledged fact whose hash later moves — never a fact that was wrong the first time it was written. Nothing in the model tests the fact against the behavior it claims. This is a trust-root gap: the chain of hashes and acknowledgements is only as true as the root fact an author first asserted.

**Fix — a pre-projection accuracy stage.** Before a contract's facts become eligible for projection, they pass an accuracy stage that grounds each fact in something stronger than its author's confidence. The stage runs in the app repository, on the feature PR, ahead of the [Help-safe projection](#help-safe-projection) allowlist.

- **Load-bearing facts are test-anchored.** Privacy, security, recognition, permission, retention and destination facts are not trusted until an automated test asserts *exactly* the stated behavior. This strengthens the rule in [Contract and evidence rules](#contract-and-evidence-rules) — that load-bearing claims must cite an automated test — from "cite a test path that exists" to "cite a test that asserts the statement"; an unrelated passing test no longer satisfies the obligation. Where a load-bearing claim has no such test, writing that test is the stage's work, not a follow-up: the fact stays untrusted, and therefore unprojectable, until the asserting test exists and passes.
- **Ordinary UI facts get adversarial verification.** A visible UI fact still cites implementation code, but citation alone no longer clears it. A second agent, given only the fact and its cited evidence, attempts to refute the fact from that evidence; only facts that survive the attempt are projected. Separating the author agent from the verifier agent keeps one reading error from both writing and blessing the same fact.
- **Owner sign-off remains, reserved for load-bearing facts.** Human acknowledgement in `myclick-help` is unchanged and stays required for load-bearing facts. The accuracy stage does not replace the human; it ensures the human signs off on a test-anchored fact rather than an agent's unverified assertion.

A fact that fails its stage — a load-bearing claim with no asserting test, or a UI fact the verifier refutes — is a fail-loud accuracy barrier of the same kind as an open load-bearing discrepancy: it blocks projection and merge until resolved rather than degrading to a warning.
