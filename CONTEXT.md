# myClick

Glossary for myClick. The canonical glossary for **persisted storage entities** (Account, Person, Click, Membership, OptIn, Embedding, Premises, Licence, Subscription) lives in [docs/data-model.md](docs/data-model.md) and is not duplicated here. This file holds terms that the data model does not — currently the in-app **Assistant** feature, under active design.

## Language

### Assistant feature

**Assistant**:
The in-app tier-1 support layer. Answers a user's question from myClick's own product knowledge, and hands off to human **Support** when it cannot resolve. A triage layer, not an agent with hands.
_Avoid_: chatbot, AI helper, bot, copilot.

**Support**:
The human-staffed help channel reached by **Escalation** — founder-handled with a 24h SLA for the first 6 months, then a VA. Owns load-bearing cases the Assistant must never decide alone (e.g. the co-parent biometric pause / custody disputes).
_Avoid_: helpdesk, customer service (fine as prose, but "Support" is the canonical noun); never conflate with "support bot".

**Escalation**:
The handoff from **Assistant** to **Support** when the Assistant cannot (or must not) resolve a query itself. Mechanically: a blind-server edge function mints an **Escalation token**, opens a PII-free GitHub tracking issue, and emails Support a PII-free notification linking to it. No child identifiers, account identifiers, or transcript ever enter GitHub or the notification email.

**Escalation token**:
The reference (e.g. `ESC-7QF2`) that ties a PII-free GitHub issue and notification to the identifying case context, which lives elsewhere (never in GitHub/email).

**Mandatory-human class**:
A fixed set of escalation categories the **Assistant** must never advise on and must hand straight to **Support** regardless of model confidence — custody/guardianship disputes, the biometric-pause request, "someone enrolled my child without consent," and legal/safety/abuse reports. For these, even the GitHub issue is a bare stub; all detail stays out-of-band.

**Deflection**:
The Assistant resolving a query end-to-end without **Escalation**. The metric the triage spine optimises for.

**Basic Help**:
The default Assistant tier, available to every user from first launch. Conversational Claude over generic product knowledge: the user's **typed question** is sent to Anthropic-hosted Claude (zero-retention), but the system attaches **no account metadata** (no Layer 1). Answers are generic, not account-specific. (Model 2: there is no zero-flow tier — even Basic leaves the device; the opt-in gates *account access*, not *whether anything leaves*.)

**Detailed Help**:
The explicit opt-in Assistant tier. On top of **Basic Help**, it additionally attaches **Layer 1** account metadata to the Claude call (under zero-retention terms) so answers can be account-specific. The opt-in gates *account access*, not whether anything leaves (everything already leaves at the Basic tier). Bounded by the **consent-authority rule** and permanently excludes Layer 2 (the E2EE photos / faces / embeddings) — that exclusion is architectural, not a policy toggle.
_Avoid_: "Level 2" / "Layer 2" for this tier (collides with the E2EE sacred layer); "premium help".

**Consent-authority rule**:
The boundary on what **Detailed Help** may send: only the Layer 1 data the opted-in user has standing to consent for — their own account state and the children they personally **guard**. Anything about other people's children (e.g. an admin's pending-approvals queue) is reduced to identifier-free aggregates (counts, states) before it leaves the device. No third party ever receives another family's child identifier.

## Relationships

- The **Assistant** escalates to **Support** (one direction; Support does not route back through the Assistant).
- The **Assistant** draws on product knowledge (the help / onboarding content of job A) to achieve **Deflection**.
- **Support** owns the cases the **Assistant** is forbidden from deciding (the biometric pause, anything touching guardianship/custody).

## Example dialogue

> **Dev:** "If a parent asks the **Assistant** why their child was blurred, does it answer?"
> **Domain expert:** "It explains the *rule* — faces are obscured unless they're in an active Click's roster at that place. It does not look at the actual photo or the actual child; that's the E2EE layer it can't see. If the parent is reporting that recognition is broken, that's an **Escalation**."

## Flagged ambiguities

- "AI assistant" was used loosely for four different products (help guide / support triage / acting agent / diagnostics). Resolved: the **Assistant** is the support-triage spine (job B); help Q&A is its knowledge, not a separate thing; acting-agent and diagnostics are parked.
- "support" was overloaded between the human channel and the new automated layer. Resolved: **Support** = humans; **Assistant** = the automated tier-1 in front of them.
- The **consent-authority rule** governs only *system-attached* data. *User-typed* free-text can still contain anyone's PII (a parent typing "Emma at Greenfield"). Resolved: free-text is treated as user-volunteered, handled by up-front disclosure + an inline nudge against including other people's details — not by scrubbing. Model 2 means there is no zero-flow tier, so a first-run disclosure ("Help is powered by Claude; messages are sent to Anthropic, not retained") is mandatory for every user before their first Help message.
