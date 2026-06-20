# ADR 0012 — The in-app Assistant calls a third-party LLM (Anthropic Claude), bounded by tiered consent, zero-retention, and an architectural Layer-2 exclusion

*Status: Proposed (2026-06-20). myClick's posture is "no third-party SDKs, no analytics, no tracking" and "the company holding the servers cannot decrypt anything sensitive," with a deliberately short public "what we store" page. We want an in-app Assistant — a tier-1 support layer that answers from product knowledge and escalates what it cannot (or must not) resolve to human Support. The contentious part is that the Assistant is powered by **Anthropic-hosted Claude**, a third party, which on its face stretches the no-third-party spirit. This ADR records that decision and — more importantly — the invariants that bound it so it stays consistent with the privacy promise. The full feature design lives in a companion design doc; the vocabulary lives in [CONTEXT.md](../../CONTEXT.md). Relates to [PROTOCOL.md §5](https://github.com/carlheinmostert/myclick-protocol) (what the server can/cannot see) and the founding brief's support model.*

## Table of contents

1. [Context](#1-context)
2. [Decision](#2-decision)
3. [The bounding invariants](#3-the-bounding-invariants)
4. [Why this is consistent with "no third-party SDKs"](#4-why-this-is-consistent-with-no-third-party-sdks)
5. [Consequences](#5-consequences)
6. [Considered alternatives](#6-considered-alternatives)
7. [Open items](#7-open-items)
8. [Relates to](#8-relates-to)

## 1. Context

Support already exists in the product plan as a human channel: founder-handled, 24h SLA for the first six months, then a VA at ~50 tickets/week, reached by email-to-support, with an "About / Help / Contact" screen. The one load-bearing case is the **co-parent biometric pause** (custody disputes), which the data model already annotates as "v1: support-triggered" (`set_biometric_pause`).

What did not exist was any automated layer in front of that human channel, and the obvious way to build one — a capable conversational assistant — collides with three standing rules: "No third-party SDKs. No analytics, no tracking," "Privacy is the product," and the marketing value of a short "what we store" page. A naive "send the user's question and their child's data to OpenAI" would be brand-ending. The design grill (2026-06-20) worked the tension down to a shape that keeps the promise honest.

## 2. Decision

Build the **Assistant**: a grounded, tier-1 **support-triage** layer (not an agent with hands), powered by **Anthropic-hosted Claude** called **server-side** from a blind edge function. It ships in two tiers:

- **Basic Help** (default, every user from first launch): the user's *typed question* is sent to Claude; the system attaches **no account metadata**. Generic answers.
- **Detailed Help** (explicit opt-in): additionally attaches **Layer 1** account metadata (the social/institutional graph the server already sees per PROTOCOL.md §5.3) so answers are account-specific.

There is therefore **no zero-flow tier** ("Model 2"): even Basic Help leaves the device, so the opt-in gates *account access*, not *whether anything leaves*. This is a deliberate product choice favouring a conversational default over the strongest possible "nothing leaves" story.

## 3. The bounding invariants

These are what make the third-party call defensible; they are not optional polish.

1. **Layer 2 is architecturally excluded.** The actual photos, faces, embeddings, and per-capture recognition results never go to Claude — not by policy but because the system is built so the company itself cannot decrypt them. Sending them would mean breaking E2EE, which breaks it for everyone.
2. **Zero retention.** The Claude calls run under Anthropic's commercial terms: inputs are not trained on and nothing is retained after the response. This is categorically different from an analytics SDK, whose purpose is to retain and profile.
3. **Consent-authority rule.** Detailed Help may send only the Layer 1 data the opted-in user has standing to consent for — their own account state and the children they personally guard. Anything about other people's children (e.g. an admin's pending-approvals queue) is reduced to identifier-free aggregates before it leaves. No third party ever receives another family's child identifier through *system-attached* data.
4. **Free-text is disclosed, not scrubbed.** User-typed content can contain anyone's PII; it is treated as user-volunteered (as with emailing support), governed by a mandatory first-run disclosure plus an inline nudge against including other people's details. Scrubbing is rejected as lossy and falsely reassuring.
5. **Grounded, fidelity-bound, two-zone knowledge.** The Assistant answers only from a curated **user-facing KB** and **escalates on miss** rather than improvising; the KB asserts only what the protocol and public claims actually say (including the honest concessions), so the public privacy page and the Assistant are one source of truth. **Internal support runbooks are walled off** from the model so it cannot coach a user through a process designed to require human verification.
6. **Escalation never leaks and never adjudicates the dangerous cases.** A fixed **mandatory-human class** (custody/guardianship disputes, biometric-pause, "someone enrolled my child," legal/safety/abuse) is always handed straight to human Support and never advised on, regardless of model confidence. Mechanically, the blind edge function mints an **Escalation token**, opens a **PII-free GitHub tracking issue**, and emails Support a **PII-free notification** linking to it; the actionable detail lives in an **ephemeral, auth-gated, server-side case record** keyed by the token (auto-expiring), never in GitHub or email. Sensitive classes put only a bare stub in GitHub.

## 4. Why this is consistent with "no third-party SDKs"

The "no third-party SDKs" rule is a *client* rule about the app not bundling code that phones home to trackers. The Claude call is made **server-side from our own blind edge function**, so no third-party SDK ships in the client, and there is no background telemetry. What remains is a deliberate, reasoned stretch of the *spirit* of data-minimalism, justified by: the feature is user-invoked (not ambient tracking); it runs zero-retention; the KB content is already open-source (so feeding architecture to the model leaks nothing); and the deflection value directly reduces the human-support load. The honest accounting is that the short public page becomes a **"what we store / what we send"** page — and that disclosure update ships *with* this feature, per the CLAUDE.md rule that a feature owns its brand-spirit changes.

## 5. Consequences

- **The public "what we store" page becomes "what we store / what we send,"** with a plain-English Claude/zero-retention disclosure. Launch dependency, not a follow-up.
- **A mandatory first-run disclosure** gates a user's first Help message.
- **A blind edge function** is added that brokers Claude calls and escalation (token mint, PII-free GitHub issue, PII-free email, ephemeral case record). The app never holds a Claude key or a GitHub token.
- **A curated, fidelity-bound KB** must be authored and kept in sync with the protocol/claims as they change (it rides feature changes).
- **Cost is borne for all users, rate-limited** (Pro gets higher limits); Help is free because deflection saves human-support time and paywalling support is self-defeating.
- **Escalation classes** include a fifth trigger — escalate-on-KB-miss — alongside mandatory-human, can't-resolve, user-asks, and needs-hands.

## 6. Considered alternatives

- **On-device model only (Apple Foundation Models).** The strongest privacy story (nothing leaves), rejected as the v1 default because of the device-coverage gap (A17+/newer iOS) against an iPhone-12 floor and a lower capability ceiling. Retained as the natural path for a future on-device Basic Help.
- **Self-hosted open model on the blind relay.** The fallback if Claude proves insufficient or its terms change; more infra/cost, deferred.
- **Other third-party LLM APIs (e.g. OpenAI).** Rejected; the deciding factor for Anthropic is the zero-retention / no-training commercial posture, which is what makes a consented metadata call defensible rather than tracking.
- **A zero-flow Basic tier (Model 1: static FAQ / on-device, with Claude only behind the opt-in).** Considered and explicitly *not* chosen — the product call (Model 2) was to give every user the conversational assistant by default, accepting the loss of the "nothing leaves unless you opt in" promise.

## 7. Open items

- **Minors.** Account holders can be 16-17 (age-16 handover) and would send their own words to Anthropic via Basic Help; Anthropic's minor-directed-service requirements and POPIA/GDPR children's provisions apply, and account-holder age may not currently be captured. Flagged as an **open compliance item for the DPIA / privacy-lawyer engagement**, with a design hook (an age affirmation in the first-run disclosure). Not resolved here.
- **Ticketing maturity.** GitHub issues are the v1 tracking surface; a dedicated support tool is a v2 question.
- **Companion design doc + Library registration.** The full feature spec (surfaces, prompts, KB structure, rate-limit values) is authored separately and registered in the Document Library.

## 8. Relates to

- **CONTEXT.md** — the Assistant vocabulary (Assistant, Support, Basic/Detailed Help, Escalation token, mandatory-human class, consent-authority rule).
- **PROTOCOL.md §5** — what the server can and cannot see (Layer 1 is the already-conceded metadata; Layer 2 is the E2EE sacred layer this ADR permanently excludes).
- **Founding brief** — the support model (email-to-support, 24h SLA), the co-parent biometric pause as the load-bearing case, and the "what we store" page as a marketing asset.
- **CLAUDE.md** — "no third-party SDKs / no tracking," "privacy is the product," and "a feature owns its brand-spirit and protocol updates."
