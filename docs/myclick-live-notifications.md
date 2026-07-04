# myClick Live Photo Notifications

> A design proposal. Prepared for Cat. By Carl-Hein Mostert. 2026-06-30.

> **Status: DRAFT, conceptual. Post-v1.0, builds on the Stream.** This captures the locked design
> for live photo delivery to the Stream — push notifications, live in-app arrival, and a Live Activity
> tile during an event. It depends on [myClick Streaming](myclick-streaming.md) already working: the
> blind relay, the per-Click group keys, the obscuring pipeline, and the Stream receive surface. The
> cryptographic and data-flow detail lands normatively in PROTOCOL.md §12 and the data model
> (protocol-spec-first rule, written with this proposal). A few thresholds are deliberately left open
> and flagged for input. Sections marked "open" invite shaping rather than presenting a finished
> decision. The user-facing copy and the one-line addition to the "what we store" page are owed when we
> build this, not changed now — they are noted here so nothing is forgotten.

> **Amendment (2026-06-30, [ADR-0030](adr/0030-notification-crypto-bridge-cached-group-key.md)).** Building the lock-screen push (flavor A) surfaced that the assembling extension is a separate process that **cannot reach the Secure-Enclave identity key** (its keychain access group is fixed at creation and cannot be shared for existing users), so it cannot recover a group key the in-app way. To assemble a thumbnail on a cold push, the recipient device now **caches each Click's group key at rest**, wrapped under a fresh **device-local notification keypair** (in a shared keychain access group), inside a **file-protected, backup-excluded App Group container**. This is an honest **at-rest posture change** — on the recipient's device only; the server still holds no key and nothing it can decrypt — recorded in [ADR-0030](adr/0030-notification-crypto-bridge-cached-group-key.md) and [PROTOCOL.md §12](https://github.com/carlheinmostert/myclick-protocol/blob/main/PROTOCOL.md). The owed "what we store" line accordingly grows to include the **wrapped group-key cache** (on-device, encrypted, no server copy) alongside the push tokens.

> **Amendment (2026-07-03).** The APNs foundation also carries a second, deliberately plainer class of push: **approval-required workflow notifications**. These are not rich photo pushes and do not wake the Notification Service Extension or read the notification group-key cache. They tell an authorised user that something needs review — a photographer/capturer request, or a Click member waiting to be admitted — and tapping opens the app on the right approval screen. They never include Approve / Reject notification actions; the decision stays inside the authenticated app UI, with the relevant names resolved on-device after a local/authenticated fetch. The APNs payload is content-light: opaque ids plus a deep-link target, never readable Click/member/person names.

## Table of Contents

1. [In one paragraph](#1-in-one-paragraph)
2. [The Stream is pull-only today](#2-the-stream-is-pull-only-today)
3. [The knot: the server cannot see the photo](#3-the-knot-the-server-cannot-see-the-photo)
4. [The solution: a poke, then assemble on the phone](#4-the-solution-a-poke-then-assemble-on-the-phone)
5. [Three flavors](#5-three-flavors)
6. [Approval-required workflow notifications](#6-approval-required-workflow-notifications)
   - [6.1 Request-outcome notifications](#61-request-outcome-notifications)
7. [How a live event is decided](#7-how-a-live-event-is-decided)
8. [One tile per Click](#8-one-tile-per-click)
9. [Mode B rides the same rails](#9-mode-b-rides-the-same-rails)
10. [What a locked phone shows](#10-what-a-locked-phone-shows)
11. [Turning it off](#11-turning-it-off)
12. [What this needs when we build it](#12-what-this-needs-when-we-build-it)
13. [Open dials](#13-open-dials)

---

## 1. In one paragraph

The Stream already brings photos of your child back to your phone — obscured, encrypted, into a private
gallery. But today you have to open the app to find them. This feature makes them arrive on their own: a
photo published to a Click shows up as a notification with the actual (already-obscured) photo as a
thumbnail, slides into the Stream live if you happen to have it open, and — during a busy event like a
sports day — gathers into a single tile on your Lock Screen that ticks up as photos come in. You watch
your child's afternoon arrive without lifting a finger. The hard part is that everything in the Stream is
end-to-end encrypted, so our server genuinely cannot see the photo it is notifying you about. The whole
design is built around that one fact, and it keeps the privacy promise intact.

## 2. The Stream is pull-only today

The Stream, as it stands, is **pull**. The app asks the relay for new photos when you open the Stream,
and again when you come back to it. Nothing pushes. A photo that lands while the app is closed — or open
but sitting idle — does not announce itself; you find it the next time you go looking.

For the promise we made — *see your child's day as it happens* — that is the missing half. The day does
happen, and the photos do land, but only if the parent keeps checking. People do not keep checking. The
moment we are after is the one where the phone lights up on its own and there is your kid, mid-laugh, at a
thing you could not attend. That moment needs push.

## 3. The knot: the server cannot see the photo

Push notifications normally work by the server building the notification — including the picture — and
handing it to Apple to deliver. We cannot do that, and the reason is the thing the whole brand is built
on: **everything in the Stream is end-to-end encrypted, so our server cannot see the photo.** There is no
readable image on our side to put in a notification. There are no readable names either — a child's name,
a Click's name, who is in the photo — those are all encrypted too, by design.

So we are stuck with a real constraint, not a convenient one. We have to send you a notification that
shows the photo and names the Click, while the two parties in the middle — our server and Apple — never
see either. If we cheated here, even a little, the privacy story would be a lie. We do not cheat here.

## 4. The solution: a poke, then assemble on the phone

The way out is to **move the assembly onto your phone**, which is the only place the keys live.

When a photo is published to a Click, our server sends a deliberately **empty** notification — we call it
a **poke**. The poke carries no picture, no names, no counts that could identify anyone. It carries only
two opaque references: which encrypted blob just landed, and which Click it belongs to. Both are
meaningless to anyone without the key — the same identity-free discipline as the provenance stamp that
goes into every photo we develop (it records anonymous Click codes, never names).

The poke wakes a small piece of the app — a **Notification Service Extension**, Apple's name for code
that runs for a moment to dress up an incoming notification before it appears. On your phone, with your
keys, that code fetches the encrypted photo, decrypts it with the Click's group key (the same key your
Stream already uses), shrinks it to a thumbnail, looks up the Click's name **locally**, and builds the
rich notification you actually see. The decrypted photo exists only for that instant and is wiped
afterwards; nothing new is stored by it. Our server and Apple stay blind couriers the whole way — they
carried a sealed box and a return address, and never opened it.

It is all Apple-native — Apple's push service, Apple's Notification Service Extension, Apple's Live
Activities. No third-party notification service, no analytics SDK, nothing that phones home. That is the
same discipline that keeps the "what we store" page short.

## 5. Three flavors

The same poke drives three different experiences, depending on where you are:

- **A — the lock-screen banner.** A photo lands and you get a banner showing the actual obscured photo as
  a thumbnail. We lean on an iOS setting most people already have on: previews appear only once the phone
  is unlocked with your face. A **locked** phone shows plain text ("New photo in Class 3B"); the picture
  appears the moment you unlock. We do not reinvent that — iOS does it for us.
- **B — live in the app.** If you happen to have the Stream open, a new photo just **slides in** at the
  top, no pull-to-refresh, no tap. The poke quietly tells the app "there's a new one, go fetch it" and it
  uses the same fetch path the Stream already uses. The photo appears where it would have appeared anyway,
  only now it appears the instant it arrives.
- **C — the Live Activity tile.** During a busy stretch — a match, an assembly, a class outing — a single
  **tile** appears on your Lock Screen (and in the Dynamic Island) for that Click. It shows the Click name
  and a running photo count, and it ticks up as more photos arrive. Tap it and you are in the Stream. This
  is the "your kid's event is happening right now" surface, and it is the one that makes a stream of
  photos feel like a live broadcast rather than a pile of separate alerts.

## 6. Approval-required workflow notifications

APNs also covers a quieter workflow lane: **something needs your approval**. This is separate from the
rich Stream photo experience above.

The first two cases are:

- **A member asked to become a photographer/capturer** in a Click. The Click admin needs to review the
  request before that account can take photos under the Click.
- **A person asked to join a Click and is waiting to be admitted.** The Click admin needs to admit or turn
  down the pending member request.

The notification is intentionally content-light. It can say, in plain terms, that a Click needs approval,
but the APNs payload must carry only opaque routing data — for example a notification kind, an opaque
Click id, an opaque request/account id where needed, and a deep-link target such as
`myclick://approvals/capture-request?click_id=…` or `myclick://approvals/member-request?click_id=…`.
It must not carry readable Click names, member names, person names, thumbnails, biometric material, or a
server-readable explanation of who is asking. Those names are resolved inside the app after the user opens
myClick and the app performs its normal authenticated/local fetch and on-device decryption.

There are **no Approve or Reject actions on the notification**. Approval is a deliberate in-app act:
tap the notification, open the correct approval screen, read the context the app can show you, then
approve or reject there. That rule matters because these are consent and role changes, not chat replies.
A locked phone may nudge; it must not let someone grant biometric-processing authority from the Lock
Screen.

Because this lane carries no photo and no encrypted thumbnail, it does **not** use the rich-photo
Notification Service Extension or the wrapped group-key cache from ADR-0030. It still uses the same APNs
token foundation and the same privacy discipline: Apple and the server get routing, not names.

### 6.1 Request-outcome notifications

When an admin **approves or rejects** a pending photographer/capturer request or a pending Click member
admission, the **requester** (not the admin) receives a second, equally content-light APNs nudge. This
is the mirror of the admin-side approval-required lane above.

Supported outcomes:

- **Member admission approved or rejected** — after `admit_member` or a pending-member `remove_member`.
- **Photographer/capturer request approved or rejected** — after `approve_capture` or `decline_capture`.

The payload uses the same privacy rules: generic alert text, notification kind, opaque Click id, optional
opaque request/account id, and a deep-link target such as
`myclick://approvals/member-request-approved?click_id=…`,
`myclick://approvals/member-request-rejected?click_id=…`,
`myclick://approvals/capture-request-approved?click_id=…`, or
`myclick://approvals/capture-request-rejected?click_id=…`. No readable names, thumbnails, biometric
material, or approve/reject result in the push itself.

There are still **no notification action buttons**. Tapping opens the authenticated app on the requester's
Click detail or status surface so they can see the updated membership or photographer-request state after
the normal local/authenticated fetch.

## 7. How a live event is decided

The interesting design question was: *how does the app know an "event" is happening?* We decided **not**
to make it a thing the server declares. Instead it is **derived from the rhythm of publishing** to a
single Click — and a photographer can also just say "we're live" directly.

- **Derived from cadence.** Our server already knows, for routing, *which Click* a photo landed in and
  *when* — and nothing about its content. When photos to one Click start arriving fast and keep arriving,
  that pattern alone is enough to say "an event is on." At that point the server lights the Live Activity
  tile on recipients' phones (using Apple's push-to-start mechanism on iOS 17.2 and up), and every
  following photo ticks the count up. The event **ends** after a quiet gap — photos stop, the tile winds
  down — or at Apple's hard limit of about eight hours, whichever comes first. A stray photo that turns up
  long after the gap is just a normal notification, not the event coming back to life. The point worth
  stressing: this needs **no new sensitive information** on our server. "An event is happening" is just a
  pattern in arrival times we already have, not a new fact we store about your child.

- **Or just say "go live."** A photographer does not have to wait for the rhythm to build. They can tap
  **"go live"** to light the tile immediately, and — this is the nice part — to **name** the event. We do
  not show them a blank box. The app proposes a sensible name straight away, drawn from where the Click is
  active — "Class 3B — Greenfield Field", or just the date, "Class 3B — 30 Jun", if there is no single
  place. It is already live with that good-enough name; if they want to change it, they tap the name (it
  has a little dashed underline), it selects, they type, done. No Save button, no empty form. They can
  ignore the rename entirely and the event is still live with a perfectly fine name.

The thresholds — how fast is "fast", how long a gap ends it — are **open on purpose** (see
[section 13](#13-open-dials)). Those are feel decisions we will tune by living with it, not numbers to
guess at now.

## 8. One tile per Click

There is **one Live Activity per Click**, full stop. If two photographers are both shooting Class 3B, or
one photographer moves from the field to the hall, you do not get two tiles or three — you get one "Class
3B is live" tile that counts up as photos arrive from anyone, anywhere in that Click. One event the parent
cares about, one tile. It matches how the Stream already thinks: per Click, not per photographer.

## 9. Mode B rides the same rails

When a school photographer imports a big external shoot — the Mode B batch, a DSLR card with 240 photos —
those land in a burst too. So they ride the **exact same** mechanism: the burst trips the "an event is
on" pattern, and parents see a live tile that reads like the import it is — **"your shoot is arriving —
156 of 240."** We did not build a second system for this; an import is just another way to make a burst of
photos appear in a Click, and the live tile handles it the same way it handles a live sports day.

## 10. What a locked phone shows

This is the part to get exactly right, because the two surfaces behave differently and one of them is ours
to police.

- **The banner (flavor A)** obeys the iOS "show previews when unlocked" setting. Locked phone: plain text,
  no picture. Unlocked: the obscured thumbnail. The OS enforces it; we trust it.
- **The Live Activity tile (flavor C)** is the catch. Live Activities **do not** obey that previews
  setting — so we enforce the rule **ourselves, in code**. While the phone is **locked**, the tile shows
  the **Click name and the count only — never a face.** The thumbnail appears only once you unlock, or
  when you open the app. We do not get to lean on a system setting here, so we built the gate in.

And to be clear, even the picture you do see is the **already-obscured** photo — strangers and any
sharing-off child are blurred in it, exactly as in the Stream. The lock-screen rule is about not putting
even that obscured image on a phone someone is holding but has not unlocked.

## 11. Turning it off

Three controls, coarse to fine, and the user owns all of them:

- **Swipe the tile away** if you do not want this event on your Lock Screen right now.
- **Mute a Click** to stop its notifications and tiles without touching any other Click.
- **The iOS master switch** for the app's notifications, which is entirely yours.

## 12. What this needs when we build it

Recorded so nothing slips. None of these change anything live today — they are owed when this feature is
actually built, and they ship **with** it:

- **The Apple-native pieces.** Apple's push service driven from a Supabase edge function, a Notification
  Service Extension to assemble the rich notification on-device, and ActivityKit for the Live Activity
  tile. The approval-required lane uses the same APNs/token foundation, but not the rich-photo extension:
  it is tap-to-open only. No third-party SDK — consistent with the no-SDK rule and the short "what we
  store" page.
- **One new line on the "what we store" page.** To send a notification to your phone, we have to store the
  routing tokens Apple gives us (a per-device push token, and the Live Activity tokens). They carry no
  photo and no biometric — they are an address, not content. That same line now also notes the
  **wrapped group-key cache** that flavor A's extension needs ([ADR-0030](adr/0030-notification-crypto-bridge-cached-group-key.md)):
  a small, **on-device, encrypted** store of each Click's group key, wrapped under a device-local
  notification key, in a file-protected container — **no copy of it ever reaches our server**, and it is
  useless off your phone. That is a small, honest addition to the page, to be written **when we build
  this**, not now. We do not edit the live page for a feature that does not exist yet.
- **The notification copy.** The plain locked-phone strings ("New photo in Class 3B"), the "go live"
  control, the event-name default, and the approval-required generic nudges ("Approval needed in myClick"
  style, with names resolved only in-app). This is brand-voice copy that belongs in the build, owned by
  this feature (the triggering feature ships its own copy), and is not written into the copy guide in
  advance.

The crypto and data-flow detail — the exact poke contents, the on-device assembly, the tokens — is
written **now**, with this proposal, in PROTOCOL.md §12 (the cryptographic protocol) and in the data
model. Protocol first, code second, as always.

## 13. Open dials

Deliberately not decided here — these are feel decisions to tune in testing, not numbers to guess:

- **The burst threshold.** How many photos, how fast, before the live tile lights on its own. Too low and
  a couple of quick shots fakes an event; too high and a real event takes too long to register.
- **The quiet gap.** How long without a new photo before the event is declared over and the tile winds
  down.
- **Whether to nudge the photographer toward "go live"** when a burst is clearly building, or leave the
  cadence to light it silently.

These three are tunable dials; the design does not hard-code them, and nothing in the data model depends
on their values.

---

*See also: [myClick Streaming](myclick-streaming.md) (the Stream this builds on), [ADR-0029](adr/0029-live-photo-notifications-stream.md)
(the decision record), PROTOCOL.md §12 (the normative crypto and data-flow), and the
[data model](data-model.md) (the push-token and mute storage).*
