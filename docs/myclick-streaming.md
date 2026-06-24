# myClick Streaming

> A roadmap proposal. Prepared for Cat. By Carl-Hein Mostert. 2026-06-07.

> Formerly **Guardian Photo Streaming** — the name it was shared with Cat under (2026-06-07).

> **Status: DRAFT, conceptual. Post-v1.0.** This captures a feature concept worked through in a
> design session on 2026-06-07 and sharpened in a follow-up design session that resolved most of the
> open product questions and settled the Light Table publish model, the receive model, and the
> stream-browsing model. A further revision (2026-06-24) reworked the publish model — the bottom of the
> Light Table **is the stream**; sharing is a deliberate per-Click dispatch via destination chips that
> clears the work queue; delivery is **instant**; and recall is **retraction across the whole retention
> window** (the developing/fixed cool-off was dropped). The same revision settled the **Stream-screen
> browsing model**: a top-level surface, peer to the camera, reached by an edge handle; one merged
> chronological timeline across all subscribed Clicks with per-Click filter pills; and receive-scope as a
> parameter of the Click subscription, not a browse filter. It depends on the v1.0 social-Click foundations — per-Click
> group keys, recognition rosters, the obscuring pipeline — already working. The conceptual model
> below is agreed between Carl and the design sessions; the normative cryptographic and data-flow
> detail will follow in the protocol spec (protocol-spec-first rule), and a few product decisions
> remain open and are flagged for input. Sections marked "open" invite shaping rather than presenting a
> finished decision.

## Table of Contents

