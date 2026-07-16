# Controller evidence view — design spec (#782)

The per-child card a school opens to prove, for one child, the whole consent story — who the guardian is and that they are verified, what was consented, and the changes they were told about — assembled on the device, exported in one tap, and never read in plaintext by our server.

## Table of contents

1. [Status](#status)
2. [What this makes true](#what-this-makes-true)
3. [Legal drivers](#legal-drivers)
4. [The per-child evidence card](#the-per-child-evidence-card)
   - 4.1 [Child identity](#41-child-identity)
   - 4.2 [Guardian](#42-guardian)
   - 4.3 [Consented to](#43-consented-to)
   - 4.4 [Verification](#44-verification)
   - 4.5 [History for this child](#45-history-for-this-child)
   - 4.6 [The develop record lives at Click level](#46-the-develop-record-lives-at-click-level)
   - 4.7 [Export evidence](#47-export-evidence)
   - 4.8 [The feel, and the house UI rule](#48-the-feel-and-the-house-ui-rule)
5. [The grain: per enrolled record, not per human](#the-grain-per-enrolled-record-not-per-human)
6. [The evidence data map](#the-evidence-data-map)
7. [The read: a dedicated child-evidence projection](#the-read-a-dedicated-child-evidence-projection)
   - 7.1 [Why not raw fetch_audit_log](#71-why-not-raw-fetch_audit_log)
   - 7.2 [The resolution logic](#72-the-resolution-logic)
   - 7.3 [The admin guardian-of-child read](#73-the-admin-guardian-of-child-read)
8. [Consent-event emission](#consent-event-emission)
9. [Export: on-device assembly, logged and gated](#export-on-device-assembly-logged-and-gated)
10. [Growing the provenance report](#growing-the-provenance-report)
11. [Current state](#current-state)
12. [Proposed backend shape](#proposed-backend-shape)
13. [What ships with this feature](#what-ships-with-this-feature)
14. [The open five percent](#the-open-five-percent)
15. [Connections](#connections)

---

## Status

Design workshopped and settled with the founder on 2026-07-16. ~95% design certainty; the open details are in [The open five percent](#the-open-five-percent). Implementation is a separate, later piece of work.

The fourth-built of the five features that make the POPIA / GDPR legal Help atom true rather than aspirational. It is the **accountability** surface: the one place a school, as controller, can stand up and *demonstrate* — per child — that it processed a child's photos lawfully. It **reads** what the other four define: consent purposes (`consent-purposes-spec.md`, #780) supply *what* was consented; guardian binding (`guardian-binding-spec.md`, #781) supplies *who* consented and that the email is verified; biometric identity validation (`biometric-identity-validation-spec.md`, #797) supplies *that the child is really that child*; proactive transparency notices (`proactive-transparency-notices-spec.md`, #784) supply the change-history and the receipts that the guardian was kept aware. #782 does not invent new consent data — it composes theirs into a per-child evidence view and a one-tap export.

It **grows an existing seed.** myClick already writes an identity-free provenance stamp on every developed photo and already has an on-device provenance report — today a developer-only screen. #782 promotes that read path into the real per-child, school-facing surface it was always built to become.

## What this makes true

The legal Help atom, rows 1 and 10 (guardian consent + accountability):

> "A school as responsible party can *demonstrate*, on demand, its lawful basis for any one child — who consented, bound to which verified contact, for which purposes, and every photo published under that consent — generated, not hand-assembled from spreadsheets."

Today that evidence is manual paperwork: a consent spreadsheet cross-referenced by hand against a folder of photos. #782 turns it into a screen the admin opens and a document the device assembles.

The honest limit, stated plainly and kept in copy: the view can only evidence what happened **inside myClick** — opt-ins, verifications, changes notified, develops and Stream deliveries. It cannot evidence what a human did with a file after it left the app, and it does not make myClick the controller. The school remains accountable; myClick hands it the record.

## Legal drivers

- **POPIA s.55 and Regulation 4** — Information Officer duties, including the duty to encourage compliance and to deal with requests and Regulator investigations; the controller must be able to show its consent basis on demand.
- **POPIA s.17 / s.18** — a responsible party must keep documentation of all processing operations and be able to show a data subject the record of collection.
- **GDPR Art 5(2) — accountability.** The controller must not only comply but be *able to demonstrate* compliance. This view is that demonstration, made per child.
- **GDPR Art 24** — the controller implements measures to ensure and *to be able to demonstrate* processing is compliant.
- **GDPR Art 30 — records of processing.** The per-child evidence pack is the child-level face of the controller's records-of-processing duty.
- Supports responding to a **parent's access request** (POPIA s.23 / GDPR Art 15) and a **Regulator audit** — the export is the artefact you hand over.
- Heightened for children throughout: POPIA s.34-35, GDPR Art 8.

## The per-child evidence card

The admin opens one child from a Click they administer and gets a single, friendly card that tells the whole story top to bottom. It is admin-facing, so it may carry more than a parent screen — but it reads as a clean card, not a spreadsheet.

The founder-approved shape, top to bottom:

1. **Child identity** — the name (resolved on-device), under a quiet "enrolled by &lt;guardian&gt;" line.
2. **Guardian** — name + verified account email, with a check that reads as verified.
3. **Consented to** — the Click's immutable purpose chips (Group Stream, Internal), and the boundary stated explicitly ("Public / external — no").
4. **Verification** — "Verified by &lt;validator&gt; on &lt;date&gt;," and what it gates ("required before any public or external use"); or the unverified state.
5. **History for this child** — a plain-language timeline (opted in; verified; notified Sports Day was added; photographer added; opted out).
6. **Export evidence** — one primary action, assembled on-device, "never leaves as plain text."

The develop record — how many photos myClick developed and how many faces it obscured — is deliberately **not** a band here: it is Click-level, not per-child (see [§4.6](#46-the-develop-record-lives-at-click-level)).

The rest of this section walks each band in turn.

### 4.1 Child identity

The child's name, resolved **on the device** — the server never holds the plaintext name. This rides the exact path the recognised-people list already uses: the admin is a Click member, holds the Click's group key, recovers the person's content key, and decrypts the name ciphertext locally. Once guardian binding (#781) ships its structured first name + surname, the card shows both (a surname is what makes one Sally distinguishable from five in a 300-child roster).

Under the name sits a quiet **"enrolled by &lt;guardian&gt;"** attribution. This is not decoration — it is load-bearing for the grain (see [The grain](#the-grain-per-enrolled-record-not-per-human)): a `Person` in myClick is one guardian's enrolment record, so the attribution names *which* enrolment this card is about.

### 4.2 Guardian

The guardian's name (decrypted on-device, as above) and their **verified account email**, with a check that means myClick has verified the email is real and controlled — the account holder proved through our own auth that they hold it. Guardian binding (#781) supplies this admin-only email read.

Honest framing carried in copy, straight from #781: the check means *the email is verified*, not that it matches the school's own record. Matching it against the school's enrolment file is the admin's own confirmation step — myClick provides the verified half, the school matches. Where a child has co-guardians, each is listed.

### 4.3 Consented to

The Click's **immutable purpose chips** — the fixed set the Click declared at creation (#780): Group Stream, Internal publication, Public, External. Because purposes are Click-level and immutable, this is a faithful statement of exactly what being recognised in this Click consented the child to.

Crucially, the **boundary is shown explicitly**, not by omission. A card that lists "Group Stream, Internal" and stops leaves the reader guessing about public use. So the card states the negative too — **"Public / external — no"** — because in an accountability document the absence of a purpose is itself evidence, and it should read as a deliberate fact, not a gap. Group Stream additionally reflects the child's per-child distribution opt-in (the one optional dial, #780): stated-and-on, or stated-but-off.

### 4.4 Verification

From biometric identity validation (#797): **"Verified by &lt;validator&gt; on &lt;date&gt;"** — the validator's name and organisation (an admin-and-evidence-only detail, never broadcast to members) and the date — plus one line on what it gates: **"Required before any public or external use."** An unverified child shows the honest unverified state instead, and — if the Click requires verification and the grace window has lapsed — the note that sensitive-purpose use is currently gated closed for this child. A borderline validation reads as "not confirmed," never a false green (#797 fails closed).

### 4.5 History for this child

A plain-language timeline of the events that touched **this** child: opted in; verified; notified that Sports Day was added; a photographer added to the Click; opted out of an event; re-validated after a re-enrol. This is the child-scoped slice of the Click change-history that #784 writes and ships as the member-facing History tab — #782 is its **admin, per-child specialisation**. Each line is an event with a server-authoritative timestamp; the notice lines ("notified: Sports Day added") are the contemporaneous receipts that the guardian was made aware ([§8](#consent-event-emission) covers the lines that do not yet emit).

### 4.6 The develop record lives at Click level

The develop record — read from the **identity-free provenance stamps** on the photos the school holds — is deliberately **not** a band on the per-child card. Here is why, and it is a founder-honest limit, not an oversight.

The stamp names **no child.** By design it carries only the Click context and the kept/obscured counts, never a person — that identity-blindness is the privacy promise, and #782 will not walk it back to manufacture a per-child count. So a develop count read from the stamps is **Click-scoped**: "under Greenfield 3B, myClick developed 24 photos and obscured 2 faces." That figure is **the same for every child in the Click** — so it is not per-child information at all, and putting "24 photos" under Sally's name would falsely read as "24 photos of Sally."

So the develop record lives at **Click level** — a "what this Click developed, and how it obscured" summary reachable from the Click (a natural home for the Click-wide roll-up in the [open five percent](#the-open-five-percent)), not a band on the per-child card. It still answers the accountability question — "under this consent, here is what myClick developed and how it obscured" — at the honest grain the stamp actually supports. See [Growing the provenance report](#growing-the-provenance-report).

### 4.7 Export evidence

A single primary action at the foot of the card: **Export evidence.** It assembles the whole card — identity, guardian, purposes, verification, and history — into a portable document **on the device**, resolving all names locally, and the copy states the guarantee plainly: **"never leaves as plain text."** It is deliberate, gated, and itself logged. [§9](#export-on-device-assembly-logged-and-gated) is the full treatment.

### 4.8 The feel, and the house UI rule

The settled feel is a **friendly per-child card, not a dense table** — the founder chose this over a formal spreadsheet. It carries more than a parent screen would, but it reads clean: labelled bands, generous spacing, plain words.

It follows the house app-UI rule exactly: **monochrome, with a single blue accent reserved for actions** (Export evidence, and any tappable link). Everything that is *data* — the name, the purpose chips, the guardian email, the verification line, the history — is neutral. Sensitivity is shown by **label**, never colour (the "Public / external — no" line, the verification-required note). As a screen more than one level deep, it carries a top-right **Done** that pops to the flow root, with the chevron stepping back one level.

## The grain: per enrolled record, not per human

The single most important thing for an admin to understand, and the one most likely to be misread as a bug: **the card is per enrolled record, not per canonical human.**

Per [ADR-0015](../adr/0015-duplicate-child-enrolment-consent.md), a `Person` in myClick is *"a biometric record one guardian created," not "a canonical human."* The enrolment write is owned by exactly one guardian, who holds that record's content key. myClick **cannot correlate the same child across accounts** — doing so would require the cross-account biometric index the whole privacy posture refuses to build. So one real child can legitimately hold **several** `Person` records: her mum enrolled her, her dad enrolled her, a different Click captured her separately.

What this means on this surface: **if two guardians each enrolled the same child, the roster shows TWO cards, and #782 shows them separately — it never fake-merges them.** They are distinguished by the **"enrolled by &lt;guardian&gt;"** attribution in the identity band ([§4.1](#41-child-identity)). Each card is a truthful, complete account of *one enrolment's* consent story.

This is deliberate, and the copy must say so, so an admin does not read two Sally cards as a duplication defect:

- Within a single Click, ADR-0015 already **nudges** a second guardian toward co-guardianship of the one canonical record rather than a second enrolment — but the nudge is overridable (two genuinely different look-alike children must be allowed through), so two records in one Click can still legitimately exist.
- Across Clicks and across accounts there is, by design, **no correlation at all** — the same human simply holds independent records.
- **Linking those records into one human view is deliberate future work** (the cross-Click identity resolution, ADR-0015 / issue [#496](https://github.com/carlheinmostert/myClick/issues/496)), not something #782 fakes. When it lands, the evidence view can offer a merged human-level read; until it does, honest separateness is the correct behaviour — an evidence document must never assert a link the system cannot actually prove.

A short in-card line makes this legible to the admin: "This is one guardian's enrolment of this child. If another guardian enrolled them too, that is a separate record with its own consent."

## The evidence data map

Every element on the card, where it comes from, how it is read, and whether the substrate is built or still designed. This is the composition #782 performs.

| Ledger element | Source feature | Read path | Built or designed |
| --- | --- | --- | --- |
| Child name (first + surname) | #781 structured names; name ciphertext exists (0028) | `list_click_recognised_people` (is_member), decrypt on-device; #781 adds the surname field | Ciphertext **built** (0028); structured surname **designed** (#781) |
| "Enrolled by &lt;guardian&gt;" attribution | `guardianship` table (0006) | new admin guardian-of-child read ([§7.3](#73-the-admin-guardian-of-child-read)) | Table **built**; admin read **designed** (#782 adds) |
| Guardian verified email | #781 member-email admin surfacing (auth layer) | new admin-gated RPC reading the auth email | **Designed** (#781) |
| Consented purposes (chips + the "no" boundary) | #780 Click purpose set | Click purpose read / About declaration | **Designed** (#780) |
| Group Stream on/off for this child | `optin.distribute` (0052) | roster / opt-in read | **Built** (0052) |
| Verification status + validator + gate | #797 verification record | verification read, admin-scoped validator detail | **Designed** (#797) |
| Opt-in fact + time | `optin.opted_in_at` (0001) | projection ([§7](#the-read-a-dedicated-child-evidence-projection)) | State stamp **built**; as an *event* needs emission ([§8](#consent-event-emission)) |
| Consent + change history (the timeline) | `audit_log` (0011); #784 change-history | `fetch_audit_log` (is_admin) → the child projection | Substrate **built** (0011), sparse; child projection + consent-event emission **designed** (#782 / #784) |
| Develop record (counts, mode, purpose) — **Click-level** ([§4.6](#46-the-develop-record-lives-at-click-level)) | provenance stamp — ADR-0014; #780 purpose; ADR-0040 photographer | on-device `ProvenanceReader` over photos the school holds | Stamp v1 **built**; purpose / style / photographer fields **designed** |
| Export artefact | on-device assembly (#782) | new server projection returns ciphertext + audit slice; device renders PDF/CSV | **Designed** (#782) |

The pattern the table shows: #782 owns almost no new *data* — it owns the **composition, the child-scoped read, one new admin guardian read, the consent-event emission it depends on, and the on-device export.** Everything else it reads from its four siblings.

## The read: a dedicated child-evidence projection

The card is served by a dedicated, `is_admin`-gated projection — call it `fetch_child_evidence(click_id, person_id)` — that returns the composed evidence for one child in one Click: the current **state** (purposes, guardian, verification) plus the child-relevant **audit slice**. It is not raw `fetch_audit_log`.

### 7.1 Why not raw fetch_audit_log

`fetch_audit_log` (0011) is the wrong grain for this surface on three counts, all real in today's code:

- **It is Click-scoped, with no person filter.** Its only filters are `{ action, since, limit }` — there is no way to ask for "the entries about this one child."
- **Its targets are mixed-grain.** An `audit_log` row's `target_kind` / `target_id` can be an opt-in id, a person id, an account id, or nothing at all (a Click-level change with no target — `delete_person` even writes a `NULL` click). A per-child view cannot just filter on `target_id = person_id`; most of the child-relevant rows do not carry the person id directly.
- **It is an admin activity feed, not an evidence projection.** It returns raw actions for a whole Click; it does no resolution and composes no state.

So #782 adds a projection that does the composition server-side (metadata only — never a plaintext name) and hands the device a clean, child-scoped evidence object to decrypt and render.

### 7.2 The resolution logic

The projection's job is to gather every audit entry that is *about this child* even when the entry does not name the child directly. It resolves across the three target grains:

- **Opt-in → person.** An entry whose target is an `optin` id is child-relevant iff that opt-in's `person_id` is this child (`approve_optin` / `reject_optin`, and the consent-act emissions of [§8](#consent-event-emission), all target opt-ins).
- **Person → direct.** An entry whose target is this `person_id` (verification, re-enrol invalidation, deletion).
- **Account → children-guarded.** An entry whose target (or actor) is an account that **guards this child** is child-relevant when it is a guardian's own act (an opt-out, a distribution change). This is the guardian-of-child resolution of [§7.3](#73-the-admin-guardian-of-child-read).
- **Click-level change → on-roster within the window.** A Click-level entry with no person target (a new event Place, a photographer added, a window extended — the #784 config changes) is attributed to this child iff the child was **on the Click's roster within the change's time window**. That is what makes "Sports Day added" show on Sally's timeline: it is a Click-level fact that affected her *because she was opted in when it happened*.

The current-state half — purposes, guardian identity + verified email, verification status — is read live from the #780 / #781 / #797 surfaces and folded in, so a single call backs the whole card.

### 7.3 The admin guardian-of-child read

There is a real gap here: **the `guardianship` table exists, but no admin can read it for a child.** Today `guardianship` (0006 — `create_person` mints the caller's primary guardianship; the two-sided `guardian_proposal` of 0030 and `request_guardianship` of 0034 add co-guardians) is only ever read for the **caller's own** context — "am I a guardian," "my guardianship requests." There is **no admin-facing "who are child X's guardians" RPC.**

#782 adds one: an `is_admin`-gated read that, for a child on the admin's Click, returns the guarding accounts (and, joined with #781's member-email surfacing, their verified emails). It is the "enrolled by" attribution and the Guardian band, and it is what lets the account→children-guarded resolution in [§7.2](#72-the-resolution-logic) work. Scoped to school Clicks and admins only, disclosed, precedented on the same PII-exception shape as [§9](#export-on-device-assembly-logged-and-gated).

## Consent-event emission

The ledger wants every line of the history to be an **event** — an append-only, server-timestamped fact. Two gaps stand between that ambition and today's code, and #782 must name both because the timeline's honesty depends on them.

**The guardian's positive consent acts do not emit audit today.** The audit log has only three writers (`bulk_approve` → `approve_optin`, `bulk_reject` → `reject_optin`, `delete_person` → `person.deleted`). The acts that *are the consent* — `opt_in_person`, `set_distribution`, a granted verification (#797), a re-enrol invalidation (#797) — write no audit entry. And #784's "record everything" back-fill deliberately covers **config-mutations** (Places, windows, photographer grants, membership), not these guardian-side consent acts. So without a change, the card's most important lines — "opted in," "turned Group Stream on," "verified" — either fall back to weaker **state stamps** (`optin.opted_in_at` gives the opt-in *time* but not an opt-out-after-the-fact event; `set_distribution` leaves no trace of *when* it flipped) or are missing as events entirely.

So #782 specifies that **these consent acts emit audit too**: `opt_in_person`, `set_distribution` (both directions), the verification grant, and the re-enrol invalidation each call `_audit_append` with a child-targeted action (e.g. `consent.opted_in`, `consent.distribution_set`, `identity.verified`, `identity.invalidated`). This is the same "every RPC audits" intent the data model already states (§7.1) and that 0011 flags as an explicit follow-up; #782 owns the consent-act slice of that back-fill because its timeline is the thing that needs it. Where the emission is not yet wired, the card falls back to the state stamp and the honest label ("opted in on 2 Mar" from `opted_in_at`, with no separate opt-out event) — never a fabricated event.

**The "consent reference" line waits on the encrypted-consent-record slice.** `optin.consent_ref` is **door-closed** today — `opt_in_person` rejects any non-null `consent_ref` (0025), so the column is always empty; the old server-side consent CSV that read it was dropped for exactly this reason (0032, and see [§11](#current-state)). So the card carries **no** "consent reference" line until the deferred encrypted-consent-record slice (data-model.md §9.5) ships and opens that column. #782 designs the card to *accept* the line later with no rework, and to simply omit it now — not to invent a reference the system cannot yet store.

## Export: on-device assembly, logged and gated

The export is the artefact a school hands to a Regulator or a complaining parent. It concentrates the most sensitive data in the app — a child's name, their guardian's email, their verification status — into one portable document. So it is treated with the most care on the surface, and three rules are load-bearing.

**On-device assembly — never a server-side plaintext read.** This is a hard line, and it has history. The old `export_click_consent_csv` (0011) assembled a consent CSV **entirely server-side**, reading the plaintext `person.display_name`. It was deliberately **dropped in migration 0032** as *"the last server-side plaintext-PII read"* — after the E2EE-at-rest sweep it was the only surviving path where the server touched a real name, and it could not ship. **#782 must not reintroduce it.** Instead, the server projection ([§7](#the-read-a-dedicated-child-evidence-projection)) returns **opaque ids + name ciphertext + the audit slice**; the **admin's device** resolves the names locally and renders the document. The replacement the drop pointed to — a client-assembled encrypted-consent-record (data-model.md §9.5) — is exactly this shape. The guarantee in the button copy, "never leaves as plain text," is literally the architecture: the server never assembled a readable name and still does not.

**Deliberate, and itself an audit event.** The export is a single, considered action, not a background dump. And because it concentrates a child's evidence into a file that leaves the app, **the export is itself logged**: it writes an append-only audit entry — *"admin &lt;x&gt; exported evidence for &lt;person&gt; at &lt;t&gt;."* The accountability tool is itself accountable; a school can show who pulled a child's evidence pack and when.

**Admin-gated, disclosed, DPIA-flagged — the PII-concentration exception.** Concentrating child names + guardian emails + verification into one document is a deliberate, named crack in the "we hold and surface almost no contact PII" posture — the same shape as, and precedented by, the disclosed PII exceptions already carved: the photographer-email accountability field ([ADR-0040](../adr/0040-provenance-records-the-photographer-as-accountability.md)) and #781's member-email surfacing. So the export inherits that treatment: **admin-only**, **disclosed** to members (in a school Click, an admin can assemble and export a child's evidence pack), and **flagged for the DPIA** as a concentration point. It earns its own line in the ADR/PROTOCOL updates this feature ships ([§13](#what-ships-with-this-feature)).

**Format.** A human-readable **PDF** is the primary artefact — it is what a Regulator or a parent reads, and it mirrors the card's shape (identity, guardian, purposes, verification, and history) with the "assembled on-device, myClick never read these names" provenance line in the footer. A machine-readable **CSV/JSON** adjunct is optional, for a school that wants the data in its own system. Both are assembled on-device from the decrypted projection; neither is ever built server-side.

## Growing the provenance report

#782 is not a greenfield screen — it is the promotion of a read path already in the app, and the growth is called out in the code itself.

Today `ProvenanceReportView` is a **developer-only** screen (the whole file is `#if MYCLICK_DEVELOPER`), reached from Settings by triple-tapping the Build row to reveal the Developer section, then a "Provenance report (dev)" link that re-collapses when you leave. It lets a developer pick photos from the camera roll or Files, reads each photo's in-file stamp back with `ProvenanceReader.read(from:)`, and folds a batch aggregate with the pure `ProvenanceReport.aggregate` function — stamped-of-total, kept, obscured, by-mode, distinct Clicks, and a time span. Click ids resolve to **names locally**, from the roster the device already holds, so the file stamp itself stays name-free. The Settings comment states the intent outright: *"the read path promotes to a parent/school surface later with no change."*

#782 is that promotion. The same fold, the same on-device stamp read, the same local id→name resolution — re-presented from a hand-picked developer batch into a **Click-level develop record** — a "what this Click developed, and how it obscured" view, scoped to a Click the admin administers (Click-level, not a per-child band, for the reason in [§4.6](#46-the-develop-record-lives-at-click-level)). What the stamps supply, and where the stamp is heading:

- **Today (built):** mode (photographed / import), kept and obscured counts (recomputed at develop by `ProvenanceStamp.from(record:appVersion:)`), the contributing Click ids, the develop time, and the app version — seven identity-free fields, versioned so new fields drop in with no migration.
- **Designed, landing with its owning feature:** the develop **purpose** (#780 §8 — "developed for Internal publication"), the obscure **style** (an ADR-0014 amendment), and the **photographer** account email (ADR-0040). The purpose field is what powers the per-photo develop-purpose supplement on the card.

The honest limit carried over from [§4.6](#46-the-develop-record-lives-at-click-level): the stamp is identity-free, so this view is a **Click-scoped** develop record read from the photos the school holds, not a per-face attribution — and it is honest about absence (a photo whose metadata a downstream platform stripped reads as "no stamp found," never "tampered").

## Current state

What exists on `origin/staging` today, and the precise gaps #782 fills. Grounding citations are `file:symbol` / `file:line` on `origin/staging`.

**The screen to grow.**

- `ios/MyClick/Settings/ProvenanceReportView.swift` — `struct ProvenanceReportView` (~:42), whole file `#if MYCLICK_DEVELOPER`. The pure fold `ProvenanceReport.aggregate` is `:7-40` (unit-tested without UI). Reads stamps via `ProvenanceReader.read(from:)`; no RPC, no server call. `clickName: (UUID) -> String` resolver injected from Settings.
- `ios/MyClick/Settings/SettingsView.swift:435` — the `NavigationLink("Provenance report (dev)")`, inside the Developer section (triple-tap the Build row to reveal; it re-collapses on reopen). The growth path is stated in the comment at ~`:428-433` (*"the read path promotes to a parent/school surface later with no change"*); the local id→name resolver is ~`:436-439` (`viewfinder.contributingClicks`).

**The provenance stamp.**

- `ios/MyClick/Provenance/ProvenanceStamp.swift` — seven identity-free fields: `schemaVersion` (`v`, first, so fields drop in with no migration), `mode` (`c`/`i`), `clickIDs: [UUID]`, `kept`, `obscured`, `timestamp`, `appVersion`. `from(record:appVersion:)` **recomputes** kept/obscured from the final face set at develop. `ProvenanceReader` (XMP then EXIF `UserComment`), `ProvenanceWriter` (bakes both, no re-encode). Designed-not-built fields: `purpose` (#780 §8), `style` (ADR-0014 amendment), `photographer` email (ADR-0040).

**The roster and premises reads (built).**

- `list_click_recognised_people` (`supabase/migrations/0028_list_click_recognised_people.sql`) — **is_member**-gated; returns `person_id`, `display_name_ciphertext`, `name_needs_backfill`, the `.group` `wrapped_content_key` + `group_key_version_id`, and `opted_in_at`. Names are E2EE ciphertext, decrypted on-device. Client type `RecognisedPersonRow` (`ios/MyClick/Backend/ApiTypes.swift:1969`).
- `list_click_members` — `ClickMemberRow` (`ApiTypes.swift:463`). `list_my_premises` (`0021`) — `PremisesRow` (`ApiTypes.swift:1399`).

**Guardianship (data exists; admin read does not).**

- `guardianship` (`0006_accounts_persons.sql` — `create_person` mints the caller's `primary`; two-sided `guardian_proposal` in `0030`, `request_guardianship` in `0034`). It is only ever read for the **caller's own** context (`is_guardian`, `list_guardianship_requests_for_me`). There is **no admin-facing "who are child X's guardians" RPC** — #782 adds one ([§7.3](#73-the-admin-guardian-of-child-read)).

**The audit substrate (built, sparse).**

- `0011_approvals_audit.sql` — `audit_log(id, click_id, actor_id, action, target_kind, target_id, detail jsonb, created_at)`, append-only via `_audit_append` (SECURITY DEFINER, no client grant, deny-all RLS; it reads `auth.uid()` for `actor_id`). Read via `fetch_audit_log(click_id, filters {action, since, limit=500})` — **is_admin**-gated; client type `AuditLogRow` (`ApiTypes.swift:2026`). Only three writers emit today (`bulk_approve` → `approve_optin`, `bulk_reject` → `reject_optin`, `delete_person` → `person.deleted`). `delete_person` writes `click_id = NULL` (`0056` ~:128), so it never appears in a Click-scoped feed. `get_pending_approvals` is also here (is_admin; `PendingApprovalRow` `ApiTypes.swift:1897`).

**The removed export, and the door-closed reference.**

- `export_click_consent_csv` was **dropped in `0032_privacy_review_acl_and_consent_csv.sql`** — *"the last server-side plaintext-PII read"*; the replacement is a client-assembled encrypted-consent-record (data-model.md §9.5). `optin.consent_ref` is **door-closed** — `opt_in_person` rejects any non-null value (`0025`), so it is always NULL.

**Designed-only (no staging code).** Verification #797 (zero code — verified badge, `requires_verification`, grace, validator all in the spec), guardian verified-email admin read + structured surname #781, consent-purpose vocabulary #780, and the provenance `purpose` / `style` / `photographer` fields. #782 reads all of these; it does not build them, and it degrades honestly where they are not yet present (a purpose-less Click shows no chips; an unverified child shows the unverified state; a missing surname shows the first name).

## Proposed backend shape

Design-level — described, not implemented. Names finalise in implementation. Everything stays metadata-only and server-blind; no name, face, or biometric crosses the server, exactly as the roster and audit reads already hold.

1. **`fetch_child_evidence(click_id, person_id)`** — a new **is_admin**-gated projection ([§7](#the-read-a-dedicated-child-evidence-projection)). Returns, for one child in one Click: the current **state** (purpose set, guardian ids + name ciphertext + verified email, verification status + validator + gate) and the child-relevant **audit slice** (resolved across the opt-in / person / account / Click-level-within-window grains of [§7.2](#72-the-resolution-logic)). Names come back as **ciphertext** for on-device decryption — never plaintext. One call backs the whole card.

2. **An admin guardian-of-child read** — a new **is_admin**-gated RPC returning the guarding accounts for a child on the admin's Click (joined with #781's member-email surfacing for the verified emails). Fills the "no admin can read guardianship for a child" gap ([§7.3](#73-the-admin-guardian-of-child-read)). Scoped to school Clicks, disclosed, DPIA-noted.

3. **Consent-event audit emission** — wire `_audit_append` into the guardian-side consent acts that do not emit today ([§8](#consent-event-emission)): `opt_in_person` → `consent.opted_in`, `set_distribution` → `consent.distribution_set` (both directions), the #797 verification grant → `identity.verified`, and the #797 re-enrol invalidation → `identity.invalidated`, each targeting the child (or its opt-in) with a structured `detail`. This is the consent-act slice of the standing §7.1 "every RPC audits" back-fill, distinct from #784's config-mutation slice.

4. **Export-evidence audit emission** — the on-device export writes an append-only *"admin exported evidence for &lt;person&gt;"* entry (a new action, e.g. `evidence.exported`), so the export is itself in the record ([§9](#export-on-device-assembly-logged-and-gated)).

5. **The export read** — the projection of item 1 is what the export renders; **no** server-side document assembly, **no** reintroduction of a server-side plaintext read (the `0032` line holds). The device decrypts the projection and produces the PDF/CSV locally.

No new key material, no third-party SDK, no content in any payload beyond the ciphertext and metadata the roster and audit reads already carry.

## What ships with this feature

Per the "triggering feature ships its own protocol and brand updates" rule, #782's implementation owns and lands, in the same work:

- **Data model** — `docs/data-model.md`: the `fetch_child_evidence` projection and its resolution rules; the admin guardian-of-child read; the consent-event and export-evidence audit emissions (the consent-act slice of the §7.1 back-fill); the per-enrolled-record grain of the evidence view.
- **ADR** — the controller evidence view and its **export PII-concentration exception** (scope, disclosure, admin-only gate, the on-device-only assembly, the export-is-audited rule), in the same disclosed-exception family as ADR-0040 and #781's member-email exception.
- **PROTOCOL.md** — a note that the evidence read and export are metadata-only + name-ciphertext, assembled on-device, with no server-side plaintext path (upholding the `0032` posture); the export audit event.
- **Copy / brand** — the founder-voice card copy (the "Public / external — no" boundary line, the verification-gate line, the "enrolled by" attribution and the per-enrolled-record explainer, the "never leaves as plain text" export line and its disclosure); keep the **"what we store"** page in step — add the admin-visible guardian-email-for-evidence line (mirroring the #781 member-email row) and note the on-device evidence assembly.
- **The export DPIA note** — the concentration of child names + guardian emails + verification into one exported document is flagged for the DPIA, alongside the ADR-0040 photographer-email and #781 member-email flags.
- The legal Help atom's row-1 / row-10 (accountability) `Subject to → planned` bullets flip toward live once this ships (it depends on its four siblings to be fully true).

## The open five percent

Settled above. Details to nail in implementation:

- **Where the Click-level develop record lives.** Decided (founder, 2026-07-16): the develop record is **Click-level, not a per-child band** ([§4.6](#46-the-develop-record-lives-at-click-level)), because the identity-free stamp yields a Click-scoped count identical for every child. The remaining detail is *where* the Click-level view sits — its own screen off the Click, or a facet of the Click-wide roll-up below — and its exact copy.
- **Field / table / RPC / action names** — `fetch_child_evidence`, the guardian-of-child read, and the `consent.*` / `identity.*` / `evidence.exported` audit actions are descriptive, not final.
- **Export format specifics** — PDF layout in myClick's film-neutral skin; whether the CSV/JSON adjunct ships at launch or follows; the exact footer provenance line.
- **The Click-level-within-window attribution rule** — the precise definition of "on-roster within the change's window" for attributing a config change to a child (inclusive of an opt-in that started mid-window? of a child opted out before the change?).
- **Co-guardian presentation** — exactly how two guardians on one child render in the Guardian band and the "enrolled by" attribution, and how that reads against the per-enrolled-record grain.
- **Sequencing against the siblings** — the card degrades honestly when #780 / #781 / #797 are absent, but the *fully true* accountability story needs all four; the build order and the interim partial-card states are an implementation call.
- **Whether the evidence view offers a Click-wide roll-up** (all children, for a whole-Click audit or a date-range pull) in addition to the per-child card, or leaves the roll-up to a later iteration. The Click-level develop record ([§4.6](#46-the-develop-record-lives-at-click-level)) is a natural part of that view.

## Connections

- Closes the accountability rows (1 and 10) of the POPIA / GDPR legal Help atom; the fourth-built of the five sibling features.
- **Reads all four siblings.** Consent purposes (`consent-purposes-spec.md`, #780) supply the purpose chips and the develop-purpose supplement; guardian binding (`guardian-binding-spec.md`, #781) supplies the guardian identity + verified email and the structured surname; biometric identity validation (`biometric-identity-validation-spec.md`, #797) supplies the verification line and gate; proactive transparency notices (`proactive-transparency-notices-spec.md`, #784) supply the change-history and the awareness receipts.
- **It is the admin scope of #784's Click History tab.** #784 ships one member-facing History tab over the Click change-history and states plainly that #782 and #783 are *role-specialised presentations of that same history* — not separate read surfaces. #782 is the admin, per-child specialisation, adding evidence framing, the composed state, and the export; #783 (parent data view / DSAR) is the guardian scope.
- **Grows the on-device provenance report** (ADR-0014; the dev-only `ProvenanceReportView`) into the real per-child school surface the code already anticipated.
- **Precedents reused:** [ADR-0015](../adr/0015-duplicate-child-enrolment-consent.md) (the per-`Person` grain — one enrolment, one guardian, shown separately); [ADR-0040](../adr/0040-provenance-records-the-photographer-as-accountability.md) (the disclosed-PII-exception shape the export mirrors); [ADR-0017](../adr/0017-passwordless-passkey-authentication.md) (the account-email identity spine the verified guardian email rides).
- Issue: [#782](https://github.com/carlheinmostert/myClick/issues/782).
