# myClick Streaming

> A roadmap proposal. Prepared for Cat. By Carl-Hein Mostert. 2026-06-07.

> Formerly **Guardian Photo Streaming** — the name it was shared with Cat under (2026-06-07).

> **Status: DRAFT, conceptual. Post-v1.0.** This captures a feature concept worked through in a
> design session on 2026-06-07 and sharpened in a follow-up design session that resolved most of the
> open product questions and settled the Light Table publish model, the receive model, and the
> stream-browsing model. A later revision (2026-06-24) reworked both surfaces and is what is captured
> below. **Publish surface — the Light Table:** it is **loupe-centric**, not a grid and not a drying
> line — a strip that opens into one large photo you page sideways through. It is where you **deal with**
> each capture: you **Publish** it down into one or more **bands** (each band a contributing Click, plus
> an **Apple Photos** band whose flick simply saves the photo to Apple Photos), or you **Shred** it. The
> surface stacks **Shred lasers hard against the very top**, the **film strip raised** beneath them, the big
> photo in the middle, and the **bands docked hard to the bottom** — made **much thinner** so several
> streams stack at once. The bands are **open, full-bleed lanes**, not boxed cards — edge to edge, separated
> only by **thin hairlines** with **no gaps**, so the rack reads as one continuous, endless stream. Each
> lane carries a **left-aligned iPhone-style on/off toggle** as its arm/disarm control (**monochrome** —
> white on, grey off, **not** iOS green), the **Click's name floating on the stream** (monochrome, with a
> legibility shadow) and a coverage chip beside it reading **"[N <face>]"** (the sharing-on count with the
> app-icon face glyph inside the brackets; colour lives **only on the chip**). An **armed** lane runs an
> ambient, edge-to-edge, **monochrome "Matrix-rain"-style horizontal data-flow** — the stream is visibly
> *flowing* — while an un-armed lane is **still**; this ambient "this stream is live" layer is **distinct**
> from the per-photo upload glyph (real upload progress — the glyph drifts across the lane and a progress ring fills) that rides on top when a photo is flicked. Arming
> lives on the bands with **no auto-pre-arm — you decide first — and the armed set is sticky across photos**
> (you publish a batch, not one photo); **one downward flick** publishes to every armed band; publishing to
> a Click is **instant** — the photo is in the recipients' Stream the moment the upload's success ACK lands,
> recallable for the whole retention window. Bands speak with **functional colour** (the one approved use
> here, on the chip not the lane): **green** = a candidate with faces, not yet armed, floating up just below
> the armed bands; **red** = armed but with zero faces for *this* photo — **advisory only, it still
> publishes** (scenery without kids still streams). **Zoom hides the
> streams**: from the first zoom step the whole band UI drops away and a drag pans the image — zoom is the
> editing posture, not a publish surface. The Light Table publishes through the **live Supabase relay** (a
> real upload), and each band is an **upload-activity lane**: the glyph's horizontal position is **real
> upload progress** (bytes on the wire, not a timer), a **progress ring** round the photo-square fills with
> the same value, and the glyph **departs only on the server's success ACK** (the WhatsApp two-ticks) — a
> **failed upload fails loud** (glyph stops, ring freezes, explicit error) and never slides off as if
> delivered. The photo's on-stream retention lives in the **Stream's Outbound feed**, not on the band.
> **Two recalls, split on the ACK:** while the glyph is still uploading you can **grab it back onto the
> Light Table to cancel the in-flight upload** (the server never received it); once it has departed on the
> ACK the photo is genuinely on the Stream until retention ends, and the durable recall for the rest of the
> window lives on the Stream's Outbound side (the Action-toolbar Retract). The band catch is "cancel it
> before it lands," the Stream is "pull it back later." Un-published captures sit on the table per the
> normal pocket leash (ADR-0006) until you deal with them. **Shred** is distinct — it deletes only the
> local copy and does not recall published copies.
> **Receive surface — the Stream:** a **vertical scrolling feed** of the actual photos (newest at the
> top, scroll down to go back in time) with a **left-edge vertical timeline spine** carrying a coverage
> heatmap that is a projection of per-photo read-state; pinch zooms out through a time-bucket
> aggregation ladder; **Download** is the verb for saving a received photo into Apple Photos; receive-scope
> stays a parameter of the Click subscription, not a browse filter. It
> depends on the v1.0 social-Click foundations — per-Click group keys, recognition rosters, the
> obscuring pipeline — already working. The conceptual model below is agreed between Carl and the design
> sessions; the normative cryptographic and data-flow detail will follow in the protocol spec
> (protocol-spec-first rule), and a few product decisions remain open and are flagged for input.
> Sections marked "open" invite shaping rather than presenting a finished decision.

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
    - 13.1 [Publishing goes into a Click — one, several, or all](#131-publishing-goes-into-a-click--one-several-or-all)
    - 13.2 [The publish gesture: arm the bands, then one flick](#132-the-publish-gesture-arm-the-bands-then-one-flick)
    - 13.3 [Instant landing, and retraction for the whole window](#133-instant-landing-and-retraction-for-the-whole-window)
    - 13.4 [The names, settled](#134-the-names-settled)
14. [What you receive when you subscribe to a Click](#14-what-you-receive-when-you-subscribe-to-a-click)
15. [Browsing the stream: the seen-map](#15-browsing-the-stream-the-seen-map)
    - 15.1 [Where the Stream lives, and getting to it](#151-where-the-stream-lives-and-getting-to-it)
    - 15.2 [A vertical feed, both directions, filtered by pills](#152-a-vertical-feed-both-directions-filtered-by-pills)
    - 15.3 [The seen-map: a left-edge timeline spine and coverage heatmap](#153-the-seen-map-a-left-edge-timeline-spine-and-coverage-heatmap)
16. [Refinements to delivery and withdrawal](#16-refinements-to-delivery-and-withdrawal)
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

**Distribution is off by default — a plain opt-in toggle, fail-closed.** A freshly-recognised child
is **not** shared in anyone's published copies until their guardian turns sharing **on** for that child
in that Click. The control is a plain on/off toggle — "Appear in shared photos" — on the recognised
child's row: the **guardian edits their own child**, and an **admin sees every child's state read-only**
(they can see who is and isn't sharing, but never flip another family's switch). This is the design we
landed on instead of forcing an explicit yes/no the moment a child joins a Click: a default of off is
the honest, fail-closed answer, so a child can never end up in the stream because a question went
unanswered. The guardian opts the child in when they're ready, and can switch it back off at any time
(a withdrawal — see [section 9](#9-what-we-can-and-cannot-undo)).

**Distribution only exists in a streaming Click.** A family Click never streams ([section 8](#8-holding-and-forgetting)),
so there is no distribution dial inside a family — photos taken under the family just land in Apple
Photos. The two-consent question only ever appears in the peer and school Clicks that actually stream.

## 6. The photo rule

When a photo is about to stream into a Click, everyone who is not in that Click's recognition roster is
already blurred (strangers). Among the recognised children who remain clear, there are two groups:

- **Sharing-on children** — their families said yes to distribution.
- **Sharing-off children** — recognised, but their families have not said yes to distribution.

The rule: the photo streams, and any sharing-off child is blurred in the copy other families receive —
exactly as a stranger would be. Only sharing-on children are clear in the published copy. The photo is
not withheld; one family's "no" simply hides their own child in everyone else's copies and takes
nothing away from anyone else's stream.

Two properties hold, and they are what keep this both simple and safe:

- At most two versions of any photo exist: the photographer's own copy (strangers blurred) and the
  published copy (strangers and sharing-off children blurred). Never a different version per recipient —
  that way lies madness.
- This is the direct answer to the obvious worry — "what about a child who must not appear in
  unofficial photos?" That child is blurred in every copy that leaves for other families, while still
  being protected and recognised in the photographer's own copy.

We considered the simpler-sounding alternative — suppress the whole photo if any sharing-off child
appears in it — and rejected it: it punishes the whole group for one family's choice, and it is hard to
explain without sounding like a penalty. Blur-and-deliver is kinder, delivers more, and is easier to
say out loud.

*Which* Click a photo streams into — one, several, or all of its contributing Clicks, chosen deliberately
and never auto-fanned — is covered in [section 13.1](#131-publishing-goes-into-a-click--one-several-or-all).
The Click you publish into need not contain everyone in the photo: anyone who is not a sharing-on member of
that Click is blurred in that copy, exactly as a stranger is.

**Provenance on the published copy.** Every photo myClick develops carries an identity-free provenance
stamp ([ADR-0014](adr/0014-unified-photo-provenance.md)), and the published copy is no exception — but it
is stamped honestly for *that* copy. The provenance "clicks" field on a published copy is **exactly the
single target Click UUID this copy is published to** — not the photographer's full set of contributing
Clicks — and the kept/obscured face counts are recomputed against the published copy's own face set, so a
sharing-off child now counts as obscured. The stamp is written into the JPEG bytes only at **Download**
(when the photo lands in someone's Apple Photos), never onto the relay ciphertext. The photographer's own
Download keeps the existing behaviour (the full contributing set). To a fellow Click member that target
UUID is no new identifier — it is the relay's `click_id`, the group-key handle they already hold. To an
outsider downstream it is a name-free per-Click **correlator**: it can tell two files came from the same
Click, but resolves to no identity without the group key. We state that trade plainly.

## 7. Delivery without ever reading a photo

The mechanics reuse what the Click model already does for face data:

- The photographer's device encrypts the published copy under the Click's group key and uploads the
  ciphertext.
- A guardian's device downloads it and decrypts it with the same group key, which only members
  hold.
- The server stores ciphertext and decides who may download it using two things it is allowed to see:
  are you a guardian with distribution consent in this Click, and do you have an active subscription or
  trial. On yes, it hands over the encrypted blob. On no, it returns only a count of waiting photos. The
  server never holds a key and never sees a photo.

That last point is what makes a paywall possible without a privacy compromise: we gate which
encrypted files we hand out, not whether we can read them. We can't read them either way.

**What counts as the first delivery (the trial trigger).** The trial clock starts on the **first
successful, server-authorized ciphertext handover** — the first fetch that passes the gate and returns a
blob URL, i.e. the first photo the app actually fetches **to show you** in the feed. (Because delivery
lands instantly, that fetch-to-view *is* the trigger.) It is **not** a glance at a list or a waiting
count, and it is **not** the client decrypting or rendering — the blind relay cannot observe those. It is
explicitly the first *delivery* fetch, not a separate "download."

**Bootstrap — "trial never started" is itself a deliverable state.** The gate admits a fetch when you are
a member, your receive-scope matches, **and** any of: an active own subscription, an active
Family-Sharing subscription, an active trial, or a **latent trial** (status `none` with `trial_started_at
IS NULL`). The first fetch through the latent-trial arm — in the **same** SECURITY DEFINER transaction,
under a row lock (idempotent upsert on the account) — stamps `trial_started_at = now()`, sets
`trial_expires_at = now() + 30d`, flips status `none → trial`, and returns the URL. It is state-stamped
and idempotent: a non-null `trial_started_at` never re-bootstraps. After expiry with no subscription, the
account goes `lapsed`, the fetch is denied, and the list returns count-only.

## 8. Holding and forgetting

- **Streaming is off until a Click's admin turns it on, and it is a non-family thing.** A Click does not
  stream at all until its admin flips the master **"Stream this Click"** switch — off by default, and
  enabling it raises a one-time confirm so nobody turns a Click into a stream by accident. The switch
  **cannot be turned on for a family Click**: a family is not a streaming destination — a photo taken
  under a family context simply goes to Apple Photos, never to the relay. Streaming is for the **peer**
  and **school** Clicks. So the whole governance surface in this section — the master switch, the
  retention window, who receives, and the per-child distribution dial — lives only in non-family Clicks.
  (The family Click stays the parent's private My-Photos pool.)
- Photos arrive into a private in-app gallery, encrypted at rest on the guardian's device, held until the
  guardian saves them into Apple Photos or lets them expire.
- On our servers, the encrypted photos live for a time-to-live, then are crypto-shredded — we discard
  the key, not merely delete the file. **Default 30 days, range 7-90 days, set per Click by its admin.**
  The retention window is the one clock that governs both the relay copy and the parents' in-app gallery.
- The two streaming-governance dials — the master switch and the retention window — are **admin-set**:
  their state is visible to every member, but only an admin can change them. Who receives (the receive
  scope) is each member's own dial, and the per-child distribution consent is the guardian's own.
- We remind a parent that photos are waiting, with notifications they can switch off.

This retention posture is a feature, not a concession. A service that forgets on a clock is easier to
trust, easier to defend to a regulator, and truer to what we actually are: a delivery pipe, not a vault.

## 9. What we can and cannot undo

Being plain about this is part of the brand.

- While a photo is still in the in-app gallery, unsaved, it can genuinely be pulled back. If consent is
  withdrawn before a parent saves a photo, it disappears. This gives us something we have never been
  able to offer before: real, retroactive removal for the window before a photo is saved.
- Once a photo is saved into Apple Photos (Downloaded), the long-standing limit returns: revocation is
  forward-only. We cannot reach into someone's camera roll. Stated plainly, as always — "revocation
  applies to future photos, and to anything not yet saved" — and stated **up front**, at the Download
  arm-confirm and on the "what we store" page, not chased after the fact.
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
- **One subscription covers the household via Apple Family Sharing** — up to six (one organiser plus up to
  five others), so both co-parents receive. Entitlement is **per account**: a subscription shared via
  Family Sharing resolves each covered account to active and **outranks** that account's personal trial,
  so "my trial expired, my partner bought" just works (each member runs an independent trial until a
  purchase lands).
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
- Write the two-consent copy — recognition is the join-time consent; distribution is a separate, plain
  opt-in toggle on the child's row, with the honest consequence line for leaving it off. This is
  high-stakes copy and belongs in the brand sprint. Two things this copy must now do, both decided since
  the first draft:
  - **Distribution is off by default — a plain opt-in toggle, not a forced question.** A freshly-recognised
    child sits at not-shared until their guardian turns "Appear in shared photos" on for that child in
    that Click. We do not force a yes/no at the moment a child joins; a default of off is the honest,
    fail-closed answer, so a child can never reach the stream because a question went unanswered. The
    toggle lives on the recognised child's row — the **guardian edits their own child**, an **admin sees
    every child's state read-only** — and the guardian can switch it on or off at any time (off is a
    withdrawal). (This **replaces** the earlier "mandatory to answer at join, no silent default" copy:
    the locked design is a default-off toggle, not a question gating the membership.)
  - **The blast-radius line must be honest about who actually receives.** When distribution is on, the
    child can appear in the stream of *any* subscribing member of that Click — not only the families of
    children photographed alongside them. The number we show at the consent moment is "this Click's
    subscribing members," not "the other parents in the photo." Saying anything narrower would be a
    quiet overstatement of the protection. (See [section 14](#14-what-you-receive-when-you-subscribe-to-a-click)
    for why the receiving audience is wider than the photographed group.)
- Rename today's "Develop" save action to **Download** everywhere in the app — the action that copies a
  photo into your Apple Photos. With no developing/fixed stream state anywhere in the model
  ([section 13.3](#133-instant-landing-and-retraction-for-the-whole-window)), the word "develop" is
  **retired from the product entirely** — it no longer names any action or state. This is a copy-guide
  change: do not call the save action "develop" any more, and introduce **Publish** (put a photo into a
  Click's stream) and **Retract** (pull a published photo back) as the new verbs. The four locked verbs
  are **Publish / Download / Retract / Shred** (the exact button text is tunable in the brand sprint;
  Publish is the model word). On the Light Table the only outbound gesture is **Publish** (the downward
  flick into armed bands); there is no separate Download action on the table — saving to Apple Photos is
  simply the **Apple Photos band** of the same Publish gesture. **Download** is the verb on the receive
  (Stream) side, for saving a received photo into Apple Photos. **Publish** pairs with **Retract**.
- Lock the positioning line — **Responsible Convenience: protect and receive.** It is a true claim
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
  letting it pass unstated. The "MyFamily" receive scope adds **no new** server-visible linkage: it is a
  server-side join over the co-appearance tags already conceded above and the social graph the server
  already sees — one clarifying DPIA sentence, not a new declaration.

## 13. Publishing and saving from the Light Table

The Light Table is the **work surface** where your photos wait after the shutter — the private, encrypted
holding place on your phone, *not* in Apple Photos and *not* in iCloud, where you fix them up, blur what
needs blurring, and make them good. It is **loupe-centric**: not a grid, not a drying line, but a strip
(zoomed-out filmstrip) that opens into **one large photo** — the loupe at fit — which you page **sideways**
through, then **pixel-peek** (the loupe zoomed in) when you want a closer look. You mostly work in the
one-large-photo view, paging through your captures a photo at a time.

The Light Table is where you **deal with** each capture. You deal with a photo by **Publishing** it down
into one or more **bands** — a Click (or several), and/or the **Apple Photos** band, which saves the photo
to Apple Photos — or by **Shredding** it (flick up to delete the local copy). Dragging it down means you have
dealt with it. An **un-published** capture simply sits on the table per the normal pocket leash
([ADR-0006](adr/0006-on-device-encrypted-store-lanes-and-persistence.md)) until you deal with it; it is
**not** on the band flow at all.

**The locked layout.** The surface stacks top-to-bottom so the publish furniture frames the photo without
crowding it. The **Shred lasers** sit hard against the **very top** — flick up and the photo leaves
through them. The **film strip** (your other captures, paged sideways) is **raised** just under the
lasers. The big photo lives in the middle. The **bands dock hard to the bottom**, one per destination,
and they are made **much thinner** than before so several streams stack in the same space — a real
multi-Click photo shows all its Clicks at once without scrolling.

The bands are **open, full-bleed lanes**, not boxed cards. Each lane runs **edge to edge**, corner to
corner, with **no rounded corners, no inset, no gap** — lanes are separated only by a **thin hairline**
and butt straight up against each other, so the rack reads as one continuous, **endless stream** rather
than a row of tiles. Each lane carries, at its **left edge**, an **iPhone-style on/off toggle** — the
explicit arm/disarm control — rendered **monochrome** (white when on, grey when off), **not** the default
iOS green, per the app's single-accent rule. The **Click's name floats on the stream itself** — overlaid
on the lane with a soft **legibility shadow**, in **monochrome** — and the **coverage chip** sits **beside
the name**, reading **"[N <face>]"**: the count of recognised subjects who would stay clear in that
Click's copy, with a small **face glyph** (lifted from the app icon's fingerprint-face mark) printed
*inside* the square brackets, so it literally reads "four and a face." Colour lives **only on the chip**;
the name itself stays monochrome.

Publishing to a Click is **instant**: the moment the upload lands on the relay, the photo is in the
recipients' Stream (your Outbound) — recallable (Retract) for the whole stream retention window. Nothing
"graduates" after a delay. The Light Table publishes through the **live Supabase relay** — a real upload
of real ciphertext over the wire, not an in-memory mock.

Each Click band carries **two distinct layers of motion**, and they mean different things:

- **Ambient: "this stream is live."** An **armed** lane runs a soft, edge-to-edge, **monochrome
  "Matrix-rain"-style horizontal data-flow** — a continuous drift of faint marks across the lane — as its
  live-state indicator: the stream is visibly *flowing*. An **un-armed** lane is **still**. This is the
  arming state made ambient and glanceable; it carries no per-photo meaning.
- **Per-photo: "this photo is uploading."** When you flick a photo down, the per-photo **upload glyph**
  rides **on top of** the ambient flow — the real-upload-progress render described next (the glyph drifts
  across the lane and a progress ring round the photo-square fills, both keyed to bytes on the wire). The
  two never collide in meaning: the ambient rain says the lane is *armed and live*; the glyph says *this
  particular photo is on the wire right now*.

Beneath the ambient flow, each Click band is an **upload-activity lane**. Publishing a photo drops its
glyph into the head of that lane and the glyph **drifts across the band toward the edge as the upload
runs** — its horizontal position is **real upload progress** (actual bytes on the wire), not a timer and
not a clock on your captures. A
**progress ring** around the photo-square fills with the same value. The glyph only **departs the channel
when the server acknowledges success** (the WhatsApp two-ticks) — *not* when the ring hits 100%; the ring
closes fully as the glyph exits. A failed upload **fails loud**: the glyph stops dead, the ring freezes,
and an explicit error shows — it never slides off the edge as though it were delivered. The band is purely
an **upload-activity** render: once a photo is on the relay, its on-stream retention and lifecycle are
shown in the **Stream's Outbound feed**, not on the band. (This **replaces** the earlier reading of the
drift as a ~24h retention countdown / "flowing river" of recently-published photos: the drift now means
upload progress, and retention lives in the Outbound feed.)

A photo has these fates, and they are independent — every combination is natural:

- **Publish** — put a copy into a Click's stream (the photo's people who are members of that Click and
  sharing-on stay clear; everyone else is blurred). Publishing is instant and recallable. **A
  successfully-published photo leaves the Light Table** — the armed flick drains it off the table and into
  the stream (the choreography is in [section 13.2](#132-the-publish-gesture-arm-the-bands-then-one-flick)).
  The *visual* removal happens when the drain completes; the *irreversible* crypto-shred of the on-device
  original still waits for confirmed delivery to **all** armed destinations, and a publish **failure restores
  the photo to the strip** — an undelivered photo is never lost. (This **reverses** the earlier reading that
  publishing leaves the photo on the table; on the locked model, publish *consumes* the photo.)
- **Apple Photos** (a band, not a separate verb) — flick into this band and the photo is saved into your
  own Apple Photos. The lane is labelled **"Apple Photos"** on a single line (the old "save to Photos"
  subtitle is dropped). This is the moment a photo can reach iCloud, so it is guarded hardest on your
  private side: a bulk "save everything" gets the loud "are you sure". On the table this *is* what
  "download" means — there is no separate Download action here. (**Download** is the verb on the receive
  side; see [section 13.4](#134-the-names-settled).)
- **Shred** — destroy the **on-device** copy (flick up). Shred deletes only your local copy; it does
  **not** recall photos you have published — those you recall with **Retract**. Shredding your last local
  copy never orphans your publishes: you can still Retract them from the Stream's Outbound side. The table
  shows whether a photo still has live publishes (read from your Outbound Stream — no new signal).

And once a photo is on a stream, a deliberate action governs it: **Retract** — pull it back off the stream
([section 13.3](#133-instant-landing-and-retraction-for-the-whole-window)).

### 13.1 Publishing goes into a Click — one, several, or all

A photo is **not** broadcast to every Click it could touch. You Publish it into a Click you *choose* — a
single, bounded audience. A captured photo carries the set of **contributing Clicks** that gave it its
recognition context (the same opaque Click ids the provenance stamp records — [ADR-0014](adr/0014-unified-photo-provenance.md)),
and those are the Clicks the app offers as Publish targets. Usually that is exactly one. When several
contributed, you may Publish into one, some, or all of them — each is its own copy on its own Click's
stream, sealed under that Click's key, and each carries the provenance stamp naming **only its own**
target Click ([section 6](#6-the-photo-rule)).

The Click you Publish into **need not contain everyone in the photo.** Anyone in it who is not a sharing-on
member of *that* Click is simply blurred in that copy — exactly as a stranger is (the photo rule,
[section 6](#6-the-photo-rule)). So there is no "do these people share a common Click?" puzzle to solve:
publish into the Click you mean, and whoever is not in it is blurred. To get the same photo to a *second*
Click is a second Publish, with that Click's people clear and everyone else blurred.

We deliberately rejected **auto-routing** — pushing a photo into every Click where its subjects appear.
It explodes the blast radius silently, defeats the per-Click consent and the per-Click confirmation, and
contradicts the "be sure when you publish" posture. Publishing is always a deliberate choice of audience.

### 13.2 The publish gesture: arm the bands, then one flick

The mistake to avoid is tying *which Clicks* to the *gesture*. They are split — and the destinations do
**not** live on the photo as chips or pull-tabs. They are **open, full-bleed lanes** (streams) running
along the bottom of the table edge to edge, one lane per destination, separated only by thin hairlines
with no gaps — the rack reads as one continuous, endless stream rather than a row of boxed cards:

- **The bands are the destinations.** Each band is one of the photo's **contributing Clicks** (the
  recognition-context Clicks recorded in the provenance stamp — [ADR-0014](adr/0014-unified-photo-provenance.md)),
  plus an **Apple Photos** band (flick a photo there and it saves to Apple Photos). The Click's name
  floats on the lane (monochrome, with a legibility shadow), with the coverage chip beside it.
- **The bands are contextual.** Only *this* photo's valid destinations are active — its contributing
  Clicks. You physically cannot publish to a Click the photo has no recognition context for; there is no
  band for it. This is what enforces "publish only into a contributing Click, never auto-fan, one blob per
  Click" at the level of the gesture itself.
- **Zero contributing Clicks** (a solo / Normal-Mode shot, or one where every recognised subject is
  sharing-off) → the band rack shows **only** the Apple Photos lane plus an inert, non-arming **"No Click to
  publish into"** placeholder (reduced-weight, dashed, no colour; it has no toggle to flip). Such a
  photo is un-publishable to a Click by construction — a bare flick does nothing (fail-closed). You can
  still save it to Apple Photos.
- **Arming lives on the bands, not the photo, and there is NO auto-pre-arm.** Nothing is lit until *you*
  decide. Each lane carries a **left-aligned iPhone-style on/off toggle** as its explicit arm/disarm
  control (this **replaces** the earlier tap-the-band / arm-dot model): flip the toggle on to arm the lane,
  off to disarm. The toggle is **monochrome** — white on, grey off, **not** iOS green. An armed lane then
  shows the ambient monochrome "Matrix-rain" flow ([section 13](#13-publishing-and-saving-from-the-light-table))
  so its live state is glanceable. **Publishing** is one **downward flick** of the large photo that
  dispatches it to *every* armed band at once.
- **Arming is sticky across photos.** Humans publish in batches — a run of shots into the same Click. So
  once you toggle a Click on, it **stays armed** as you page sideways through your captures; you do not
  re-arm per photo. Disarming is sticky the same way: toggle a Click off and it stays off until you
  manually flip it back on (then it sticks again). A sticky-armed Click is only a live **target** for a
  photo where it is
  **actually a contributing Click** — paging to a photo that Click did not contribute to simply has no band
  for it, so the sticky arm cannot leak a publish into a Click the photo has no recognition context for.

This **replaces** the earlier per-photo "pre-arm the strictly-highest-coverage Click, never carry across"
model: there is no highest-coverage pre-arm at all now, and the armed set deliberately *does* carry across
(sticky), because that is how people actually publish a batch.

The bands also surface their own **upload activity**: a band you have just published into shows its
in-flight glyph drifting across it under the live upload-progress render ([section 13](#13-publishing-and-saving-from-the-light-table)).

This rides the gestures the Light Table already has: **up = Shred** (destroy the on-device copy); **a
downward flick = Publish** (dispatch to every armed band); **sideways = page through your captures**;
**tap-in = the loupe** (fix the photo, look closer).

**The armed flick: drain, teleport, reconstitute (locked choreography).** An **armed** downward flick has
**no bounce**. It does **not** spring back — it flows straight into the publish. (The spring-back is for a
**rejected** flick only; see "A no-op flick fails loud" below.) On an armed flick the photo "teleports"
into the stream:

- **Gravity-fed drain, in the held slot, transparent.** The photo **drains out its own bottom**: its
  **bottom edge stays pinned** at its strip slot while the **top edge descends into it**, the image pouring
  downward out the bottom — a **gravity-fed drain**, *not* a bottom-up dissolve. It drains **in place** in
  its strip slot (anchored to the slot's live rect) over a **transparent** background, so the dissolve
  **reveals what is behind** rather than painting over it.
- **Matrix-rain channel into the armed lanes.** The draining image feeds a **vertical** monochrome
  Matrix-rain channel that pours from that fixed bottom edge **down into each armed lane** — distinct from
  the lane's ambient *horizontal* "this stream is live" flow.
- **Reconstitution in every armed lane.** The file **reconstitutes bottom-up at the true centre of every
  armed lane simultaneously** (one glyph per lane — there is no clone), then picks up the live upload phase:
  **sealing-chase → border-fill on real bytes → chase-awaiting-ack → depart** on the success ACK, or
  **fail loud** in place ([section 13](#13-publishing-and-saving-from-the-light-table)).
- **The strip heals only after the drain.** During the drain the photo's strip slot is **held open** and
  the strip stays **centred** — it does **not** reflow mid-drain. Only when the drain **completes** is the
  frame removed (via the table's proven, centring-safe cut/keep swap), and **then** the strip heals:
  neighbours slide in and the next photo re-centres. So the photo's *visual* departure is at **drain-end**;
  the *irreversible* shred of the on-device original still waits for confirmed delivery to **all** armed
  destinations, and a publish **failure restores the photo to the strip** (never lose an undelivered photo).

Each band carries its **coverage** in the leading-edge chip. Coverage of a Click C, for *this* photo, is
the count of the photo's recognised subjects who are **sharing-on** in C (approved distribution consent,
`OptIn.distribute = true`) — the faces that would stay **clear** in C's published copy. It is computed
per-photo on-device; the relay is never consulted. A child whose distribution is **off — the default**
counts as **not** sharing-on (fail-closed); only an explicit `OptIn.distribute = true` adds a subject to
the coverage count. The chip reads **"[N <face>]"** — that count, with the app-icon face glyph inside the
brackets.

**The bands speak with functional colour** (the one explicitly-approved use of colour on this surface — a
working signal, not decoration). The colour rides on the **coverage chip**, not the lane fill or the name
(the name stays monochrome); the lane's own signal is its **position** in the rack:

- **Green = a candidate.** A band that has faces (coverage ≥ 1) but is **not yet armed** floats **up**, to
  sit directly **below the armed bands** — these are the streams this photo would naturally go to, offered
  for a toggle. Green says "there are people here for you; arm me?"
- **Red = armed but empty for this photo.** A **sticky-armed** Click where *this* photo has **zero**
  recognised faces for that Click reads **red** on its chip. Red is **advisory only — it still publishes.**
  A scenery shot with no kids in it can legitimately go into the Click (the photo rule blurs nobody who is
  not there); red is just an honest heads-up that you are about to publish a photo with none of that
  Click's people clearly in it, not a block. The flick fires.
- An armed band that **does** have faces for this photo reads as the plain armed state (neither the green
  candidate nor the red advisory) — its lane shows the ambient monochrome "Matrix-rain" flow.

So as you page through a batch, the armed bands stay put at the bottom (sticky), the green candidates rise
just beneath them as each photo's coverage changes, and a sticky-armed Click that this particular frame
left empty flips red to tell you so — without ever stopping the publish.

**The Apple Photos band is off by default** (tunable). A bare flick publishes to whatever Clicks are armed
and does **not** also save a personal copy; toggle the Apple Photos lane on when you want one. Every
combination is one flick: a Click only, Apple Photos only (keep, don't publish), both, or several Clicks
plus Apple Photos.

Two safety rails sit on the easy gesture. The **first time you Publish into a given Click**, a one-time
confirm shows that Click's blast-radius number ("this goes to the N subscribing members of <Click>");
after that, publishing into it is the silent flick, with the band always visibly labelled as that Click's
stream so you never forget it is communal. An **"all"** dispatch shows the *combined* reach before it
commits.

**A no-op flick fails loud — never a silent no-op.** The **spring-back / bounce belongs to the rejected
flick only** — an armed flick never bounces (it drains; see above). Because there is no auto-pre-arm, a
fresh photo can start with nothing armed; flick down then (nothing armed, or a zero-Click photo with no
lane to toggle on) and the photo **springs back** with a short bounce, a single rejection haptic, and a
one-line caption — **"Pick a stream to publish to."** Any green candidate bands pulse once to point at the
fix. (This is the arm-something-first prompt, not the old top-coverage tie — there is no tie any more,
because nothing is pre-armed.)

**Zoom hides the streams.** Zoom is the **editing** posture, not a publish surface. From the **first zoom
step onward** — level-1, the double-tap — the whole **streams UI is hidden**: the bands, the coverage
chips, the green/red signals all drop away, and a drag **pans the image** so you cannot accidentally fling
a photo away while inspecting a detail. Flick-to-publish and flick-to-shred are therefore unavailable while
zoomed; to publish, zoom back out to fit (where the bands reappear) and flick, or use the **Action
toolbar** (the FloatingToolPill — the per-photo tool surface that registers its tools per zoom level:
table, loupe-at-fit, loupe-zoomed).

**If nobody does anything**, a published photo stays on the stream for the Click's full retention window
and then deletes itself — crypto-shredded (the key thrown away, not merely the file), so it vanishes from
the stream and from the gallery of anyone who saw it but never Downloaded it. Nobody has to clean up.
Copies someone Downloaded before the window closed survive, forward-only.

### 13.3 Instant landing, and retraction for the whole window

There is **no developing-then-fixed two-step and no cool-off.** The moment you Publish, the photo is live
and a recipient can Download it. We considered a darkroom "developing" grace state, and a stronger
variant that *defers delivery to the end of the retention window*, and rejected both ([section 18](#18-open-decisions),
ADR-0016 §3): the deferred model would have inverted the whole "see your child's day as it happens"
promise, and the screenshot reality makes a "guaranteed total recall" leaky anyway. What we keep instead
is simpler and just as honest:

- A published photo lands immediately, the instant the upload's success ACK arrives, and can be Downloaded
  immediately.
- **Pulling a photo back comes in two forms** — and the line between them is the **upload's success ACK**,
  not a fixed time:
  - **Catch it on the wire — CANCEL the in-flight upload.** While a published glyph is still **drifting on
    its band** the upload is **still running and the server does not yet have the photo** (departure is
    gated on the success ACK). Grab the glyph and drag it back onto the Light Table and you **cancel the
    in-flight upload** — the request is aborted before the relay ever commits a blob, so there is nothing on
    the server to recall. It is the literal, tactile inverse of the publish flick, and the cleanest possible
    undo: the photo simply never arrived.
  - **Pull it back later — the durable Outbound Retract.** Once the glyph has **departed the channel on the
    server's ACK**, the photo is genuinely on the Stream until retention ends, and the durable recall for the
    rest of that window lives on the **Stream's Outbound side** (the Action-toolbar Retract — [section 15.2](#152-a-vertical-feed-both-directions-filtered-by-pills)).
    The band catch is "cancel it before it lands"; the Outbound Retract is "pull it back after it landed."
  - The **durable Retract** stops serving the photo and crypto-shreds it, so it is pulled back from every
    recipient who has **not** yet Downloaded it. Because retracting only ever *removes* access, it is the
    **safe** direction — so it does **not** need the heavy two-tap arm-confirm that Download needs on the
    receive side. A deliberate grab of the small glyph (band) or the Outbound Retract is enough; the only
    requirement is that the band grab stay clearly distinct from the dispatch flick, so neither is ever
    mistaken for the other.
- **Shred is distinct from Retract.** Shred deletes only your **local** pocket copy; it does **not** recall
  copies you have published. To recall a published copy you Retract it. Shredding your last local copy
  never orphans your publishes — you can still Retract them from the Stream's Outbound side, and the table
  reads your Outbound to show whether a photo still has live publishes.
- A copy someone **already Downloaded** is in their Apple Photos and out of our reach — forward-only, the
  same honest limit we state everywhere. The window simply gives a long, real chance to change your mind
  before that happens.

An accidental publish is therefore fully recoverable: catch the glyph while it is still drifting and the
upload is **cancelled before it ever reaches the server** (nobody could have it), or, once it has departed
on the server's ACK, Retract it from the Stream's Outbound side — and unless someone was very fast to
Download, nobody keeps it.

### 13.4 The names, settled

The four action names are settled — **Publish / Download / Retract / Shred** (exact button words are
final-tunable in the brand sprint; the model is fixed):

- **Publish** puts a copy into a Click's stream (the downward flick into a Click's armed band). On the
  Light Table this is the **only** outbound gesture. **Publish** pairs with **Retract**.
- **Download** saves into Apple Photos. On the Light Table there is **no separate Download action** —
  saving to Apple Photos is simply the **Apple Photos band** of the same Publish gesture. **Download** is the
  verb on the **receive (Stream) side**, for saving a *received* photo into Apple Photos. This **renames**
  today's "Develop"-to-Photos action — we do **not** call the save action "develop" any more, and with no
  developing state anywhere in the model, **"develop" is retired from the product entirely**, naming no
  action and no state.
- **Retract** pulls a *published* photo (already on the server) back off the stream — the durable
  Outbound-side recall. Catching a glyph that is still **uploading** is the distinct **cancel-the-upload**
  act (the photo never reached the server), not a Retract.
- **Shred** deletes the **on-device** copy (flick up); it does not recall published copies.

The band on the Light Table is an **upload-activity** render, **not** a clock on your captures and **not** a
retention countdown. A glyph crosses the band as the **upload progresses** (real bytes on the wire) and
**departs only on the server's success ACK**; a failed upload **fails loud** in place and never slides off
as if delivered. Once a photo is on the relay, its on-stream **retention and lifecycle live in the Stream's
Outbound feed**, not on the band. An **un-published** capture is **not** on a band at all — it sits on the
table per its own pocket leash ([ADR-0006](adr/0006-on-device-encrypted-store-lanes-and-persistence.md))
until you deal with it. Only **Shred** removes a local copy early; only what you publish additionally lives
on the relay's separate, shorter clock (the stream retention window, surfaced in Outbound).

## 14. What you receive when you subscribe to a Click

What a subscription buys is the right to *receive* — not the right to "receive my own child." This
matters, and it widens the paying audience in a good way. A grandparent, an aunt, a coach who is a
member of the Click can subscribe and receive, whether or not any child in the roster is theirs.
Receiving is decoupled from enrolment.

Inside each Click you choose a scope on your member card. The three options carry neutral labels —
**Off / MyFamily / Everything** — and **MyFamily is the default**. You set **your own** scope; an admin
sees every member's scope read-only but never sets it for you:

- **Off** — you receive nothing from this Click, and there is no waiting-count pill for it (a Click set to
  Off contributes nothing and shows 0).
- **MyFamily** (the default) — you receive only photos one of your own opted-in children appears in. This
  is the default for everyone, and it is the meaningful setting for a parent who has children in the
  Click. "MyFamily" routing adds **no new** server-visible linkage — it is a server-side join over the
  co-appearance tags already conceded ([section 12](#12-legal-and-dpia-notes)) and the social graph the
  server already sees.
- **Everything** — you receive every photo in the Click (subject to the rule below).

The **waiting count** a non-entitled member sees is the honest "photos that would reach you" number — it
is computed **after** your receive-scope and the sharing-off blur are applied, never the Click's gross
total. A scope of Off shows 0 and no pill.

The scope choices that make sense depend on the Click:

- If you have no children opted in to the Click, "MyFamily" would be empty, so only "Everything" is
  meaningful.
- If you have children opted in, "MyFamily" is the default, and "Everything" is available depending on
  the Click's shape.

"Everything" is gated by the Click's shape, reusing the distinction the model already draws between
symmetric and asymmetric Clicks (and recall a **family** Click never streams at all, so it is never one
of these — the streaming Clicks are always peer or school):

- In a **symmetric** Click — a friend group, a class parent group, where everyone is a peer —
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

**Scope is a property of your subscription to the Click, not of the browser.** Off / MyFamily /
Everything is set on your member card where you manage that Click — durable state that decides what even
*enters* your stream. It is deliberately separate from the transient filter pills you use while browsing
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
Stream returns to the camera).

The Stream is a **vertical scrolling feed**, and that vertical axis is what makes the edge handle safe:
because scrolling the feed is a **vertical** gesture, **horizontal** drag is free to mean "cross to the
other room." The earlier worry about an edge handle colliding with a full-swipe is resolved — the two
gestures run on different axes. (On the Light Table, paging the day is also horizontal; the Stream's feed
is the vertical one.)

### 15.2 A vertical feed, both directions, filtered by pills

The Stream is a **vertical scrolling feed of the actual photos** — not a grid of small thumbnails by
default — laid out like a news feed: **newest at the top, scroll down to go back in time.** You see real
photos at a real size, one moment at a time, with light day/time dividers between them.

It is **one merged feed** — every photo from every Click you subscribe to, interleaved in the order
things actually happened, not split Click-by-Click. A row of **filter pills, one per subscribed Click**,
lets you show or hide each Click's photos; this is a **pure display filter** — it changes only what you
are looking at, never what you receive (that is the subscription's job —
[section 14](#14-what-you-receive-when-you-subscribe-to-a-click)). The pill set is exactly the Clicks you
are subscribed to. A photo published into several Clicks appears **once** and stays visible while any of
its Clicks' pills is on. With many Clicks the row overflows into a "+N" affordance.

The Stream holds **both directions** — the photos you have **published** (outbound) and the photos
others published that you **receive** (inbound) — and a top-level **Outbound | Inbound** toggle switches
between them (the per-Click pills filter *within* whichever side you are viewing). Your own published
photos appear **once, under Outbound** — you are the publisher, so they are never echoed back to you as
incoming. This makes the per-photo actions fall out cleanly (see below): an **outbound** photo offers
**Retract** (and Download); an **inbound** photo offers **Download** only. Opening the Stream cold or from
the camera's edge handle lands on **Inbound**, the receiving view (the default landing side is tunable).

**New arrivals never move the ground under you.** A new photo adds a fresh row and a fresh bright band at
the **top** of the feed, but the **viewport never moves** — insertion is anchor-preserving at every zoom
level. You scroll up to the new arrivals when you choose; they never push your place down.

**Per-photo actions are the Action toolbar, on screen.** Acting on a photo is done through the same
**FloatingToolPill** the camera and Light Table use — free-floating, draggable by its grip, clamped
on-screen, registering its tools per zoom level and acting on the selected photo. It is
shown **on screen with its tools visible** — explicitly **not** a tucked-away dots/ellipsis menu and
**not** a bespoke tap-in sheet. A **single tap selects** a photo — binding the pill to it **without
opening it**; the loupe is a separate press / pinch-in. Its tools here are **Download** (a two-tap
arm-confirm, because Download crosses the iCloud-leak boundary) and, on outbound photos only, **Retract**
(also a two-tap arm-confirm; Retract is outbound-only — you can only pull back your own publishes). A
**long-press** enters **multi-select**, and a **bulk Download** fires the **same loud confirm** as the
Light Table's "save everything" — the receive side must never be a softer path to the iCloud-leak
boundary. There is **no bulk Retract**.

**One pill, no bars.** The Stream consolidates **all** of its chrome into that single FloatingToolPill —
there is **no top app bar and no bottom bar.** Everything that today sits in a fixed top bar joins the
per-photo actions inside the pill: the **Outbound | Inbound** direction toggle, the **per-Click filter
pills**, and the **zoom-level** control (Feed / 5-min / 30-min / Day). After this the Stream surface is
just three things — the **vertical photo feed**, the **left-edge timeline spine**, and the **one floating
pill.** We do this for three reasons: a **single control language** across camera, Light Table, and Stream,
so you learn the pill once and it works everywhere; **more photo on screen** with no bars eating the top and
bottom; and because it applies the app-wide **"no app bars, one floating toolbar"** principle — the same
principle that produced the viewfinder's merged pill — to the Stream as well. The one **open build-time
detail** is how the variable-length per-Click filter-pill row is presented *inside* the pill — it can
overflow to a **"+N"** affordance — but that is an in-pill layout question; the **placement is locked**.

**A Downloaded photo is marked** in the stream with a durable, **local** "Downloaded" glyph — on-device
only, never a server signal and never a receipt to the publisher.

### 15.3 The seen-map: a left-edge timeline spine and coverage heatmap

To make a stream completable, the app shows a quiet, private picture of what you have actually looked at —
not by filling a region, but by projecting each photo's own read-state onto a time axis.

- **A left-edge vertical timeline spine.** Running down the left edge of the feed — matching the feed's
  own vertical scroll axis — is a time spine: **newest at the top, older toward the bottom**, with
  time and day markers and a **draggable scrubber** you grab to jump across hours and days. Alongside it,
  on the **Inbound** side, runs a **coverage heatmap**: **bright/hot = not-yet-seen, dim/cool = seen** — a
  *monochrome* heat read as brightness, never colour (the app's look is one accent on a neutral ground).
  As you scroll photos into view they are marked seen and the spine **cools in behind you**; fresh
  arrivals add **bright bands at the top**. You scrub to the bright stretches; when the whole spine has
  cooled, you are caught up. (The **Outbound** spine measures something different — see below.)
- **What "seen" means.** A photo is marked seen when it is **at least 50% inside the viewport for a
  continuous dwell** (about 400 ms) — not on any single pixel entering the screen, and not only on a
  scroll-stop. Opening the **single-photo loupe** counts as seen **immediately**. "Seen" is per-photo and
  travels with the photo across every zoom level. (The 50% and 400 ms are tunable dials — [section 18](#18-open-decisions).)
- **A per-photo read flag — and the seen-map is a projection of it, never a region fill.** This is the
  load-bearing principle. "Read" is a property of the **photo**, not of a place on the bar. The flag is
  **per-photo, per-recipient, durable, and local** to the recipient. When photos move — a new arrival
  appears at the top, a pinch re-buckets them, a filter pill hides some — each photo's read-state
  **travels with it**, and the spine is **recomputed** from each photo's current position plus its own
  flag. We never paint a positional "fill" that a moved photo would leave stranded.
- **The read flag carries across a corrected re-publish.** When a guardian tightens distribution and a
  photo is silently re-published as a corrected version ([section 16](#16-refinements-to-delivery-and-withdrawal)),
  the corrected version is **the same photo** to the recipient — so its "seen" state **must** carry across.
  A privacy-tightening correction must never re-open a cleared gap or nudge the recipient back at the
  child. We carry it **without any new server-visible field**: the predecessor's identity rides **inside**
  the group-key-sealed payload (there is no public "lineage" column on the relay blob), so the on-device
  read store resolves "seen" across versions locally and the corrected version drops **silently into the
  same feed slot**, not as a fresh bright band.
- **The Outbound spine measures time-to-expiry, not seen.** Everything you published is trivially "seen"
  by you, so on the **Outbound** side the same monochrome scrubber is redefined: **bright = soonest to its
  relay TTL**, dim = furthest out. The label is honest — "soonest to expire" — so you can find what is
  about to drop off the stream.
- **Stable position.** New photos never shove your place in the scroll. They arrive as fresh bright bands
  at the top of the spine for you to scroll up to when you choose, so you are never disoriented by the
  ground moving under you (anchor-preserving insertion — [section 15.2](#152-a-vertical-feed-both-directions-filtered-by-pills)).

**Pinch to zoom out — the time-bucket aggregation ladder.** A pinch changes the zoom *level*, and zooming
out **aggregates by time bucket**, the bucket widening with depth — a multi-step ladder, not a single
jump to a grid:

- **Default feed** — big photos, roughly a moment at a time, light day/time dividers.
- **~5-minute "moments"** — photos from the same short window sit side by side, **earliest-left to
  latest-right**, with a **"+N"** overflow; each cluster is labelled with its time-range and count.
- **~30-minute "sessions"** — smaller thumbnails, more per row.
- **By-day** — tiny thumbnails, a day at a glance.

(The bucket sizes — 5 minutes, 30 minutes, a day — are tunable dials, not hard-locked; see
[section 18](#18-open-decisions).) **Zooming in past the feed** goes the other way: tap a feed photo to
open a **single-photo loupe** and inspect it before you Download — parity with the Light Table's loupe.
As the thumbnails shrink down the ladder, the **left spine takes over navigation**: it carries the time
labels per cluster and you scrub it to jump across days, so the smaller the photos get, the more the
timeline does the steering.

Two rules are load-bearing and non-negotiable:

- **The read flag never leaves your device, and is never a read-receipt.** It is per-recipient and local;
  it is never sent to the server, and it is never turned into "Carl viewed your photo" for anyone else.
  The heatmap is a **private local projection** of your own flags, nothing more. That kind of
  read-receipt is precisely the surveillance pattern this product defines itself against, and we do not
  build it. (In the data model this is on-device-only review metadata — it never enters the cryptographic
  protocol or the server at all.)
- **We gamify closure, never engagement.** The reward is the calm of "you are all caught up" — the
  feeling of an empty inbox or closing a ring once. There are no streaks, no daily nudges, no points for
  coming back. Streaks and daily targets would rebuild the very FOMO machine we are rejecting. The only
  thing the spine ever pushes you toward is *finishing*, not *returning*.

The spine also does a concrete job: it helps you grab the keepers before they expire. Scrub to the bright
(unseen) stretches and Download the ones you want before the window closes. A bright stretch whose photos
are about to expire can earn one gentle, honest nudge — "you have not looked at these and they go soon" —
a reminder to finish, not a hook to keep you scrolling.

**"Caught up" is honest about what is hidden.** Caught-up is computed over the photos **currently
visible** — the active side (Outbound or Inbound) intersected with the Clicks whose pills are **on**. If
you are caught up in that view while unseen photos still wait under an **off** pill or on the other side,
we say so plainly: **"All caught up here — N more under hidden Clicks."** No streak, no nudge to return —
just an honest count.

**Recall while you are looking.** If a publisher **Retracts** a photo (or a guardian withdraws a child)
while you have it open, your next fetch fails closed and the open photo **blanks** to a neutral "this
photo was pulled back" placeholder — fail-loud, never a silent stale clear copy — and the feed row
collapses. Recall **discovery is pull-only**: your client learns of it on its next re-fetch, when the
relay denies the blob; we never send a targeted "it was pulled" push. The honest limit, stated plainly:
**Retract reaches every copy still on the stream within seconds; it cannot reach a copy you already
Downloaded, nor un-see bytes already on a screen** — the universal screenshot limit.

**No notification chases a prior downloader.** If a child's distribution is withdrawn *after* someone has
already Downloaded a photo, we send that downloader **no** notification. Tracking who-downloaded-what to
notify them would require a server-visible download ledger we refuse to build, and it would be a guilt-trip
with no remedy. We state the forward-only limit **up front** — at the Download arm-confirm and on the
"what we store" page — rather than chasing it after the fact.

**Gesture grammar on the Stream:** **vertical drag = scroll the feed**; **pinch = zoom level** (out
through the bucket ladder, in to the single-photo loupe); **horizontal = cross to the camera** (the edge
handle). Per-photo actions are the Action toolbar described in [section 15.2](#152-a-vertical-feed-both-directions-filtered-by-pills).

## 16. Refinements to delivery and withdrawal

A small cluster of consent and delivery decisions were settled this session. They are technical, and the
normative detail lives in PROTOCOL.md and the data model — but each has a plain consequence worth stating
here, because each protects a promise the feature makes.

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
- **Turning distribution back on is forward-only — it does not reach back to un-blur in-flight copies.**
  Switching a child's distribution from off to on is a **pure consent-state write**. It does **not** reach
  into copies already on the stream to un-blur them: the relay is blind and holds no clear pixels, and the
  clear pixels live only briefly on the photographer's device — depending on reaching back would be a
  forbidden silent conditional. **Future** Publishes simply build that child clear (the existing lazy
  build at Publish already reads current consent state, so there is no new flow and no new RPC). If the
  photographer still has the photo on their Light Table, they may simply Publish it again — that is the
  normal path, not a special one, and we do not auto-prompt for it.

## 17. Decisions locked

| Topic | Decision |
| --- | --- |
| Brand | Free for consent and protection; paid for streaming. "Free for parents" repositioned to "free to enrol and protect." |
| Pricing shape | One small monthly subscription per parent + a discounted annual option, unlimited photos within the retention window. No credits, no per-photo metering, no deliberately-degraded low-res teasers. |
| Price anchor | "Music-subscription" tier (working anchor R35-R49/month), positioned against the WhatsApp scroll, not against iCloud storage. ZAR primary; Apple tiers map to other markets. The exact number is set with Cat at launch (see [section 18](#18-open-decisions)). |
| Household | One subscription covers the household via Apple Family Sharing — **up to six** (one organiser plus up to five others). Entitlement is **per account**: a Family-Shared subscription resolves each covered account to active and **outranks** that account's personal trial. |
| Free trial | A 30-day window whose clock starts on **first delivery** — the first server-authorized ciphertext handover (the first photo the app fetches to *show* the parent), **not** a list/count glance and **not** client decrypt/render, **not** sign-up, **not** purchase. One trial per account (not per Click). **Bootstrap:** "trial never started" is a deliverable state — the gate admits a latent trial (status `none`, `trial_started_at IS NULL`) and the first such fetch, in the same row-locked SECURITY DEFINER transaction, stamps `trial_started_at`/`trial_expires_at` and flips `none → trial`; idempotent (a non-null `trial_started_at` never re-bootstraps). After expiry with no sub: `lapsed`, fetch denied, list returns count-only. App-managed entitlement, deliberately *not* StoreKit's built-in intro trial. |
| Two consents | Recognition and distribution are separate. Distribution is per child, per Click, parent-controlled, and **off by default — a plain opt-in toggle ("Appear in shared photos") on the child's row, fail-closed**. A freshly-recognised child sits at not-shared until the guardian turns it on; we do **not** force a yes/no at join. The **guardian edits their own child**; an **admin sees every child's state read-only**. (Replaces the earlier "mandatory to answer at join, no silent default" model.) |
| Streaming switch / non-family | Streaming is a **non-family** feature, **off by default**. A Click's **admin** turns it on with the master **"Stream this Click"** switch (a one-time confirm on enable); the switch **cannot be enabled for a family Click** — a family never streams, its photos just go to Apple Photos (the My Photos band). The whole streaming-governance surface (master switch, retention, receive scope, distribution) lives only in **peer** and **school** Clicks. The master switch and the retention window are **admin-set, member-visible** (`set_streaming_enabled` / `set_stream_ttl_days`, both `is_admin`-gated). |
| Photo rule | Blur sharing-off children in the published copy and deliver; never withhold the whole photo; never a per-recipient version. |
| Delivery | End-to-end encrypted relay; the server gates download by entitlement and never decrypts. |
| Receive model | Receiving is decoupled from enrolment — any member with the sub or trial may receive. Per-Click scope on the member card, neutral labels **Off / MyFamily / Everything**, **default MyFamily** (`receive_scope = 'mine'` — your family's photos; `all` = everything). Each member edits **their own** scope; an admin sees all members' scope read-only. "Everything" is gated by Click shape — any member in a symmetric Click; staff/admins only in an asymmetric (school) Click. Every sharing-off child stays blurred even in the "Everything" view. The money is one global subscription; scope is a free setting on top. |
| Retention / TTL | One window governs both the relay and the parents' in-app gallery. **Default 30 days, range 7-90 days, admin-set per Click** (`set_stream_ttl_days`); crypto-shred at the window; opt-out reminders. The photographer's own Light Table copy is *not* governed by this window (separate, longer local pocket leash, ADR-0006). |
| Light Table publish model | The Light Table is **loupe-centric** — a strip that opens into one large photo you page **sideways** through, then pixel-peek — and is where you **deal with** each capture: **Publish** it down into one or more bands, or **Shred** it. Publishing to a Click is **instant** (in the recipients' Stream the moment the upload's success ACK lands, recallable for the retention window) — nothing "graduates." **Locked layout**: **Shred lasers hard against the very top**, **film strip raised** beneath them, big photo in the middle, **bands docked hard to the bottom** and made **much thinner** so several streams stack at once. The bands are **open, full-bleed lanes** (not boxed cards) — edge to edge, separated only by **thin hairlines** with **no gaps**, so the rack reads as one continuous, endless stream. Each lane carries a **left-aligned iPhone-style on/off toggle** as its arm/disarm control (**monochrome** — white on, grey off, **not** iOS green), the **Click's name floating on the stream** (monochrome, legibility shadow), and a leading **coverage chip** reading **"[N <face>]"** — the sharing-on count with the **app-icon fingerprint-face glyph inside the brackets** ("4 and a face"); **colour lives only on the chip**, not the lane or the name. An **armed** lane runs an ambient, edge-to-edge, **monochrome "Matrix-rain"-style horizontal data-flow** (the stream is visibly *flowing*); an un-armed lane is **still** — this ambient "this stream is live" layer is **distinct** from the per-photo upload glyph (real upload progress — the glyph drifts across the lane and a progress ring fills) that rides on top when a photo is flicked. Destinations are horizontal **bands** — each band a **contributing Click**, plus an **Apple Photos** band (single-line label "Apple Photos"; flick = save to Apple Photos; there is **no separate Download verb on the table**). Bands are **contextual** (only this photo's contributing Clicks); a **zero-Click** photo shows only Apple Photos + an inert, non-arming "No Click to publish into" placeholder (un-publishable by construction). **Arming model (replaces the old highest-coverage pre-arm + the old tap-the-band/arm-dot control)**: **NO auto-pre-arm — the user decides first** via the lane toggle; arming is **sticky across photos** (humans publish in batches) and disarming is sticky too (manual re-arm, then sticks); a sticky-armed Click is only a **target** on a photo where it is **actually a contributing Click**. **One downward flick publishes** to every armed band. **Armed-flick choreography (locked)**: an armed flick has **NO bounce** — it flows straight into the publish; the photo **drains gravity-fed out its own bottom** (bottom edge pinned at its strip slot, top edge descending into it, image pouring downward — **not** a bottom-up dissolve), **in place** in the slot over a **transparent** background (the dissolve reveals what's behind); the drained image feeds a **vertical** Matrix-rain channel into each armed lane and **reconstitutes bottom-up at the true centre of every armed lane simultaneously** (one glyph per lane, **no clone**), then picks up the upload phase (sealing-chase → border-fill on real bytes → chase-awaiting-ack → depart, or fail-loud). The **strip stays centred and the slot is held open during the drain** (no mid-drain reflow); only on **drain-complete** is the frame removed via the table's proven centring-safe cut/keep swap, **then** the strip heals (neighbours slide in, next photo re-centres). **Publish consumes the photo** — a successfully-published photo **leaves the Light Table** (reverses the earlier "publish keeps it on the table"); *visual* removal at drain-end, *irreversible* crypto-shred gated on **confirmed delivery to all armed destinations**, **restore-to-strip on publish failure** (never lose an undelivered photo). **Coverage(C)** = count of this photo's recognised subjects who are sharing-on in C (computed on-device; relay never consulted; distribution-off — **the default** — counts as not-sharing-on, fail-closed). **Functional colour (Carl-approved, on the chip)**: **GREEN** = candidate (has faces, not armed) → floats **up to just below the armed bands**; **RED** = armed but **zero** recognised faces for this photo → **advisory only, STILL PUBLISHES** (scenery without kids still streams). **Apple Photos band off by default** (tunable). A **no-op flick fails loud** — spring-back + bounce + rejection haptic + "Pick a stream to publish to" (green candidates pulse once) — but there is **no tie state any more** (nothing is pre-armed). The **bounce/spring-back is the REJECTED (unarmed) flick only**; an armed flick never bounces (it drains, above). Gestures: **up = Shred**, **downward flick = Publish**, **sideways = page**, **tap-in/double-tap = zoom**. **Zoom hides the streams**: from the **first zoom step (level-1, double-tap) onward** the whole streams UI is hidden and a drag **pans** — zoom is the **editing** posture, not a publish surface; publish via the **Action toolbar (FloatingToolPill)** or zoom out. The Light Table publishes through the **live Supabase relay** (real upload), not the in-memory mock. **The band is an upload-activity lane**: the glyph's horizontal position = **real upload progress** (bytes on the wire, not a timer); a **progress ring** round the photo-square fills with the same value and closes as the glyph exits; **departure is gated on the server's success ACK** (WhatsApp two-ticks), **not** on the ring hitting 100%; a **failed upload fails loud** (glyph stops, ring freezes, explicit error — never slides off as delivered). On-stream **retention/lifecycle lives in the Stream's Outbound feed, not the band** (replaces the old ~24h retention-countdown drift / "flowing river" reading). **Two recalls, split on the ACK**: while still uploading, **catch the glyph = CANCEL the in-flight upload** (it never reached the server); after it departs on the ACK, the durable recall for the rest of the window is the **Stream's Outbound Retract** ("pull it back later"). **Shred ≠ Retract**: Shred deletes only the **local** copy and does **not** recall publishes (Retract does); the table reads Outbound to show live publishes; shredding the last local copy never orphans publishes. **"Develop" retired entirely.** Locked verbs: **Publish / Download / Retract / Shred**. |
| Publish routing | A photo is Published into a **chosen** Click — one, some, or all of its **contributing** Clicks — never auto-fanned to every Click its subjects appear in. The target Click need not contain everyone: non-members are blurred (the photo rule). One blob per Click; each published copy's provenance stamp names **only its own** target Click UUID. |
| Delivery & recall | **Instant landing** — a published photo is downloadable the moment its upload's **success ACK** lands; no developing/fixed, no cool-off. Pulling a photo back comes in **two forms split on the ACK**: (1) the **upload cancel** — while the glyph is still **drifting (uploading)** and the server does **not yet hold the photo**, grab it back onto the Light Table to **abort the in-flight upload** (nothing was committed on the relay — the cleanest undo, the photo simply never arrived); (2) the **durable Retract** — once the glyph has **departed on the server's ACK**, Retract it for the rest of the window from the **Stream's Outbound side** (Action-toolbar Retract — "pull it back later"), which stops serving the photo and crypto-shreds it, pulling back every copy not yet Downloaded. Retract is the **safe** direction (removes access), so the band catch needs **no two-tap arm-confirm** — a deliberate grab of the glyph, kept distinct from the dispatch flick, suffices (the Stream-side Retract uses the standard two-tap arm-confirm). **Failed upload fails loud** — the glyph stops, the ring freezes, an explicit error shows; it **never** slides off as if delivered. **Recall while viewing**: an open photo that is retracted/withdrawn **blanks** to a "pulled back" placeholder on next fetch (fail-loud); discovery is **pull-only** (no targeted push). Downloaded copies are forward-only; no notification chases a prior downloader. |
| Seen-map | A bounded, completable stream with a **left-edge vertical timeline spine** (newest top, older bottom; time/day markers, draggable scrubber). **Inbound** spine carries a **monochrome coverage heatmap** — **bright = not-yet-seen, dim = seen**; **Outbound** spine is redefined as **time-to-expiry** (bright = soonest to relay TTL). **"Seen"** is set at **≥50% in viewport for ~400ms continuous dwell** (not any-pixel, not scroll-stop-only); opening the single-photo loupe counts as seen immediately; per-photo, travels across zoom (thresholds tunable). The heatmap is a **projection of per-photo read-state**, never a positional/region fill: "read" is a property of the **photo** (per-photo, per-recipient, durable, **local**), so read-state **travels with the photo** when it moves and the spine is recomputed. **Read flag carries across a Decision-B re-publish** — the corrected version is the same photo, delivering **silently into the same feed slot**; predecessor identity rides **inside the group-key-sealed payload** (no new server-visible/"lineage" field), resolved on-device. The read flag never leaves the device and is never a read-receipt. **Caught-up** is computed over the **visible** set (active side ∩ on-pills); when caught-up-in-view with unseen under hidden Clicks/the other side, show honest "All caught up here — N more under hidden Clicks." Gamify closure, never engagement (no streaks, no daily nudges). |
| Stream screen (navigation + browsing) | The Stream is a **top-level surface, a peer to the camera** — Stream on the left, camera on the right — crossed by an **edge handle**. It is a **vertical scrolling feed of the actual photos** (not a grid of small thumbnails by default): **newest at top, scroll down = older**, like a news feed. Gestures: **vertical drag = scroll**, **pinch = zoom level**, **horizontal = cross to the camera** (the vertical scroll axis frees horizontal for crossing — resolves the old edge-handle/full-swipe collision). **Pinch out** climbs a **time-bucket aggregation ladder**: feed → ~5-min "moments" (side by side earliest-left→latest-right, "+N" overflow, time-range+count label) → ~30-min "sessions" (smaller thumbs) → by-day (tiny thumbs); bucket sizes are tunable. **Pinch/tap in** opens a **single-photo loupe** (inspect before Download, parity with the Light Table). As thumbs shrink the **left spine takes over navigation** (time labels, scrub across days). **New arrivals are anchor-preserving** — a fresh row + bright band at the top, viewport never moves, at every zoom. Browsing is **one merged feed** across all subscribed Clicks with **per-Click filter pills** as a pure display filter (tap to show/hide; pill set = your subscribed Clicks; a multi-Click photo shows once; "+N" overflow). The Stream holds **both directions** with a top-level **Outbound \| Inbound** toggle (pills filter within the chosen side); your own published photos appear **once under Outbound**, never echoed as inbound. Per-photo actions are the **on-screen Action toolbar (FloatingToolPill)** with tools visible — **not** a dots/ellipsis menu, **not** a tap-in sheet: a **single tap selects** (binds the pill, does **not** open; loupe is a separate press/pinch-in); **Download** (two-tap arm-confirm; crosses the iCloud-leak boundary) for anyone, **Retract** (two-tap arm-confirm) **outbound-only**; **long-press → multi-select** with a **bulk Download** firing the **same loud confirm** as the table's save-all (no bulk Retract). A **Downloaded photo carries a durable local "Downloaded" glyph** (on-device only, never a server signal/receipt). Receive-scope (Off / MyFamily / Everything, default MyFamily) is a durable parameter of the **Click subscription**, set on your member card — explicitly **not** the browse pills; the non-entitled **waiting count** is computed **after** receive-scope + sharing-off blur (the honest "would reach you" number; Off shows 0/no pill). |
| Stream chrome consolidation | The Stream has **no top app bar and no bottom bar** — **all** of its chrome lives in the single **FloatingToolPill** (the same free-floating pill the camera and Light Table use). The per-photo actions (Download / Retract) sit there alongside the **Outbound \| Inbound** toggle, the **per-Click filter pills**, and the **zoom-level** control (Feed / 5-min / 30-min / Day). The surface is then just the **vertical feed + the left-edge timeline spine + the one floating pill**. Rationale: one consistent control language across camera / Light Table / Stream (learn the pill once), more photo on screen with no bars top and bottom, and the app-wide "no app bars, one floating toolbar" principle (the viewfinder's merged pill) applied to the Stream. **Open build-time detail (not a model change):** how the variable-length filter-pill row is presented *inside* the pill (it can overflow to "+N") — the placement is locked, the in-pill layout is a build detail. |
| Group-key rotation | On rotation, every unshredded stream photo is re-locked for the remaining members (Decision A) — a membership change never silently empties a waiting gallery. The leaver loses access immediately; new members get no pre-join backlog. |
| Withdrawal | Withdrawing distribution re-blurs the child on the withdrawing guardian's own device and re-publishes a corrected version; the old version is crypto-shredded (Decision B). Never pull-the-whole-photo; never per-recipient versions. Already-saved copies are forward-only. **Off → on is forward-only too**: turning distribution back on is a pure consent-state write that does **not** reach back to un-blur in-flight copies (the relay is blind, the clear pixels live only briefly on the photographer's device); **future** Publishes build the child clear (existing lazy build at Publish reads current state — no new flow, no new RPC). |
| School-sponsored streaming | Kept open via a source-agnostic entitlement (a school can be the payer for a parent's receive entitlement). Source-agnosticism is baked in now; the school-facing billing/admin UX is deferred until a school asks. Not "never," not a roadmap commitment. |
| Apple App Store policy | Verified, no blocker. Auto-renewable subscriptions are allowed regardless of category; gating *receiving* (new value) behind a paywall is allowed; the 30-days-from-first-photo window is an app-managed entitlement, not a StoreKit intro trial; Family Sharing covers up to six (one organiser plus up to five others); the transparent count-nudge (no blurred ransom teaser) clears the anti-bait-and-switch rules. |
| Positioning | Responsible Convenience. |

## 18. Open decisions

Most of what was open on the product side is settled above. What remains splits into a **hard pre-code
gate** (the relay-and-distribution cryptography and two consent-correctness blockers, which must be
resolved in PROTOCOL.md *before* any streaming code — protocol-spec-first) and a set of **tunable dials**.

**Pre-code gate — must be settled in PROTOCOL.md before any streaming code:**

| Open question | Notes |
| --- | --- |
| Relay-and-distribution cryptography (owed in PROTOCOL.md) | The normative relay/distribution crypto, before any streaming code: per-blob atomicity/ordering (compare-and-set); who re-seals on group-key rotation and the **orphaned-publisher** case; the honest bound of forward-immediate revocation under **cached** keys; the concurrency of withdrawal / rotation / expiry **races**; school-scale re-seal bounds; and the atomicity/idempotency of **one Publish to many Clicks**. |
| Cross-photographer withdrawal authorization | Consent-correctness blocker: does a guardian's distribution withdrawal reach **other** photographers' copies of *their* child, and by what authorization rule? Must be specified before code. |
| Distribution-consent freshness at Publish | Consent-correctness blocker: a **re-read rule** at Publish time so a stale local cache can never publish a clear copy of a **just-withdrawn** child. Must be specified before code. |

**Tunable dials (set in build, no model change):**

| Open question | Notes |
| --- | --- |
| Exact price number | The structure is locked; the exact monthly price (working anchor R35-R49) is set with Cat at launch, ideally A/B tested. |
| Time-bucket sizes | The aggregation-ladder bucket sizes — ~5-min "moments", ~30-min "sessions", by-day — are tunable dials, not hard-locked. The ladder *shape* (feed → moments → sessions → day, with pinch-in to a single-photo loupe) is settled; the exact thresholds are tuned in build. |
| Seen dwell threshold | "Seen" fires at **≥50% in viewport for ~400 ms continuous dwell** (loupe-open counts immediately). The 50% and 400 ms are tunable dials, not hard-locked. |
| In-product feature name | The marketing/surface label of the feature is parked for the brand sprint (Cat owns naming). Working term: "the Stream." The action names are settled (**Publish / Download / Retract / Shred** — see [section 13](#13-publishing-and-saving-from-the-light-table)). |
| Apple Photos band default | The **Apple Photos band** (labelled "Apple Photos", single line) is **off by default**, so a flick publishes to the armed Clicks without also saving a personal copy to Apple Photos. Recorded as tunable — flipping it to on-by-default needs no model change. |

## 19. Sequence

Protocol-spec-first, as always. Nothing here ships in v1.0; this is the first major parent-side feature
for the version after, and it is the parent monetisation the current model lacks.

1. Add a relay-and-distribution section to PROTOCOL.md — the normative cryptography and data-flow,
   including the group-key-rotation re-seal of in-flight blobs and the withdrawal re-publish flow,
   the per-blob atomicity/ordering and one-Publish-to-many-Clicks idempotency, the orphaned-publisher
   re-seal case, the honest revocation bound under cached keys, and the withdrawal/rotation/expiry
   race concurrency — and settle the two consent-correctness blockers (cross-photographer withdrawal
   authorization, and the distribution-consent freshness re-read at Publish). All of this lands
   **before any code is written** (the pre-code gate — [section 18](#18-open-decisions)).
2. Extend the data model: the distribution-consent flag (**default off, fail-closed**), the streaming
   entitlement, the receive-scope (**default MyFamily**), the master streaming switch and the retention
   TTL (both **admin-set, member-visible**, and the switch **rejecting family Clicks**), the relay
   storage, and the **per-photo, per-recipient read flag** that powers the Stream's coverage heatmap
   (local-only, never a read-receipt). (The billing model is already provider-agnostic, which helps.)
   Recorded in [data-model.md](data-model.md) and [ADR-0016](adr/0016-streaming-relay-distribution-and-light-table-publish.md).
3. Write the UX spec for the two-consent screens, the loupe-centric Light Table publish-and-save model,
   the receive scope, the in-app gallery, and the seen-map — including the **destination-band dispatch**,
   the **glyph-out-of-band retract**, the vertical-feed Stream with its **left-edge timeline spine and
   coverage heatmap** and **pinch time-bucket ladder**, and the download and expire states.
4. Then implementation — gated on the v1.0 social-Click foundations being solid.