1. [In one paragraph](#1-in-one-paragraph)
2. [The gap it fills](#2-the-gap-it-fills)
3. [What it feels like](#3-what-it-feels-like)
4. [What stays true, and the one thing that changes](#4-what-stays-true-and-the-one-thing-that-changes)
5. [The two consents](#5-the-two-consents)
6. [The photo rule](#6-the-photo-rule)
7. [Delivery without ever reading a photo](#7-delivery-without-ever-reading-a-photo)
8. [Holding and forgetting](#8-holding-and-forgetting)
9. [What we can and cannot undo](#9-what-we-can-and-cannot-undo)
10. [Money](#10-money)
11. [What this changes in our promises and copy](#11-what-this-changes-in-our-promises-and-copy)
12. [Legal and DPIA notes](#12-legal-and-dpia-notes)
13. [Publishing and saving from the Light Table](#13-publishing-and-saving-from-the-light-table)
14. [What you receive when you subscribe to a Click](#14-what-you-receive-when-you-subscribe-to-a-click)
15. [Browsing the stream: the seen-map](#15-browsing-the-stream-the-seen-map)
16. [Two refinements to delivery and withdrawal](#16-two-refinements-to-delivery-and-withdrawal)
17. [Decisions locked](#17-decisions-locked)
18. [Open decisions](#18-open-decisions)
19. [Sequence](#19-sequence)

---

## 1. In one paragraph

Today, a parent who enrols their child gets protection: faces obscured, their child kept out of
strangers' photos. They get nothing back. myClick Streaming adds the other half — photos
taken of your child inside a Click you trust flow back to your phone in near-real-time, into a private
in-app gallery, ready for you to save. You see your child's day as it happens, even when you could
not be there, and you can confirm the photos are appropriate. The promise, in plain words: take the
time to register your children, and you both protect their image and get convenient, real-time access
to it. We call the posture **Responsible Convenience**.

## 2. The gap it fills

The current commercial model is deliberate: photographers and schools pay, parents do not (founding
brief §9; data-model §6). That is right for adoption, but it leaves the largest population we will ever
have — parents — with no reason to pay, and no strong reason beyond protection to stay engaged day
to day. myClick Streaming is the parent-side hook the model is currently missing.

It also reaches a different kind of parent than the privacy-first early adopter the brief targets. The
parent whose real pain is the class WhatsApp group — hundreds of photos to scroll, most of them
other people's children — does not want a lecture on encryption. They want a curated stream of their
own child without the wade. Protection sells to the privacy-minded; convenience sells to everyone
else. The same enrolment buys both. That is the whole point of Responsible Convenience: we do not
ask the convenience-first parent to care about privacy, we just never make them pay for it with their
child's safety.

## 3. What it feels like

A parent opens myClick the evening after a sports day they could not attend. There are 18 new photos
of their child waiting in the Class 3B gallery, delivered on their own — nobody had to pick them out
and send them. They look through, save the few they want into Apple Photos, and let the rest expire.
The step that normally never happens — someone bothering to share — happened by itself.

## 4. What stays true, and the one thing that changes

This feature keeps the privacy posture intact in every way that matters, and changes exactly one
public claim — honestly.

**Stays true:**

- Only the obscured photo ever leaves a device. The unobscured frame still dies in memory (Mode A).
  Strangers are always blurred.
- Raw images of children never reach the server. What we relay is the obscured output, end-to-end
  encrypted under the Click's group key. We cannot read it.
- No persistent biometric is ever created for unconsented faces. Unchanged.

**Changes, honestly:**

The line "nothing is retained on our servers" (founding brief §1, §6) stops being literally true,
because we briefly hold encrypted photos in transit. The honest replacement: we never hold a photo
we can read, and we delete what we hold within a set window. We are not a cloud photo-storage
service; we are an automated photo-delivery service that forgets. The "what we store" page grows by
one short line — encrypted, time-limited, undecryptable by us.

| Before | After |
| --- | --- |
| Nothing is retained on our servers. | We never hold a photo we can read, and we delete what we hold within a set window. |
| The "what we store" list is two lines. | The list gains one line: encrypted, time-limited photos in transit to your Click. |

## 5. The two consents

Enrolment today asks one question. Streaming needs two, and they must feel genuinely separate,
because parents will otherwise blur them together:

- **Recognition** — keep my child visible in photos taken in this Click. (today's opt-in)
- **Distribution** — let other families in this Click receive copies of photos my child is in. (new)

Why they must be separate: a parent may happily let their child be recognised and un-blurred in the
official school album, yet not want hundreds of other families to each hold copies of their child on
their phones. Distribution is set per child, per Click, and it stays in the parent's hands — they might
switch it on for the small class-mom Click they trust and leave it off for the 800-parent school Click.
Putting that dial in the parent's hands is the design, not a footnote to it.

## 6. The photo rule

When a photo is about to stream into a Click, everyone who is not in that Click's recognition roster is
already blurred (strangers). Among the recognised children who remain clear, there are two groups:

- **Sharing-on children** — their families said yes to distribution.
- **Sharing-off children** — recognised, but their families have not said yes to distribution.

The rule: the photo streams, and any sharing-off child is blurred in the copy other families receive —
exactly as a stranger would be. Only sharing-on children are clear in the shared copy. The photo is
not withheld; one family's "no" simply hides their own child in everyone else's copies and takes
nothing away from anyone else's stream.

Two properties hold, and they are what keep this both simple and safe:

- At most two versions of any photo exist: the photographer's own copy (strangers blurred) and the
  shared copy (strangers and sharing-off children blurred). Never a different version per recipient —
  that way lies madness.
- This is the direct answer to the obvious worry — "what about a child who must not appear in
  unofficial photos?" That child is blurred in every copy that leaves for other families, while still
  being protected and recognised in the photographer's own copy.

We considered the simpler-sounding alternative — suppress the whole photo if any sharing-off child
appears in it — and rejected it: it punishes the whole group for one family's choice, and it is hard to
explain without sounding like a penalty. Blur-and-deliver is kinder, delivers more, and is easier to
say out loud.

*Which* Click a photo streams into — one, several, or all of its contributing Clicks, chosen deliberately
and never auto-fanned — is covered in [section 13.1](#131-sharing-goes-into-a-click--one-several-or-all).
The Click you share into need not contain everyone in the photo: anyone who is not a sharing-on member of
that Click is blurred in that copy, exactly as a stranger is.

## 7. Delivery without ever reading a photo

The mechanics reuse what the Click model already does for face data:

- The photographer's device encrypts the shared copy under the Click's group key and uploads the
  ciphertext.
- A guardian's device downloads it and decrypts it with the same group key, which only members
  hold.
- The server stores ciphertext and decides who may download it using two things it is allowed to see:
  are you a guardian with distribution consent in this Click, and do you have an active subscription or
  trial. On yes, it hands over the encrypted blob. On no, it returns only a count of waiting photos. The
  server never holds a key and never sees a photo.

That last point is what makes a paywall possible without a privacy compromise: we gate which
encrypted files we hand out, not whether we can read them. We can't read them either way.

## 8. Holding and forgetting

- Photos arrive into a private in-app gallery, encrypted at rest on the guardian's device, held until the
  guardian saves them into Apple Photos or lets them expire.
- On our servers, the encrypted photos live for a time-to-live, then are crypto-shredded — we discard
  the key, not merely delete the file. Default one month, maximum three months, configurable by the
  originating Click.
- We remind a parent that photos are waiting, with notifications they can switch off.

This retention posture is a feature, not a concession. A service that forgets on a clock is easier to
trust, easier to defend to a regulator, and truer to what we actually are: a delivery pipe, not a vault.

## 9. What we can and cannot undo

Being plain about this is part of the brand.

- While a photo is still in the in-app gallery, unsaved, it can genuinely be pulled back. If consent is
  withdrawn before a parent saves a photo, it disappears. This gives us something we have never been
  able to offer before: real, retroactive removal for the window before a photo is saved.
- Once a photo is saved into Apple Photos, the long-standing limit returns: revocation is forward-only.
  We cannot reach into someone's camera roll. Stated plainly, as always — "revocation applies to
  future photos, and to anything not yet saved."
- The per-Click distribution dial keeps the blast radius small by design: parents stream only inside the
  Clicks they trust, so a withdrawal touches a handful of phones, not hundreds.

## 10. Money

This is the parent-side business model the current plan is missing. Its shape:

- **Free stays free where it counts** — enrolment, recognition, protection. The repositioned brand
  line: "Free to enrol and protect your children's images."
- **Paid is the convenience** — receiving the stream. "Paid for convenient, targeted photo streaming."
  One small monthly subscription per parent, unlimited photos within the retention window. No credits,
  no per-photo metering, no deliberately-degraded "low-res teasers." We considered and rejected all
  three: charging by the photo for access to your own child, or sending a blurred version to pressure a
  purchase, is exactly the kind of thing this brand must not do.
- **One subscription covers the household via Apple Family Sharing** — both co-parents receive.
- **A non-subscriber is never left blind.** They see that photos exist — a count and a reminder — which
  is the honest nudge to subscribe, not a blurred ransom image of their child.
- **Demonstrate value first.** A parent's first event streams in full, free; then it asks for the
  subscription. The conversion moment is the strongest one there is: right after they have watched their
  child's day arrive on its own. (Exact trial shape is open — see §14.)
- **It is a separate paid thing from the photographer licence.** The licence is the right to take photos
  under a Click (schools and photographers pay). The subscription is the right to receive (parents pay).
  They are independent: capture without receiving, receive without capturing, both, or neither. This
  mirrors the model's existing habit of keeping rights orthogonal.
- **A lever for later:** a school could choose to sponsor streaming for its parents as an add-on to its
  own subscription, keeping it free to those families. We are not building that first, but nothing in the
  model closes the door.

## 11. What this changes in our promises and copy

For the brand sprint — these are copy and positioning decisions, owned with Cat, not engineering ones:

- Reposition "Free for parents" to "Free to enrol and protect your children's images." It never
  promised that every feature would be free; this makes that explicit and honest. Update the copy-guide
  preferred-phrase table.
- Edit "nothing is retained on our servers" to the "we never hold a photo we can read, and we delete it
  within a set window" framing (founding brief §1, §6).
- Grow the "what we store" page by one encrypted, time-limited line.
- Write the two-consent copy — two clearly separated questions (recognition, distribution) with the
  honest consequence line for "no." This is high-stakes copy and belongs in the brand sprint. Two
  things this copy must now do, both decided since the first draft:
  - **The distribution question is mandatory to answer.** Adding a child to a Click forces an explicit
    yes or no on distribution before the child's membership completes — there is no silent default in
    either direction. If the question somehow goes unanswered, the stored state is off (fail-closed),
    but the screen never lets it sit there silently. The guardian can change the answer later.
  - **The blast-radius line must be honest about who actually receives.** When distribution is on, the
    child can appear in the stream of *any* subscribing member of that Click — not only the families of
    children photographed alongside them. The number we show at the consent moment is "this Click's
    subscribing members," not "the other parents in the photo." Saying anything narrower would be a
    quiet overstatement of the protection. (See [section 14](#14-what-you-receive-when-you-subscribe-to-a-click)
    for why the receiving audience is wider than the photographed group.)
- Rename today's "Develop" save action to **Download** everywhere in the app — the action that copies a
  photo into your Apple Photos. With the developing/fixed stream state dropped
  ([section 13.3](#133-instant-landing-and-retraction-for-the-whole-window)), the word "develop" is
  **retired from the product entirely** — it no longer names any action or state. This is a copy-guide
  change: do not call the save action "develop" any more, and introduce **Share** (publish to a Click's
  stream) and **Retract** (pull a shared photo back) as the new verbs.
- Develop the positioning line — **Responsible Convenience: protect and receive.** It is a true claim
  and a saleable one, which is rare.

## 12. Legal and DPIA notes

- Short, configurable retention is a data-minimisation win under POPIA and GDPR — it strengthens, not
  weakens, the DPIA, in the same way the school workflow does (founding brief §7).
- Distribution is a new processing purpose — sharing a child's image with other guardians — and needs
  its own consent and its own line in the privacy policy and DPIA scope from the start. It is not covered
  by the existing recognition consent.
- For school Clicks, the school remains data controller and myClick remains processor. Distribution
  consent sits with the parent, per child, per Click.
- Nothing readable is ever stored. Everything relayed is obscured and end-to-end encrypted; there is no
  readable child image on our servers at any resolution. We are not doing low-res, and the principle is
  why: there is no privacy discount for resolution, so we keep nothing readable at all.
- One honest piece of metadata to declare. To route a photo to the right families, the relay knows which
  recognised children co-appear in a photo within a Click — by person id, never by face or name. That is
  a small increment of co-appearance information on top of the social graph the server already concedes
  it can see. We name it in the DPIA and put it in scope for the v2 metadata-hiding work, rather than
  letting it pass unstated.

## 13. Publishing and saving from the Light Table

The Light Table is two things at once: the **work surface** where a photo waits after the shutter — the
private, encrypted holding place on your phone, *not* in Apple Photos and *not* in iCloud, where you fix
it up, blur what needs blurring, and make it good — and a **to-do list** you clear. Every photo on the
table is something you have not dealt with yet; dealing with it takes it *off* the list, so the pile
empties as you work and you feel yourself making progress. The bottom of the table is no longer a private
"drying line" — it shows your **outbound** stream: the photos you have published, as a **capped** collage
(only as many as the strip comfortably holds), in the same visual language as the full Stream screen and a
door into it ([section 15](#15-browsing-the-stream-the-seen-map)). It shows *outbound only* — your own
sent photos — never the inbound photos other people shared; those live in the Stream proper.

A photo has three fates, and they are independent — every combination is natural:

- **Share** — send a copy into a Click's stream (the photo's people who are members of that Click and
  sharing-on stay clear; everyone else is blurred). Sharing is a *publish*, not a move.
- **Download** — copy the photo into your own Apple Photos. This is the moment a photo can reach iCloud,
  so it is guarded hardest on your private side: a bulk "Download everything" gets the loud "are you
  sure". It is the **same** verb you use to save a photo out of a stream you *receive* — "Download means:
  into my Apple Photos" reads one way across the whole app, whether the photo is one you took or one that
  arrived for you. (This renames today's "Develop"-to-Photos action; see [section 13.4](#134-the-names-settled).)
- **Shred** — destroy the on-device copy. The only action that removes a photo from the table; it never
  touches Apple Photos or anyone else's copy.

And once a photo is on a stream, a fourth, deliberate action governs it: **Retract** — pull it back off
the stream ([section 13.3](#133-instant-landing-and-retraction-for-the-whole-window)).

### 13.1 Sharing goes into a Click — one, several, or all

A photo is **not** broadcast to every Click it could touch. You Share it into a Click you *choose* — a
single, bounded audience. A captured photo carries the set of **contributing Clicks** that gave it its
recognition context (the same opaque Click ids the provenance stamp records — [ADR-0014](adr/0014-unified-photo-provenance.md)),
and those are the Clicks the app offers as Share targets. Usually that is exactly one. When several
contributed, you may Share into one, some, or all of them — each is its own copy on its own Click's
stream, sealed under that Click's key.

The Click you Share into **need not contain everyone in the photo.** Anyone in it who is not a sharing-on
member of *that* Click is simply blurred in that copy — exactly as a stranger is (the photo rule,
[section 6](#6-the-photo-rule)). So there is no "do these people share a common Click?" puzzle to solve:
share into the Click you mean, and whoever is not in it is blurred. To get the same photo to a *second*
Click is a second Share, with that Click's people clear and everyone else blurred.

We deliberately rejected **auto-routing** — pushing a photo into every Click where its subjects appear.
It explodes the blast radius silently, defeats the per-Click consent and the per-Click confirmation, and
contradicts the "be sure when you share" posture. Sharing is always a deliberate choice of audience.

### 13.2 The publish gesture: arm where it goes, then one flick sends it and clears it

The mistake to avoid is tying *which Clicks* to the *gesture*. They are split:

- **Where it goes** is a property you set on the photo. Each photo carries small **destination chips** —
  its contributing Clicks, plus a **My Photos** chip (the Download destination). You tap to arm the ones
  you want.
- **Sending** is one downward flick that dispatches the photo to *every* armed destination at once and
  **removes it from the to-do list.** One decision, off the list, progress made — never a re-drag, never
  a photo that springs back and clutters the pile.

This rides the gestures the Light Table already has: **up = the lasers = Shred** (delete); **down =
dispatch** (send to the armed destinations and clear); **sideways = browse**; and a **tap-in** opens the
loupe to fix the photo, *and* is where you arm chips and, later, Retract.

Defaults keep the common case to a single flick and the ambiguous case deliberate:

- **One contributing Click** → it is pre-armed; a bare flick down sends it there and clears it.
- **Several contributing Clicks** → the app pre-arms the Click with the **most coverage** (the one that
  would keep the most people clear — most members who are also sharing-on). If there is **no clear
  winner** (a tie at the top), it arms **nothing**, and the flick will not fire until you tap at least one
  chip — a deliberate choice exactly where the choice is genuinely ambiguous.
- **My Photos is off by default** (tunable). So a bare flick *shares* to the most-coverage Click and does
  **not** also save a personal copy; arm My Photos when you want one. Every combination is one flick: a
  Click only, My Photos only (keep, don't share), both, or several Clicks plus My Photos.

Two safety rails sit on the easy gesture. The **first time you Share into a given Click**, a one-time
confirm shows that Click's blast-radius number ("this goes to the N subscribing members of <Click>");
after that, sharing into it is the silent flick, with the collage always visibly labelled as that Click's
stream so you never forget it is communal. An **"all"** dispatch shows the *combined* reach before it
commits.

**If nobody does anything**, a shared photo stays on the stream for the Click's full retention window and
then deletes itself — crypto-shredded (the key thrown away, not merely the file), so it vanishes from the
stream and from the gallery of anyone who saw it but never Downloaded it. Nobody has to clean up. Copies
someone Downloaded before the window closed survive, forward-only.

### 13.3 Instant landing, and retraction for the whole window

There is **no developing-then-fixed two-step and no cool-off.** The moment you Share, the photo is live
and a recipient can Download it. We considered a darkroom "developing" grace state, and a stronger
variant that *defers delivery to the end of the retention window*, and rejected both ([section 18](#18-open-decisions),
ADR-0016 §3): the deferred model would have inverted the whole "see your child's day as it happens"
promise, and the screenshot reality makes a "guaranteed total recall" leaky anyway. What we keep instead
is simpler and just as honest:

- A shared photo lands immediately and can be Downloaded immediately.
- **Retraction works for the entire retention window.** Tap into a photo on the stream and Retract it —
  always a deliberate tap-in, never a casual swipe. Retraction stops serving the photo and crypto-shreds
  it, so it is pulled back from every recipient who has **not** yet Downloaded it.
- A copy someone **already Downloaded** is in their Apple Photos and out of our reach — forward-only, the
  same honest limit we state everywhere. The window simply gives a long, real chance to change your mind
  before that happens.

Sharing is the only *easy* gesture; everything consequential — Download, Retract, Shred — takes a
deliberate tap-in. An accidental share is therefore fully recoverable: tap in, Retract, and unless
someone was very fast, nobody has it.

### 13.4 The names, settled

The action names are settled (exact button words are final-tunable in the brand sprint; the model is
fixed): **Share** publishes a copy to a Click's stream; **Download** saves into Apple Photos (this
**renames** today's "Develop"-to-Photos action — we do **not** call the save action "develop" any more,
and with the developing state gone, "develop" is retired from the product entirely); **Retract** pulls a
shared photo back off the stream; **Shred** deletes the on-device copy. The photographer's own Light
Table copy is *not* governed by the stream's retention window — it keeps its own much longer local
"bounded-with-a-nudge" leash (the pocket retention of ADR-0006). Only what you put on the stream lives on
the relay's clock.

## 14. What you receive when you subscribe to a Click

What a subscription buys is the right to *receive* — not the right to "receive my own child." This
matters, and it widens the paying audience in a good way. A grandparent, an aunt, a coach who is a
member of the Click can subscribe and receive, whether or not any child in the roster is theirs.
Receiving is decoupled from enrolment.

Inside each Click you turn the stream on or off, and choose a scope:

- **Off** — you receive nothing from this Click (you still see the count nudge if photos are waiting).
- **Just mine** — you receive only photos one of your own opted-in children appears in. This is the
  default for a parent who has children in the Click.
- **Everything** — you receive every photo in the Click (subject to the rule below).

The scope choices that make sense depend on the Click:

- If you have no children opted in to the Click, "Just mine" would be empty, so only "Everything" is
  meaningful.
- If you have children opted in, "Just mine" is the default, and "Everything" is available depending on
  the Click's shape.

"Everything" is gated by the Click's shape, reusing the distinction the model already draws between
symmetric and asymmetric Clicks:

- In a **symmetric** Click — a family, a friend group, a class parent group, where everyone is a peer —
  any member may choose "Everything."
- In an **asymmetric** Click — a school, where a few staff capture for a large body of parents —
  "Everything" is for staff and admins only. An ordinary parent receives just their own children's
  photos. A single parent receiving every photo of every child in an 800-family school is exactly the
  outcome the asymmetric shape exists to prevent.

And the off-switch always wins. Even in the "Everything" view, every sharing-off child is blurred. A
family's "no" to distribution fully protects their child in every copy that leaves, including the
all-photos view. "Everything" means every *photo*, never every *face*.

The money is one global subscription (see [section 10](#10-money)) — turning a Click's stream on, and
choosing its scope, are free settings layered on top. You do not pay per Click.

**Scope is a property of your subscription to the Click, not of the browser.** Off / Just-mine /
Everything is set where you manage that Click — durable state that decides what even *enters* your
stream. It is deliberately separate from the transient filter pills you use while browsing
([section 15](#15-browsing-the-stream-the-seen-map)): the subscription decides *what you receive at all*;
the pills only decide *what you are looking at right now*. A Click set to Off contributes nothing to your
stream and shows no pill.

This is also why the consent copy must be honest about reach (see
[section 11](#11-what-this-changes-in-our-promises-and-copy)): because any subscribing member can choose
"Everything," a child whose distribution is on can appear in any subscribing member's stream of that
Click — not only in the streams of the families whose children were photographed alongside them. The
blast-radius number we show at consent time is "this Click's subscribing members."

## 15. Browsing the stream: the seen-map

Infinite feeds are designed never to end. You scroll, you lose track of what you have already seen, and
you never feel finished — that is the point of them, and it is the opposite of what a parent looking
through their child's day wants. myClick's stream is **bounded**: it is the photos from the Clicks you
subscribe to, within their retention windows — a finite set. Because it is finite, it can be *completed*.
Designing for completion rather than for endless engagement is the philosophical heart of this feature,
and a genuine differentiator a feed-driven competitor cannot copy without abandoning their own business
model.

### 15.1 Where the Stream lives, and getting to it

The Stream is a **top-level surface, a peer to the camera** — not a screen buried inside it — because the
people it serves most (a parent who only receives, a grandparent, a coach) may never take a photo. The
two surfaces are fixed neighbours: **the Stream on the left, the camera on the right.** You cross between
them with an **edge handle** — a small handle at the screen edge nearest the other room, dragged across
with a slide animation (a left-edge handle in the camera opens the Stream; a right-edge handle in the
Stream returns to the camera). An edge handle, not a full-screen swipe, because the Light Table already
uses horizontal drag to page the strip — the edge handle keeps "leave for the other room" from colliding
with "page this strip." A **second door** into the Stream is the published collage at the bottom of the
Light Table ([section 13](#13-publishing-and-saving-from-the-light-table)): tapping it opens the Stream too.

### 15.2 One merged timeline, filtered by pills

By default the Stream is **one merged timeline** — every photo from every Click you subscribe to,
interleaved in the order things actually happened, not split Click-by-Click. Across the top sits a row of
**filter pills, one per subscribed Click.** Tapping a pill shows or hides that Click's photos; this is a
**pure display filter** — it changes only what you are looking at, never what you receive (that is the
subscription's job — [section 14](#14-what-you-receive-when-you-subscribe-to-a-click)). The pill set is
exactly the Clicks you are subscribed to. A photo shared into several Clicks appears **once** and stays
visible while any of its Clicks' pills is on. With many Clicks the row overflows into a "+N" affordance.

The Stream holds **both directions** — the photos you have **published** (outbound) and the photos
others shared that you **receive** (inbound) — and a top-level **Outbound | Inbound** toggle switches
between them (the per-Click pills filter *within* whichever side you are viewing). Your own sent photos
appear **once, under Outbound** — you are the publisher, so they are never shown back to you as incoming.
This makes the per-photo actions fall out cleanly: an **outbound** photo offers **Retract** (and
Download); an **inbound** photo offers **Download** only. Opening the Stream from the Light Table's
outbound collage lands you on **Outbound**; opening it cold or from the camera's edge handle lands on
**Inbound**, the receiving view (the default landing side is tunable).

### 15.3 The seen-map

To make a stream completable, the app keeps a quiet, private record of what you have actually looked at:

- **A per-photo attention record, on your device only.** For each photo it notes whether — and roughly
  how long — you looked at it, bucketed into plain meanings (did not register / glanced / properly
  looked) with a cap, so the reward is for attention, not for staring at one photo.
- **A timeline scrubber.** Across the bottom runs time: earlier on the left, now on the right. The
  scrubber zooms to fit the content — when there are many photos it clusters them by event or day with a
  sense of how much is in each cluster; when there are few it shows one cell per photo. The fill is a
  single, calm accent (not a rainbow heat-map — the app's look is one accent on a neutral ground): faint
  means "not yet seen," filled means "seen." You scrub to the faint gaps. When the whole strip is
  filled, you are caught up. The map spans the **merged** timeline and honours the active filter pills,
  so "caught up" means caught up across everything you are currently looking at.
- **Stable position.** New photos never shove your place in the scroll. They collect in a clearly
  marked "new since you last looked" band that you choose to visit, so you are never disoriented by the
  ground moving under you.

Two rules are load-bearing and non-negotiable:

- **The attention record never leaves your device.** It is never sent to the server, and it is never
  turned into a read-receipt for anyone. There is no "Carl viewed your photo." That kind of read-receipt
  is precisely the surveillance pattern this product defines itself against, and we do not build it. (In
  the data model this record is on-device-only review metadata, like the order you arrange photos in on
  the Light Table — it never enters the cryptographic protocol or the server at all.)
- **We gamify closure, never engagement.** The reward is the calm of "you are all caught up" — the
  feeling of an empty inbox or closing a ring once. There are no streaks, no daily nudges, no points for
  coming back. Streaks and daily targets would rebuild the very FOMO machine we are rejecting. The only
  thing the map ever pushes you toward is *finishing*, not *returning*.

The map also does a concrete job: it helps you grab the keepers before they expire. Scrub to the unseen
gaps, Download the ones you want before the window closes. A faint stretch whose photos are about to
expire can earn one gentle, honest nudge — "you have not looked at these and they go soon" — which is a
reminder to finish, not a hook to keep you scrolling.

(The exact axis spacing — proportional clock-time in the zoomed-out overview so the day's rhythm shows,
even spacing with time labels when zoomed in so each photo is easy to tap — is a recommendation, not
hard-locked. See [section 18](#18-open-decisions). The axis is always "time," just at the right
resolution for what is on screen.)

## 16. Two refinements to delivery and withdrawal

Two cryptographic decisions were settled this session. They are technical, and the normative detail
lives in PROTOCOL.md and the data model — but each has a plain consequence worth stating here, because
each protects a promise the feature makes.

- **A membership change must not silently empty a parent's waiting gallery.** When someone leaves or is
  removed from a Click, the Click's group key rotates. As part of that rotation, every photo still
  in flight on the stream is re-locked for the members who remain — so a routine membership change does
  not quietly wipe the photos other parents are still waiting to see. The person who left is excluded, so
  they lose access immediately. A new member, on the other hand, sees no backlog of photos from before
  they joined — what is past stays past for them.
- **Withdrawing distribution re-blurs the child; it does not yank the whole photo.** If a guardian
  switches a child's distribution off while photos that child is in are still on the stream, we do not
  punish everyone by pulling the whole photo. Instead, the relay stops serving that photo, and the
  withdrawing guardian's *own* phone quietly redoes it — blurring just their child (using the exact
  face region we already recorded, so no fresh face-finding is needed), re-locking it, and putting the
  corrected version back. The old version is crypto-shredded. Honest apps drop the copies nobody saved;
  anything already saved is forward-only, as always. The server never edits a pixel — a phone does, and
  the server stays blind. A guardian's phone may always fetch its own child's photos for this purpose,
  subscription or not, because this is a privacy operation, not a convenience.

## 17. Decisions locked

| Topic | Decision |
| --- | --- |
| Brand | Free for consent and protection; paid for streaming. "Free for parents" repositioned to "free to enrol and protect." |
| Pricing shape | One small monthly subscription per parent + a discounted annual option, unlimited photos within the retention window. No credits, no per-photo metering, no deliberately-degraded low-res teasers. |
| Price anchor | "Music-subscription" tier (working anchor R35-R49/month), positioned against the WhatsApp scroll, not against iCloud storage. ZAR primary; Apple tiers map to other markets. The exact number is set with Cat at launch (see [section 18](#18-open-decisions)). |
| Household | One subscription covers the household via Apple Family Sharing (up to five members). |
| Free trial | A 30-day window whose clock starts when the *first photo is delivered* to the parent — not at sign-up, not at purchase. One trial per account (not per Click). Full viewing and saving during the 30 days; after expiry it reverts to the count-only nudge until they subscribe. This is an app-managed entitlement window, deliberately *not* StoreKit's built-in intro trial (which would start at purchase). |
| Two consents | Recognition and distribution are separate. Distribution is per child, per Click, parent-controlled, and **mandatory to answer** at the moment a child joins a Click — no silent default in either direction; the stored fallback in the absence of an answer is off (fail-closed), but the screen never lets it sit silently. |
| Photo rule | Blur sharing-off children in the shared copy and deliver; never withhold the whole photo; never a per-recipient version. |
| Delivery | End-to-end encrypted relay; the server gates download by entitlement and never decrypts. |
| Receive model | Receiving is decoupled from enrolment — any member with the sub or trial may receive. Per-Click scope: Off / Just-mine (default for parents with children in the Click) / Everything. "Everything" is gated by Click shape — any member in a symmetric Click; staff/admins only in an asymmetric (school) Click. Every sharing-off child stays blurred even in the "Everything" view. The money is one global subscription; scope is a free setting on top. |
| Retention / TTL | One window governs both the relay and the parents' in-app gallery. Default 30 days, Click-configurable from ~7 days up to a 3-month ceiling; crypto-shred at the window; opt-out reminders. The photographer's own Light Table copy is *not* governed by this window (separate, longer local pocket leash, ADR-0006). |
| Light Table publish model | The bottom of the Light Table **is the stream** (a collage), and the table is a **to-do list you clear**. Destinations are **chips on the photo** — its contributing Clicks plus a **My Photos** chip — and **one downward flick dispatches** to every armed destination and **removes the photo from the to-do list**. Gestures: **up = Shred**, **down = dispatch (Share / Download)**, **sideways = browse**, **tap-in = fix + arm chips + Retract**. Default arm = the **most-coverage** contributing Click; **no clear winner → arm nothing, force a choice**; **My Photos off by default** (tunable). Share / Download / Shred independent; **Retract** pulls a shared photo back. **"Develop" retired entirely**; the save action is **Download**. |
| Share routing | A photo is Shared into a **chosen** Click — one, some, or all of its **contributing** Clicks — never auto-fanned to every Click its subjects appear in. The target Click need not contain everyone: non-members are blurred (the photo rule). One blob per Click. |
| Delivery & recall | **Instant landing** — a shared photo is downloadable the moment it is published; no developing/fixed, no cool-off. **Retraction** works the **whole retention window** (a deliberate tap-in): it pulls back every copy not yet Downloaded; Downloaded copies are forward-only. |
| Seen-map | A bounded, completable stream with an on-device-only per-photo attention record and a single-accent timeline scrubber. The attention record never leaves the device and is never a read-receipt to anyone. Gamify closure ("you're all caught up"), never engagement (no streaks, no daily nudges). |
| Stream screen (navigation + browsing) | The Stream is a **top-level surface, a peer to the camera** — Stream on the left, camera on the right — crossed by an **edge handle** (not a full-screen swipe, to avoid colliding with the strip's paging); the Light Table's published collage is a second door in. Browsing is **one merged chronological timeline** across all subscribed Clicks, with **per-Click filter pills** that are a pure display filter (tap to show/hide; the pill set = your subscribed Clicks; a multi-Click photo shows once). The Stream holds **both directions** with a top-level **Outbound \| Inbound** toggle (pills filter within the chosen side); your own published photos appear **once under Outbound**, never as inbound. The **Light Table's bottom strip shows outbound only**, capped to the screen real estate. Receive-scope (Off / Just-mine / Everything) is a durable parameter of the **Click subscription**, set on the Click's surface — explicitly **not** the browse pills. Per photo: Download for anyone, Retract only on outbound (your own shares). |
| Group-key rotation | On rotation, every unshredded stream photo is re-locked for the remaining members (Decision A) — a membership change never silently empties a waiting gallery. The leaver loses access immediately; new members get no pre-join backlog. |
| Withdrawal | Withdrawing distribution re-blurs the child on the withdrawing guardian's own device and re-publishes a corrected version; the old version is crypto-shredded (Decision B). Never pull-the-whole-photo; never per-recipient versions. Already-saved copies are forward-only. |
| School-sponsored streaming | Kept open via a source-agnostic entitlement (a school can be the payer for a parent's receive entitlement). Source-agnosticism is baked in now; the school-facing billing/admin UX is deferred until a school asks. Not "never," not a roadmap commitment. |
| Apple App Store policy | Verified, no blocker. Auto-renewable subscriptions are allowed regardless of category; gating *receiving* (new value) behind a paywall is allowed; the 30-days-from-first-photo window is an app-managed entitlement, not a StoreKit intro trial; Family Sharing covers up to five; the transparent count-nudge (no blurred ransom teaser) clears the anti-bait-and-switch rules. |
| Positioning | Responsible Convenience. |

## 18. Open decisions

A short list now — most of what was open is settled above.

| Open question | Notes |
| --- | --- |
| Exact price number | The structure is locked; the exact monthly price (working anchor R35-R49) is set with Cat at launch, ideally A/B tested. |
| Seen-map axis spacing | Recommendation, not hard-locked: proportional clock-time in the overview (the day's rhythm), even spacing with time labels when zoomed in (each photo tappable). |
| In-product feature name | The marketing/surface label of the feature is parked for the brand sprint (Cat owns naming). Working term: "the Stream." The Light Table action names are settled (Share / Download / Retract / Shred — see [section 13](#13-publishing-and-saving-from-the-light-table)). |
| My Photos default | "My Photos" (Download) is **off by default** on the destination chips, so a bare flick shares without also saving a personal copy. Recorded as tunable — flipping it to on-by-default needs no model change. |

## 19. Sequence

Protocol-spec-first, as always. Nothing here ships in v1.0; this is the first major parent-side feature
for the version after, and it is the parent monetisation the current model lacks.

1. Add a relay-and-distribution section to PROTOCOL.md — the normative cryptography and data-flow,
   including the group-key-rotation re-seal of in-flight blobs and the withdrawal re-publish flow —
   before any code is written.
2. Extend the data model: the distribution-consent flag, the streaming entitlement, the receive-scope,
   the retention and TTL fields, and the relay storage. (The billing model is already provider-agnostic,
   which helps.) Recorded in [data-model.md](data-model.md) and [ADR-0016](adr/0016-streaming-relay-distribution-and-light-table-publish.md).
3. Write the UX spec for the two-consent screens, the Light Table publish-and-save model, the receive
   scope, the in-app gallery, and the seen-map — including the destination-chip dispatch, retract,
   download, and expire states.
4. Then implementation — gated on the v1.0 social-Click foundations being solid.
