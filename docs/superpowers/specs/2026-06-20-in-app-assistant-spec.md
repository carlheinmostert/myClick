# Spec — the in-app Assistant (tier-1 support triage, Claude-powered, escalates to human Support)

Status: DRAFT — designed 2026-06-20 (grill-with-docs session). The architectural decision and its bounding invariants are recorded in [ADR-0012](../../adr/0012-in-app-assistant-third-party-llm-bounded-by-tiered-consent.md); the vocabulary is in [CONTEXT.md](../../../CONTEXT.md). This spec is the buildable feature definition. It is the source for the tracking issue on Project #4.

## Table of contents

1. [Problem statement](#1-problem-statement)
2. [Solution](#2-solution)
3. [User stories](#3-user-stories)
4. [Design decisions](#4-design-decisions)
5. [Implementation decisions (modules)](#5-implementation-decisions-modules)
6. [Testing decisions](#6-testing-decisions)
7. [Out of scope](#7-out-of-scope)
8. [Further notes & open items](#8-further-notes--open-items)

---

## 1. Problem statement

A myClick user who is confused — *"why was this face blurred?"*, *"how do I opt my child into the class Click?"*, *"is my data safe?"* — has nowhere to turn inside the app except an "About / Help / Contact" screen and an email to support that a human answers within 24 hours. For the common questions that is slow and expensive: the founder (then a VA) answers the same how-do-I and why-did-that-happen questions over and over. And for the *rare, dangerous* questions — a custody dispute, "someone enrolled my child without my consent" — there is no guided, safe path to the human who must handle them; the user is left to compose a cold email and hope.

Meanwhile the whole product rests on a precise privacy promise ("the company holding the servers cannot decrypt anything sensitive"; "no third-party SDKs, no tracking"), so any help feature must not quietly become the thing that breaks that promise.

## 2. Solution

An in-app **Assistant**: a grounded, tier-1 **support-triage** layer that answers from myClick's own product knowledge and hands off to human **Support** whatever it cannot — or must not — resolve. It is a triage layer, not an agent with hands.

- It answers the common questions instantly, in the founder's voice, from a curated knowledge base — and only from that base (it escalates rather than guessing).
- It recognises the dangerous question classes and routes them straight to a human, calmly, without ever trying to adjudicate them.
- It is powered by Anthropic-hosted Claude under zero-retention terms, called server-side from a blind edge function, bounded by a tiered-consent model that keeps the privacy promise honest (full rationale and invariants in [ADR-0012](../../adr/0012-in-app-assistant-third-party-llm-bounded-by-tiered-consent.md)).

Two tiers (Model 2 — there is no zero-flow tier; the opt-in gates *account access*, not *whether anything leaves*):

- **Basic Help** — default, every user from first launch. The user's typed question goes to Claude; the system attaches no account metadata. Generic answers.
- **Detailed Help** — explicit opt-in. Additionally attaches the user's **Layer 1** account metadata so answers are account-specific, bounded by the consent-authority rule.

## 3. User stories

**Discovery & first run**
1. As a confused user, I want a Help entry point inside the app, so that I can get unstuck without leaving for email.
2. As a privacy-conscious user, I want to be told *before my first Help message* that my messages are sent to Anthropic-hosted Claude and not retained, so that I can decide knowingly.
3. As a user, I want the first-run disclosure to warn me not to include other people's names or details, so that I do not over-share by reflex.
4. As a user, I want to start using Basic Help without any setup, so that help is available immediately.

**Basic Help (generic)**
5. As a parent, I want to ask "why do faces get blurred?", so that I understand the obscuring rule.
6. As a new user, I want to ask "how do I create a Click?", so that I can set up my family or class.
7. As a parent, I want to ask "how do I opt my child into a Click?", so that they get recognised.
8. As a school staffer, I want to ask "how does Mode B import work?", so that I can process a DSLR shoot.
9. As a user, I want to ask "is my data safe / what do you store?", so that I get a true, source-backed answer rather than marketing.
10. As a user, I want the Assistant to answer in plain, warm, honest language, so that it matches the rest of the product.
11. As a user, I want the Assistant to say "I don't know — let me get a human" when a question is outside its knowledge, so that I'm never given a confident wrong answer.

**Detailed Help (account-aware, opt-in)**
12. As a parent, I want to opt into Detailed Help, so that the Assistant can answer using my actual Clicks and opt-ins.
13. As a parent who opted in, I want to ask "why was my child blurred?" and get "their opt-in is still pending in Greenfield 3B", so that I know the specific cause.
14. As a parent, I want to revoke the Detailed Help opt-in at any time, so that I stay in control of what is shared.
15. As an admin who opted in, I want Detailed Help about *my own* account state, so that I get specific help without exposing other families.
16. As a parent, I want to be sure that opting in never sends another family's child's details to a third party, so that my consent only covers what is mine to give.

**Escalation**
17. As a user whose question the Assistant can't resolve, I want a one-tap handoff to human Support, so that I'm not stuck.
18. As a user, I want to explicitly ask for a human at any time, so that I'm never trapped with the bot.
19. As a distressed parent in a custody situation, I want the Assistant to route me straight to a human without trying to advise me, so that a sensitive matter is handled by a person.
20. As a user reporting "someone enrolled my child without consent", I want immediate human escalation, so that the safeguarding case reaches a person fast.
21. As a user, I want to be told clearly that my matter has been handed to a human and what happens next, so that I'm not left wondering.
22. As the founder/Support, I want each escalation to arrive as a tracked GitHub issue plus an email notification, so that nothing falls through the cracks.
23. As the founder/Support, I want the GitHub issue and the notification email to contain no child names, account identifiers, or transcript, so that I never create a durable PII leak in a third-party tracker.
24. As the founder/Support, I want to click from the notification to a secure place that resolves the escalation token to the actionable detail, so that I can actually work the case.
25. As the founder/Support, I want the most sensitive classes (custody/pause/abuse) to put only a bare stub in GitHub, so that nothing sensitive is ever written there.
26. As the founder/Support, I want the actionable case record to auto-expire, so that conversation context does not quietly become a permanent store.

**Cost & fairness**
27. As a free user, I want Help to be free, so that I can learn to use the app without paying.
28. As the business, I want Help rate-limited per user with higher limits for Pro, so that cost and abuse stay bounded.

**Truthfulness & safety**
29. As a user, I want the Assistant's answers about privacy to match exactly what the public "what we store / what we send" page says, so that the two never contradict.
30. As the business, I want the Assistant unable to coach anyone through an internal support procedure (e.g. a biometric pause), so that processes requiring human verification stay human.

## 4. Design decisions

These are locked from the grill; the rationale and the invariants that make the third-party call defensible are in [ADR-0012](../../adr/0012-in-app-assistant-third-party-llm-bounded-by-tiered-consent.md).

- **Spine = tier-1 support triage** (job B); help/onboarding Q&A is its knowledge (job A). An acting-agent (C) and a diagnostic helper (D) are parked as possible later capabilities, not built now.
- **Brain = Anthropic-hosted Claude**, called **server-side from a blind edge function**, **zero-retention**. The app never holds a Claude key.
- **Two tiers, Model 2.** Basic Help (typed question only, all users) / Detailed Help (opt-in adds Layer 1 metadata). No zero-flow tier; the opt-in gates account access.
- **Layer 2 is architecturally excluded.** Photos, faces, embeddings, per-capture recognition results never go to Claude — the system cannot decrypt them and will not.
- **Consent-authority rule** governs *system-attached* data: send only what the opted-in user has standing to consent for (own account state + personally-guarded children); reduce anything about other people's children to identifier-free aggregates before it leaves.
- **Free-text is disclosed, not scrubbed.** A mandatory first-run disclosure plus an inline nudge against other people's details; user-typed content is treated as user-volunteered.
- **Grounded, retrieval-only, escalate-on-miss.** The Assistant answers only from a curated user-facing KB; an out-of-KB question is an escalation, not a guess.
- **Fidelity rule.** The KB asserts only what the protocol and public claims actually say (including the honest concessions); the public "what we store / what we send" page and the Assistant draw from one source of truth.
- **Two KB zones.** A user-facing KB the model retrieves from; internal support runbooks walled off from the model entirely.
- **Escalation triggers (five):** mandatory-human class, can't-resolve, user-asks-for-human, needs-hands-the-Assistant-doesn't-have, and KB-miss.
- **Mandatory-human class** (fixed list): custody/guardianship disputes, the biometric-pause request, "someone enrolled my child without consent", legal/safety/abuse. Always handed to a human, never advised on, regardless of model confidence.
- **Escalation mechanics:** a blind edge function mints an Escalation token, opens a PII-free GitHub tracking issue, and emails Support a PII-free notification linking to it; the actionable detail lives in an ephemeral, auth-gated, server-side case record keyed by the token (auto-expiring). Sensitive classes put only a bare stub in GitHub. The app never holds a GitHub token.
- **Cost:** Help is free for everyone, rate-limited per user; Pro gets higher limits.
- **Disclosure update ships with the feature:** the public "what we store" page becomes "what we store / what we send."

## 5. Implementation decisions (modules)

Sketched as deep modules with simple, testable interfaces. No file paths or code — those drift.

- **AssistantKB (retrieval).** Input: a user query. Output: the relevant grounded passages, or an explicit *no-match*. Encapsulates the curated user-facing KB and the grounding/escalate-on-miss decision. Deep and stable; the KB content changes but the interface does not.
- **ContextAssembler (privacy-critical).** Input: the current tier (Basic/Detailed) and local app state. Output: the sanitised context payload that may be sent. Enforces the consent-authority rule — guardianship-scoping own-children detail and reducing foreign-children data to identifier-free aggregates — and attaches nothing at the Basic tier. This is the module the privacy promise lives or dies on.
- **MandatoryHumanClassifier (safety guardrail).** Input: the user's message (and minimal signal). Output: whether it falls in a mandatory-human class. A hard-coded guardrail evaluated independently of the model's own answer; a positive result forces escalation and suppresses any advisory response.
- **InferenceBroker (blind edge function).** The client → edge function → Claude path. Holds the Claude key server-side, runs zero-retention, returns an answer plus a resolution classification (resolved vs escalate-class). The client never sees a provider key.
- **EscalationService (blind edge function).** Input: an escalation request (token-mintable). Effects: mint the Escalation token, create the PII-free GitHub issue (bare stub for sensitive classes), send the PII-free email notification, write the ephemeral auth-gated case record keyed by the token. Side-effects are mockable for tests.
- **DisclosureGate.** Tracks first-run disclosure acknowledgement and the Detailed Help opt-in/revoke state. Gates the first Help message and every Detailed Help call.
- **RateLimiter.** Per-account caps with Basic/Detailed and free/Pro variants.
- **AssistantUI.** The Help surface on the existing About/Help/Contact screen: the conversation, the tier/opt-in control, the explicit escalate affordance, and the handoff confirmation. A thin surface over the modules above.

The four privacy/safety-critical deep modules are **ContextAssembler**, **MandatoryHumanClassifier**, **EscalationService**, and **AssistantKB**.

## 6. Testing decisions

Test external behaviour, never implementation detail.

- **ContextAssembler** (heaviest coverage): a Basic-tier payload contains *no* account metadata; a Detailed-tier payload for a guardian contains their own guarded children's relevant state; a Detailed-tier payload for an admin with a pending-approvals queue contains *no* foreign child identifiers — only aggregates (counts/states). These are the consent-authority guarantees, asserted as black-box behaviour.
- **MandatoryHumanClassifier:** custody / biometric-pause / "enrolled my child without consent" / abuse phrasings all yield escalate-and-do-not-advise; benign phrasings do not trip it. False-negatives are the dangerous failure and get the most cases.
- **EscalationService:** the produced GitHub issue body and the notification email contain no child names, account identifiers, or transcript; sensitive classes produce a bare stub; the case record holds the detail, is keyed by the token, is auth-gated, and expires.
- **AssistantKB:** an in-KB question returns grounded passages; an out-of-KB question returns *no-match* (which the caller turns into an escalation); the KB cannot assert a privacy claim absent from its source (fidelity).
- **DisclosureGate / RateLimiter:** the first Help message is blocked until disclosure is acknowledged; Detailed Help is blocked unless opted in; limits apply per tier and per plan.

Prior art: the existing RPC idempotency/state-stamp tests and the on-device bench/SimRig patterns are the closest analogues for black-box behavioural testing in this codebase.

## 7. Out of scope

- **On-device model** (Apple Foundation Models) for a future zero-flow Basic Help — v2.
- **Self-hosted open model** on the blind relay — only the fallback if Claude proves insufficient or its terms change.
- **Acting-agent (job C)** and **diagnostic helper (job D)** — parked.
- **A dedicated ticketing tool** — GitHub issues are the v1 tracking surface.
- **Authoring the KB content itself** — a separate piece of work (the "safe content docs"); this spec defines the system that consumes them.
- **Minors compliance resolution** — flagged for the DPIA / privacy lawyer (see below).
- **Premises-encryption / metadata-hiding** — unrelated v2 protocol items.

## 8. Further notes & open items

- **Minors (open compliance item).** Account holders can be 16-17 (age-16 handover) and would send their own words to Anthropic via Basic Help on first launch; Anthropic's minor-directed-service requirements and POPIA/GDPR children's provisions apply, and account-holder age may not currently be captured. Carried to the DPIA / privacy-lawyer engagement, with a design hook (an age affirmation in the first-run disclosure). Not resolved by this spec.
- **Disclosure page.** Updating the public "what we store" → "what we store / what we send" is a launch dependency of this feature, per the CLAUDE.md rule that a feature owns its brand-spirit changes.
- **One source of truth.** The KB, the public privacy page, and ADR-0012 must stay consistent; KB updates ride feature changes.
