# ADR 0045 — Biometric identity validation runs on-device against fingerprints; the sample is ephemeral and only a metadata receipt persists

*Status: **Accepted** (2026-07-16). **Carl signed off on 2026-07-16** — the decision below is closed, and the acceptance half of the merge gate is met. This remains a new use of the E2EE biometric-matching capability, so per the repo rule the companion `PROTOCOL.md` note still lands with the feature before merge. Implements the [biometric identity validation design spec](../design/biometric-identity-validation-spec.md) (workshopped and settled with the founder 2026-07-15, ~95% design certainty), slice 797-1 ([#814](https://github.com/carlheinmostert/myClick/issues/814)) of [#797](https://github.com/carlheinmostert/myClick/issues/797). Sibling of guardian binding (#781): #781 proves the **guardian** is real, this proves the **child** is real. Feeds the controller evidence view (#782). Reuses the on-device matching capability defined in myclick-protocol `PROTOCOL.md` §7 and inherits its accuracy limits (#50). Leans on ADR-0015 / #496 (how a person's identity spans Clicks) and ADR-0007 (the encrypted crop sidecar this deliberately does **not** touch).*

## Table of contents

1. [Context](#1-context)
2. [Decision drivers](#2-decision-drivers)
3. [Decision](#3-decision)
   - [3.1 Compare fingerprints; never reveal the face](#31-compare-fingerprints-never-reveal-the-face)
   - [3.2 The comparison happens on the admin's device, because it cannot happen anywhere else](#32-the-comparison-happens-on-the-admins-device-because-it-cannot-happen-anywhere-else)
   - [3.3 The sample is ephemeral; no new persistent biometric is created](#33-the-sample-is-ephemeral-no-new-persistent-biometric-is-created)
   - [3.4 A stricter bar than recognition, and fail-closed](#34-a-stricter-bar-than-recognition-and-fail-closed)
   - [3.5 The record is metadata only, and keyed to the biometric](#35-the-record-is-metadata-only-and-keyed-to-the-biometric)
   - [3.6 Scoped surfacing: the tick is global, the validator detail is not](#36-scoped-surfacing-the-tick-is-global-the-validator-detail-is-not)
   - [3.7 This grants an admin no power they did not already have](#37-this-grants-an-admin-no-power-they-did-not-already-have)
4. [Why this does not weaken the privacy posture](#4-why-this-does-not-weaken-the-privacy-posture)
5. [What we do not claim](#5-what-we-do-not-claim)
6. [Alternatives considered](#6-alternatives-considered)
7. [Consequences](#7-consequences)
8. [Open items](#8-open-items)
9. [Relates to](#9-relates-to)

## 1. Context

Guardian-email binding (#781) proves **who** consented is a real, school-known guardian. It does not prove **what** they enrolled. "Sally" is a label a guardian typed into a text field. Nothing in the system stops them enrolling any face at all and calling it Sally — a sibling, a cousin, a stock photo, themselves.

For a family Click that does not matter much; the guardian is enrolling their own child for their own benefit. For a **school acting as controller** it matters a great deal. POPIA s.34-35 and GDPR Art 8 put the school on the hook for the children's data it processes, and the accountability duty means it has to be able to say *why* it believes its enrolled set really is its children, correctly named. Today the honest answer is "a parent typed it in." That is the gap.

The obvious fix is the one we cannot take. Showing an admin the enrolled photo of a child so they can eyeball it is the single wall myClick will not breach — the whole product is built on "nobody sees a child's enrolled face, ever, including us." A verification feature that works by revealing faces would trade away the thing the brand is for.

So the question this ADR answers is: **can a school gain real confidence that the fingerprint labelled Sally is Sally, without anyone ever seeing Sally's enrolled face?**

## 2. Decision drivers

- **The wall is not negotiable.** No design that reveals an enrolled face to anyone — admin, teacher, us — is admissible, whatever the compliance upside.
- **The server must stay structurally blind.** Not "we promise not to look": the server holds no key and must remain unable to perform or re-derive this comparison even under legal compulsion. Any design where the server does the matching is dead on arrival.
- **A false green is far worse than a false red.** An unverified real child is an inconvenience — someone re-runs the check. A wrongly-verified child is a school *vouching* for an identity that is not true, durably, in a record other Clicks then lean on. The asymmetry must be encoded in the threshold, not in a warning label.
- **This is a new use of an existing capability, not a new capability.** The design is only defensible because an admin's device already decrypts roster embeddings to run recognition. If the feature required granting anyone a new power over children's biometrics, it would need a much harder justification.
- **The burden of proof has to be delegable.** A school with 800 children cannot have one person verify all of them. Whoever actually recognises each child must be able to do it, once, and have it count everywhere.
- **Honest about limits, in the copy and in the record.** Face comparison is probabilistic. The product must say "matched to high confidence", never "verified identity", and must never imply a certainty it does not have.

## 3. Decision

### 3.1 Compare fingerprints; never reveal the face

Validation compares **embeddings**, not pictures. The admin supplies a **fresh sample** — the school's file photo of the child, or the live child in front of them. The device embeds that sample and compares it to the child's already-enrolled embedding. Out comes match / no-match plus a confidence.

The enrolled face is never rendered, never returned, never shown — to the admin, to the guardian, or to us. The feature's entire input is a photo the admin *already has*, and its entire output is a yes/no. This is what makes it safe to offer at all: fingerprints in, a verdict out.

### 3.2 The comparison happens on the admin's device, because it cannot happen anywhere else

The comparison runs on the entitled admin's phone. The server is not involved and **could not be**: it holds only ciphertext and no key (`PROTOCOL.md` §5.2). This is a structural property, not a policy choice — there is no configuration, no legal order, and no future refactor that makes a server-side comparison possible without first breaking the key hierarchy.

Only myClick can do this, precisely *because* only myClick holds E2EE fingerprints and matches on-device. The constraint we accepted everywhere else turns out to be the enabling condition here.

### 3.3 The sample is ephemeral; no new persistent biometric is created

The fresh sample's photo and its embedding are held in memory, used for exactly one comparison, and zeroed — the same discipline already applied to unconsented faces on the recognition path (`PROTOCOL.md` §7.2, §4.6). Nothing about the sample is written to disk, sent, cached, or logged.

Concretely: the sample's embedding is a function-local that dies with the call; the working vector is explicitly zeroed on every exit path including the throwing one; and `MobileFaceNetEmbedder` separately zeroes its internal float buffer the moment it packs the vector. **No new persistent biometric is created anywhere** — not on the device, not on the server. In particular this feature writes **no encrypted crop sidecar** (ADR-0007): a sidecar is an artifact of *enrolment*, and a verification sample is not an enrolment.

### 3.4 A stricter bar than recognition, and fail-closed

Verification reuses the production `Matcher` — the same tier-aware, qualifying-best fold every recognition decision runs through — but holds it to a **stricter threshold** than the 0.40 recognition bar. Reuse, not re-implementation: a second cosine loop would be exactly the drift the codebase already legislates against (#566, #614), and a bar that means one thing in recognition and another in verification would be a bug waiting to happen.

The bar is stricter because the two decisions carry different costs. A recognition false-accept keeps one face visible in one photo. A verification false-accept is a school **vouching** for a wrong identity — a durable, delegable green tick. Recognition is tuned for recall; verification must be tuned for precision.

Everything that does not clear the bar is **`not_confirmed`**, including a borderline near-miss and a person with no enrolled captures at all. There is no third state, and `not_confirmed` deliberately reads the same for "this is visibly someone else" and "we could not be sure enough" — because the product must not imply a certainty it does not have. There is no path that produces a false green.

> **The exact threshold is BENCH-GATED and is not settled by this ADR.** The design spec parks it in "the open five percent" as a bench-calibration question, and the shipped constant (`BiometricVerifier.defaultVerificationThreshold`) is an explicit placeholder pending a labelled bench run. Accepting this ADR accepts the *shape* — "stricter than recognition, fail-closed, one named dial" — not the number.

### 3.5 The record is metadata only, and keyed to the biometric

A **verification record** persists the outcome of a comparison that already happened somewhere the server cannot see. It carries exactly:

- which person was verified (the biometric identity),
- who vouched (validator account + the Click they acted under),
- when,
- the decision (`verified` / `not_confirmed`),
- a **coarse** confidence bucket (`high` / `medium` / `low`).

And nothing else. Explicitly **not** stored, now or ever: any image, crop, frame or thumbnail; any embedding — neither the sample's nor the enrolled one; and **no raw similarity score**. The raw cosine is a biometric-derived scalar, so only the coarse band crosses the wire. A per-child fine-grained similarity is precisely the kind of quiet biometric accretion this product refuses to build.

The record is keyed to **`person_id` — the biometric identity — and not to a membership**. Validate Sally once and the status holds everywhere that biometric lives (7B, whole-school, marketing). That is what lets a large organisation push the burden of proof down to whoever actually recognises each child: her 7B teacher validates her once, and it counts across every Click she is in.

The validator's *name* and *org* are not stored as text. The record holds an account id and a Click id; the readable names are already E2EE ciphertext (0023 / 0027) and resolve client-side for a reader holding the group key. The server never learns a readable validator or school name.

A full dump of this table tells an attacker that some account vouched for some person id at some time — and nothing whatsoever about either face.

### 3.6 Scoped surfacing: the tick is global, the validator detail is not

The **tick** is global: any member who shares a Click with the child (or the child's guardian) can see that the biometric is verified. The **validator detail** — who vouched, and under which org — is surfaced to **admins and the evidence view (#782) only**.

The split is the point. Broadcasting the detail to every member would quietly tell one Click's parents *which other school* validated a child. The record carries the detail; the surfacing is scoped. Two reads, two gates.

### 3.7 This grants an admin no power they did not already have

A Click member's device already decrypts roster embeddings to run recognition — that is how a photographer who is not the guardian still recognises the kids. Verification points that existing capability at a new question. It adds no decryption right, no new key, no new access to any child's data, and it cannot render a face because it never decodes one.

This is the load-bearing argument for why the feature is safe, and it is why the write is gated on **admin of a Click the child is actually opted into** rather than admin-of-anything: person ids are not secret (the roster reads hand them to members), so admin-ness alone would let any school admin vouch for any child id they happened to learn. Requiring the child to be on the vouching admin's own roster binds the vouch to a real relationship.

## 4. Why this does not weaken the privacy posture

- **No new biometric persists.** The sample is zeroed; the enrolled embedding is untouched; no sidecar is written. The `PROTOCOL.md` §7.2 unconsented-face invariant is unchanged, and the sample is handled to the same standard.
- **The server's view grows by one metadata row.** It gains "account A vouched for person P under Click C at time T, decision D, band B." It gains no pixels, no vectors, and no score. This is a smaller concession than the audit log we already keep.
- **No face is ever revealed.** Structurally: the feature has no code path that renders an enrolled face, because it never decodes one.
- **Fail-closed everywhere.** Under the bar, no face in the sample, more than one face in the sample, no locally-held fingerprint, a detector failure — all resolve to "not confirmed" or a refusal, never a green.
- **Ambiguity is refused, not guessed.** A sample with two faces in frame is rejected rather than resolved by picking the largest or most central. Guessing which face to vouch for is exactly how a wrong child gets a tick.
- **A refusal is not a verdict about the child.** "No face found" and "too many faces" are facts about the *photo*. They are returned to the admin and **not recorded**, because filing them as `not_confirmed` would smear a child with a receipt for a check that never ran.

## 5. What we do not claim

- **A match is not a proof.** Face comparison is probabilistic and inherits our threshold's false-accept/reject risk (#50). A validation is a strong *confidence*, not certainty. The copy says "matched to high confidence" and the fail-closed state says "not confirmed" — never "verified identity", never "not Sally".
- **School-attested, not KYC.** As with #781, this raises confidence; it does not make myClick an identity authority. We are recording that a named adult, entitled by a real relationship, vouched — not that the state agrees.
- **Source-level, not binary-level.** As with the §4.6 zeroing guarantee: a reviewer can read the open-source code and confirm the sample is zeroed and never written. Bit-for-bit verification of the shipped binary awaits reproducible builds, which we do not have. We will not imply more assurance than we can deliver.
- **Verification does not gate recognition.** Nothing in this ADR obscures a real child internally over an admin's paperwork lag. The teeth (gating the sensitive/public purposes after a grace period) are a separate slice of #797 and are deliberately out of scope here.

## 6. Alternatives considered

- **Server-side comparison.** Rejected, and impossible by construction: the server holds no key. Making it possible would mean breaking the key hierarchy — i.e. destroying the product's premise to add a feature to it.
- **Show the admin the enrolled face and let them eyeball it.** Rejected. This is the one wall we do not breach. It is also *worse* evidence than the fingerprint compare, since it depends on the admin's memory of a child's face on a given day.
- **Trust the label (status quo).** Rejected. It is the gap the school-as-controller thesis has to close, and "a parent typed it in" is not an accountability answer.
- **Reuse the 0.40 recognition threshold.** Rejected. It is tuned for recall, and a vouch is a precision decision with a durable downstream cost. Hence the separate, stricter, bench-gated bar.
- **Record the raw similarity score.** Rejected. A fine-grained, per-child biometric-derived scalar accreting on the server is precisely what we refuse to build. The coarse bucket carries everything the evidence view legitimately needs.
- **A per-membership verification row.** Rejected. It would make a school re-verify the same child in every Click she is in, which defeats the delegation the design exists to enable. Keyed to the biometric instead.
- **Let a not-confirmed result revoke an existing tick.** Deferred, deliberately. How multiple validations compose is an open item (§8); inventing a revocation rule here would be inventing policy under cover of an implementation.

## 7. Consequences

**Positive**

- A school gets a real, defensible answer to "how do you know this is your children?" — and, stacked with #781's guardian binding, the spec's *compounding confidence*: email says this is a real guardian; fingerprint says this is really that child.
- The burden of proof is delegable and done once, which is what makes it tractable at 800 children.
- The evidence view (#782) gets a real feed with no new privacy cost.
- It is a genuine moat: it works only because of the E2EE + on-device architecture, so it is not a feature a cloud-recognition competitor can copy.

**Negative / accepted**

- The server learns one more metadata fact per validation (who vouched for whom, when). Conceded openly, and it is strictly less than the existing audit log.
- Validation is only as good as the fresh sample. A bad sample produces a not-confirmed and an admin who has to try again. We accept the friction; the alternative is a false green.
- The threshold is one more bench-calibrated dial to maintain, and it must be re-validated whenever the embedding model changes.
- A validation is about the fingerprint *as enrolled today*. Re-enrolment should drop the tick (spec §4.5) — that mechanism is **not** in this slice (§8), so until it lands the verified set can go stale after a re-enrol.

## 8. Open items

These are named, not hidden. None of them block the shape this ADR records; all of them block "done".

1. **The confidence threshold — BENCH-GATED.** The shipped constant is a placeholder. Required evidence before ship: a genuine fresh sample of an enrolled child clears the bar, and a sample of a **different** child — especially a sibling, the hardest near-miss (ADR-0015) — stays under it. Precision is the target.
2. **Invalidation on re-enrol (spec §4.5).** The tick must drop when the biometric is re-enrolled, and the admin be notified to re-validate. Needs an enrolment-epoch signal to compare against; not implemented in slice 797-1.
3. **Multiple validations on one biometric.** Accumulate? Most recent wins? Most-trusted wins? The read currently reports both the additive tick and the latest decision rather than pre-judging this.
4. **Delegation/process config.** How a school assigns "the 7B teacher validates 7B".
5. **Model-version stamping.** A validation is model-dependent; recording which embedding model vouched would let a model upgrade invalidate correctly. Deliberately out of the metadata-only set for now.
6. **The teeth.** Gating the sensitive purposes (public/external) on verification after a Click's grace period — a separate slice of #797.
7. **Validate-flow UI and the verified-badge treatment** in myClick's native skin.

## 9. Relates to

- [Biometric identity validation design spec](../design/biometric-identity-validation-spec.md) — the settled design this implements.
- Guardian binding (#781) — the sibling; proves the guardian where this proves the child.
- Controller evidence view (#782) — the consumer of these records.
- myclick-protocol `PROTOCOL.md` §7 (on-device matching), §7.2 (the unconsented-face invariant), §4.6 (the zeroing guarantee), §5.1/§5.2 (the server's view) — the protocol this extends.
- [ADR-0007](0007-encrypted-face-crop-sidecar.md) — the enrolment crop sidecar, which this feature deliberately does not write.
- [ADR-0015](0015-duplicate-child-enrolment-consent.md) / #496 — how a person's identity spans Clicks, which "global per biometric" leans on.
- Recognition accuracy limits (#50) — inherited wholesale.
