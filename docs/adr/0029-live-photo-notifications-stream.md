# ADR 0029 — Live photo notifications for the Stream: content-free pokes, on-device assembly, cadence-derived live events

*Status: Proposed (2026-06-30). Records the locked design for live photo delivery to the Stream — a push-and-live-delivery feature that is **not** a no-op: it adds a content-free APNs poke data-flow, per-device push tokens, and on-device notification assembly. Today the Stream is request-based (pull): it fetches on view mount and on return, with no realtime. This adds three flavors of push — **(A)** a lock-screen banner that shows the already-obscured photo as a thumbnail (withheld until the owner's Face ID unlock via iOS's native previews-when-unlocked); **(B)** live in-app insertion, where a new photo slides into an open Stream with no manual refresh; and **(C)** a Live Activity (ActivityKit) tile, one per Click during a live event, that shows a Click name + running photo count while LOCKED (no face) and reveals the obscured thumbnail only on unlock / in-app. The privacy spine: everything in the Stream is end-to-end encrypted, so the **server cannot see the photo**. On publish the server fires a **content-free, identity-free poke** (mutable-content APNs carrying only an opaque blob/Click reference — no image, no names) and a **Notification Service Extension** on the recipient device wakes, fetches the ciphertext, decrypts it with the Click group key (PROTOCOL.md §6), downscales to a thumbnail, resolves the Click name LOCALLY, and assembles the rich notification — Apple and the server stay blind relays. A live event is **derived from publish cadence to a single Click** (the relay reads only blob-arrival metadata it already holds — which Click, when — never content): a burst crosses a threshold → push-to-start the Live Activity (iOS 17.2+), each later publish ticks the count via a content-free update push, the window ends after a quiet gap (or iOS's ~8h cap). A photographer may also explicitly tap **"go live"** to start the tile instantly and NAME the event (mint a sensible default from the Click's active premises, inline dashed-underline rename, no blank form, no Save). **One tile per Click**; Mode B batch imports ride the same cadence ("your shoot is arriving — 156 of 240"). All Apple-native (APNs via a Supabase edge function + Notification Service Extension + ActivityKit), no third-party SDK. New stored data is non-sensitive routing only (push tokens + a per-Click mute); "this Click is live" is DERIVED, not stored sensitive metadata. Burst-size and quiet-gap thresholds are **OPEN**, set by feel during testing. Extends the privacy-is-the-product and develop-is-the-leak-boundary principles. Builds on [ADR-0016](0016-streaming-relay-distribution-and-light-table-publish.md), [ADR-0028](0028-light-table-publish-consolidated-streaming-line.md), and mirrors the identity-free discipline of [ADR-0014](0014-unified-photo-provenance.md). The cryptographic and data-flow detail is written now in [PROTOCOL.md §12](../../myclick-protocol/PROTOCOL.md) and [data-model.md](../data-model.md); the Swift surfaces and the user-facing copy / "what we store" line are owed at build time.*

> **Amendment (2026-06-30, [ADR-0030](0030-notification-crypto-bridge-cached-group-key.md)).** Flavor A's on-device assembly is **not** "nothing new persisted" after all. A Notification Service Extension is a separate process whose keychain access group is fixed at creation, so it cannot reach the Secure-Enclave identity key (it cannot be shared for existing users) and therefore cannot recover a group key the in-app way. To assemble a thumbnail on a cold push, the recipient device now **caches each Click's group key at rest**, wrapped under a fresh **device-local notification keypair** (shared keychain access group), in a **file-protected, backup-excluded App Group container**. This is a posture delta versus the "nothing new persisted / no new key material" line above and in [PROTOCOL.md §12](../../myclick-protocol/PROTOCOL.md) — it is on-device only (the server still holds no key and nothing it can decrypt) and is governed by [ADR-0030](0030-notification-crypto-bridge-cached-group-key.md). The owed **"what we store" line accordingly grows** to include the **wrapped group-key cache** (on-device, encrypted, no server copy) **and the push tokens** — both owed at build time, not now.

> **Amendment (2026-07-03).** The APNs foundation also includes **approval-required workflow notifications** for consent/role review work: pending photographer/capturer requests and pending Click member admission. This lane is intentionally **not** a rich photo push. Its APNs payload is content-light (opaque ids + a deep-link target), it carries no names/images/person ids/biometric material, it does not use notification Approve/Reject actions, and tapping it opens the authenticated app on the relevant approval screen so the user can review context and decide deliberately.

