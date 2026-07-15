# Consent purposes — design spec (#780)

Per-purpose publication consent, and purpose-aware develop / Stream gating.

## Table of contents

1. [Status](#status)
2. [What this makes true](#what-this-makes-true)
3. [Legal drivers](#legal-drivers)
4. [Where we are today](#where-we-are-today)
5. [The model](#the-model)
   - 5.1 [The purpose vocabulary is a fixed capability ladder](#51-the-purpose-vocabulary-is-a-fixed-capability-ladder)
   - 5.2 [A Click declares its purpose set](#52-a-click-declares-its-purpose-set)
   - 5.3 [Consent is all-or-nothing; granularity lives in the Click structure](#53-consent-is-all-or-nothing-granularity-lives-in-the-click-structure)
   - 5.4 [The opt-in remembers the accepted set](#54-the-opt-in-remembers-the-accepted-set)
   - 5.5 [Changing a Click's purposes](#55-changing-a-clicks-purposes)
   - 5.6 [The freely-given nudge](#56-the-freely-given-nudge)
   - 5.7 [Recognition stays the separate switch](#57-recognition-stays-the-separate-switch)
6. [Enforcement — the two gates](#enforcement--the-two-gates)
   - 6.1 [The Stream gate](#61-the-stream-gate)
   - 6.2 [The develop / export gate](#62-the-develop--export-gate)
   - 6.3 [Outputs are gated by consented purposes](#63-outputs-are-gated-by-consented-purposes)
   - 6.4 [Recipients download from the Stream](#64-recipients-download-from-the-stream)
7. [Provenance and evidence hooks](#provenance-and-evidence-hooks)
8. [Data model](#data-model)
9. [Migration off the single distribute toggle](#migration-off-the-single-distribute-toggle)
10. [Honest limits and copy](#honest-limits-and-copy)
11. [What ships with this feature](#what-ships-with-this-feature)
12. [The open five percent](#the-open-five-percent)
13. [Connections](#connections)

---

## Status

Design workshopped and settled with the founder on 2026-07-15. This spec is the design record at roughly 95% certainty; the remaining open details are listed in [The open five percent](#the-open-five-percent). Implementation is a separate, later piece of work — this document is not an implementation plan.

This is one of five features that make the POPIA / GDPR legal Help atom (`myclick-help` → `atoms/myclick-and-the-law-on-childrens-photos.md`) true rather than aspirational. Sibling issues: #781 (guardian binding), #782 (controller evidence view), #783 (parent data view), #784 (transparency notices). #780 is the foundation the others read.

## What this makes true

The legal Help atom, rows 1 and 5, promise:

> "Consent is captured per publication purpose (public and press default off), not a blanket yes."
>
> "Those purposes are enforced at the two points we control — develop and the Stream."
>
> "a photo only develops or publishes for the purposes its subjects consented to."

Today none of that is true: opting a child into a Click means "recognise my child here," with a single on/off switch for whether the child appears in shared copies. It does not distinguish "keep this inside the class" from "put this on the school's public Instagram." That gap currently falls on the school. #780 moves it into the app.

## Legal drivers

- POPIA s.11 and s.13-14 — consent must be specific and purpose-specified; use limited to the purpose.
- GDPR Art 6 (lawfulness) and Art 5(1)(b) (purpose limitation).
- Heightened for children: POPIA s.34-35, GDPR Art 8.
- The bundling / "freely given" constraint: GDPR Art 7(4) and Recital 43 — consent to a sensitive purpose must not be forced as the price of a routine one. This is why the model needs the [freely-given nudge](#56-the-freely-given-nudge).

Public disclosure of a child (a public website, social media, regional press) needs specific, informed, separately-given consent — not a tacit bundle folded into "recognise my child."

## Where we are today

Consent is **two dials on the same person-to-Click join** (ADR-0016), not one:

- **Recognition** — an approved `optin` row (`optin.state = 'approved'`). Governs whether the child is recognised and cleared in the photographer's own frame. Guardian-gated and, since ADR-0018 / migration 0053, minted immediately by `opt_in_person`.
- **Distribution** — the `optin.distribute` boolean (migration 0052), default `false`, fail-closed. Governs whether the child appears un-obscured in shared / streamed copies. Guardian-set via `set_distribution`; withdrawn via `withdraw_distribution` (which flips a `DistributionRevocation` marker). Surfaced in the two-toggle Recognised-people screen (`ios/MyClick/Clicks/ClickRecognisedPeopleModel.swift`).

There is **no "purpose" concept anywhere** — schema, RPCs, or iOS. The founding brief (§431) flagged per-child per-purpose consent as "data-model ready" but deferred it to v1.1. #780 is that feature. It **generalises the single `distribute` boolean into a set of purposes**; recognition is untouched.

## The model

### 5.1 The purpose vocabulary is a fixed capability ladder

myClick ships one fixed, organisation-agnostic vocabulary (not admin-authored). A purpose therefore means the same thing at every organisation — which is what makes consent provable and comparable, keeps the guardian's screen simple, and lets sensitive defaults be baked in rather than left to an admin to remember.

The purposes are ordered by **who can see the child and what the photographer may do** — a capability ladder, not a flat list. Channels (a newsletter, a website, an Instagram account, a newspaper) are examples inside a rung, never purposes in their own right: the same newsletter is Internal if it goes only to members and Public if it is posted openly, so the channel cannot be the unit of consent — the reach is.

| Rung | Purpose | What it permits | Examples |
| --- | --- | --- | --- |
| 1 (default) | **In-app (Stream)** | Publish to the Click's Stream only. **No photographer export.** | the Click's Stream |
| 2 | **Internal publication** | Export a file for the community. | class booklets, newsletters, internal prints |
| 3 | **Public** | Export to the organisation's own public channels. | public website, public social accounts |
| 4 | **External / third-party** | Hand to another controller who republishes. | press, sponsors, partner organisations |

**The develop / export boundary sits between rung 1 and rung 2.** Below it (In-app / Stream) nothing leaves myClick: the photographer cannot export, and the only way a copy reaches anyone is a consented recipient downloading it from the Stream. At rung 2 and above, a real file is produced and myClick's control ends — the same forward-only limit as revocation.

Rung 1 is the **default** and the safest posture. Rungs 3 and 4 are public disclosure and always require specific consent; they can never be defaulted on. Rung 4 additionally crosses into a second controller's hands, the highest risk, which is why it is kept distinct from rung 3 even though both are "out in the world."

### 5.2 A Click declares its purpose set

A Click declares which rungs of the ladder it is *for* — its purpose set, a subset of the vocabulary chosen by the Click admin. The Click's declared purposes are the thing a guardian is asked to consent to.

### 5.3 Consent is all-or-nothing; granularity lives in the Click structure

**The defining rule:** to opt a child into a Click, the guardian accepts the Click's *whole* declared purpose set. There is no per-purpose cherry-picking. If a guardian objects to any purpose in the set, they do not opt in to that Click — the Click *is* its purposes.

Granularity is therefore achieved by **the school running more than one Click**, not by partial ticks. A parent who will allow internal use but not press joins a narrower Click that declares only the purposes they accept, and declines the broader one. Choosing *which Click* is the consent lever; choosing *which purposes within a Click* is not. This is the Click-as-primitive model doing exactly what it is for.

Worked example: a Click "Grade 3B" declares `{in_app_stream, internal_publication, public}`. A guardian who is fine with the Stream and a booklet but not the public website cannot opt into "Grade 3B." The school also runs "Grade 3B — internal" declaring `{in_app_stream, internal_publication}`; that guardian opts into the narrower Click, their child clears for the Stream and internal booklets, and is obscured anywhere Public is the target.

### 5.4 The opt-in remembers the accepted set

The consent record stores the *exact set the guardian accepted*, as a snapshot at accept-time. This is what makes two later things correct:

- A develop-for-Public obscures a child whose Click never included Public, while clearing children whose Click did — even though both children are recognised in the same frame. Enforcement is simply "is the target purpose in this child's accepted set?"
- Changing a Click's declared purposes later cannot silently expand what a guardian already agreed to, because the guardian's snapshot is fixed until they re-accept.

So "per publication purpose" is true at the enforcement layer; it is the guardian's *choice* that is all-or-nothing, not the stored record.

### 5.5 Changing a Click's purposes

- **Adding a purpose** re-consents *only the new one*. Existing guardians' snapshots still cover everything they already accepted; the newly-added purpose is fail-closed (the child is obscured for it) until each guardian re-accepts the expanded set. A child stays in the internal photos they were already consented to even if the admin adds Public and a parent has not yet re-accepted.
- **Removing a purpose** simply narrows the Click; no re-consent is needed.
- **Silent expansion is impossible** — there is no path by which an admin change grows a guardian's snapshot without a fresh accept.

### 5.6 The freely-given nudge

All-or-nothing only gives a parent a *real* choice if the school actually offers a narrower Click. If the only Click on offer bundles a public purpose in, the parent's options collapse to "accept public" or "nothing" — the GDPR Art 7(4) / Recital 43 bundling risk.

myClick cannot dictate a school's Click structure, but it **nudges**: when an admin adds a Public or External purpose to a Click, myClick prompts them to also offer an internal-only Click, so that opting into internal never forces accepting a public purpose. In scope for #780.

### 5.7 Recognition stays the separate switch

Recognition (the approved `optin`) is unchanged and remains the first, independent dial: "recognise my child, or don't." Purposes only decide where a *cleared* photo may then travel. A child can be recognised with an empty purpose set (recognised in the photographer's own frame, appears in no shared copy at all) — for example a family Click whose photos are never shared.

## Enforcement — the two gates

Because consent is a remembered set, enforcement everywhere reduces to one question: **is the target purpose in this child's accepted set?** If not, the child is obscured (fail-closed, exactly as today).

### 6.1 The Stream gate

Publishing to a Click's Stream *is* the In-app (rung 1) purpose — the Stream is only ever the consented community. There is no purpose picker at the Stream: a child appears iff In-app is in their accepted set. Public and External never arise here, because the Stream never leaves the group.

### 6.2 The develop / export gate

When a photographer sends photos out of the Light Table (to Apple Photos or a folder), they first declare the **target purpose** — what this batch is for — defaulting to the least-sensitive purpose in play. myClick obscures any child whose accepted set does not include that purpose, so the file lands already correct for where it is going. A child from a Public-consented Click is clear; a child from an Internal-only Click is obscured — in the very same export.

Two supporting touches:

- **A live count** at the moment of develop — e.g. "Public: 12 of 18 clear, 6 obscured" — so the photographer sees the consequence before the file exists, not after.
- **An honest word at the boundary.** Because people read "internal" as "safe," the instant a develop crosses from Stream-only into any exporting purpose, myClick states plainly: "Correct for [purpose] — once it leaves myClick, we can't control where it goes." Same leak-boundary weight as any export, made most visible for internal precisely because it feels safe.

Because the photographer's declared purpose is an explicit, recorded act, it is also the seed the controller evidence view (#782) reads later: "this file was developed for Public on this date."

### 6.3 Outputs are gated by consented purposes

The rule that falls out of the ladder: **the Light Table's available outputs are gated by what the subjects consented to.**

- All subjects on In-app / Stream only → the only available action is "Publish to Stream." Develop-to-Apple-Photos is disabled (greyed).
- A subject whose Click added Internal-publication (or higher) → export unlocks for that purpose, and only the purpose-consented children come through clear in the exported file.

This is what makes rung 1 genuinely safe: under the default posture, no file can be produced at all — the photo can only flow through the controlled Stream.

### 6.4 Recipients download from the Stream

Under In-app / Stream, the only path a copy reaches anyone is a **consented recipient downloading it from the Stream** — the parent, and the teacher as a Stream member, each pull their own copy of the already-correctly-rendered internal photo. The photographer cannot bulk-export the set. So a copy still reaches parents' devices, but through the controlled, revocable Stream path, not an uncontrolled photographer export.

## Provenance and evidence hooks

Every developed photo already carries an identity-free provenance stamp (ADR-0014: obscuring mode, contributing Click UUIDs, kept/obscured counts, develop timestamp, app version; ADR-0040 added the photographer). #780 **adds the declared target purpose to the stamp.** No re-encode; it extends the existing EXIF `UserComment` + XMP schema, which is versioned so the field drops in with no migration.

This is what makes the honest-limit story hold: an Internal-purpose booklet that later surfaces on a public page is *provable* misuse — the file itself carries "developed for Internal," so the child consented to internal and the stamp shows the file was only ever meant for internal. myClick could not prevent the misuse, but it made it evidence. This seeds both the controller evidence view (#782) and the parent data view (#783).

## Data model

Proposed shape (field and table names to be finalised in implementation):

- **Purpose vocabulary** — a fixed enum with four ordered values: `in_app_stream`, `internal_publication`, `public`, `external`. Ordering encodes the capability ladder; the develop/export boundary is "> `in_app_stream`."
- **Click purpose set** — a `click_purpose(click_id, purpose, added_at)` join (or an equivalent ordered array on the Click), the set the admin declared. `added_at` gives the admin-side audit trail #782 needs.
- **Accepted set** — an `optin_purpose(person_id, click_id, purpose, consented_at)` join, the guardian's accepted snapshot. This **replaces** the single `optin.distribute` boolean. `consented_at` is the per-purpose consent timestamp (note today's `optin` row has no server timestamp — this closes that gap for the sensitive dimension).
- **Enforcement query** — a child is cleared for a target purpose iff an `optin_purpose` row exists for that purpose in a Click that authorises the photographer for this capture. The precise multi-Click resolution is an open detail (see [The open five percent](#the-open-five-percent)).
- **RPC surface** — new / changed SECURITY DEFINER RPCs (no direct DB access): declare/modify a Click's purpose set (admin, with the nudge); accept a Click's purpose set at opt-in (guardian, all-or-nothing, behind the existing ~5s `ConsentReadBackGate`); re-accept an expanded set; read a child's accepted purposes (feeds #782/#783). `set_distribution` / `withdraw_distribution` are superseded.

All server-side records stay metadata-only and server-blind, consistent with the E2EE posture — no names, no images; Click and purpose ids resolve to names only on an entitled member's device.

## Migration off the single distribute toggle

Every existing opt-in must map defensibly, never a silent upgrade:

- `optin.distribute = true` → insert `optin_purpose(person, click, 'in_app_stream', migrated_at)`. Today's "appear in shared copies" is exactly the Stream, so it maps to rung 1 and nothing higher.
- `optin.distribute = false` → no purpose rows (recognition only, no distribution).
- No existing consent is ever mapped to `internal_publication`, `public`, or `external` — those require a fresh, specific accept.
- The `distribute` boolean is retired once the migration and the enforcement read-path both move to `optin_purpose`.

## Honest limits and copy

The user-facing copy must match the article's already-written limits, not invent new ones:

- **Forward-only.** myClick controls the develop and its own Stream. Once a file is exported it cannot be clawed back — the same forward-only limit as revocation.
- **Internal is intended scope, not containment.** Consenting to Internal means "my child in the community's own materials." If the school then uses an internal file publicly, that is the school breaching consent (and provable via the stamp), not myClick failing to prevent it.
- **The school stays the controller.** myClick enforces the purposes the school declares; it does not decide them, and it does not become the controller.
- Founder voice: plain English, honest about the limit at exactly the moment it bites (the export boundary).

## What ships with this feature

Per the "the triggering feature ships its own brand and protocol updates" rule, the implementation of #780 owns and lands, in the same work:

- **Protocol / data-flow** — the `optin.distribute` → `optin_purpose` change and the provenance stamp's new purpose field are a data-flow change; `myclick-protocol` (`PROTOCOL.md`, the provenance and consent sections) updates *before* code lands.
- **Data model** — `docs/data-model.md` updates: the two-dials section becomes recognition + the purpose ladder.
- **ADR-0014** — amended to record the develop purpose in the stamp.
- **Copy / brand** — the develop-boundary honesty line and the guardian all-or-nothing accept copy; keep the "what we store" page and the legal Help atom claims in step.
- The legal Help atom's rung-1/rung-5 `Subject to → planned` bullets flip to live once this ships.

## The open five percent

Genuinely settled above. The details still to nail during implementation:

- **Multi-Click purpose resolution** — the exact rule when a recognised child belongs to more than one contributing Click with different accepted sets (most-permissive-across-authorised-Clicks vs per-Click), and how it interacts with the premises-scoped recognition union.
- **Exact develop UI** — where the purpose picker and live count sit in the Light Table develop flow (`LightTableInspectEditor`), and the greyed-output affordance.
- **Admin "declare purposes" screen** — the concrete admin UX for choosing a Click's set and the nudge dialogue.
- **Re-accept flow** — how an expanded-set re-consent is surfaced to guardians (ties into #784 transparency notices).
- **Field / table / RPC names** and whether the Click's set is a join or an ordered array.

## Connections

- Generalises the per-Click distribution-consent invariant from Click scope to purpose scope (the invariant that opting into a Click is not consent to appear outside it).
- Supersedes the v1.0 single per-Click distribution toggle (`optin.distribute`, ADR-0016).
- Enforced at the Light Table develop/publish pipeline and the Stream.
- Feeds the provenance stamp (ADR-0014) and, through it, the controller evidence view (#782) and parent data view (#783).
- Guardian binding (#781) attaches "who accepted" onto the same opt-in this feature reshapes.
- Issue: [#780](https://github.com/carlheinmostert/myClick/issues/780).
