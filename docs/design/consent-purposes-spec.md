# Consent purposes — design spec (#780)

Per-purpose publication consent, mapped onto the two opt-ins we already have.

## Table of contents

1. [Status](#status)
2. [What this makes true](#what-this-makes-true)
3. [Legal drivers](#legal-drivers)
4. [Where we are today](#where-we-are-today)
5. [The model](#the-model)
   - 5.1 [A fixed vocabulary of four independent purposes](#51-a-fixed-vocabulary-of-four-independent-purposes)
   - 5.2 [Purposes map onto the two existing opt-ins](#52-purposes-map-onto-the-two-existing-opt-ins)
   - 5.3 [A Click declares its purposes at creation, and they are immutable](#53-a-click-declares-its-purposes-at-creation-and-they-are-immutable)
   - 5.4 [Type and purposes are independent](#54-type-and-purposes-are-independent)
   - 5.5 [Export purposes are all-or-nothing; Group Stream stays optional](#55-export-purposes-are-all-or-nothing-group-stream-stays-optional)
   - 5.6 [The freely-given nudge](#56-the-freely-given-nudge)
6. [Where purposes are presented](#where-purposes-are-presented)
   - 6.1 [Click creation: the purposes screen](#61-click-creation-the-purposes-screen)
   - 6.2 [The About section: the standing declaration](#62-the-about-section-the-standing-declaration)
   - 6.3 [The opt-in: two toggles, no purpose UI](#63-the-opt-in-two-toggles-no-purpose-ui)
7. [Enforcement — the two gates](#enforcement--the-two-gates)
8. [Provenance and evidence hooks](#provenance-and-evidence-hooks)
9. [Data model](#data-model)
10. [Migration](#migration)
11. [Honest limits and copy](#honest-limits-and-copy)
12. [What ships with this feature](#what-ships-with-this-feature)
13. [The open five percent](#the-open-five-percent)
14. [Connections](#connections)

---

## Status

Design workshopped and settled with the founder on 2026-07-15. This spec is the design record at roughly 95% certainty; the remaining open details are in [The open five percent](#the-open-five-percent). Implementation is a separate, later piece of work.

One of five features that make the POPIA / GDPR legal Help atom (`myclick-help` → `atoms/myclick-and-the-law-on-childrens-photos.md`) true rather than aspirational. Sibling issues: #781 (guardian binding), #782 (controller evidence view), #783 (parent data view), #784 (transparency notices). #780 is the foundation the others read.

## What this makes true

The legal Help atom, rows 1 and 5:

> "Consent is captured per publication purpose (public and press default off), not a blanket yes."
>
> "Those purposes are enforced at the two points we control — develop and the Stream."
>
> "a photo only develops or publishes for the purposes its subjects consented to."

Today opting a child into a Click means "recognise my child here," with a single on/off for whether the child appears in shared copies. It does not distinguish "keep this inside the class" from "put this on the public website." #780 closes that gap.

## Legal drivers

- POPIA s.11 and s.13-14 — consent must be specific and purpose-specified; use limited to the purpose.
- GDPR Art 6 (lawfulness) and Art 5(1)(b) (purpose limitation).
- Heightened for children: POPIA s.34-35, GDPR Art 8.
- Bundling / "freely given": GDPR Art 7(4) and Recital 43 — consent to a sensitive purpose must not be the price of a routine one. See [the freely-given nudge](#56-the-freely-given-nudge).

## Where we are today

Consent is **two opt-ins on the same person-to-Click join** (ADR-0016), and #780 keeps both exactly as they are:

- **Recognition** — an approved `optin` row. Governs whether the child is recognised and cleared in the photographer's own frame, which is what lets the photographer *get* a usable picture. Guardian-gated; since ADR-0018 / migration 0053, minted immediately by `opt_in_person`.
- **Group Stream distribution** — the `optin.distribute` boolean (migration 0052), default `false`, fail-closed, guardian-set via `set_distribution`. Governs whether the child appears in the group's in-app Stream. Surfaced today as the "Appear in the streamed photos" toggle (`ios/MyClick/Clicks/ClickRecognisedPeopleModel.swift`).

There is **no "purpose" concept anywhere**. The founding brief (§431) flagged per-purpose consent as "data-model ready" but deferred it. #780 is that feature — and, importantly, it does **not** add new consent switches. It adds a *declaration* (the Click's purposes) that maps onto the two opt-ins above.

## The model

### 5.1 A fixed vocabulary of four independent purposes

myClick ships one fixed, organisation-agnostic vocabulary (not admin-authored), so a purpose means the same thing everywhere. The four purposes are **independent** — not a nested ladder. A channel (a newsletter, a website, a newspaper) is an *example inside* a purpose, never a purpose itself: the same newsletter is internal if it goes only to members and public if it is posted openly, so reach is the unit, not the channel.

| Purpose | What it means | Where the photo goes |
| --- | --- | --- |
| **Group Stream** | Photos appear in the group's in-app Stream; members view them in the app | Stays inside myClick's control |
| **Internal publication** | Class booklets, newsletters, printed photos — for inside the group | Leaves as a file |
| **Public** | Your public website and social accounts; anyone can see it | Leaves as a file |
| **External / third-party** | Handed to press, sponsors, or partners who republish it | Leaves as a file |

The dividing line that matters is **Group Stream (stays in the app) vs the three export purposes (leave as a file)** — that is the develop/export leak boundary. Public and External are public disclosure of a child and always require specific consent; they can never be defaulted on.

### 5.2 Purposes map onto the two existing opt-ins

This is the core of the design. We invent no new consent mechanism; each stated purpose is a *requirement* against one of the two opt-ins we already have:

| A Click states this purpose | …which requires this existing opt-in |
| --- | --- |
| Group Stream | "Appear in the Group Stream Photos" (the distribution opt-in) |
| Internal publication | Recognition — "so the photographer can get the picture" |
| Public | Recognition |
| External / third-party | Recognition |

The three export purposes all map to the **same** opt-in (recognition), because recognition is what lets the photographer get a usable picture to develop/export. *Which* export purpose a photo may actually be developed for is carried by **which purposes the Click stated** (see [enforcement](#enforcement--the-two-gates)) — not by a separate switch.

### 5.3 A Click declares its purposes at creation, and they are immutable

The purposes are chosen **when the Click is created**, and **locked for the life of the Click**. To use different purposes, you create a new Click.

Why immutable rather than "add a purpose later, re-consent the delta": adding, say, Public to a 300-member Click would need a whole re-approval protocol — notify everyone, track who re-accepted, fail-closed the new purpose per member until they do. That machinery should not exist. Immutability is cleaner to build *and* cleaner legally: a Click becomes a stable, well-defined consent object; a guardian always consented to exactly this fixed set, never a moving target. A changed need is an honest new consent context, which is a new Click. (This reverses an earlier draft that allowed additive re-consent.)

### 5.4 Type and purposes are independent

Click creation already asks the Click type (school / peer). The type does **not** filter the purposes — the purposes screen always offers the full four. A peer Click can legitimately want Public (a small group of representative children gathered for public/marketing use), so discriminating by type would wrongly block real cases. Family Clicks are auto-created and never go through this creation flow, so they are simply not in scope here.

### 5.5 Export purposes are all-or-nothing; Group Stream stays optional

The two opt-ins are not equal partners, and the asymmetry is deliberate:

- **The export purposes are all-or-nothing, via recognition.** To opt a child into a Click at all, the guardian grants recognition, and doing so accepts the Click's stated export purposes as a package. No cherry-picking a subset. A guardian who objects to a purpose does not opt in — or joins a narrower Click. Granularity lives in the Click structure, never a partial tick.
- **Group Stream is optional, via the distribution opt-in.** Even when a Click states Group Stream, the guardian freely chooses — it is the existing "Appear in the Group Stream Photos" toggle, default off, fail-closed. So a parent can opt their child in for internal-publication + recognition and keep streaming **off**, precisely because they are not comfortable with their child flowing around a big group of other parents.

The honest rationale for copy: the export purposes are the *organisation's* stated use that defines the Click (accept them or don't join); the Stream is *peer visibility within the group* — a personal comfort choice, freely on or off.

### 5.6 The freely-given nudge

All-or-nothing only gives a parent a real choice if a narrower Click exists. If the only Click on offer bundles a public purpose in, the parent's options collapse to "accept public" or "nothing" — the Art 7(4) / Recital 43 bundling risk.

myClick cannot dictate a school's Click structure, but it nudges **at creation**: selecting a Public or External purpose prompts the admin to also stand up an internal-only Click, so opting into internal never forces accepting a public purpose. In scope for #780.

## Where purposes are presented

Two surfaces, plus the read-back gate — and, crucially, *nothing about purpose* on the per-child opt-in.

### 6.1 Click creation: the purposes screen

After the type step, a dedicated, well-designed purposes screen (mockup settled 2026-07-15). It:

- Groups the four purposes by the leak boundary — "Stays in myClick" (Group Stream) above, "Leaves as a file" (the three exports) below — because that control distinction is the headline and it explains the channels almost by itself.
- Spells out each purpose's channels in plain words.
- Flags Public and External with a monochrome "needs specific consent" marker (single-accent app UI; sensitivity by label, not colour).
- Is multi-select (additive — any combination).
- States the lock ("set now, and locked once the Click is created").
- Fires the [freely-given nudge](#56-the-freely-given-nudge) once a public purpose is selected.

### 6.2 The About section: the standing declaration

After creation, the Click's About section shows `Type: <school/peer>` and `Purpose:` the selected purposes as read-only pills. This is the always-visible declaration of what the Click is for — a prospective guardian can read it *before* opting in and decline a Click whose purposes they reject.

### 6.3 The opt-in: two toggles, no purpose UI

Because purpose is set at the Click level and visible in About, the per-child opt-in (Recognise People → a child) carries **nothing about purpose**. It is just:

- **Recognise** — always present, required.
- **Appear in Group Stream** — present only if the Click stated the Group Stream purpose; optional, default off.

For a plain family Click (no stated purposes) it is simply "recognise my child," exactly like today.

**Sensitive purposes still get a word at the consent moment, with no new page.** When a Click includes Public or External, the existing ~5s recognise read-back gate (`ConsentReadBackGate`) carries one line — "This Click may use [child]'s photos publicly — confirm." The About pill is the standing notice; this makes the sensitive purposes specifically acknowledged right at opt-in, which is what specific-consent law wants, without breaking the two-toggle screen.

## Enforcement — the two gates

Enforcement everywhere reduces to: is this photo's target purpose one the child's Click stated (and the required opt-in granted)? If not, the child is obscured (fail-closed).

### 7.1 The Stream gate

Publishing to a Click's Stream is the Group Stream purpose. A child appears in the Stream iff the Click stated Group Stream **and** that child's distribution opt-in is on. No picker; Public and External never arise here because the Stream never leaves the group.

### 7.2 The develop / export gate

When a photographer sends photos out of the Light Table (to Apple Photos or a folder), they declare the **target export purpose** — internal publication, public, or external — defaulting to the least-sensitive one in play. myClick obscures any child whose recognised Click did not state that purpose, so the file lands already correct. A child from a Public-stating Click is clear; a child from an internal-only Click is obscured — in the same export.

Two supporting touches:

- **A live count** at develop — "Public: 12 of 18 clear, 6 obscured" — so the consequence is visible before the file exists.
- **An honest word at the boundary.** The instant a develop crosses into an export purpose, myClick states plainly: "Correct for [purpose] — once it leaves myClick, we can't control where it goes." Most visible for internal, precisely because it feels safe.

The declared purpose is an explicit, recorded act — the seed the controller evidence view (#782) reads later.

### 7.3 Outputs gated by consented purposes

The available outputs at the Light Table follow from the subjects' purposes:

- Subjects whose Clicks stated no export purpose → develop-to-Apple-Photos is disabled; the only path a copy reaches anyone is a consented recipient downloading it from the Stream (if Group Stream is stated and their distribution opt-in is on).
- A subject whose Click stated an export purpose → export unlocks for that purpose, and only the purpose-consented children come through clear.

## Provenance and evidence hooks

Every developed photo already carries an identity-free provenance stamp (ADR-0014; ADR-0040 added the photographer). #780 **adds the declared target purpose to the stamp** — no re-encode; it extends the versioned EXIF `UserComment` + XMP schema, so the field drops in with no migration.

This is what makes the honest-limit hold: an internal-publication booklet that later surfaces on a public page is *provable* misuse — the file carries "developed for Internal publication," so the child consented to internal, and the stamp shows the file was only ever meant for internal. myClick could not prevent it, but it made it evidence. Seeds the controller evidence view (#782) and the parent data view (#783).

## Data model

Immutability plus Click-level export consent make this much smaller than an earlier per-child-snapshot draft. Names to be finalised in implementation:

- **Click purpose set** — a fixed, immutable set of `{group_stream, internal_publication, public, external}` chosen at creation. A `click_purpose(click_id, purpose)` join (or ordered array on the Click), written once, never mutated. This carries the admin-side declaration #782 reads.
- **Export-purpose consent is Click-level, carried by recognition.** Because the set never changes and every recognised child in the Click accepted the same fixed set, there is **no per-child purpose row**. Being recognised in the Click *is* accepting its export purposes. Enforcement for a target export purpose P: a child is cleared iff P is in the purpose set of a Click the child is recognised in that authorises the photographer for this capture.
- **Group Stream is per-child**, carried by the existing `optin.distribute` — unchanged. A child appears in a Click's Stream iff the Click stated Group Stream and `distribute` is true.
- **RPC surface** — a new/changed admin RPC to set a Click's purpose set at creation (immutable thereafter; fires the nudge). Recognition (`opt_in_person`) and distribution (`set_distribution`) are otherwise untouched. All server records stay metadata-only and server-blind; purpose ids resolve to names only on an entitled device.

## Migration

- Existing `optin.distribute = true` maps cleanly to the **Group Stream** purpose being active for that child — today's "appear in shared copies" is exactly the Stream.
- Existing Clicks have **no export purposes** (the concept did not exist), and — because purposes are immutable — they cannot gain them. A school that wants to publish from an existing group creates a new Click with the export purposes and re-invites. This is consistent with immutability being the whole point: you never silently acquire an export purpose over an existing consent.
- No new per-child rows to backfill.

## Honest limits and copy

Match the article's already-written limits, do not invent new ones:

- **Forward-only.** myClick controls the develop and its own Stream. Once a file is exported it cannot be clawed back — the same limit as revocation.
- **Internal is intended scope, not containment.** Consenting to internal publication means "my child in the community's own materials." If the school then uses that file publicly, that is the school breaching consent (provable via the stamp), not myClick failing to prevent it.
- **The school stays the controller.** myClick enforces the purposes the school declares; it does not decide them and does not become the controller.

## What ships with this feature

Per the "triggering feature ships its own protocol and brand updates" rule, the implementation of #780 owns and lands, in the same work:

- **Protocol / data-flow** — the Click purpose-set declaration and the provenance stamp's new purpose field; `myclick-protocol` (`PROTOCOL.md`, consent + provenance sections) updates before code lands.
- **Data model** — `docs/data-model.md`: the two dials stay, plus the immutable Click purpose set and the purpose→opt-in mapping.
- **ADR-0014** — amended to record the develop purpose.
- **Copy / brand** — the purposes screen copy, the About declaration, the develop-boundary honesty line, and the sensitive-purpose read-back line; keep the "what we store" page and the legal Help atom claims in step.
- The legal Help atom's row-1 / row-5 `Subject to → planned` bullets flip to live once this ships.

## The open five percent

Settled above. Details still to nail in implementation:

- **Multi-Click purpose resolution** — the exact rule when a recognised child belongs to more than one contributing Click with different stated purposes, and how it composes with the premises-scoped recognition union.
- **Exact develop UI** — where the target-purpose picker and live count sit in the Light Table develop flow (`LightTableInspectEditor`), and the disabled-output affordance.
- **The creation purposes screen** in myClick's native film-neutral skin (layout, grouping, and copy are settled; the visual skin is not yet drawn in-app).
- **Field / table / RPC names** and whether the Click's set is a join or an ordered array.

## Connections

- Generalises the per-Click distribution-consent invariant to purpose scope (opting into a Click is not consent to appear outside it).
- Builds on, and leaves untouched, the two existing opt-ins (recognition + `optin.distribute`, ADR-0016).
- Enforced at the Light Table develop/publish pipeline and the Stream.
- Feeds the provenance stamp (ADR-0014) and, through it, the controller evidence view (#782) and parent data view (#783).
- Guardian binding (#781) attaches "who accepted" onto the recognition opt-in this feature reads.
- Issue: [#780](https://github.com/carlheinmostert/myClick/issues/780).