## Table of contents

1. [Context](#1-context)
2. [Decision](#2-decision)
   - [2.1 Three flavors: lock-screen push, live in-app, Live Activity](#21-three-flavors-lock-screen-push-live-in-app-live-activity)
   - [2.2 The content-free poke and on-device assembly](#22-the-content-free-poke-and-on-device-assembly)
   - [2.3 A live event is derived from cadence, plus an explicit go-live](#23-a-live-event-is-derived-from-cadence-plus-an-explicit-go-live)
   - [2.4 One Live Activity per Click](#24-one-live-activity-per-click)
   - [2.5 Mode B parity](#25-mode-b-parity)
   - [2.6 Locked-tile content and the lock-screen rule](#26-locked-tile-content-and-the-lock-screen-rule)
   - [2.7 Dismissal, mute, and the global off-switch](#27-dismissal-mute-and-the-global-off-switch)
   - [2.8 Approval-required workflow notifications](#28-approval-required-workflow-notifications)
3. [Why derive a live event from cadence](#3-why-derive-a-live-event-from-cadence)
4. [What changes](#4-what-changes)
5. [Consequences](#5-consequences)
6. [Affected artifacts](#6-affected-artifacts)
7. [Relates to](#7-relates-to)

## 1. Context

The Stream — the receive surface of myClick Streaming ([docs/myclick-streaming.md](../myclick-streaming.md), [ADR-0016](0016-streaming-relay-distribution-and-light-table-publish.md)) — is **request-based** today. The app fetches the Click's deliverable blobs when the Stream view mounts and again when the user returns to it; there is no realtime path. A photo published while the Stream is closed (or open but idle) does not announce itself; the recipient learns it exists only the next time the app asks. For a feature whose whole promise is "see your child's day as it happens," pull-only delivery is the gap: the day happens, but the parent has to keep checking.

The obvious fix — push notifications — runs straight into the privacy spine. **Everything in the Stream is end-to-end encrypted, so the server cannot see the photo** (PROTOCOL.md §5.2, §11.3). A conventional rich push works by the server (or a push provider) assembling the notification — including the image — and handing Apple a payload to deliver. myClick cannot do that: there is no readable photo on the server to put in a payload, and putting names or counts that reveal identity into a push would concede exactly the metadata the rest of the system refuses to hold in the clear. The notification has to be assembled **without the server or Apple ever seeing the photo or the names**, the same constraint the relay already lives under.

This ADR records the locked design that resolves that constraint, and the live-event model layered on top of it. It is recorded as a design + data-flow decision because it is **not** a no-op: it introduces a new server-to-device poke, new (non-sensitive) stored routing data, and a new on-device assembly step. The streaming crypto, the group key, the blind relay, and the delivery gate are all [ADR-0016](0016-streaming-relay-distribution-and-light-table-publish.md)'s / PROTOCOL.md §11's, reused unchanged — this ADR adds a notification layer over them and reuses the existing per-Click group key with **no new key material**.

## 2. Decision

### 2.1 Three flavors: lock-screen push, live in-app, Live Activity

Live delivery ships in three flavors, all driven by the same content-free poke ([section 2.2](#22-the-content-free-poke-and-on-device-assembly)):

- **A — lock-screen push (one-shot).** When a photo is published to a Click, each recipient gets a banner that shows the actual already-obscured/developed photo as a thumbnail. It relies on iOS's native **"previews when unlocked"** behaviour: the thumbnail is withheld until the owner's Face ID unlocks the phone — a **locked** phone shows generic text only ("New photo in Class 3B"), and the image appears once unlocked. We do not re-implement that gate for push; the OS enforces it.
- **B — live in-app.** If the Stream is open when a photo arrives, it **slides in** at the top of the feed with no manual refresh, using the anchor-preserving insertion the feed already specifies ([ADR-0016](0016-streaming-relay-distribution-and-light-table-publish.md), data-model §9.2). The same poke that drives A triggers a **targeted fetch-and-insert** that reuses the existing request path (`list_stream` / `fetch_stream_blob_ciphertext`, data-model §7.10) — there is no separate live-delivery channel for the bytes; the poke only says "fetch now."
- **C — Live Activity (ActivityKit).** During a live event, **one tile per Click** appears on the Lock Screen / Dynamic Island. While the phone is **LOCKED** it shows the Click name + a running photo count only — **no face** ([section 2.6](#26-locked-tile-content-and-the-lock-screen-rule)). The obscured thumbnail is revealed only on **unlock / in-app**. Tapping the tile opens the Stream for that Click.

### 2.2 The content-free poke and on-device assembly

The relay never sees the photo, so the rich notification is built **on the recipient's device**, not on the server:

- **On publish, the server fires a content-free, identity-free poke** via APNs to the other members of the Click. It is a **mutable-content** push whose payload carries **only an opaque blob reference and an opaque Click reference** — **no image bytes, no thumbnail, no names, no identity-revealing counts**. This is the same identity-free discipline the provenance stamp keeps ([ADR-0014](0014-unified-photo-provenance.md)): an opaque UUID is a routing handle, not an identity.
- **A Notification Service Extension** (`UNNotificationServiceExtension`) on the recipient device wakes on the mutable-content push, **fetches the ciphertext blob** through the existing gated path, **decrypts it with the Click group key** — held in the shared keychain / app group, never leaving the device (PROTOCOL.md §6) — **downscales it to a thumbnail**, **resolves the Click name LOCALLY** (from the on-device roster / the group-key-sealed `click.name`, data-model §3.1), and **assembles the rich notification**. Cleartext exists only transiently in the extension and is **zeroed** after the thumbnail is attached; **nothing new is persisted** by the assembly step (the photo itself lands through the ordinary Stream path, governed by ADR-0021's smart pocket).
- **The server and Apple remain blind relays.** Neither sees the image or the names; faces are assembled only on recipient devices. The poke is routing metadata — when a blob arrived, for which Click — on top of the social graph the server already concedes (PROTOCOL.md §5.3).
- **All Apple-native.** APNs is driven by a **Supabase edge function**; delivery is a **Notification Service Extension** plus **ActivityKit**. There is **no third-party push or analytics SDK**, consistent with the no-SDK rule and the "what we store" page.

### 2.3 A live event is derived from cadence, plus an explicit go-live

A "live event" is **derived from publish cadence to a single Click, not declared** — with an explicit override available:

- **Cadence-derived.** The relay reads only **blob-arrival metadata it already holds** — which Click a blob landed in, and when — and **no content**. When the publish cadence to one Click crosses a **burst threshold** and keeps arriving, the relay sends a **Live Activity push-to-start** (iOS 17.2+ push-to-start token) to the Click's recipients. Each subsequent publish sends a **content-free update push** that ticks the count and prompts the device to assemble the next thumbnail on-device. The window **ends after a quiet gap** (no new publishes for the gap duration) or at iOS's **~8h hard cap**, whichever is first. A late lone photo arriving after the gap is just a **normal push** ([section 2.1](#21-three-flavors-lock-screen-push-live-in-app-live-activity) flavor A), not a resurrection of the ended tile.
- **Explicit "go live" override.** In addition to cadence, a photographer may tap **"go live"** to (a) **start the tile instantly** rather than waiting for the burst threshold, and (b) give the event a **name**. Naming must **not** be a blank form: the app **mints a sensible default immediately**, derived from the Click's active premises (e.g. "Class 3B — Greenfield Field"), falling back to the date ("Class 3B — 30 Jun") when there is no single premises. The default is shown with an **inline dashed-underline rename** — one tap to edit, select-all, no Save button — and the event is **already live with a good-enough name** whether the photographer renames it or not. This follows the "never make users fill in blank forms to create things" and "auto-focus name on create" rules from CLAUDE.md.

The exact **burst-size** and **quiet-gap** thresholds are **OPEN** — set by feel during testing, like the seen-map dwell dial ([myclick-streaming.md §18](../myclick-streaming.md)). They are tunable dials, not load-bearing on the schema.

### 2.4 One Live Activity per Click

Scope is **one Live Activity per Click** — the tile **merges all photographers and all premises** of that Click into a single running tile. Two photographers shooting the same class, or one photographer moving between premises, do not spawn two tiles; the recipient sees one "Class 3B is live" tile that ticks up as photos from any source arrive. This keeps the Lock Screen honest (one event the parent cares about, not a per-photographer pile-up) and matches the receive model, where the Stream is already organised per Click.

### 2.5 Mode B parity

A **Mode B batch import** ([ADR-0026](0026-mode-b-import-foreground-attended-cancellable-batch.md)) lands blobs in a burst too — a school photographer importing a 240-photo shoot publishes a rapid run into the Click. That burst **rides the same cadence mechanism**: it crosses the burst threshold and presents as a live tile, framed as the shoot arriving — **"your shoot is arriving — 156 of 240."** No separate code path; Mode B is just another source of a publish burst to one Click, and the derived-live-event logic does not distinguish the source.

### 2.6 Locked-tile content and the lock-screen rule

The lock-screen content rule differs between the push (flavor A) and the Live Activity (flavor C), and the difference is the reason we enforce one of them ourselves:

- **Push (flavor A) obeys the OS.** The lock-screen thumbnail is governed by iOS's **previews-when-unlocked** notification setting — the OS withholds the image on a locked phone and reveals it on unlock. We rely on that native behaviour and add nothing.
- **Live Activity (flavor C) does NOT obey that setting.** Live Activities **do not honour** the notification previews-when-unlocked control. So we **enforce the locked-content rule ourselves**: while the phone is **locked**, the tile shows the **Click name + running count only — never a face**. The **obscured thumbnail is revealed only on unlock / in-app**. This is a deliberate, code-enforced gate, not a setting we can lean on, and it is the single most important correctness point of flavor C.

Even the revealed thumbnail is the **already-obscured/developed** photo — strangers and sharing-off children are blurred in it ([myclick-streaming.md §6](../myclick-streaming.md)). The lock-screen rule is about not surfacing even that obscured image to someone holding a locked phone they have not unlocked.

### 2.7 Dismissal, mute, and the global off-switch

The recipient has three independent controls, coarse to fine:

- **Swipe-remove the tile** — dismiss a Live Activity the recipient does not want on their Lock Screen right now (per-event, transient).
- **Per-Click mute** — a stored preference (data-model) that suppresses pokes, pushes, and tiles for one Click without affecting others.
- **The global iOS off-switch** — the system-level notification toggle for the app, which the user owns entirely.

### 2.8 Approval-required workflow notifications

The same APNs foundation also supports a separate notification class for **approval-required workflows**.
These are not Stream-photo pokes, do not carry media, and do not require the Notification Service Extension
or ADR-0030's wrapped group-key cache.

The first supported workflows are:

- **Photographer/capturer request approval.** A Click member has asked to become a photographer/capturer
  under the Click (`request_capture` / `list_pending_capture_requests` / `approve_capture` /
  `decline_capture`, ADR-0025).
- **Click member admission.** An account has joined by invite and is waiting for an admin to admit or reject
  the pending membership (`list_pending_members` / `admit_member` / `remove_member`, PROTOCOL.md §6.2).

The payload is **privacy-safe and content-light**. It MAY contain a notification class/kind, an opaque
Click id, an opaque request/account id when that is needed for routing, and a deep-link target such as
`myclick://approvals/capture-request?click_id=…` or
`myclick://approvals/member-request?click_id=…`. It MUST NOT contain readable Click names, member names,
person names, thumbnails, biometric material, or any direct approve/reject result.

There are **no notification actions for approval or rejection**. The APNs delivery is a nudge and a route,
not a decision surface. Tapping the notification opens the app to the relevant approval screen, where the
app performs its normal authenticated/local fetch, resolves names on-device where the user is entitled to
see them, and shows the existing Approve / Reject UI. This keeps the consent boundary deliberate: a locked
phone may say work is waiting, but it cannot grant biometric-processing authority.

**Request-outcome notifications (2026-07-04).** When an admin approves or rejects one of those requests,
the **requester** receives a matching content-light push — not the admin. Kinds include
`member-request-approved`, `member-request-rejected`, `capture-request-approved`, and
`capture-request-rejected`. Payloads carry the same opaque ids and deep-link discipline; tapping opens the
requester's Click detail or status surface inside the authenticated app. Still no notification actions.

## 3. Why derive a live event from cadence

We chose to **derive** the live event from publish cadence rather than make it a **declared** server state, and the reason is the privacy spine.

A declared "this event is live" state would be a **new piece of sensitive metadata the server holds** — an explicit assertion that something is happening at a Click right now, modelled as its own server entity. Deriving it instead means the server adds **no new knowledge**: it already sees blob-arrival times per Click (the social-graph metadata PROTOCOL.md §5.3 concedes), and "a burst is in progress" is a pure function of timestamps it already holds. The liveness is computed from arrival cadence, not stored as a sensitive fact. The only thing genuinely new on the server is **non-sensitive routing data** — the push tokens needed to reach a device, and a per-Click mute — which carry no content and no identity beyond a device-to-account mapping.

The explicit "go live" override is the human escape hatch on top of the derived default: a photographer who knows the event is starting can light the tile immediately and name it, rather than waiting for the relay to infer a burst. It changes the *trigger* (a tap instead of a threshold crossing) and adds a *name* (a string the photographer types, sealed and resolved on-device like every other Click-scoped name), but it does not change the privacy model — the tile content is still assembled on recipient devices from the content-free poke.

This mirrors the discipline everywhere else in the system: keep the server reasoning over metadata it already concedes, and push every content and identity decision onto the device that holds the keys.

## 4. What changes

This is **not** a no-op. Four concrete additions land:

- **A poke data-flow.** On publish, the relay (a Supabase edge function) sends a content-free, identity-free APNs poke to a Click's other members, and a content-free Live Activity push-to-start / update push during a derived or explicit live window. This is a new server-to-device signal carrying only opaque references. It is specified in **PROTOCOL.md §12** (written now).
- **An approval-required APNs lane.** When a photographer/capturer request or pending-member admission needs
  admin review, the server may send a content-light APNs notification to entitled admins. This lane carries
  opaque routing ids and a deep-link target only; it is tap-to-open, with no notification actions.
- **Push tokens and a mute preference (new stored data).** Per-device **APNs device token** and **Live Activity push-to-start / update tokens**, per account; and a **per-Click notification mute** preference. These are non-sensitive routing data — they carry no content and no biometric. They are specified in **data-model.md** (written now). The "this Click is live now" state is **derived** from arrival times the server already holds and is **not** stored sensitive metadata.
- **On-device assembly.** The Notification Service Extension that wakes on the poke, fetches and decrypts the ciphertext under the existing group key, downscales to a thumbnail, resolves the Click name locally, and assembles the rich notification; cleartext is transient and zeroed; nothing new is persisted by it. Specified in **PROTOCOL.md §12**.

What does **not** change: the streaming crypto, the per-Click group key, the blind relay, the five-clause delivery gate, the locked verbs (Publish / Download / Retract / Shred), and the smart-pocket persistence are all exactly as [ADR-0016](0016-streaming-relay-distribution-and-light-table-publish.md) / PROTOCOL.md §11 / [ADR-0021](0021-smart-pocket-persistent-local-replica.md) fix them. **No new key material** is introduced — the group key from PROTOCOL.md §6 is reused to decrypt the blob in the extension exactly as the in-app Stream does.

## 5. Consequences

- **The Stream gains realtime delivery without conceding the photo.** A published photo announces itself the instant it lands — lock-screen banner, live in-app slide-in, or a ticking Live Activity — while the server and Apple still never see the image or the names. The notification is assembled on the device that already holds the key.
- **The server's new knowledge is bounded to routing.** Push tokens (a device-to-account mapping) and a per-Click mute. The live-event state is derived from blob-arrival timestamps the server already concedes — no new sensitive metadata, no declared "live" entity.
- **Approval pushes route users to context; they do not decide.** A notification can wake an admin for a
  pending photographer/capturer or member request, but approve/reject remains in the authenticated app
  surface after context has been fetched and names resolved locally.
- **One tile per Click keeps the Lock Screen honest** — all photographers and premises of a Click merge into a single ticking event, including Mode B imports presented as "your shoot is arriving."
- **Flavor C's locked-content rule is a code-enforced gate, not a setting.** Because Live Activities ignore previews-when-unlocked, the "name + count while locked, face only on unlock" rule is ours to enforce. This is the most error-prone surface and is called out explicitly so the build cannot regress it.
- **The thresholds are deliberately open.** Burst size and quiet gap are feel dials set in testing; the design does not hard-code them, and the schema does not depend on them.
- **A privacy-posture and copy increment is owed at build time, not now.** The push tokens add one short line to the "what we store" page (encrypted-blind routing tokens, no content), and the notification copy (the generic locked-phone strings, the "go live" / event-name UI) is owed with the build — implemented by the same feature that ships them, per the triggering-feature-ships-its-own-brand-updates rule, but **not** changed on the live page now for an unbuilt feature.

## 6. Affected artifacts

- **[PROTOCOL.md](../../myclick-protocol/PROTOCOL.md) — new section 12 (Notification and live delivery), written now.** Specifies the content-free / identity-free poke (what it MAY and MUST NOT contain), on-device assembly in the Notification Service Extension (decrypt under the §6 group key; transient zeroed cleartext; nothing new persisted), the Live Activity push-to-start + content-free update pushes, cadence-derived live windows computed from arrival metadata the relay already holds, **no new key material**, push tokens as non-sensitive routing data, and the privacy invariant (Apple and the server never see image or names; faces are assembled only on recipient devices). Burst / quiet-gap thresholds marked OPEN. (The existing "## 12. Open questions" is renumbered to "## 13. Open questions" by this change.)
- **[data-model.md](../data-model.md) — new push-token + notification-preference entities, written now.** Per-device APNs device token and Live Activity push-to-start / update tokens (per account); a per-account/per-Click notification **mute** preference; and a note that "this Click is live" is **derived**, not stored sensitive metadata.
- **The Swift Stream / notification surfaces — future build.** The Notification Service Extension, the ActivityKit Live Activity (one per Click), the live in-app insertion on the existing feed, the "go live" control with inline event-name rename, and the per-Click mute UI. Lands on the Streaming surfaces under the feature-branch → staging flow; **not** part of this ADR's scope to write.
- **Approval-required app routing — app notifications foundation.** APNs token capture, token persistence via
  RPC, and deep-link routing to the existing Click approval surfaces may land before the rich-photo NSE work.
  It must preserve the no-action-buttons and content-light-payload rules above.
- **The "what we store" page + user-facing copy — owed at build time.** One short "what we store" line for the push tokens (encrypted-blind routing, no content), and the notification copy (generic locked-phone strings, "go live" / event-name UI). Owed with the build, implemented by this feature; **not** changed on the live page or copy guide now, for an unbuilt feature.

## 7. Relates to

- **[ADR-0016](0016-streaming-relay-distribution-and-light-table-publish.md)** — the streaming relay and the Publish act. **Publishing is the act that triggers a poke**: every blob this ADR notifies about is a `StreamBlob` published through ADR-0016's blind relay, and the poke fires on that publish. The crypto, the group key, the delivery gate, and the verbs are all ADR-0016's, unchanged; this ADR adds only the notification-and-live-delivery layer over them.
- **[ADR-0028](0028-light-table-publish-consolidated-streaming-line.md)** — the Light Table publish surface whose per-photo flick produces each publish. A poke fires per published blob; the no-bulk-publish rule means each is a deliberate, individually-reviewed send, so each poke corresponds to a human-reviewed photo.
- **[ADR-0014](0014-unified-photo-provenance.md)** — the identity-free provenance stamp. This ADR **mirrors that identity-free discipline** in the poke: opaque blob and Click UUIDs only, never a name, never a face, never an identity-revealing count.
- **[ADR-0021](0021-smart-pocket-persistent-local-replica.md)** — the smart-pocket persistent local replica the live in-app insertion writes received photos into. The notification assembly persists nothing new; the photo lands through this existing path.
- **[ADR-0026](0026-mode-b-import-foreground-attended-cancellable-batch.md)** — the Mode B batch import whose burst rides the same cadence mechanism and presents as a live "your shoot is arriving" tile.
- **CLAUDE.md** — the **develop-is-the-leak-boundary** principle (the notification surfaces an already-obscured photo; the locked-tile rule keeps even that obscured image off a locked phone) and the **privacy-is-the-product / fail-closed** posture (the server cannot see the photo, so the notification is assembled on-device; the live event is derived from conceded metadata, not declared as new sensitive state). Also the **never-make-users-fill-blank-forms** / **auto-focus-name-on-create** rules (the "go live" event name mints a sensible default with inline rename, no Save), the **no-third-party-SDK** rule (APNs + Notification Service Extension + ActivityKit only), and the **triggering-feature-ships-its-own-brand-and-protocol-updates** rule (the "what we store" line and copy land with the build, owned by this feature).
