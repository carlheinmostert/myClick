# Biometric identity validation + verified status — design spec

Let a school confirm that the enrolled biometric labelled "Sally" is actually Sally — by comparing fingerprints, with no face ever shown — and carry that verified status through the app.

## Table of contents

1. [Status](#status)
2. [The problem this closes](#the-problem-this-closes)
3. [The mechanism — validation without a face reveal](#the-mechanism--validation-without-a-face-reveal)
4. [The verified-status system](#the-verified-status-system)
   - 4.1 [The verified badge](#41-the-verified-badge)
   - 4.2 [The "requires verification" switch and grace period](#42-the-requires-verification-switch-and-grace-period)
   - 4.3 [Verification is global per biometric, validator recorded](#43-verification-is-global-per-biometric-validator-recorded)
   - 4.4 [Who validates, and delegation](#44-who-validates-and-delegation)
   - 4.5 [Invalidation on re-enrol](#45-invalidation-on-re-enrol)
   - 4.6 [The teeth: gating the sensitive purposes](#46-the-teeth-gating-the-sensitive-purposes)
5. [Layering, and honest limits](#layering-and-honest-limits)
6. [Crypto and protocol posture](#crypto-and-protocol-posture)
7. [Data model](#data-model)
8. [What ships with this feature](#what-ships-with-this-feature)
9. [The open five percent](#the-open-five-percent)
10. [Connections](#connections)

---

## Status

Design workshopped and settled with the founder on 2026-07-15. ~95% design certainty; open details in [The open five percent](#the-open-five-percent). Implementation is separate, later work, and this is protocol-level — it earns its own ADR before code.

Sibling of guardian binding (#781). #781 proves the *guardian* is real (verified-email match); this proves the *child* is real (fingerprint match). Both feed the controller evidence view (#782). Issue: [#797](https://github.com/carlheinmostert/myClick/issues/797).

## The problem this closes

Guardian-email binding (#781) proves *who* consented is a real, school-known guardian. It does not prove *what* they enrolled. "Sally" is a label the guardian typed — they could enrol any face and call it that. A school as controller (POPIA s.34-35 / GDPR Art 8 + the accountability duty) wants confidence that the enrolled set really is its children, correctly named. This closes that gap — without ever putting a child's face in front of an admin, which is the one wall myClick cannot breach.

## The mechanism — validation without a face reveal

The move that makes this safe: we compare **fingerprints** (face embeddings), never show the enrolled **face**. The admin provides a fresh sample and gets back match / no-match; the enrolled picture is never revealed to anyone.

It works *because of* the existing architecture:

- Click members' devices already decrypt the roster embeddings to run recognition (that is how a photographer who is not the guardian still recognises the kids). So an **admin, on their own device, already has what it takes to match against the enrolled fingerprint.**
- The admin snaps a **fresh sample** — the school's file photo of the child, or the live child. Their device computes that sample's embedding and compares it to the enrolled embedding — **on the admin's device, never the server** (the server cannot decrypt anything, which is exactly the guarantee that keeps this safe). Out comes match / no-match.
- The fresh sample is **ephemeral**: embedding computed, compared, then the photo and the vector are zeroed — the same discipline already used for unconsented faces. No new persistent biometric is created; no enrolled face is ever shown.
- A **validation record** is written — child, validator (admin name + org), timestamp, confidence, result. Metadata only, no face, no sample. It feeds #782.

Only myClick can do this, because only myClick holds the E2EE fingerprints *and* matches on-device.

## The verified-status system

### 4.1 The verified badge

Each face in a Click's recognition set carries a **verified badge** (a Twitter-style tick) once validated; unverified faces are visibly not.

### 4.2 The "requires verification" switch and grace period

A per-Click **"requires verification"** switch (for school / organisation Clicks) turns enforcement on. It carries a **configurable grace period** — how long an unverified person is tolerated before the [teeth](#46-the-teeth-gating-the-sensitive-purposes) bite. The grace period *is* the school's risk dial: `0` days = gate immediately (strict), longer = a real onboarding window. Most Clicks (family, peer) leave the switch off; verification is then optional/informational.

### 4.3 Verification is global per biometric, validator recorded

Validation is of the **biometric**, not a Click membership: validate Sally once and the tick shows **everywhere that biometric lives**. Every validation records **who vouched** (validator name + org) and when.

The **tick is global**; the validator's **detail** (name + org) is surfaced to **admins and the evidence view only**, not broadcast to every member — so the burden-sharing works without quietly telling one Click's parents which *other* school validated a child. The record carries the detail; the surfacing is scoped.

### 4.4 Who validates, and delegation

**Any admin of any Click the person is in** can validate them. Because validation is global, an organisation can delegate the work to the people who actually know each child: Sally in 7B is validated by her 7B teacher, and that validation then counts across every one of the school's Clicks she is in (7B, whole-school, marketing). This is how a large organisation manages the burden of proof — it is pushed down to whoever recognises the child, and done once.

### 4.5 Invalidation on re-enrol

If the biometric is re-enrolled (a new embedding), the tick **drops** — the old validation was about the old fingerprint — and the admin is **notified to re-validate**. This is the honest ongoing hygiene: the verified set stays true, it does not quietly rot.

### 4.6 The teeth: gating the sensitive purposes

Verification gates **publication, not recognition**, and it layers on #780:

- **During** the grace window, an unverified-but-consented child is tolerated — they can still go public if their guardian consented, because the school is mid-verification.
- **After** the grace window lapses, unverified faces are **gated from the sensitive purposes** (public / external) until someone validates them — a second fail-closed gate on top of #780's consent gate.
- **Internal / Group Stream is never gated** either way. No real child is obscured internally over an admin's paperwork lag; nothing sensitive goes out on an unproven identity.

## Layering, and honest limits

The point is **compounding confidence**: email (#781) says *this is a real guardian*; fingerprint says *this is really that child*. Stacked, they give a school more assurance than either alone — best-effort, honestly labelled.

- **A match is not a proof.** Face comparison is probabilistic; it inherits our recognition threshold and its false-accept / reject risk (#50). A validation is a strong *confidence*, not certainty — copy and the record say "matched to high confidence," and a borderline result **fails closed to "not confirmed,"** never a false green.
- **School-attested, not KYC.** As with #781, this raises confidence; it does not make myClick the identity authority.

## Crypto and protocol posture

- **On-device compare only.** The server can never decrypt embeddings; the comparison happens on the entitled admin's device. The server stores only the validation **result** (metadata).
- **Ephemeral sample.** The fresh snap's photo and embedding are zeroed after the decision — consistent with "no persistent biometric for unconsented faces." Nothing new persists except the metadata record.
- **No new face exposure.** This reuses the existing recognition capability (embedding matching) for a validation purpose; it grants an admin no power they do not already have as a Click member/photographer, and it never reveals an enrolled face.
- This is a new use of the biometric-matching capability, so it lands with its **own ADR + a `PROTOCOL.md` note** (the on-device compare, the ephemeral sample, the metadata-only record) — protocol spec before code.

## Data model

Names to be finalised in implementation:

- **Verification record per biometric** — status (unverified / verified / needs-revalidation), validator (account + name + org), timestamp, confidence, result. Keyed to the person's biometric identity (so it spans Clicks), surfaced on every roster row that person appears in, dropped on re-enrol.
- **Per-Click** — the `requires_verification` flag + `grace_period`.
- **The gate** — the sensitive-purpose develop/Stream check (from #780) gains an "and verified, if this Click requires it and the grace has lapsed" condition.
- Leans on how a child's identity spans Clicks (ADR-0015 / the re-enrol propagation, #496), which the spec pins during implementation.

## What ships with this feature

- **ADR** — biometric identity validation (on-device compare, ephemeral sample, metadata-only record, no face reveal).
- **PROTOCOL.md** — the validation flow and the verification record.
- **Data model** — the verification record; the Click flags; the sensitive-purpose gate condition.
- **UI** — the verified badge on the recognition set; the validate action (snap a sample → match result); the re-validate notification.
- **Copy** — "matched to high confidence"; the fail-closed "not confirmed"; the requires-verification and grace-period settings.
- Structured first + surname names (captured at the family) are shared with #781; findability depends on them.

## The open five percent

- The **confidence threshold** for a "match" validation (likely stricter than the recognition threshold, given the stakes) — a bench-gated tuning question.
- The **delegation/process** config (how a school assigns "7B teacher validates 7B").
- **Multiple validations** on one biometric (accumulate a list? show the most recent / most-trusted?).
- The **person-identity-across-Clicks** resolution (ADR-0015 / #496) that lets "global per biometric" work.
- Exact validate-flow UI and the verified-badge treatment in myClick's native skin.

## Connections

- Sibling of guardian binding (#781); layers on it for compounding confidence.
- Feeds the controller evidence view (#782).
- Gates #780's sensitive purposes (public / external) as a second fail-closed condition.
- Reuses the on-device recognition/embedding-matching capability; inherits its accuracy limits (#50).
- Leans on the family-is-roster-source rule ([[project_family_is_roster_source]]) and how identity spans Clicks (ADR-0015, #496).
