# Proactive transparency notices — design spec (#784)

Tell a child's guardians when the thing they consented to changes — and keep the opt-out one tap away at the moment it matters. Record every change, show it in plain sight on the Click, and ping only the ones that widen what can happen to a child.

## Table of contents

1. [Status](#status)
2. [What this makes true](#what-this-makes-true)
3. [Legal drivers](#legal-drivers)
4. [The reframe: this is not re-consent](#the-reframe-this-is-not-re-consent)
5. [The trigger model](#the-trigger-model)
   - 5.1 [Record everything, ping selectively](#51-record-everything-ping-selectively)
   - 5.2 [The "widens scope" test](#52-the-widens-scope-test)
   - 5.3 [The change taxonomy](#53-the-change-taxonomy)
6. [Batching: one digest per Click, not one push per edit](#batching-one-digest-per-click-not-one-push-per-edit)
7. [Audience resolution and the unreachable-parent flag](#audience-resolution-and-the-unreachable-parent-flag)
8. [The notice itself](#the-notice-itself)
   - 8.1 [Content-light push, readable detail in-app](#81-content-light-push-readable-detail-in-app)
   - 8.2 [Founder-voice copy templates](#82-founder-voice-copy-templates)
   - 8.3 [Copy and footer reconciliation](#83-copy-and-footer-reconciliation)
9. [The two parent opt-out controls](#the-two-parent-opt-out-controls)
   - 9.1 [Not this event (per-event, made reversible)](#91-not-this-event-per-event-made-reversible)
   - 9.2 [Not any event (standing, per-Click)](#92-not-any-event-standing-per-click)
   - 9.3 [How they compose](#93-how-they-compose)
10. [The durable record](#the-durable-record)
    - 10.1 [The audit log is the change-history](#101-the-audit-log-is-the-change-history)
    - 10.2 [Delivery table vs audit, and why they are separate](#102-delivery-table-vs-audit-and-why-they-are-separate)
    - 10.3 [The Click History tab](#103-the-click-history-tab)
11. [The sensitivity gradient](#the-sensitivity-gradient)
12. [Current state](#current-state)
13. [Proposed backend shape](#proposed-backend-shape)
14. [Deploy and out-of-band checklist](#deploy-and-out-of-band-checklist)
15. [What ships with this feature](#what-ships-with-this-feature)
16. [The open five percent](#the-open-five-percent)
17. [Connections](#connections)

---

## Status

Design workshopped and settled with the founder on 2026-07-15. ~95% design certainty; open details in [The open five percent](#the-open-five-percent). Implementation is a separate, later piece of work, and the notification path is protocol-adjacent — it earns a `PROTOCOL.md` note and coordinates with ADR-0030 (Live notifications) before code.

The fifth and last of the features that make the POPIA / GDPR legal Help atom true rather than aspirational. It sits downstream of the other four: consent purposes (#780) defines *what* a guardian consented to; guardian binding (#781) and biometric identity validation (#797) establish *who* consented and *that the child is real*; this feature keeps the guardian **aware and able to act** as the consented context evolves. It ships the member-facing Click History tab and writes the change-history behind it — the shared source the controller evidence view (#782) and the parent data view / DSAR (#783) later specialise.

## What this makes true

The legal Help atom, row 9 (transparency):

> "When the processing context for your child changes — a new event, a wider window, a new photographer — you are told, at the time, in a message that carries a one-tap opt-out. That message is the record that you were made aware."

Today the app lets a school **type** a parent notice against an event, saves it, and never sends it — a parked "2c" deferral (`add_event_premises` accepts `p_notify_copy` and discards it; every window mutator carries a `-- Re-notify via 2c.` stub). The promise is written in the UI ("Sending isn't switched on yet") but not kept. #784 keeps it, and generalises it from "an event happened" to "the Click's configuration changed in a way that affects a child."

## Legal drivers

- **POPIA s.18** — a data subject must be notified when their personal information is collected, and when the processing is materially extended.
- **GDPR Art 13-14** — information to be provided to the data subject; **Art 5(1)(a)** — transparency; **Recital 39** — data subjects should be *made aware* of the processing and its extent.
- **"As easy to withdraw as to give"** — GDPR Art 7(3): consent (here, the standing opt-in) must be as easy to withdraw as it was to give. A notice that arrives with the opt-out attached is how withdrawal stays practically exercisable at the moment it is relevant.
- Heightened for children throughout: POPIA s.34-35, GDPR Art 8.

## The reframe: this is not re-consent

The single most important design decision, and the one that keeps this small.

The **opt-in already is the consent.** Under #780 a guardian opts a child into a Click, and that opt-in records a fixed, immutable set of purposes chosen when the Click was created. Purposes never change at runtime — to use different purposes you make a new Click. So a notice is emphatically **not** a request to re-consent, and it is **not** a fresh consent gate. If it were, we would be building the very re-approval protocol #780 deliberately refused (notify everyone, track who re-accepted, fail-closed per member until they do).

The notice has exactly two jobs:

1. **Keep the opt-OUT practically exercisable** at the moment it is relevant — the child's guardian gets a message with a one-tap "not this event" / "not any event" right there.
2. **Surface material changes to the thing the guardian consented to** — the *purposes* are frozen, but the *surroundings* (where, when, and who can photograph the child under those purposes) can and do change after opt-in. A new Sports Day event Place, a photographer added to the roster, an extended window — these are genuinely new information about the child's processing context.

That reframe is why the trigger generalises. The old model waited for an "event" to be created. The new model watches the **Click's configuration** and fires whenever a change **widens what can happen to a child**.

A terminology note the founder corrected in the workshop: what the code calls an **"event"** is a **time-constrained Place** — a premises with `kind='event'` and a `start_at`/`end_at` window, hung on a Click. These are typically created *after* parents have already opted in (you set up Sports Day in week 30, not at enrolment), which is exactly why a new event Place is real news, not a formality.

## The trigger model

### 5.1 Record everything, ping selectively

Two distinct actions, deliberately decoupled:

- **Record** — *every* configuration change to a Click writes an append-only entry to the audit log. No exceptions, no judgement call at the record step. This is the durable change-history #782 and #783 read.
- **Ping** — a push notification fires *only* for the subset of changes that **widen what can happen to a child**.

So a cosmetic rename is recorded and silent; a new Sports Day Place is recorded *and* pings. The record is complete regardless; the ping is selective. Keeping these separate means the evidence trail is never thinned by a notification-policy decision, and the notification policy can be tuned without ever losing history.

### 5.2 The "widens scope" test

The ping test is a single question: **does this change make it possible for the child to be photographed, recognised, or published in a way that was not already true?**

- **Widening → ping.** A new place, a longer/moved-later window, a new photographer, a new member who can recognise the child, a materially larger geofence — each opens a door that was shut.
- **Reducing → record only.** A photographer removed, a place deleted, a window shortened, a geofence shrunk — each *closes* a door. Nothing new can happen to the child; there is nothing to warn about. Recorded silently for the evidence trail.
- **Cosmetic → record only.** A Click rename, a place-label edit, a trivial polygon nudge that does not expand the covered area — no effect on what happens to any child. Recorded silently.

Fail-safe direction: when a change is ambiguous between "widening" and "cosmetic," it **pings** (a spurious "we made some changes — tap to review" is harmless; a missed widening is the failure we are paid to avoid).

### 5.3 The change taxonomy

| Change to a Click | Recorded? | Pings? | Why |
| --- | --- | --- | --- |
| New **event Place** (timed premises) created | Yes | **Yes** | A new place *and* time the child can be photographed — usually created after opt-in, so genuinely new |
| New **permanent Place** added | Yes | **Yes** | Widens where recognition fires for the child |
| Event window **extended or moved later** | Yes | **Yes** | The child is in-scope for longer |
| New **photographer** granted capture rights | Yes | **Yes** | A new person can now photograph the child under this Click |
| New **member who can recognise** the child joins the roster | Yes | **Yes** | Widens who holds the child's recognition context |
| Geofence **polygon expanded** (covers materially more area) | Yes | **Yes** | Widens where recognition fires |
| Event window **shortened or moved earlier** | Yes | No | Reducing — narrows scope |
| **Place removed** / event deleted | Yes | No | Reducing — narrows scope |
| **Photographer's** capture rights revoked | Yes | No | Reducing — fewer people can capture |
| Click **renamed** | Yes | No | Cosmetic — no effect on a child |
| Place **label** edited (no window/polygon change) | Yes | No | Cosmetic |
| **Trivial polygon nudge** (no area expansion beyond threshold) | Yes | No | Cosmetic — no material widening |

The sensitivity gradient (see [§11](#the-sensitivity-gradient)) is a **modifier** on the "Yes" rows, not a row of its own: any pinging change on a Click whose fixed purpose set includes a **sensitive** purpose (public / external, per #780) may be surfaced more prominently. It is never a new purpose edit — purposes cannot change (#780 immutability).

## Batching: one digest per Click, not one push per edit

An admin setting up Sports Day makes a cluster of edits in one sitting — create the event Place, adjust the window twice, add two photographers. That must arrive as **one** digest notification per Click ("Greenfield 3B has changes — tap to review"), never five buzzes.

The mechanism reuses machinery already in the outbox pattern:

- The delivery outbox carries a **partial unique index** on `(push_token_id, click_id) where state in ('pending','sending')` — at most one *live* digest row per device per Click. This is the same `_live_unique` shape the approval and stream outboxes already use to suppress duplicate live pushes.
- Each widening change calls the enqueue helper, which **upserts** the guardian's live digest row. On conflict (a row already pending for this device+Click), it does **not** create a second row — it pushes `available_at` forward to `now() + debounce_interval` (a quiet-period debounce) and leaves the row otherwise intact.
- The drainer only claims rows whose `available_at <= now()` — i.e. rows that have been **quiet for the debounce window**. So a burst collapses into one row whose send is deferred until the admin stops editing, then goes out once.

Default `debounce_interval`: **10 minutes** (a feel dial — long enough to coalesce a normal editing session, short enough that the parent hears about Sports Day the same afternoon; see [The open five percent](#the-open-five-percent)). The digest deep-links into the Click's change-history, which shows the *whole* cluster of changes since the guardian last looked — the batching is not just transport thrift, it is a better read for the parent (one coherent "here's what changed," not five fragments).

## Audience resolution and the unreachable-parent flag

The audience is the **guardians of the children on that Click's roster** — resolved server-side, entirely from routing metadata, never from a name or a face:

```
Click roster children  (approved optins for the Click)
   -> guardianship       (each child's guardian account(s))
      -> guardian accounts
         -> push_token    (per-account APNs routing tokens)
```

- **Deduped per (guardian account, Click).** A guardian who guards three children on the same Click gets **one** digest for that Click, not three.
- **The opt-out state gates the audience for event-scoped pings.** A guardian who has already turned on "not any event" for a child (see [§9.2](#92-not-any-event-standing-per-click)) still gets the digest — the digest is *awareness*, and they may want to review a photographer change even while their child is standing-excluded from events. (Muting is a separate, explicit choice.)

**Unreachable parents are surfaced, not skipped.** A roster child whose guardian accounts have **zero** `push_token` rows (no device signed in, or notifications never granted) produces no delivery row — but that gap is the whole "reasonable effort" story, so it must be visible. A parallel query lists, for the admin, the roster children whose guardians could not be reached by push, so the school can reach the family another way (the out-of-band channel it already uses). We never silently drop a child from the notice audience.

This preserves the honest limit the issue states plainly: the notice reaches app users; a guardian who muted notifications or is not on the app still needs the school's own communication. myClick **complements** the school's privacy notices; it does not replace them — and it tells the admin exactly where its reach ran out.

## The notice itself

### 8.1 Content-light push, readable detail in-app

The APNs push is **content-light**, exactly matching the existing convention (`app-notifications-core.mjs`): the payload carries only opaque routing — the `click_id`, a change-kind code, and a `deep_link` — plus a generic alert. **No child names, no faces, no biometrics, no identity-revealing counts** ever cross APNs from the server.

The readable copy is assembled and shown **in-app on tap**, via the deep link (`myclick://click-changes?click_id=<id>`), which opens the Click's change-history view. As with the Stream poke, the Click *name* is resolved **locally** on the device (the app already holds the Click) so the parent sees "Greenfield 3B has changes" even though the server never put that name in the payload. Two honest options for the lock-screen line, defaulting to the simpler:

- **Default (simple):** a generic server alert ("You have updates to review in myClick"), enriched to the Click name only after tap / in-app. Lightest; no extension needed.
- **Upgrade (named on the banner):** a `mutable-content` push whose Notification Service Extension resolves `click_id -> name` locally and rewrites the banner to "Greenfield 3B has changes," the same trick the Stream poke uses. Nicer, heavier. Named as the upgrade, not the launch requirement.

### 8.2 Founder-voice copy templates

The in-app detail view leads with a one-line summary per change type. Plain English, warm, honest about limits; the child is referred to by the name the *device* resolves, never the server:

- **New event:** "Greenfield 3B has added an event: Sports Day at Marks Park, Sat 12 Jul, 9am-1pm. Your opt-in already covers it. If you'd rather [child] sat this one out, tap Not this event."
- **Extended window:** "Sports Day at Greenfield 3B now runs until 3pm (it was 1pm). Same event, longer. Tap to manage or opt [child] out."
- **New photographer:** "Greenfield 3B added a photographer for its photo group. Nothing else changed — your opt-in covers who can take [child]'s photo under this Click. Tap to see who."
- **New place:** "Greenfield 3B added a place where photos are taken: [place]. Recognition only fires inside it, and only for Greenfield 3B members. Tap to review."
- **Generic digest (a cluster):** "Greenfield 3B has changes — a few things were updated. Tap to review what changed and manage [child]."

Every template ends on a manage/opt-out affordance — the point of the whole feature is that the door out is right there.

### 8.3 Copy and footer reconciliation

Per the "triggering feature ships its own copy" rule, #784 owns and updates the copy that currently promises a send that never happens. Both must change **with** this feature, not later:

- The client default note `PremisesEventControls.defaultNotifyCopy(clickName:)` — today: *"Photos are being taken at [Click] during this event. Only [Click] members will recognise your people; everyone else is obscured."* It stays as the admin's editable **note to parents**, but it is now genuinely *shown* in the digest detail. Its framing shifts from "saved for later" to "this is what parents will read."
- The footer — today: *"We'll show parents this note when the event's notifications go out. **Sending isn't switched on yet** — for now this is saved with the event, ready for when it is."* This sentence becomes **false** the moment #784 ships and must be rewritten to the truth, e.g.: *"Parents on the app get this note when the event is added or its time changes, with a one-tap way to opt their child out. Parents not on the app still need your own message — we'll show you who we couldn't reach."*
- The two `ApiClient` doc-comments that already over-claim — `addEventPremises` says it "fires parent notifications" and `eventExcludePerson` says "Admin-gated" (the SQL is guardian-gated) — are corrected as part of this work (see [Current state](#current-state)).

## The two parent opt-out controls

Both are **per child**, both are guardian-gated, and neither withdraws the Click-level opt-in (the child stays recognised and consented; these are event-scope preferences layered on top).

### 9.1 Not this event (per-event, made reversible)

The existing per-event exclusion, scoped to **one** timed Place. It does not touch the Click or any other/future event. After the event ends, the child is "included by default" again for the *next* new event — which is acceptable **precisely because** #784 now notifies on every new event: nobody silently slips back into a shoot they weren't told about.

Two gaps this spec closes:

- **It must be reversible.** Today there is `event_exclude_person` but **no un-exclude RPC** — a parent who taps "not this event" and changes their mind mid-event cannot flip back. #784 adds `event_include_person(premises_id, person_id)`, guardian-gated, idempotent, that removes the exclusion row. A parent can toggle inclusion for a live event either way.
- **It is guardian-gated, and the code says so.** The SQL `event_exclude_person` is already `is_guardian`-gated; the *client doc-comment* wrongly says "Admin-gated." Corrected here so the intent is unambiguous.

### 9.2 Not any event (standing, per-Click)

A **new** standing switch: set once for a child on a Click, and the child is auto-excluded from **all future events** on that Click until it is turned off. This spares privacy-conscious parents from having to catch and decline every single event notification — set-and-forget, the opposite ergonomic of the per-event control.

- Guardian-gated, per (child, Click).
- It is a **persistent exclusion preference**, not a withdrawal of the opt-in. The child stays recognised and consented for the Click's ordinary (non-event) scope; the distribution opt-in is untouched. It says only: "keep [child] out of this Click's *events*."
- It composes at recognition-resolve time (see below), so a new event Place created next month automatically excludes the child without anyone lifting a finger.

### 9.3 How they compose

Recognition treats a child as **excluded from a given event** iff **either**:

- an `event_exclusion` row exists for that specific event Place (the per-event control), **or**
- a standing per-Click exclusion is on for that child (the standing control).

Recommended: evaluate this **live** at recognition-set resolution (the device already composes the recognition universe from premises + exclusions), rather than materialising per-event exclusion rows from the standing switch when an event is created. Live evaluation avoids backfill races (an event created while the switch is toggling) and keeps the standing switch a single source of truth. The alternative — stamping concrete `event_exclusion` rows at event-creation from the standing switch — is noted but not preferred.

Interaction to state plainly in copy: while the standing switch is **on**, a per-event "include this one" is contradictory (the standing rule re-excludes). So the UI surfaces the standing switch as the **dominant** control — turning it on visibly supersedes per-event toggles; `event_include_person` is meaningful only when the standing switch is off. (See [The open five percent](#the-open-five-percent) for the exact affordance.)

## The durable record

### 10.1 The audit log is the change-history

Every configuration change writes an append-only entry to the existing `audit_log` (0011): who changed what, when, with a structured `detail` payload (the before/after of a window, the label, a polygon-bbox delta). Across time this becomes the **full change-history of the Click** — the single source that both #782 (school-facing evidence) and #783 (parent DSAR) read back through `fetch_audit_log` and a guardian-scoped equivalent.

For **pushed** changes, a second class of entry records the awareness itself: when the drainer sends a digest, it writes one append-only "guardian notified" entry **per notified guardian account** (target = the account, `detail` = the change reference + send time). *That* entry — per-account, immutable, server-timestamped — is the record that the guardian was made aware. It is the contemporaneous receipt the legal drivers ask for.

This finally honours the intent the codebase already states but does not yet keep: `data-model.md` §7.1 says "every RPC writes its own audit entry," and migration 0011 flags that only the bulk-approval family wires `_audit_append` so far ("back-filling audit emission into families 1-7 is a follow-up, noted here so the gap is explicit"). #784's "record everything" half **is** that back-fill for the config-mutating RPCs.

### 10.2 Delivery table vs audit, and why they are separate

The transport attempts live in a **separate delivery/outbox table** (operational), and that table is deliberately **not** the system-of-record for awareness. The distinction matters and must be preserved:

| | Delivery outbox row | Audit "guardian notified" entry |
| --- | --- | --- |
| Grain | **Per device** (`push_token_id`) | **Per account** |
| Mutability | **Mutable** — state churns pending -> sending -> sent/failed, retried with backoff | **Immutable** — append-only, never rewritten |
| Lifetime | **Purgeable** — cascade-deleted when a token is rotated or an account churns (both FKs are `on delete cascade`) | **Durable** — survives token/account churn (the account FK is `on delete set null`, the entry stays) |
| Timestamp | Device attempt time | **Server-authoritative** awareness time |
| Purpose | *Did the packet get to this phone?* (operational, retriable) | *Was this guardian made aware?* (legal, evidentiary) |

If we used delivery rows as the awareness record, a parent who changed phones would lose the proof they were ever notified — the delivery row cascade-deletes with the old token. The awareness must be a per-account, immutable, server-timestamped fact that outlives any device. Hence the two-record design: the outbox is how we *try* to deliver and retry; the audit entry is the standing truth that we *did* make the guardian aware.

### 10.3 The Click History tab

The change-history is not only a compliance artefact fetched under legal duress — it ships as an **everyday, member-facing surface: a History tab on the Click itself**, alongside Members and Places. Any member can open it and read a plain-language timeline of what changed, when, and by whom — "Sports Day added," "Ms Adams added as a photographer," "window extended to 3pm," "three families joined." This is myClick's transparency posture made tangible: the record sits in plain sight, not locked behind a data-request form. It ships **with #784**, not as a later add-on.

It is **scoped by role**, because the history necessarily contains information about other people:

- **Admin (school):** the full Click history — every config change. This is the substrate the controller evidence view (#782) specialises, adding per-child evidence framing and a regulator-ready export.
- **Guardian (parent):** the slice that touches *their* child — events affecting the child, photographer and place changes on the Click — plus their own actions ("you opted Sam out of Sports Day"). This is what the parent data view / DSAR (#783) specialises, adding withdraw / delete controls.
- **Plain member:** the Click-level changes that affect everyone (a new place, a new event, a new photographer), but **not** membership churn about specific other families — "the Patels joined" is not shown to unrelated members, which would leak other people's participation.

Names resolve **on-device**, as everywhere in myClick: the server stores opaque account and Click ids in the audit `detail`; the app renders "Ms Adams" or "Sam" locally, only from what that member is already entitled to see. No name, face, or biometric crosses the server for the history any more than it does for the notice.

The digest push (§8) deep-links straight into this tab, filtered to "what changed since you last looked" — so the notification and the everyday surface are the **same view, reached two ways**.

**Relationship to #782 / #783.** The History tab is the shared, member-facing read surface, and it is part of #784. #782 and #783 are **not** separate read surfaces bolted on later — they are **role-specialised presentations of this same history**: #782 is the admin scope with evidence framing and export; #783 is the guardian scope with DSAR actions. One audit source, three scopes, one mental model.

## The sensitivity gradient

Reusing the sensitivity split from #780 / #797 (sensitive = public / external publication vs internal / Group Stream), the notice **loudness** is a tunable policy dial, not a blocking gate:

- **Default:** a material (widening) change → a standard digest push. Simple, uniform.
- **When the Click's fixed purpose set includes a sensitive purpose:** the same change *may* be surfaced more prominently — a higher-priority alert, a non-collapsible in-app banner, or a "this Click can publish [child] publicly" reminder line in the detail. The gradient rides the Click's *fixed* purpose declaration (#780) — it does not re-open or re-consent anything.

Deliberately **not over-engineered**: it is one dial with a conservative default (notify; sensitive may be louder), not a matrix of per-change severities. The dial's exact settings are a policy choice, left open below.

## Current state

What exists on `origin/staging` today, and the precise gaps #784 fills. Grounding citations are `file:symbol` on `origin/staging`.

**The trigger side is authored but muted.**

- `supabase/migrations/0003_premises.sql` — `premises(id, click_id, kind ['permanent'|'event'], label, polygon jsonb, start_at, end_at, created_at)`; an event auto-deactivates at *read* time (no stored active flag). `event_exclusion(premises_id, person_id, created_at, unique(premises_id, person_id))` is the per-child event opt-out.
- `supabase/migrations/0008_premises.sql` — `add_event_premises(..., p_notify_copy default null)` is `is_admin`-gated and **discards `p_notify_copy`**: the comment reads *"Parent notification (p_notify_copy) is dispatched by the 2c notification layer... No-op here beyond the data change."* There is **no `notify_copy` column** — the copy is accepted and dropped. `extend_event` and `update_premises` both end on a bare `-- Re-notify via 2c.` stub. `event_exclude_person(premises_id, person_id)` is **`is_guardian`-gated**, and there is **no un-exclude RPC**.
- `0035_update_event_window.sql` adds `update_event_window` and `set_premises_window` (both confirmed in `ApiClient.swift`) — more window mutators, same re-notify-deferred posture.
- `supabase/migrations/0021_list_my_premises.sql` — `list_my_premises()` returns `id, click_id, kind, label, polygon, start_at, end_at` — **no notify field** (a read gap: the client can't see what copy is attached).
- `ios/MyClick/Clicks/Premises/PremisesEventControls.swift` — authors the window + `notifyCopy` only, **no send button**. `defaultNotifyCopy(clickName:)` supplies the default note; the footer says *"Sending isn't switched on yet — for now this is saved with the event, ready for when it is."*
- `ios/MyClick/Backend/ApiClient.swift` — `addEventPremises(...)` doc-comment wrongly says it *"fires parent notifications"*; `eventExcludePerson(...)` doc-comment wrongly says *"Admin-gated"* (the SQL is guardian-gated). `ApiTypes.swift` `AddEventPremissesParams` still encodes and sends `p_notify_copy` (which the server drops). All three are corrected by this feature.

**The dispatch + record rails already exist — this feature clones them.**

- `supabase/migrations/0062_push_tokens_foundation.sql` — `push_token(account_id, platform, environment, bundle_id, token_hex, ...)`, keyed **per account**, written only via `upsert_push_token` (self-scoped). APNs routing only, no content.
- `supabase/migrations/0063_approval_notification_delivery.sql` and `0065_stream_notification_delivery.sql` — the **outbox pattern to clone**: a `*_delivery(id, push_token_id -> on delete cascade, target_account_id -> on delete cascade, <subject route>, state in (pending|sending|sent|failed), attempt_count, available_at, locked_at, sent_at, last_error, created_at, updated_at)` with a partial `_live_unique` index on `state in ('pending','sending')`. Fan-out enqueue helpers (`_enqueue_approval_notification_for_admins`, wired into `join_click` / `request_capture`); service-role `claim_*` (`for update skip locked`) and `mark_*` with bounded backoff. `0065` also shows the **per-member notification preference** precedent (`membership.stream_notifications_enabled` + `set_stream_notifications_enabled`).
- `supabase/functions/_shared/app-notifications.ts` + `app-notifications-core.mjs` — the sender: APNs ES256 provider JWT from secrets `APNS_KEY_ID` / `APNS_TEAM_ID` / `APNS_PRIVATE_KEY_P8`; content-light payloads `{ aps:{ alert:{ title, body } }, kind, click_id, deep_link }` with `myclick://...` deep links. Dedup lives in SQL, not the sender.
- `supabase/functions/send-stream-notifications/index.ts` — the drainer template: authorised by `APP_NOTIFICATION_DISPATCH_SECRET`, claims via the RPC boundary, mints short-lived artefacts at dispatch, sends, marks each row.
- Scheduling is **out-of-band**: `supabase/config.toml` documents that the Stream drainer's cron (`send-stream-notifications-every-minute`) is provisioned in the Supabase dashboard via pg_cron + pg_net — **not in git**. A new drainer needs its own dashboard cron entry.
- **Audit substrate:** `0011_approvals_audit.sql` — `audit_log(id, click_id, actor_id, action, target_kind, target_id, detail jsonb, created_at)`, append-only via `_audit_append` (SECURITY DEFINER, no client grant, deny-all RLS); read via `fetch_audit_log(click_id, filters)` (`is_admin`-gated — the seed of #782). Only **three** writers exist today: `bulk_approve -> 'approve_optin'`, `bulk_reject -> 'reject_optin'`, `delete_person -> 'person.deleted'` (and `delete_person` passes `null` click_id — precedent that a system/global entry can carry a null click).
- `optin` (`0001_enums_and_core_entities.sql`) carries `opted_in_at` + `created_at` but is a **single state-stamped row** per (person, click) — opt-out does not rewrite `opted_in_at`. So it gives opt-in time, **not** an opt-out-after-notice event history. A one-tap opt-out from a notice therefore needs its **own** timestamped record (an audit entry), not a mutation of `optin`.

**Operational flag:** there is a **duplicate migration number 0065** on staging (`0065_revoke_capture.sql` *and* `0065_stream_notification_delivery.sql`). The highest number in the tree is `0072`. Any new migration this feature adds should take **`0073`** (the next free number) and must not re-collide.

## Proposed backend shape

Design-level — described, not implemented. Names finalise in implementation.

1. **New outbox table** `click_change_notification_delivery` — clones the `stream_notification_delivery` shape: `(id, push_token_id -> cascade, target_account_id -> cascade, click_id -> cascade, change_ref, state, attempt_count, available_at, locked_at, sent_at, last_error, created_at, updated_at)`, deny-all RLS, with the partial unique index on `(push_token_id, click_id) where state in ('pending','sending')` that does double duty as the **batching key** (one live digest per device per Click). `change_ref` points at the audit anchor for the digest (what changed since the guardian last looked).

2. **Enqueue helper** `_enqueue_click_change_notification(click_id)` — internal, SECURITY DEFINER, no client grant. Resolves roster children -> guardianship -> guardian accounts -> `push_token`, and upserts one live digest row per token. On conflict, bumps `available_at = now() + debounce_interval` (the debounce) instead of inserting a second row. Called by the config-mutating RPCs **only on a widening change** (the [taxonomy](#53-the-change-taxonomy)).

3. **Audit emission wired across the config-mutating RPCs** (the "record everything" half) — `add_event_premises`, `extend_event`, `update_premises`, `update_event_window`, `set_premises_window`, `delete_premises`, `add_premises`, the capture-grant/revoke RPCs, and roster-affecting membership changes each call `_audit_append` with a structured `action` (e.g. `premises.event.created`, `premises.event.extended`, `premises.window.shortened`, `premises.deleted`, `capture.granted`, `member.joined`) and a `detail` jsonb carrying the before/after. This finally back-fills the §7.1 "every RPC audits" intent for these families.

4. **New drainer edge function** `send-click-change-notifications` — clones `send-stream-notifications`: `APP_NOTIFICATION_DISPATCH_SECRET`-authorised, claims via a new `claim_click_change_notification_deliveries` (`for update skip locked`, only rows `available_at <= now()` — i.e. debounce-quiet), builds one content-light digest push per claimed row, sends via the shared APNs core, and marks each via `mark_click_change_notification_delivery` (bounded backoff, fail after N attempts). **On a successful send it writes the per-account immutable "guardian notified" audit entry.** Because the drainer runs as service-role with no `auth.uid()`, it needs a service-role audit-append path (the current `_audit_append` reads `auth.uid()` for `actor_id`) — a system-actored variant (null / sentinel actor), consistent with `delete_person`'s null-click precedent.

5. **Un-exclude RPC** `event_include_person(premises_id, person_id)` — guardian-gated, idempotent; removes the `event_exclusion` row. The reversible half of the per-event control.

6. **Standing per-Click exclusion storage** — a small table `standing_event_exclusion(id, click_id, person_id, created_at, unique(click_id, person_id))` (mirrors `event_exclusion` but Click-scoped and standing), set/cleared by a guardian-gated `set_standing_event_exclusion(click_id, person_id, enabled)`. Read into recognition-set resolution alongside `event_exclusion` (the OR-composition of [§9.3](#93-how-they-compose)). It does **not** touch `optin` or distribution.

7. **Read surfaces** — the **Click History tab**: a role-scoped change-history read (plain-member / guardian / admin scopes) powering the everyday tab and the digest deep-link, with #782 and #783 as its admin- and guardian-specialised presentations. Plus `list_my_premises` (or a sibling) gains the attached notify note (closing the read gap), and the admin **reach report** lists roster children whose guardians have no `push_token` (the unreachable flag).

No new key material, no third-party SDK, no content in any payload — the whole feature rides routing metadata and the existing group/auth primitives.

## Deploy and out-of-band checklist

- **Migration number:** take **`0073`** (next free; `0065` is already doubly used — do not re-collide).
- **New dashboard cron entry** (the load-bearing out-of-band step): provision a pg_cron + pg_net schedule (e.g. `send-click-change-notifications-every-minute`) POSTing to the new edge function with `APP_NOTIFICATION_DISPATCH_SECRET`, exactly as `send-stream-notifications-every-minute` is set up. This is **not in git** — document it in `config.toml` comments (like the Stream drainer) and add it in the Supabase dashboard for both staging and production at deploy.
- **Secrets:** none new. `APNS_KEY_ID`, `APNS_TEAM_ID`, `APNS_PRIVATE_KEY_P8`, and `APP_NOTIFICATION_DISPATCH_SECRET` are already present for the approval/stream drainers.
- **`config.toml`:** register `[functions.send-click-change-notifications] verify_jwt = false` (service-role, secret-gated), matching the other dispatchers.
- **Copy:** ship the rewritten `PremisesEventControls` footer and the corrected `ApiClient` doc-comments in the same change (see [§8.3](#83-copy-and-footer-reconciliation)).

## What ships with this feature

Per the "triggering feature ships its own protocol and brand updates" rule, #784's implementation owns and lands, in the same work:

- **PROTOCOL.md** — the change-notification flow (content-light poke, on-device name resolution, the awareness-vs-delivery record separation) as a section alongside §12 (Stream pokes); coordinate with ADR-0030.
- **ADR** — the change-notification model and the awareness-record design (why the audit entry, not the delivery row, is the system-of-record); the standing-exclusion + un-exclude RPCs.
- **Data model** — `docs/data-model.md`: the new outbox table, the standing-exclusion table, the audit-emission back-fill for the config-mutating families, and the reach report.
- **Client UI** — the member-facing **Click History tab** (the role-scoped timeline), the reversible per-event and standing per-Click opt-out controls, and the digest detail view the push deep-links into.
- **Copy / brand** — the `PremisesEventControls` footer rewrite, the founder-voice digest templates, the corrected `ApiClient` doc-comments; keep the "what we store" page in step (add the per-device change-notification routing row, mirroring the Stream poke line).
- The legal Help atom's row-9 `Subject to -> planned` bullet flips to live once this ships.

## The open five percent

Settled above. Details to nail in implementation:

- **The debounce interval** (default 10 min) and whether it is fixed, per-Click, or admin-tunable — a feel dial.
- **The "material" threshold for a polygon change** — how much geofence expansion counts as widening vs a cosmetic nudge (an area/overlap ratio to be set on the bench with real polygons).
- **The standing-vs-per-event UI affordance** — exactly how the standing switch visibly supersedes the per-event toggle so the interaction never reads as contradictory.
- **The lock-screen enrichment choice** — generic alert (default) vs the `mutable-content` NSE that names the Click on the banner (the Stream-poke upgrade).
- **The sensitivity gradient's exact settings** — what "louder" concretely means for a sensitive-purpose Click (priority, banner persistence, an extra reminder line), and whether it is one global default or an admin dial.
- **Field / table / RPC / action names** and whether the reach report is its own RPC or a facet of the change-history read.
- **The History tab's role-scoping rules** — precisely what a plain member sees versus a guardian versus an admin, especially which membership changes are visible to whom without leaking other families' participation.

## Connections

- Closes the transparency row of the POPIA / GDPR legal Help atom; the fifth of five sibling features.
- Depends on **consent purposes (#780)** — purposes are the immutable thing consented to; this feature notifies on changes *around* them, never re-consents them, and reuses #780's sensitive-vs-internal split for the [gradient](#the-sensitivity-gradient).
- Depends on **guardian binding (#781)** — the audience resolves through guardianship; a notice reaches the guardian the school knows.
- Reuses **biometric identity validation (#797)** — shares the sensitive-purpose sensitivity split; a re-enrol invalidation (a #797 concern) is itself a recordable change.
- Ships the member-facing **Click History tab** as the shared read surface over the change-history; the **controller evidence view (#782)** and the **parent data view / DSAR (#783)** are role-specialised presentations of that same tab (admin export + evidence; guardian DSAR controls), layered on it downstream — not separate read surfaces. One audit source, three scopes.
- Reuses the notification rails built for **approval pushes** (ADR-0025 lineage) and **Stream pokes** (ADR-0030, PROTOCOL.md §12) — same outbox pattern, same content-light discipline, same APNs core, distinct from Live Photo notifications (#543) which are photo-arrival, not consent-change.
- Issue: [#784](https://github.com/carlheinmostert/myClick/issues/784).
