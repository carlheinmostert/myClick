# ADR 0049 — Open-source licensing: MPL 2.0 for code, CC BY 4.0 for the specification

*Status: **Proposed (2026-07-21). Awaiting Carl's decision — nothing here is settled.** CLAUDE.md carried "Apache 2.0 or MPL 2.0 (decide at repo creation)" as an open question for fourteen months while a public repo shipped under MPL 2.0 and `backlog.md` recorded the choice as DONE. This ADR exists because that split — a decision acted on in public but never recorded as a decision — is exactly the gap ADRs are for. It lays out the two candidate licences honestly, recommends **MPL 2.0 for code and CC BY 4.0 for the specification document**, names what that choice does NOT protect against (more than the current one-line rationale admits), and flags two housekeeping gaps that need fixing whichever licence wins. It is engineering-informed reasoning, **not legal advice**. Relates to [ADR-0003](0003-open-source-posture-private-working-public-mirror.md) (the private-working / public-mirror split this licenses), the founding brief's §6 trust stack, and `backlog.md` §1 (open-source housekeeping) and §2 (trademark clearance, where the fork-naming question actually belongs).*

## Table of contents

1. [Context](#1-context)
2. [What is actually true today](#2-what-is-actually-true-today)
3. [The decision required](#3-the-decision-required)
4. [The comparison, question by question](#4-the-comparison-question-by-question)
5. [The specification is a document, not code](#5-the-specification-is-a-document-not-code)
6. [Recommendation, per repository](#6-recommendation-per-repository)
7. [What this choice does not protect against](#7-what-this-choice-does-not-protect-against)
8. [Two gaps that need closing either way](#8-two-gaps-that-need-closing-either-way)
9. [Revisit triggers](#9-revisit-triggers)
10. [Legal-adjacent, not legal](#10-legal-adjacent-not-legal)
11. [Relates to](#11-relates-to)

## 1. Context

myClick's credibility rests on auditability. The founding brief's trust stack and [ADR-0003](0003-open-source-posture-private-working-public-mirror.md) both make the same promise: a researcher or a careful parent can read the privacy-critical code and the protocol spec and check that we did what we claim. "Publish auditable code and the protocol spec; develop privately" is the settled posture.

A licence is how that promise is made legally real. Publishing source without an explicit licence grant is not generosity — under default copyright it is **all rights reserved**. Readers may look, but have no clear right to copy, compile, fork, or quote. For a product whose entire pitch is "check us," shipping code that a cautious auditor's lawyer would tell them not to touch is a bad look, and it is the state any unlicensed public repo lands in by default.

CLAUDE.md listed the licence as undecided ("Apache 2.0 or MPL 2.0 — decide at repo creation") until July 2026. That line was not stale-because-forgotten. It was stale **because it had been answered elsewhere and never written down as a decision**. Repairing that gap is the point of this ADR.

## 2. What is actually true today

Worth stating plainly, because the picture is not what either the stale CLAUDE.md line or a quick glance suggests. Verified against GitHub and `origin/main` on 2026-07-21:

| Repository | Visibility | Licence | Notes |
|---|---|---|---|
| **`myClick`** (private working) | Private | None | No `LICENSE` file anywhere in the tree. Correct — the README says "Do not add an open-source LICENSE to this repo," and it carries Cat's equity terms. |
| **`myclick-protocol`** (public spec) | **Public** | **MPL 2.0** | Live and public. Holds `PROTOCOL.md`, `README.md`, `SECURITY.md`, `CONTRIBUTING.md`. The README states the copyleft-lite rationale. Reference implementation listed as "to come" — so today the MPL covers a prose document and nothing else. |
| **`myclick-ios`** (intended public mirror) | **Private** | None | Last pushed 2026-05-29, four days before ADR-0003 consolidated the app into `myClick/ios/`. A stale shell. **Not live, not public.** |
| **`myclick-help`** | Private | None | Postdates ADR-0003's two-repo framing; inherits whatever the app mirror gets if any of it is ever published. |

Three consequences follow, and they change the shape of the decision:

- **The choice is already public, in one place.** MPL 2.0 is live in `myclick-protocol`, quoted in its README's privacy framing, and recorded in `backlog.md` as resolved. Reversing it means relicensing a public repo and retracting a published copyleft claim.
- **The app code is not published, so nothing has to be relicensed.** The good news. The "already live without a licence" risk is **prospective, not current** — it is the state `myclick-ios` would land in if it flipped public as it stands, not a hole open today. Applying a licence before the flip is clean application, not a relicence.
- **The one thing that IS published is arguably mis-licensed.** MPL 2.0 is a software licence sitting on a ~13-section English document. See §5.

## 3. The decision required

**Carl has approved recording this decision. He has not yet picked the licence.** What needs a call:

1. **Code licence — MPL 2.0 or Apache 2.0?** Governs the iOS app mirror, the server E2EE module, and the protocol repo's future reference implementation.
2. **Specification licence — keep MPL 2.0 on `PROTOCOL.md`, or add CC BY 4.0 for the document text?**
3. **Copyright holder — Carl personally, or a to-be-formed entity?** (§8, and cheapest to answer now.)

## 4. The comparison, question by question

Run as though the choice were open, so this records reasoning rather than ratifying a fait accompli.

### 4.1 Auditability: neither licence helps, and we should say so

Auditability comes from **publishing** source, not from licensing it. Under both Apache 2.0 and MPL 2.0 a reader may read, compile, diff, and publish findings. On "someone can check we did what we claim," the two are **identical**. Any copy implying the licence is what makes us auditable is overclaiming.

The one genuine difference is second-order: MPL extends the audit surface to **forks**. Modify a covered file and MPL §3.2 obliges you to publish that modified file, so a downstream fork stays checkable. Apache does not. That is real, and it is the only auditability argument that survives scrutiny — and it is narrower than it sounds (§4.2).

### 4.2 The fork protection is real but substantially narrower than claimed

The current rationale in `backlog.md` — "keeping forks honest about what they changed" — overstates what MPL delivers. Four holes, worst first:

- **File-level scope is the big one.** MPL 2.0 covers *files*, and §3.3 expressly permits combining covered files with proprietary code in a Larger Work. A hostile fork need not touch a single covered file to gut the privacy guarantee: add a capture path that bypasses the pipeline, add a post-processing stage, or — easiest — **swap the CoreML model file** for one with a permissive threshold. Behaviour changes completely; §3.2 never fires. The exact scenario the rationale claims to close is comfortably achievable under MPL.
- **Copyleft does not enforce itself.** It is a lawsuit someone must notice, fund, and be willing to file in whichever jurisdiction the fork operates. A pre-revenue solo founder in SA realistically cannot. Treat MPL as deterrent and signal, not mechanism.
- **The "similar name" half is not copyright at all.** It is trademark. Both licences explicitly withhold trademark rights — Apache §6 and MPL §2.3(b). Neither does anything about a confusingly-named fork. That belongs to the attorney engagement in `backlog.md` §2, where it already sits.
- **App Review is a stronger gate than the licence.** A hostile fork of an iOS biometrics app must clear App Review under its own developer account with its own privacy nutrition label — a far higher bar than any licence term.

Net: keep MPL for what it *does* do — a fork that edits the pipeline in place must show its edit — and stop claiming more than that in public copy. The `myclick-protocol` README's current sentence is defensible but sits right at the edge; it should be scoped when the licence is confirmed.

### 4.3 The Apache patent grant matters much less here than it looks

Two things are commonly got wrong, and both cut against Apache in this configuration.

**MPL 2.0 has a patent grant too.** §2.1(b) grants patent rights over the covered software and §5.2 is a patent-retaliation termination clause. "Apache has a patent grant, MPL doesn't" is simply false. Apache's is broader, more explicitly drafted, and instantly recognised by corporate legal departments — but the difference is degree, not kind.

**The direction of the risk is wrong.** An outbound patent grant protects *users of our code* from *us*. The real patent risk in biometrics is **inbound** — face recognition is a crowded, heavily-patented field. Neither licence gives myClick any defence there.

**The inbound-hygiene benefit is nil.** Apache's grant is most valuable when outside contributors submit code and you want their patent rights conveyed automatically. `CONTRIBUTING.md` in the protocol repo says the opposite in terms: the engineering is closed during the founding period. There are no contributors to take grants from.

There is a mild argument the other way: if myClick ever files a patent on consent-scoped recognition, Apache's broad irrevocable grant to all users is harder to live with than MPL's narrower one. Probably moot, but it points the same direction. **Weight this consideration near zero for now.** It re-inflates if contributions open post-v1.0.

### 4.4 Ecosystem norms favour Apache, but the cost of ignoring them is small here

The Swift/iOS norm is overwhelmingly permissive: Swift itself and the corelibs are Apache 2.0 with the Runtime Library Exception; swift-nio, swift-log and swift-collections are Apache 2.0; Alamofire, SnapKit and `supabase-swift` are MIT; Supabase itself is Apache 2.0. MPL is rare in iOS, the notable exception being Firefox for iOS — Mozilla's own.

But the goodwill cost of swimming against that norm **only bites if you want a contributor pipeline**, and we explicitly do not. "Audit, don't contribute" is already written and public. You cannot lose contributor goodwill you have declined to solicit.

Two real costs remain, plus one non-cost worth killing now:

- *Real:* **downstream integration friction.** If a school-MIS vendor or hardware partner ever wants to embed RecognitionKit, MPL triggers a legal review Apache would not. Modest — MPL sits on most corporate allowed-lists as weak copyleft — but non-zero.
- *Real:* **MPL's per-file notice duty** (§3.1, Exhibit A) is more load-bearing than Apache's, and we currently satisfy it nowhere. See §8.
- *Not a cost:* **the App Store copyleft objection.** That is the VLC/GPL problem and it does not apply. MPL 2.0 is file-level, and §3.3 expressly permits distributing a Larger Work under other terms. Firefox for iOS ships under MPL on the App Store today. Someone will raise this; it is answerable in one sentence.

## 5. The specification is a document, not code

This is the part of the current arrangement that is genuinely wrong, and the reason the spec repo gets its own answer.

MPL 2.0 is a *software* licence. Its operative machinery — "Source Code Form", "Executable Form", "Larger Work", the §3.2 duty to publish modified files — is drafted for code and is close to meaningless applied to prose. What is the Executable Form of `PROTOCOL.md`? Today the repo is a ~13-section English document under a code licence, and the README already promises a reference implementation, so the repo will genuinely be mixed.

Comparable projects are inconsistent, so there is no norm to defer to: Matrix puts Apache 2.0 on its spec (the same category error), the Noise spec is public domain, W3C uses a purpose-built permissive document licence, IETF uses its own Trust Legal Provisions, and Signal's protocol docs have no clear open licence at all.

**Proposal: CC BY 4.0 for the specification text; MPL 2.0 retained at the repo root for code.** Split-by-file-type licensing in a mixed repo is normal and unambiguous, stated in the README and in a header at the top of `PROTOCOL.md`.

CC BY specifically, and not the other CC variants:

- **CC BY 4.0** lets a researcher quote the spec in a paper, or a school's DPO paste sections into a DPIA, without a licensing conversation. That serves the audit story directly — these are precisely the readers the trust stack is courting.
- **Not CC BY-SA** — it would force their derivative document under share-alike terms. Friction aimed at the wrong people.
- **Not any ND variant** — NoDerivatives blocks translation, and SA has eleven official languages.
- **Not any NC variant** — NonCommercial is notoriously ambiguous and is not considered an open licence.

## 6. Recommendation, per repository

**Confirm MPL 2.0 for all code, add CC BY 4.0 for the specification document, keep the private repo explicitly proprietary.** The three repos have three different jobs and should not carry the same licence.

| Repository | Proposed | Why |
|---|---|---|
| **`myClick`** (private working) | **No open-source licence, ever.** Add an explicit "All rights reserved — proprietary and confidential" notice in place of silence. | The README's "do not add a LICENSE here" is correct and stays. Silence and explicit reservation are legally similar, but for a repo carrying Cat's equity terms the explicit line is worth having and costs nothing. |
| **`myclick-ios`** (public code mirror) | **MPL 2.0, applied before it flips public.** | Nothing is published yet, so this is clean application rather than a relicence. Must land with per-file headers (§8) — the flip is the deadline. |
| **`myclick-protocol`** — spec text | **CC BY 4.0.** | It is a document. MPL's machinery does not describe it, and CC BY removes friction for exactly the researchers and DPOs we want reading it. |
| **`myclick-protocol`** — code | **MPL 2.0 (retained at repo root).** | The reference implementation is promised; the root licence is already correct for it. |
| **`myclick-help`** | Follows the app mirror if any of it is ever published; otherwise proprietary. | Not addressed by ADR-0003; flagged here so it is not forgotten. |

The honest ordering of reasons for MPL over Apache, strongest first:

1. **It is already public.** MPL 2.0 is live, quoted in a public README's privacy framing, and recorded as resolved. Switching now means relicensing a public repo, retracting a published copyleft claim, and explaining why. Path-dependency is a legitimate tiebreaker precisely when the merits are close — and here they are close.
2. **The narrow copyleft benefit is the one that matches the brand.** "Modifications to the privacy-critical files must themselves be published" is a true sentence we can put on a marketing page, provided it is scoped honestly (§4.2). Apache offers no equivalent. For a product positioned as "check us," extending the check to forks is on-message.
3. **Apache's headline advantage is near-zero in this configuration.** No contributors, no patents held, and the real patent exposure is inbound and unaddressed by either licence.

**The case for Apache, stated fairly:** if the licence were being chosen fresh today with no history, the Swift ecosystem-norm argument would be strong, and Apache is the lower-friction, better-recognised default. It is a genuinely defensible choice, not a wrong one. What tips it is history and brand fit, not technical merit.

**A middle path exists and is deliberately not taken yet:** MPL for the app and privacy-critical modules, Apache for anything split out for reuse. Defensible, but "one licence, stated once" is worth something to a trust-first brand. Hold it in reserve for the partner scenario in §9.

## 7. What this choice does not protect against

Recorded verbatim because the current one-line rationale oversells it, and because being straight about limits is the house voice:

- **A similarly-named competing app.** Trademark, not copyright. Both licences explicitly withhold trademark rights.
- **A fork that adds files rather than modifying covered ones** — including swapping the CoreML model or adding a bypass capture path. MPL is file-level; this hole is wide, and it is the specific scenario the rationale claims to close.
- **Anything, without enforcement.** Copyleft requires noticing the violation and funding a lawsuit.
- **Code being wrong.** A licence is not an audit. The brief's own trust stack lists a paid third-party audit at R500k MRR; neither the licence nor publication substitutes for it.
- **A competitor reading the public code and reimplementing from scratch.** Copyright covers expression, not method.
- **Runtime data handling.** Licences govern code redistribution. POPIA/GDPR obligations are an entirely separate track.

## 8. Two gaps that need closing either way

Both are independent of which licence wins.

**No per-file licence headers anywhere in `ios/`.** The whole subtree on `main` was grepped for `SPDX-License-Identifier`, MPL Exhibit A text, and Apache header text — **zero hits**. This matters *more* under MPL than under Apache, because MPL operates file by file and §3.1's notice duty attaches per file. Without headers, file-level copyleft is materially harder to assert on a file that has been copied out of the repo. Add Exhibit A or an `SPDX-License-Identifier: MPL-2.0` line to source files **before the mirror flips public**. This is the concrete gap created by choosing MPL and never following through, and the publish gate ADR-0003 describes is the natural place to enforce it.

**Fix the copyright holder line before Cat contributes code.** Relicensing later requires the copyright holder's consent. While Carl is sole author that is a one-person decision; once a cofounder contributes, joint authorship makes any future relicence — including the Apache switch under §9 — substantially harder. Decide now whether the holder is Carl personally or a to-be-formed entity, and record it here. **This is the cheapest it will ever be to get right**, and the window closes the day Cat commits code.

## 9. Revisit triggers

Concrete conditions that would reopen the code-licence choice:

- **A school-MIS or hardware partner wants to embed RecognitionKit.** MPL adds a legal-review step Apache would not. This is where the §6 middle path comes off the shelf.
- **Contributions open after v1.0 and outside contributors actually arrive.** Apache's inbound patent grant and its ubiquity start to matter for real.
- **A patent filing on consent-scoped recognition.** Would want a deliberate look at the outbound grant's breadth.

## 10. Legal-adjacent, not legal

This is engineering-informed reasoning. Licence selection is a legal question with commercial consequences, and it has not been reviewed by a lawyer.

It also intersects with work already in flight: the confusing-fork scenario is a trademark problem, and the reason it is a trademark problem is the trademark carve-outs in both licences. An attorney is already engaged (or being engaged) for the six-jurisdiction trademark work per `backlog.md` §2. The cheapest correct move is **three short line items added to that existing engagement**, not a separate one:

1. Confirm MPL 2.0 is appropriate for the app and modules.
2. Confirm CC BY 4.0 for the specification document, and the split-by-file-type structure in a mixed repo.
3. Fix the copyright holder — Carl personally or an entity — before a second author contributes.

Treat §6 as the default to implement once Carl signs off, unless the attorney says otherwise.

## 11. Relates to

- **[ADR-0003](0003-open-source-posture-private-working-public-mirror.md)** — establishes the private-working / public-mirror split and the per-release publish gate. This ADR licenses what that one publishes, and §8's header requirement belongs in that gate.
- **`backlog.md` §1** (open-source housekeeping — the `DONE / MPL 2.0` row this ADR turns into a recorded decision) and **§2** (trademark clearance — where the fork-naming question actually lives).
- **`docs/myClick_founding_brief.md` §6** — the trust stack, including the paid third-party audit that the licence does not substitute for.
- **CLAUDE.md** — the "open-source by default" and "Apache 2.0 or MPL 2.0 (decide at repo creation)" lines; the latter was removed in July 2026 and this ADR is its replacement. On acceptance, CLAUDE.md's licence line should be updated to point here.
- **`docs/HANDOVER.md`** — deprecated and unmaintained; still carries the stale "Apache 2.0 or MPL 2.0" line. Deliberately left alone.
