# Parent data view / DSAR — design spec (#783)

The screen a parent opens on their own child and gets the whole truth: everything myClick holds, everywhere the child is recognised, every control to change it — in one honest place, assembled on the parent's own device, and never read in plaintext by our server.

## Table of contents

1. [Status](#status)
2. [What this makes true](#what-this-makes-true)
3. [Legal drivers](#legal-drivers)
4. [The "your child's data" screen](#the-your-childs-data-screen)
   - 4.1 [Child identity](#41-child-identity)
   - 4.2 [The forward-only banner, front and centre](#42-the-forward-only-banner-front-and-centre)
   - 4.3 [Recognised in — one card per Click](#43-recognised-in--one-card-per-click)
   - 4.4 [Recent activity](#44-recent-activity)
   - 4.5 [Two whole-child actions: download and delete](#45-two-whole-child-actions-download-and-delete)
   - 4.6 [The feel, and the house UI rule](#46-the-feel-and-the-house-ui-rule)
5. [Mostly already built — the consolidation story](#mostly-already-built--the-consolidation-story)
6. [The grain: per enrolled record, and the co-parent limit](#the-grain-per-enrolled-record-and-the-co-parent-limit)
7. [The guardian-scoped read: fetch_my_child_evidence(person_id)](#the-guardian-scoped-read-fetch_my_child_evidenceperson_id)
8. [The controls, consolidated](#the-controls-consolidated)
9. [Download and portability — both forms, the lighter self-to-self posture](#download-and-portability--both-forms-the-lighter-self-to-self-posture)
10. [Delete — the erasure control](#delete--the-erasure-control)
11. [Honest limits](#honest-limits)
12. [Current state](#current-state)
13. [Proposed shape](#proposed-shape)
14. [What ships with this feature](#what-ships-with-this-feature)
15. [The open five percent](#the-open-five-percent)
16. [Connections](#connections)

---

## Status

Design workshopped and settled with the founder on 2026-07-16. ~95% design certainty; the open details are in [The open five percent](#the-open-five-percent). Implementation is a separate, later piece of work.

The **fifth and last** of the five features that make the POPIA / GDPR legal Help atom true rather than aspirational, and the one that faces the person the whole product is built to protect: **the parent, on behalf of their child.** It is the **data-subject** surface — access, control, portability, and erasure — where its four siblings are controller-facing plumbing. Consent purposes (`consent-purposes-spec.md`, #780) define *what* was consented; guardian binding (`guardian-binding-spec.md`, #781) and biometric identity validation (`biometric-identity-validation-spec.md`, #797) establish *who* consented and *that the child is real*; proactive transparency notices (`proactive-transparency-notices-spec.md`, #784) keep the guardian *aware*. #783 gives the guardian the **mirror image of all of it** — one screen to see everything and change anything.

Its defining fact, and the reason it is small: **most of it already exists but is scattered and partly headless.** The consent controls are built and guardian-gated — they just live per-Click, one Click at a time. The full-account export is built and has *no button*. The cross-Click "where is my child recognised" read is built and drives the exposure pills already on the roster. #783 is largely **consolidation** — pulling built, guardian-gated controls into one per-child screen — plus one new guardian-scoped read, a surface for the existing export, an on-device access document, and a UI for the already-built per-event opt-out.

It is the **guardian scope of #784's Click History tab.** #784 ships one member-facing History tab over the Click change-history and states plainly that #782 and #783 are *role-specialised presentations of that same history*. #782 is the admin, per-child specialisation (evidence framing + export); #783 is the guardian scope — the same history, sliced to the parent's own child, with the withdraw / download / delete controls attached.

## What this makes true

The legal Help atom, row 9 (transparency), read from the parent's side:

> "As a parent you can open your own child and see, in plain language, everything myClick holds about them and everywhere they are recognised — and change any of it, or take it all away, from that same screen."

Today a parent's controls are real but **fragmented**. To turn off streaming for their child in one Click, a parent walks into that Click, into its Recognised People list, into the child's row, and flips a switch — then does it again for the next Click. To see where the child is recognised at all, they read the exposure pills on the roster. To leave a Click, they opt out from inside it. To delete the child, they swipe on the roster. Nothing gathers "your child's data" into one place the way a data subject expects to find it. #783 gathers it.

The honest limit, stated plainly and kept front and centre in copy: the screen can show and change what happens **inside myClick from now on** — it cannot reach a photo already shared into someone else's library, and it cannot show a *different* enrolment of the same child that another account made and myClick, by design, never linked (see [Honest limits](#honest-limits)). The parent controls the future and sees their own record completely; myClick is honest about the two edges it cannot cross.

## Legal drivers

- **POPIA s.23 — access to personal information.** A data subject may require confirmation of what personal information a responsible party holds and a record of it. #783 is that record, per child, for the guardian.
- **POPIA s.24 — correction and deletion.** The right to correct or delete personal information. Correction is already met by the inline name edit; deletion is the whole-child `delete_person` purge.
- **POPIA s.18 — notification** and the transparency duty this view discharges directly to the subject.
- **GDPR Art 15 — right of access.** "Just show me what you hold about my child," in a form a parent can read. The on-device access document.
- **GDPR Art 17 — right to erasure.** The delete control.
- **GDPR Art 7(3) — withdraw as easily as given.** Consent must be as easy to withdraw as it was to give. The per-Click recognition and streamed-photos toggles put withdrawal exactly where the parent looks for it — one tap, same screen, no form.
- **GDPR Art 20 — data portability.** A machine-readable copy of the data the subject provided. The existing full-account export.
- **GDPR Art 5(1)(a), Art 12-14** — transparency and information to be provided.
- Heightened for children throughout: **POPIA s.34-35, GDPR Art 8** — a child's data is processed under a guardian's authority, so the data-subject rights are exercised *by the guardian*, which is exactly the gate this screen runs on (`is_guardian`, primary or co).

## The "your child's data" screen

The parent opens their own child from the roster and gets a single, honest screen — **the same per-child screen they already use** (`PersonDetailView`), grown to carry the data-subject story top to bottom. It is parent-facing, so it reads warm and plain, not like an evidence document; where #782's admin card states boundaries for a regulator, this one speaks to a parent about their kid.

The founder-approved shape, top to bottom:

1. **Child identity and verified status** — the child's name, "your child," and a steady tick when the school has confirmed the child's identity.
2. **The forward-only banner** — the honest limit, stated plainly, up top.
3. **Recognised in** — one card per Click the child is opted into, each showing the Click's declared purpose above two per-Click toggles, with the per-event opt-out below the cards.
4. **Recent activity** — the guardian-scoped slice of the change-history, with a way through to the full history.
5. **Two whole-child actions** — download the child's data, and delete the child's record.

The rest of this section walks each band in turn.

### 4.1 Child identity

The child's name, resolved **on the parent's own device**, under a quiet **"your child"** framing. The server never holds the plaintext name; the parent's device decrypts the name ciphertext locally via the parent's **own vault wrap** (`fetch_my_person_vault_wrap`, migrations 0029 / 0057) — the same decrypt path the roster and the cross-Click exposure pills already use. This is a guardian looking at a child they enrolled or co-guard, so the read rides the guardian's own key material, not a Click group key ([§7](#the-guardian-scoped-read-fetch_my_child_evidenceperson_id)).

The name is **inline-editable in the app bar**, exactly as today (the house inline-edit affordance — a dashed underline, no Save button, auto-commits on blur). That inline edit *is* the correction right (POPIA s.24 / GDPR Art 16): a parent fixes a misspelled name or a wrong age in place, and it propagates from the family record outward (the family is the roster source — `guardian-binding-spec.md` §5.3). No separate "correct my data" flow is needed; the one we built already is it.

Beside the name sits a **steady verified indicator** — a small green tick when the school has confirmed the child's biometric identity (#797), with "verified by the school" naming *who* does it, so a parent knows it is not their task. It is shown **always**, not only when something is wrong: a status a parent first meets *as a problem* reads as alarm, so the reassurance is the default and its **absence** becomes the signal. When the child is not yet verified the indicator stays calm — a plain "not yet verified — your school does this," never a red alert. The validator's organisation (the #797 admin-and-evidence-only detail) is not shown to a parent; they see *that* their child is verified — the plain, reassuring fact — not the cross-school validator record.

### 4.2 The forward-only banner, front and centre

Directly under the identity, before any control, sits the honest limit — the founder-voice moment of the feature. It is not buried in a footnote or a help page; it is the second thing the parent reads, because it frames every toggle below it:

> "Changes apply to new photos within seconds. We can't reach photos already shared — withdrawing is forward-only."

This is the same limit myClick states everywhere revocation appears (`copy-guide.md:52` — *"We can't reach into other people's photos — revocation is forward-only"*; `copy-guide.md:150`; `myClick_founding_brief.md:294` — *"We can't reach into someone else's camera roll... Revocation applies to future photos"*), placed here at the exact moment a parent is about to change their mind about a child's exposure. Putting it up top is deliberate: a parent who flips a toggle should already know, before they tap, precisely what the tap can and cannot undo. Honest about limits, front and centre — not a disclaimer we hope they miss.

### 4.3 Recognised in — one card per Click

The heart of the screen: **one card per Click the child is opted into**, drawn cross-Click from the exposure read the roster pills already run (`list_my_people_click_exposure`, migration 0019). Each card carries, top to bottom:

- **The Click's declared purpose**, in plain language — from #780's immutable purpose set — e.g. *"Photos used for: the stream, school materials, and a public gallery."* This line is **load-bearing**, not decoration. It is what informs the parent's decision *at the moment of the decision*, and it quietly surfaces #780's **sensitivity gradient**: a Click that can publish publicly reads visibly heavier than one that only streams inside the group. A parent deciding whether to keep streaming on for a class Click and a marketing Click should see, on each card, that those two Clicks do very different things with a photo. Parent-friendly prose, never jargon chips — the About-section pills are the school's declaration; this is the same fact said to a parent.
- **"Recognised here"** — the recognition opt-in for this Click. On means the child is recognised and cleared in a photographer's frame under this Click; off is `opt_out_person` (the guardian's own-child withdrawal, guardian-gated). Turning it off is *withdrawing consent* for that Click (the copy-guide term for leaving a Click, `copy-guide.md:177`).
- **"Appears in streamed photos"** — the Group Stream distribution opt-in for this Click (`set_distribution`, migration 0052; guardian-gated). On means the child appears in the group's in-app Stream; off means the child is blurred in every published copy while staying recognised in the photographer's own frame. The term is **"streamed photos"**, never "shared photos" (matching #780 / #784 and the live label already in the app).

Below the cards, the **per-event opt-out** lives here too — the control that holds a child out of one specific event without touching the Click ("Not this event"), plus its standing form ("Not any event"). These are defined and made reversible by #784 (`event_exclude_person` / `event_include_person` / `standing_event_exclusion`); #783 is where the **parent-facing surface** for them lives, on the child's own screen, reading those controls ([§8](#the-controls-consolidated)).

The grain is deliberate: **consent controls are per-Click** (recognition + streamed-photos, one pair per Click; the per-event hold below). There is intentionally **no** "take my child out of every Click at once" shortcut — the per-Click toggles are the granular control, and delete is the nuclear one. A parent who wants out of everything deletes the record; a parent who wants out of *this* Click flips *this* card.

### 4.4 Recent activity

A short, plain-language timeline of what recently touched **this** child — the **guardian-scoped slice** of the Click change-history #784 writes: *"You added Sam to Greenfield 3B," "Told: Sports Day added," "Greenfield 3B added a photographer."* It mixes the guardian's **own acts** (opting in, flipping distribution, opting out of an event) with the **Click-level changes the guardian was notified about** — the same events the #784 digest deep-links into, here as a standing list rather than a push.

A **"view full history"** affordance leads into the complete guardian-scoped History tab (#784's guardian scope), of which this band is the recent head. Names resolve **on-device**, only from what the guardian is entitled to see — the server stores opaque ids in the audit `detail` and never a name, exactly as everywhere else.

This band is honest about its own completeness: it shows what myClick recorded as **events**. Where a consent act does not yet emit an audit event (see [§7](#the-guardian-scoped-read-fetch_my_child_evidenceperson_id) and #782's consent-event emission gap), the band falls back to the state stamp and the honest label — never a fabricated line.

### 4.5 Two whole-child actions: download and delete

At the foot, two actions that concern the **whole child**, not a single Click:

- **Download [child]'s data** — the access + portability right, in **both** its forms ([§9](#download-and-portability--both-forms-the-lighter-self-to-self-posture)): the machine-readable full export, and a friendly on-device document.
- **Delete [child]'s record** — the erasure right ([§10](#delete--the-erasure-control)): the built nine-table server purge plus device tombstone, guardian-gated, forward-only, destructive, behind an honest confirm that names the shred.

The asymmetry with the per-Click controls above is the settled design: **consent is per-Click; access, portability, and erasure are whole-child.** You tune exposure one Click at a time, but you download or delete the child as a whole — because the data and the biometric are the child's, held once, spanning the Clicks.

### 4.6 The feel, and the house UI rule

The settled feel is a **warm, plain per-child screen** — the parent's honest home for their kid's data, not a compliance form. It follows the house app-UI rule exactly: **monochrome, with a single blue accent reserved for actions** (Download, Delete, "view full history", and the toggles' interactive affordance). Everything that is *data* — the name, the purpose lines, the activity timeline — is neutral, and sensitivity is shown by **label and words**, not by tinting (a public-capable Click reads heavier because its purpose line *says* so). The one deliberate exception is **status colour**, used only for a universal signal and only twice: the **green verified tick** (trust confirmed) and the **red delete** (destructive) — the convention every OS shares, held to those two meanings so colour never creeps into data or categories. As a screen more than one level deep it carries a top-right **Done** that pops to the roster root, with the chevron stepping back one level.

## Mostly already built — the consolidation story

The single most important framing for anyone scoping #783: it is **largely consolidation**, not new machinery. Almost every control already exists, guardian-gated and correct — it is just scattered across the app or headless. This table is the feature, at a glance.

| Control on the screen | Built / scattered / headless / designed | Where it lives today | #783's move |
| --- | --- | --- | --- |
| **"Recognised here"** (recognition opt-in / withdraw) | **Built**, guardian-gated | `opt_in_person` / `opt_out_person` (`ApiClient.swift:349` / `:641`); UI is Switch 1 per-Click in `ClickRecognisedPeopleSection.swift` | Surface as a per-Click toggle on the child's own screen, cross-Click |
| **"Appears in streamed photos"** (distribution opt-in) | **Built**, guardian-gated | `set_distribution` (`ApiClient.swift:666`, migration 0052); UI is Switch 2, "Appear in the streamed photos", in `ClickRecognisedPeopleSection.swift:29` | Same toggle, consolidated per-Click on the child's screen |
| **Per-Click declared purpose** (informs the decision) | **Designed** (#780) | Click About-section pills (Click-level) | Render the plain-language purpose above the two toggles, per card |
| **Per-event opt-out** ("Not this event" / "Not any event") | RPC **built, no UI**; reversibility + standing switch **designed** (#784) | `event_exclude_person` (`ApiClient.swift:754`; SQL `0008_premises.sql`, guardian-gated); `event_include_person` + `standing_event_exclusion` are #784 | Give it a parent-facing UI below the cards, reading #784's controls |
| **Cross-Click "where is my child recognised"** | **Built** (drives the roster pills) | `list_my_people_click_exposure` (migration 0019); `clickExposurePills` on `RosterListView.swift:521` off `PeopleExposureModel` | Grow the pills into full per-Click cards on `PersonDetailView` |
| **Rename / correct** (POPIA s.24 / Art 16) | **Built** | `update_person` (rename/age, ciphertext); inline name edit in the app bar (`PersonDetailView.swift` toolbar) | Already satisfied — the inline edit *is* the correction right |
| **Download — full export** (Art 20 portability) | **Built, headless** | `export_my_data()` (migration 0006) → `exportMyData()` (`ApiClient.swift:438`) → `ExportedAccountData`; **no UI caller exists** | Add the download button — give the built export a surface |
| **Download — per-child access document** (Art 15) | **Designed** | on-device assembly, same posture as #782 §9 | Render on-device via the parent's vault wrap; lighter self-to-self posture |
| **Delete [child]'s record** (Art 17 erasure) | **Built**, guardian-gated | `delete_person` (migration 0056, ADR-0023) + `RosterAuthority.delete` tombstone; UI = swipe (`RosterListView.swift:180`) + "Remove from roster" (`PersonDetailView.swift:261`) | Keep as the whole-child destructive action; reframe copy as the erasure right |
| **Recent activity** (guardian slice) | **Designed** (#784) | the Click History tab, guardian scope | Surface the guardian-scoped recent slice + "view full history" |
| **Verified status** (shown, not a control) | **Designed** (#797) | admin / evidence-side today (#782 badge, #797 record) | Show a steady verified tick near identity — always on, calm when pending |
| **The composed read** | **Designed** (#783 adds) | — | New `fetch_my_child_evidence(person_id)` — one cross-Click, guardian-gated read backs the whole screen |

The pattern the table shows: #783 owns almost no new *machinery* — it owns the **consolidation onto one screen, one new guardian-scoped read, one export surface, one on-device document, and the parent UI for the per-event opt-out.** Everything else already works; it is just not gathered where a data subject would look for it.

## The grain: per enrolled record, and the co-parent limit

The parent side inherits the same grain as #782, and it must be said honestly here too so a parent never reads it as a gap.

Per [ADR-0015](../adr/0015-duplicate-child-enrolment-consent.md), a `Person` in myClick is *"a biometric record one guardian created," not "a canonical human."* myClick **cannot correlate the same child across accounts** — doing so would need the cross-account biometric index the whole privacy posture refuses to build. So the DSAR is scoped to **the records this parent guards** — primary or co-guardian (the `is_guardian` gate is primary-or-co, `0005_predicates.sql:71`, so co-parents each get the full view of the shared record).

What this means for the parent, stated plainly:

- **A parent sees everything under the enrolment records they guard** — completely. If mum and dad co-guard one record, both see the same full picture of that record and can both act on it.
- **But if a co-parent made a separate, *uncorrelated* record of the same child** (dad enrolled her independently in his own account, never linked), this DSAR literally **cannot** show that record. myClick never linked the two children, so it has nothing to reveal — not "hidden," genuinely *not held as one thing*.

This is a **feature of the privacy posture, not a limitation of the DSAR**: the same refusal-to-correlate that means myClick can never build a cross-account map of a child is what bounds what any one parent's DSAR can enumerate. The copy says this without apology — "This is the record you guard. If someone else enrolled [child] separately in their own account, that's their record, held apart — myClick never links a child across accounts." The honest limit reads as the promise it actually is.

## The guardian-scoped read: fetch_my_child_evidence(person_id)

The screen is served by a dedicated, `is_guardian(person_id)`-gated projection — call it **`fetch_my_child_evidence(person_id)`** — the **guardian variant** of #782's admin `fetch_child_evidence(click_id, person_id)`. It composes the same underlying material, re-scoped from admin to guardian and from one-Click to cross-Click. Precisely what changes:

**The gate flips admin → guardian.** #782's read is `is_admin`-gated (a school proving a child in a Click it administers). #783's is `is_guardian`-gated, **per person** — so it is available to whoever guards the child, and because the gate is primary-or-co, **both co-parents** get it. A parent needs no admin rights anywhere to see their own child.

**The scope goes cross-Click.** #782 answers "this child, in *this* Click." #783 aggregates **every Click the record is opted into** — the whole "recognised in" set that the exposure read (`list_my_people_click_exposure`, 0019) already computes. One call backs every card.

**It drops what only a controller needs.** Re-scoping to the guardian removes three things #782 carries:

- **#782's admin guardian-of-child read (§7.3)** — the "who guards this child" RPC. The parent *is* the guardian; there is nothing to look up.
- **#781's verified-email surfacing** — that is the *school* checking the parent's email against its roster. When the parent views their own child, the school-match is irrelevant; the parent knows who they are.
- **#797's validator-org detail** — an admin-and-evidence-only field (which organisation vouched). A parent sees *whether* their child is verified (a plain fact about their own child), not the cross-school validator detail that #797 deliberately keeps admin-scoped.

**It keeps the audit-slice resolution.** #782 §7.2's logic — gathering every audit entry *about this child* across the opt-in / person / account / Click-level-within-window grains — is exactly what powers the recent-activity band and the full guardian history. #783 reuses it wholesale, filtered to the guardian's own child.

**It adds inline controls.** #782's read backs a *view* (and an export). #783's backs a **control panel** — the same composed state, but every element is actionable: the toggles write `opt_out_person` / `set_distribution`, the per-event control writes the #784 exclusion RPCs, the actions call the export and `delete_person`. The read composes; the screen acts.

**Decrypt via the parent's vault wrap, not the group key.** #782 decrypts names via the admin's Click **group key** (an admin is a Click member). #783 decrypts via the parent's **own person vault wrap** (`fetch_my_person_vault_wrap`, 0029 / 0057) — the guardian holds their child's content key directly, independent of any Click membership, so the read works even for a Click the parent is authenticated-only in. Names come back as **ciphertext**; the parent's device resolves them locally. The server stays blind, exactly as it is for the roster.

## The controls, consolidated

The screen gathers four kinds of control, and the grain of each is a settled decision:

- **Per-Click recognition** — "Recognised here," writing `opt_in_person` / `opt_out_person` (guardian-gated). One per Click card. Off is *withdraw consent* for that Click, forward-only.
- **Per-Click streamed-photos** — "Appears in streamed photos," writing `set_distribution` (guardian-gated, migration 0052). One per Click card. Off blurs the child in every published copy while keeping them recognised in the photographer's own frame.
- **Per-event opt-out** — "Not this event" (one timed Place) and "Not any event" (standing, per-Click). Guardian-gated, below the cards. The RPCs are #784's (`event_exclude_person` exists today, guardian-gated but with a stale client doc-comment; `event_include_person` and `standing_event_exclusion` are #784's additions). #783 provides the **parent-facing surface**; the two features co-own the event-exclusion story, and whichever lands first fixes the stale comment ([§14](#what-ships-with-this-feature)).
- **Whole-child** — download and delete, at the foot, concerning the child as a whole.

**The purpose line is what makes the per-Click decision informed.** This is the #780 hook, and it is why each card leads with the Click's declared purpose. A parent flipping "Appears in streamed photos" on a class Click is making a small, low-stakes choice; the *same* toggle on a Click whose purpose line says "a public gallery" is a materially bigger one. Showing the purpose above the toggles surfaces #780's **sensitivity gradient** exactly where it matters — at the tap — so the control is not just present but *understood*. A parent should never flip a public-capable Click's switch thinking it only affects the in-app stream. The card tells them, in their own words, what this Click does with a photo before they decide.

There is deliberately **no bulk "opt out of everything" control.** The per-Click toggles are the granular lever; `delete_person` is the whole-child one. Anything in between would be a false convenience — a parent who wants their child out of *every* Click wants the record gone, and delete is the honest, complete way to do that.

## Download and portability — both forms, the lighter self-to-self posture

"Download [child]'s data" is **both** rights at once, because a parent means two different things by "give me my child's data," and myClick answers both:

**(a) The machine-readable full export — portability (GDPR Art 20).** The built `export_my_data()` (migration 0006) returns the self-scoped, account-wide export blob — `ApiClient.exportMyData()` (`:438`) decodes it into `ExportedAccountData` (an opaque `JSONValue` passthrough; the ciphertext is never returned as server-read plaintext). It is **account-scoped** and **already built** — and today it has **no UI caller anywhere**. #783 gives it its surface: a "download the full data file" affordance for the parent who wants the portable, machine-readable copy to take elsewhere.

**(b) The friendly on-device per-child document — access (GDPR Art 15).** The "just show me, readably, what you hold about my child" form: a human-readable document assembled **on the parent's device**, in the same on-device posture as #782 §9 — the server returns ciphertext + opaque ids, and the parent's device decrypts via its **vault wrap** and renders the document locally. It mirrors the screen's shape (identity, recognised-in with purposes, recent activity) into something a parent can read and keep.

**The self-to-self posture — why (b) is lighter than #782's admin export.** #782's export is an admin concentrating a *different person's* child's name + guardian email + verification into a document that leaves the app — a genuine disclosure across a trust boundary, so it earns an **admin gate**, a **PII-concentration DPIA exception**, and its own **`evidence.exported` audit event**. #783's per-child document is a parent exporting **their own child to themselves** — a **self-to-self disclosure**, where the data never leaves the data subject's own control boundary. So it needs **none** of that machinery:

- **No admin gate** — the guardian gate that already runs the screen is the whole authorisation.
- **No PII-concentration DPIA exception** — nothing is concentrated across a trust boundary; the parent already holds this about their own child.
- **No `evidence.exported` audit event** — there is no cross-boundary disclosure to record. (The parent's *own* actions on the screen still write their ordinary audit lines; it is only the export-as-disclosure event that #782 needs and #783 does not.)

The distinction is elegant and worth stating in the ADR: **the same on-device assembly, minus the safeguards that only a cross-boundary disclosure requires.** A parent reading their own child's data to themselves is the one case where the heavy export treatment is simply not warranted.

## Delete — the erasure control

"Delete [child]'s record" is the erasure right (POPIA s.24 / GDPR Art 17), and it is **already built** — #783 reframes its copy, it does not build new deletion.

The control is the existing `delete_person` (migration 0056, [ADR-0023](../adr/0023-person-deletion-purges-server.md)): a nine-table server purge (content-key wraps, embedding, opt-ins, event exclusions, distribution revocations, stream-blob subjects, pending guardian proposals + requests, guardianships, then the person row — all-or-nothing) plus the `RosterAuthority.delete` **device tombstone** that keeps the reinstall-heal from resurrecting the person. It is:

- **Guardian-gated** — `is_guardian` is read *before* the existence check; a non-guardian fails loud, and no one can delete a child they don't guard (`0056` ~:98).
- **Idempotent** — already-gone is a no-op, no exception-driven control flow.
- **Audited** — writes an append-only `person.deleted` entry (with a null `click_id`, since a purge is account-scoped not Click-scoped, `0056:128`).
- **Forward-only** — it removes the content; it performs **no group-key rotation** (this is content removal, not member revocation), and it cannot recall a photo already streamed or developed. The forward-only banner ([§4.2](#42-the-forward-only-banner-front-and-centre)) is the same honest limit, restated at the destructive edge.

Today this fires from a roster swipe (`RosterListView.swift:180`) and the "Remove from roster" button (`PersonDetailView.swift:261`), behind a confirm that names the shred. #783 keeps the mechanism and reframes the copy as what it legally is — **erasure of the child's record** — so a parent exercising Art 17 finds it named as such, at the foot of their child's data screen, next to download. Delete stays deliberately the **only** whole-child "take it all away" action; there is no softer bulk withdrawal that leaves the record behind.

## Honest limits

Three limits, all stated plainly in copy, none of which reads as a gap once explained:

1. **Forward-only revocation, front and centre.** Every control on the screen changes what happens to **new** photos, within seconds — none can reach a photo already shared into someone else's library or developed to their Apple Photos. This is the banner at the top ([§4.2](#42-the-forward-only-banner-front-and-centre)), the same limit myClick states everywhere revocation appears, placed at the moment of the decision rather than hidden. "Withdrawing is forward-only" is not fine print here; it is the second line on the screen.

2. **The per-enrolled-record grain — the co-parent limit.** The DSAR shows everything under the records the parent guards (primary or co), completely — but it cannot show a *separate, uncorrelated* record another account made of the same child, because myClick never links a child across accounts ([§6](#the-grain-per-enrolled-record-and-the-co-parent-limit); [ADR-0015](../adr/0015-duplicate-child-enrolment-consent.md)). Stated as the privacy promise it is, not an omission.

3. **On-device, server-blind.** The whole view is assembled from ciphertext the parent's own device decrypts via their vault wrap; the server never holds the plaintext name, never reads the child's data, never assembles the document. The access document "never leaves as plain text" is literally the architecture — there is no server-side plaintext read to leak, upholding the same posture that dropped the last server-side plaintext-PII path in migration 0032.

## Current state

What exists on `origin/staging` today, and the precise gaps #783 fills. Grounding citations are `file:symbol` / `file:line` on `origin/staging`.

**The screen to grow.**

- `ios/MyClick/Roster/PersonDetailView.swift` — `struct PersonDetailView` (:11), `var body` (:150). Today it is capture/enrolment management (looks/variants + the encrypted matcher-crop sidecars, Sections at :152 / :198), the inline-editable name in the app-bar `.toolbar` (:271, the house dashed-underline affordance, no Save), and one destructive action — "Remove from roster" (:261), which routes through `roster.delete` → `delete_person`. **The consent controls are not here today.**
- `ios/MyClick/Roster/RosterListView.swift` — "My Family" (`navigationTitle` ~:271); the cross-Click exposure pills `clickExposurePills` (~:521) off `PeopleExposureModel` / `list_my_people_click_exposure` (server-blind name ciphertext); swipe-to-delete (:180).

**The consent controls (built, guardian-gated, but scattered per-Click).**

- `ios/MyClick/Clicks/ClickRecognisedPeopleSection.swift` — the per-Click dependents surface: `ClickDependentDetailView` carries the **two switches** — Switch 1 "Recognise [dependent]" (the opt-in, ~:23) and Switch 2 "Appear in the streamed photos" = `set_distribution` (~:29). This is where a parent tunes a child *today*, one Click at a time.
- `opt_in_person` / `opt_out_person` — `ApiClient.swift:349` / `:641`, both guardian-gated (`opt_out_person` is the guardian's own-child withdrawal, distinct from the admin's `admin_remove_person`, which is `is_admin`-gated roster curation, `:658`).
- `set_distribution` — `ApiClient.swift:666`, migration 0052; **guardian-gated** (the doc-comment confirms `is_guardian`-gated server-side; distribution-off blurs the child in every published copy while clear in the photographer's own copy). Internal doc-comment still says "Appear in shared photos"; the user-facing label is already "streamed photos."
- `event_exclude_person` — `ApiClient.swift:754`; SQL `supabase/migrations/0008_premises.sql` (~:219), **`is_guardian`-gated** ("you may only exclude a child you guard"), event-kind premises only. The **client doc-comment wrongly says "Admin-gated"** (`ApiClient.swift:753`). **RPC built, no UI, no un-exclude** (the reversibility, the standing switch, and the comment fix are #784).

**The whole-child actions (built).**

- `delete_person` — migration 0056, [ADR-0023](../adr/0023-person-deletion-purges-server.md): nine-table purge + device tombstone, guardian-gated (`is_guardian` before existence check, ~:98), idempotent, audited `person.deleted` (null click, :128), forward-only (no key rotation, ~:35). UI: swipe `RosterListView.swift:180` + button `PersonDetailView.swift:261`.
- `update_person` — rename / age, ciphertext; drives the inline name edit (the correction right).

**The export (built, headless).**

- `export_my_data()` — migration 0006; `ApiClient.exportMyData()` (`:438`) → `ExportedAccountData` (`ApiTypes.swift:1046-1049`, a `typealias … = JSONValue` opaque passthrough; ciphertext never returned as server-read plaintext). Self-scoped, account-wide. **No UI caller exists anywhere** — #783 gives it a button.

**The guardian reads (built).**

- `list_my_people_click_exposure` (migration 0019) — cross-Click "where is my child recognised," server-blind name ciphertext; `PersonClickExposureRow` (`ApiTypes.swift:757`); drives the roster pills.
- `is_guardian(person_id)` (`0005_predicates.sql:71`) — true for a **primary or co** guardian (data-model §8.2). `fetch_my_person_vault_wrap` (0029 / 0057) — the parent-device decrypt path. `fetch_my_persons` (0006 / 0025) — what myClick holds about my child. `list_my_clicks` `my_recognised` (0059).
- Co-guardianship: `request_guardianship` + accept wired (`GuardianshipRequestsModel.swift`); propose / accept / handover (0030) built but no UI.

**Designed-only (no staging code).** `event_include_person` + `standing_event_exclusion` (both `proactive-transparency-notices-spec.md` §9, absent from staging); the #780 consent-purpose vocabulary and the plain-language purpose line; the #784 guardian-scoped History tab; `fetch_my_child_evidence` (#783 adds); the per-child on-device access document. #783 reads all of these where present and degrades honestly where absent (a purpose-less Click shows the plain "recognise my child" pair; a Click with no recent changes shows an empty activity band).

## Proposed shape

Design-level — described, not implemented. Names finalise in implementation. Everything stays metadata-only and server-blind; no name, face, or biometric crosses the server, exactly as the roster, exposure, and audit reads already hold.

1. **`fetch_my_child_evidence(person_id)`** — a new **`is_guardian`-gated** projection ([§7](#the-guardian-scoped-read-fetch_my_child_evidenceperson_id)). The guardian, cross-Click variant of #782's `fetch_child_evidence`: returns, for one child the caller guards, the composed **state** (the recognised-in Click set with each Click's #780 purpose, the two opt-in states per Click, verification status as a plain fact) plus the child-relevant **audit slice** (reusing #782 §7.2's resolution logic, filtered to the guardian's child). Names come back as **ciphertext** for on-device decryption via the parent's **vault wrap**. One call backs the whole screen. Drops #782's admin guardian-of-child read, #781's verified-email surfacing, and #797's validator-org detail; keeps the audit-slice resolution; adds that every element is actionable.

2. **The export surfaces** — a "Download [child]'s data" affordance that offers **both** forms ([§9](#download-and-portability--both-forms-the-lighter-self-to-self-posture)): a button that calls the built `export_my_data()` for the machine-readable full file (giving the headless RPC its first UI), and an on-device per-child access document assembled from the projection's ciphertext + ids, decrypted and rendered locally — **no** admin gate, **no** DPIA exception, **no** export audit event (the self-to-self posture).

3. **The per-event opt-out UI** — the parent-facing surface for "Not this event" (`event_exclude_person`) and "Not any event" (`standing_event_exclusion`), below the Click cards, reading and writing the #784 RPCs (including `event_include_person` for reversibility). Co-owned with #784; #783 owns the placement on the child's screen.

4. **The consolidated control panel on `PersonDetailView`** — the per-Click cards (purpose line + the two existing guardian-gated toggles), the recent-activity band with "view full history" into the #784 guardian History tab, and the two whole-child actions. Grows the existing screen; introduces no new consent mechanism.

No new key material, no third-party SDK, no content in any payload beyond the ciphertext and metadata the roster, exposure, and audit reads already carry.

## What ships with this feature

Per the "triggering feature ships its own protocol and brand updates" rule, #783's implementation owns and lands, in the same work:

- **Data model** — `docs/data-model.md`: the `fetch_my_child_evidence` guardian projection and its cross-Click, vault-wrap-decrypt scope; the parent DSAR's per-enrolled-record grain and the co-parent limit; the note that the built `export_my_data` gains a parent surface and the on-device per-child access document its self-to-self (no-gate / no-DPIA / no-audit) posture.
- **ADR** — the parent data view / DSAR, centred on the **self-to-self disclosure** distinction (why the parent's own-child access document is exempt from the export PII-concentration exception #782 carries), and the guardian-scoped re-scope of the #782 read. In the same disclosed-decision family as ADR-0023 (deletion) and ADR-0015 (the per-record grain).
- **PROTOCOL.md** — a note that the guardian evidence read and the on-device access document are metadata-only + name-ciphertext, decrypted via the parent's vault wrap, with no server-side plaintext path (upholding the 0032 posture); and that the parent's own-child export is a self-to-self disclosure carrying no cross-boundary audit event.
- **Copy / brand** — the founder-voice screen copy: the **forward-only banner** ([§4.2](#42-the-forward-only-banner-front-and-centre), quoting the established revocation line), the "Recognised here" / "Appears in streamed photos" labels and the **"streamed photos"** term (never "shared"), the plain-language purpose lines, the **per-enrolled-record / co-parent** explainer ([§6](#the-grain-per-enrolled-record-and-the-co-parent-limit)), the "withdraw consent" framing for turning a Click off, the download's two forms, and the delete-as-erasure confirm. Keep the **"what we store"** page in step — note that a parent can see and export their own child's full record on-device.
- **The stale doc-comment fix** — correct `eventExcludePerson`'s "Admin-gated" doc-comment (`ApiClient.swift:753`) to guardian-gated, matching the SQL. This is co-owned with #784 (which also lists it); whichever ships first fixes it, and the other drops the line — it must not be double-applied or left undone.
- The legal Help atom's row-9 (transparency) and the access/erasure/portability bullets flip toward live once this ships (it depends on #780 / #784 to be fully true).

## The open five percent

Settled above. Details to nail in implementation:

- **How the per-Click purpose renders in plain language.** #780 supplies the immutable purpose set; the exact parent-friendly sentence per purpose combination (and how the sensitivity gradient reads without colour) is a copy pass.
- **Field / RPC / action names** — `fetch_my_child_evidence` and the export/document surfaces are descriptive, not final.
- **The per-child access document format** — layout in myClick's film-neutral skin, what it includes beyond the screen's bands, and the on-device render path (shared with, or forked from, #782's export renderer).
- **The per-event opt-out placement** — exactly how "Not this event" / "Not any event" sit below the cards, and how the standing switch's dominance (per #784 §9.3) reads on the parent's screen.
- **Verification indicator wording** — decided (founder, 2026-07-16): the verified status shows **always** — a steady green tick near the identity, calm "not yet verified — your school does this" when pending — never contextual-only, so a parent meets it as reassurance, not alarm ([§4.1](#41-child-identity)). The remaining detail is the exact pending-state copy and whether the tick offers a tap-through explainer.
- **The recent-activity depth** — how many lines the band shows before "view full history," and how it degrades where a consent act does not yet emit an audit event (the #782 emission gap).
- **Sequencing against the siblings** — the screen degrades honestly when #780 / #784 are absent (no purpose line; empty activity band), but the *fully honest* view needs both; the build order is an implementation call.

## Connections

- Closes the transparency / data-subject-access rows of the POPIA / GDPR legal Help atom; the fifth and last of the five sibling features, and the one that faces the parent.
- **The parent mirror of the controller evidence view (#782).** Same composed material, re-scoped admin → guardian, one-Click → cross-Click, group-key-decrypt → vault-wrap-decrypt, view+export → view+control. Drops #782's guardian-of-child read, #781's verified-email, and #797's validator-org detail; keeps #782 §7.2's audit resolution; adds inline controls and the self-to-self download.
- **The guardian scope of #784's Click History tab.** #784 ships one member-facing History tab over the change-history and names #782 and #783 as role-specialised presentations of it. #783 is the guardian scope — the child's slice, with withdraw / download / delete attached. One audit source, three scopes.
- **Reads its siblings.** #780 supplies the per-Click purpose line and its sensitivity gradient; #781 supplies the structured name (captured at the family, inherited) the screen resolves; #797 supplies the plain verified-status fact; #784 supplies the change-history behind recent activity and the per-event / standing opt-out RPCs the screen surfaces.
- **Precedents reused:** [ADR-0015](../adr/0015-duplicate-child-enrolment-consent.md) (the per-`Person` grain and the co-parent limit); [ADR-0023](../adr/0023-person-deletion-purges-server.md) (the built erasure the delete control fires); the 0032 server-blind posture (no server-side plaintext read) the on-device document upholds.
- Issue: [#783](https://github.com/carlheinmostert/myClick/issues/783).
