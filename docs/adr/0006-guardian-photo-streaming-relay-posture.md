# ADR 0006 — Guardian photo streaming: server-side encrypted photo relay, refining "nothing is retained on our servers"

*Status: Proposed (2026-06-07). Refines the "nothing is retained on our servers" claim (founding brief §1, §6) for the post-v1.0 Guardian Photo Streaming feature. Conceptual model: [docs/myClick_guardian_photo_streaming.md](../myClick_guardian_photo_streaming.md). Normative mechanism to land in myclick-protocol `PROTOCOL.md` (new section) and [docs/data-model.md](../data-model.md) before implementation. Drafted in [docs/guardian-photo-streaming-technical-design.md](../guardian-photo-streaming-technical-design.md).*

## Table of contents

1. [Context](#1-context)
2. [Decision](#2-decision)
3. [Alternatives considered](#3-alternatives-considered)
4. [Consequences](#4-consequences)

## 1. Context

Today a parent who enrols a child gets protection and nothing back, and the commercial model (founding brief §9; data-model §6) charges photographers and schools, never parents — leaving the largest user population with no paid hook. Guardian Photo Streaming closes both gaps: photos taken of a child inside a trusted Click flow back to that child's guardians in near-real-time.

Doing so requires an obscured photo to travel from a photographer's device to guardians' devices. That is the first cross-device photo flow in the product, and the first time any photo — even obscured, even encrypted — touches our servers. The standing claim "nothing is retained on our servers" (founding brief §1, §6) forbids it.

As with ADR-0005, the question is whether the absolutist claim defends the right threat. The threat it guards against — a photo we can read sitting on our infrastructure — remains fully preventable with end-to-end encryption. What the claim actually blocks is a feature whose privacy can be preserved by other means. The narrower, achievable guarantee is: *we never hold a photo we can read, and we delete what we hold within a set window.*

## 2. Decision

Allow a **transient, end-to-end-encrypted, time-limited photo relay** through our servers, and replace the claim **"nothing is retained on our servers"** with **"we never retain a photo we can read, and we delete what we hold within a set window."**

- **Only the obscured shared copy is ever uploaded.** The unobscured original still never persists and is never uploaded (ADR-0005; Mode A and Mode B unchanged). The shared copy additionally blurs children whose families have not granted distribution consent (the "blur-and-deliver" rule).
- **Encrypted with a per-photo content key**, wrapped per recipient guardian under that guardian's identity public key. Targeted delivery (a photo reaches only the guardians of the children visible in it) is therefore a *cryptographic* property, not merely an access-control policy: a non-recipient cannot decrypt even if they obtain the ciphertext.
- **The server stores ciphertext, opaque wraps, and minimal metadata** (Click, uploader, recipient account set, timestamps, expiry). It never holds a key and never sees plaintext.
- **Time-to-live: default one month, maximum three months, per-Click configurable.** At expiry the server crypto-shreds (discards ciphertext and wraps; the content key existed only wrapped, so it becomes unrecoverable).
- **Entitlement gates delivery, not legibility.** A paid streaming subscription (or trial) controls whether the server *serves* the ciphertext to an entitled recipient; it never controls whether the server can read it, because the server never can.

The normative cryptography and data-flow are specified in the technical-design draft and will be folded into `PROTOCOL.md` (public) and `data-model.md` before any implementation.

## 3. Alternatives considered

- **Keep "nothing is retained" verbatim; build no relay.** Rejected: it forecloses the parent-side feature and the only parent-side monetisation in the plan, to defend a threat (a readable photo on our servers) that end-to-end encryption still fully prevents.
- **Peer-to-peer delivery, no server.** Rejected for now: it requires both devices online at once, needs NAT traversal, and breaks the core value ("the photos arrive even though you weren't there and your phone was in your pocket"). Worth revisiting as a future hardening, not a v-next default.
- **Server stores which children appear in each photo, to compute delivery.** Rejected: that leaks child-in-photo metadata the server does not otherwise hold. Per-recipient identity-key wraps achieve the same targeted delivery while leaking only the adult *recipient* set — which the conceded social graph (PROTOCOL.md §5.3) already exposes.
- **Upload plaintext, delete after delivery.** Rejected for ADR-0005's reasons: a readable copy on our infrastructure, however briefly, is precisely what this brand cannot have. A crash, a backup, or a wrong storage location turns "briefly" into "leaked."

## 4. Consequences

- **The claim changes, honestly.** "Nothing is retained on our servers" is retired in the founding brief (§1, §6) and the copy guide, and replaced with the "nothing we can read, deleted on a clock" framing. The "what we store" page gains one short, encrypted, time-limited line.
- **New consent and new metadata enter DPIA scope.** Distribution is a distinct processing purpose; recipient sets and timing are new metadata. Short, configurable retention is a data-minimisation win that strengthens the DPIA, as the school workflow does (founding brief §7).
- **Forward-only revocation gains a real retroactive window.** Relayed photos still pending (not yet saved by a recipient) can be pulled when consent is withdrawn; photos already saved into Apple Photos cannot. Stated plainly, as always.
- **The cost model changes.** Photos are megabytes where embeddings are kilobytes; relay storage and egress are a real new cost. The parent subscription is what funds it.
- **Privacy posture preserved end to end.** No readable child image ever exists on our servers, at any resolution. We deliberately do not ship a low-resolution tier, because there is no privacy discount for resolution.
- This ADR is private (myClick repo); the public, normative form lands in `PROTOCOL.md` (myclick-protocol) before code, per the protocol-spec-first rule.
