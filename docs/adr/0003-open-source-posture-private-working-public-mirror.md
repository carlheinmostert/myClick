# ADR 0003 — Open-source posture: private working repo, public code mirror

*Status: Accepted (2026-06-03). Amends the "develop in public from day one" principle in CLAUDE.md.*

## Table of contents

1. [Context](#1-context)
2. [Decision](#2-decision)
3. [Alternatives considered](#3-alternatives-considered)
4. [Consequences](#4-consequences)

## 1. Context

myClick's credibility rests on the *auditability of the privacy-critical code and the cryptographic protocol* — a researcher or a careful parent can verify that embeddings never leave the device, that unconsented faces are not persisted, and that the crypto is what we claim. CLAUDE.md states "open-source by default" and "develop in public from day one."

"Develop in public from day one" conflates two different things: publishing auditable *code and spec* (which earns trust) with conducting the *development process* — issues, comments, triage, work-in-progress — in public (which earns no extra trust and carries real cost). Three forces argue against a public process: a growing body of confidential business/legal records (cofounder agreement, NDA, cap table, trademark filings, DPAs) that must never become public; responsible disclosure (unpatched vulnerabilities in a biometrics app must not be discussed publicly); and founder throughput.

Git history is permanent: any private content that shares a history with a repo that later goes public is a leak risk. For a children's-privacy brand, such a leak is existential.

## 2. Decision

Two repositories, by role — no renames, no history surgery:

- **`myClick` — the private working repository.** Everything lives here: the iOS app code (under `ios/`), issues, the managed-issues bot and board, all engineering and product docs, the founding brief, and business/legal records. It is confidential and is **never published**.
- **`myclick-ios` — the public code mirror.** It receives clean, code-only snapshots of `myClick/ios/` on a release cadence, gated by a pre-publish secret scan. One-directional; issues disabled.

Because `myClick` is never published, the confidential material (brief, agreements, issues, candid comments) is safe by construction, and only curated code flows outward.

Amend the CLAUDE.md principle from "develop in public from day one" to **"publish auditable code and the protocol spec; develop privately."** The recognition and crypto code remain fully auditable via the mirror; only the process stays private.

## 3. Alternatives considered

- **Fully-public process** (the original literal reading). Rejected: no trust benefit beyond code/spec auditability; harms responsible disclosure; imposes founder cost; risks confidential business records sharing history with public-bound code.
- **Monorepo now, split the iOS app to public at month 6.** Rejected: error-prone history surgery at the highest-stakes moment; contradicts "no secrets in git history."
- **A four-way split** (separate private business repo, public mirror, public spec, private dev hub, with renames). Rejected as over-engineered: the two existing repos already carry the two roles needed; assigning roles beats restructuring.

## 4. Consequences

- Carl works in one private repo (`myClick`); issues, comments, and WIP are candid and private. The pressure of a public process is removed.
- Public auditability is preserved where it matters: the `myclick-ios` code mirror (and the protocol spec).
- The iOS app code is consolidated from `myclick-ios` into `myClick/ios/`; from then on all iOS development happens in `myClick`, and `myclick-ios` only receives publishes.
- New standing work: a per-release publish step (snapshot of `myClick/ios/` + secret scan) — a one-directional gate, far cheaper and safer than history surgery. Specified separately; built when the first release is cut.
- The managed-issues bot/skill is committed into `myClick/.claude/skills/` so the cloud Routine (which runs against `myClick`) can find it. Because `myClick` stays private and the skill folder is outside the published `ios/` subtree, there is no public-exposure concern.
- `myclick-protocol` is left untouched; its role is a separate, deferred decision.
- CLAUDE.md is updated to match; this ADR is the record.
