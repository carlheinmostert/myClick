# myClick — Guardian Photo Streaming

*A roadmap proposal · Prepared for Cat · By Carl-Hein Mostert · 2026-06-07*

> Status: DRAFT, conceptual. Post-v1.0. This captures a feature concept worked through in a design session on 2026-06-07. It depends on the v1.0 social-Click foundations — per-Click group keys, recognition rosters, the obscuring pipeline — already working. The conceptual model below is agreed between Carl and the design session; the normative cryptographic and data-flow detail will follow in the protocol spec (protocol-spec-first rule). Several product decisions that were open at first pass were resolved on 2026-06-07 (see §13) while Carl was travelling; the few that remain genuinely open are in §14.

**Companion documents** (the engineering and decision detail behind this proposal):

- [docs/adr/0006-guardian-photo-streaming-relay-posture.md](adr/0006-guardian-photo-streaming-relay-posture.md) — the decision record for the server-side encrypted relay, and the honest change to "nothing is retained on our servers."
- [docs/guardian-photo-streaming-technical-design.md](guardian-photo-streaming-technical-design.md) — the protocol and data-model design, for folding into `PROTOCOL.md` and `data-model.md` before any code.
- [docs/guardian-photo-streaming-ux.md](guardian-photo-streaming-ux.md) — the screens, states, and high-stakes copy drafts.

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
13. [Decisions locked in this session](#13-decisions-locked-in-this-session)
14. [Open decisions](#14-open-decisions)
15. [Sequence](#15-sequence)

---

## 1. In one paragraph

Today, a parent who enrols their child gets protection: faces obscured, their child kept out of strangers' photos. They get nothing back. Guardian Photo Streaming adds the other half — photos taken of your child inside a Click you trust flow back to your phone in near-real-time, into a private in-app gallery, ready for you to save. You see your child's day as it happens, even when you could not be there, and you can confirm the photos are appropriate. The promise, in plain words: *take the time to register your children, and you both protect their image and get convenient, real-time access to it.* We call the posture **Responsible Convenience**.

## 2. The gap it fills

The current commercial model is deliberate: photographers and schools pay, parents do not (founding brief §9; data-model §6). That is right for adoption, but it leaves the largest population we will ever have — parents — with no reason to pay, and no strong reason beyond protection to stay engaged day to day. Guardian Photo Streaming is the parent-side hook the model is currently missing.

It also reaches a different kind of parent than the privacy-first early adopter the brief targets. The parent whose real pain is the class WhatsApp group — hundreds of photos to scroll, most of them other people's children — does not want a lecture on encryption. They want a curated stream of their own child without the wade. Protection sells to the privacy-minded; convenience sells to everyone else. The same enrolment buys both. That is the whole point of Responsible Convenience: we do not ask the convenience-first parent to care about privacy, we just never make them pay for it with their child's safety.

## 3. What it feels like

A parent opens myClick the evening after a sports day they could not attend. There are 18 new photos of their child waiting in the Class 3B gallery, delivered on their own — nobody had to pick them out and send them. They look through, save the few they want into Apple Photos, and let the rest expire. The step that normally never happens — someone bothering to share — happened by itself.

## 4. What stays true, and the one thing that changes

This feature keeps the privacy posture intact in every way that matters, and changes exactly one public claim — honestly.

**Stays true:**

- Only the obscured photo ever leaves a device. The unobscured frame still dies in memory (Mode A). Strangers are always blurred.
- Raw images of children never reach the server. What we relay is the obscured output, end-to-end encrypted so that only the receiving families can read it. We cannot.
- No persistent biometric is ever created for unconsented faces. Unchanged.

**Changes, honestly:**

The line *"nothing is retained on our servers"* (founding brief §1, §6) stops being literally true, because we briefly hold encrypted photos in transit. The honest replacement: *we never hold a photo we can read, and we delete what we hold within a set window.* We are not a cloud photo-storage service; we are an automated photo-delivery service that forgets. The "what we store" page grows by one short line — encrypted, time-limited, undecryptable by us.

| Before | After |
|---|---|
| Nothing is retained on our servers. | We never hold a photo we can read, and we delete what we hold within a set window. |
| The "what we store" list is two lines. | The list gains one line: encrypted, time-limited photos in transit to your Click. |

## 5. The two consents

Enrolment today asks one question. Streaming needs two, and they must feel genuinely separate, because parents will otherwise blur them together:

- **Recognition** — keep my child visible in photos taken in this Click. *(today's opt-in)*
- **Distribution** — let other families in this Click receive copies of photos my child is in. *(new)*

Why they must be separate: a parent may happily let their child be recognised and un-blurred in the official school album, yet not want hundreds of other families to each hold copies of their child on their phones. Distribution is set **per child, per Click**, and it stays in the parent's hands — they might switch it on for the small class-mom Click they trust and leave it off for the 800-parent school Click. Putting that dial in the parent's hands is the design, not a footnote to it.

## 6. The photo rule

When a photo is about to stream into a Click, everyone who is not in that Click's recognition roster is already blurred (strangers). Among the recognised children who remain clear, there are two groups:

- **Sharing-on children** — their families said yes to distribution.
- **Sharing-off children** — recognised, but their families have not said yes to distribution.

The rule: **the photo streams, and any sharing-off child is blurred in the copy other families receive** — exactly as a stranger would be. Only sharing-on children are clear in the shared copy. The photo is not withheld; one family's "no" simply hides their own child in everyone else's copies and takes nothing away from anyone else's stream.

Two properties hold, and they are what keep this both simple and safe:

- **At most two versions of any photo exist:** the photographer's own copy (strangers blurred) and the shared copy (strangers *and* sharing-off children blurred). Never a different version per recipient — that way lies madness.
- This is the direct answer to the obvious worry — *"what about a child who must not appear in unofficial photos?"* That child is blurred in every copy that leaves for other families, while still being protected and recognised in the photographer's own copy.

We considered the simpler-sounding alternative — suppress the whole photo if any sharing-off child appears in it — and rejected it: it punishes the whole group for one family's choice, and it is hard to explain without sounding like a penalty. Blur-and-deliver is kinder, delivers more, and is easier to say out loud.

## 7. Delivery without ever reading a photo, and only to the right families

A relayed photo goes only to the families of the children in it — not to the whole Click. This is the most consequential refinement from the technical design: it keeps the spread small and matches the promise of a curated stream of *your* child rather than a firehose of everyone's.

- The photographer's device encrypts the shared copy so that only those specific families can open it. Other members of the Click cannot open it even if they somehow obtained the file, and neither can we.
- Those families' devices download and open it. The server stores the encrypted file and decides only *who may download it*, using two things it is allowed to see: are you one of the intended families, and do you have an active subscription or trial. On yes, it hands over the encrypted file. On no, it returns only a count of waiting photos.
- The server never holds a key and never sees a photo.

That is what makes a paywall possible without a privacy compromise: **we gate which encrypted files we hand out, not whether we can read them.** We can't read them either way.

## 8. Holding and forgetting

- Photos arrive into a **private in-app gallery**, encrypted at rest on the guardian's device, held until the guardian saves them into Apple Photos or lets them expire.
- On our servers, the encrypted photos live for a **time-to-live**, then are **crypto-shredded** — we discard the key, not merely delete the file. Default **one month**, maximum **three months**, configurable by the originating Click.
- We remind a parent that photos are waiting, with notifications they can switch off.

This retention posture is a feature, not a concession. A service that forgets on a clock is easier to trust, easier to defend to a regulator, and truer to what we actually are: a delivery pipe, not a vault.

## 9. What we can and cannot undo

Being plain about this is part of the brand.

- **While a photo is still in the in-app gallery, unsaved, it can genuinely be pulled back.** If consent is withdrawn before a parent saves a photo, it disappears. This gives us something we have never been able to offer before: real, retroactive removal for the window before a photo is saved.
- **Once a photo is saved into Apple Photos, the long-standing limit returns:** revocation is forward-only. We cannot reach into someone's camera roll. Stated plainly, as always — *"revocation applies to future photos, and to anything not yet saved."*
- Two things keep the blast radius small by design: parents stream only inside the Clicks they trust, and a photo only ever reaches the families of the children actually in it. A photo of three children reaches three families, even inside an 800-parent school Click — so a withdrawal touches a handful of phones, not hundreds.

## 10. Money

This is the parent-side business model the current plan is missing. Its shape:

- **Free stays free where it counts** — enrolment, recognition, protection. The repositioned brand line: *"Free to enrol and protect your children's images."*
- **Paid is the convenience** — receiving the stream. *"Paid for convenient, targeted photo streaming."* One small monthly subscription per parent, **unlimited photos within the retention window**. No credits, no per-photo metering, no deliberately-degraded "low-res teasers." We considered and rejected all three: charging by the photo for access to your own child, or sending a blurred version to pressure a purchase, is exactly the kind of thing this brand must not do.
- **One subscription covers the household** via Apple Family Sharing — both co-parents receive.
- **A non-subscriber is never left blind.** They see that photos exist — a count and a reminder — which is the honest nudge to subscribe, not a blurred ransom image of their child.
- **Demonstrate value first.** A parent's first event streams in full, free; then it asks for the subscription. The conversion moment is the strongest one there is: right after they have watched their child's day arrive on its own. (Exact trial shape is open — see §14.)
- **It is a separate paid thing from the photographer licence.** The licence is the right to *take* photos under a Click (schools and photographers pay). The subscription is the right to *receive* (parents pay). They are independent: capture without receiving, receive without capturing, both, or neither. This mirrors the model's existing habit of keeping rights orthogonal.
- **A lever for later:** a school could choose to sponsor streaming for its parents as an add-on to its own subscription, keeping it free to those families. We are not building that first, but nothing in the model closes the door.

## 11. What this changes in our promises and copy

For the brand sprint — these are copy and positioning decisions, owned with Cat, not engineering ones:

- **Reposition "Free for parents"** to *"Free to enrol and protect your children's images."* It never promised that every feature would be free; this makes that explicit and honest. Update the copy-guide preferred-phrase table.
- **Edit "nothing is retained on our servers"** to the *"we never hold a photo we can read, and we delete it within a set window"* framing (founding brief §1, §6).
- **Grow the "what we store" page** by one encrypted, time-limited line.
- **Write the two-consent copy** — two clearly separated questions (recognition, distribution) with the honest consequence line for "no." This is high-stakes copy and belongs in the brand sprint.
- **Develop the positioning line** — Responsible Convenience: protect and receive. It is a true claim and a saleable one, which is rare.

## 12. Legal and DPIA notes

- **Short, configurable retention is a data-minimisation win** under POPIA and GDPR — it strengthens, not weakens, the DPIA, in the same way the school workflow does (founding brief §7).
- **Distribution is a new processing purpose** — sharing a child's image with other guardians — and needs its own consent and its own line in the privacy policy and DPIA scope from the start. It is not covered by the existing recognition consent.
- **For school Clicks**, the school remains data controller and myClick remains processor. Distribution consent sits with the parent, per child, per Click.
- **Nothing readable is ever stored.** Everything relayed is obscured and end-to-end encrypted; there is no readable child image on our servers at any resolution. We are not doing low-res, and the principle is why: there is no privacy discount for resolution, so we keep nothing readable at all.

## 13. Decisions locked in this session

| Topic | Decision |
|---|---|
| Brand | Free for consent and protection; paid for streaming. "Free for parents" repositioned to "free to enrol and protect." |
| Pricing shape | Monthly subscription, unlimited within the retention window. No credits, no metering, no low-res. |
| Pricing level | *Hypothesis, not locked:* one low consumer tier around R49/month, final number Cat's to set on a market read. |
| Household | One subscription covers both co-parents via Apple Family Sharing. |
| Two consents | Recognition and distribution are separate; distribution is per child, per Click, parent-controlled. |
| Photo rule | Blur sharing-off children in the shared copy and deliver; never withhold the whole photo; never a per-recipient version. |
| Delivery model | **Targeted** — a relayed photo reaches only the guardians of the children visible in it, not the whole Click. Enforced cryptographically (per-recipient wraps). |
| Delivery security | End-to-end encrypted relay; the server gates download by entitlement and never decrypts. |
| Free trial | The first Click a parent engages streams in full, free; further Clicks need the subscription. |
| Distribution defaults | Family Click on; class/group Click off with one-tap enable; school Click off with explicit per-child enable. |
| Retention | Default 1 month, maximum 3 months, per-Click configurable; crypto-shred; opt-out reminders. |
| Feature name | Working name only ("your child's photo stream" / the gallery); brand sprint owns the real one. |
| School-sponsored streaming | Documented as a future lever; not built first. |
| Positioning | Responsible Convenience. |

## 14. Open decisions

These are the items that were *not* resolved on 2026-06-07 and genuinely need Carl and Cat.

| Open question | Notes |
|---|---|
| Final price and annual option | The R49/month figure in §13 is a placeholder. The real number, and whether an annual plan ships at launch, is a business and Cat call pending a market read. |
| Trial spend control | Should a parent be able to choose *which* Click spends their one free trial, rather than it defaulting to the first they engage? Friendlier, slightly more to build. |
| Per-child pull-back precision | When a guardian withdraws one of several children in a Click, the first version conservatively pulls unsaved photos of all their children in that Click. Accept that, or build per-child precision from the start? |
| Apple review fit | Confirm the auto-renewable consumer subscription and Family Sharing posture against current App Store guidelines, and the "restore purchases" UX. |
| School Click wholesale disable | Is per-child explicit enable enough for school Clicks, or should a school admin also be able to switch streaming off for a Click entirely? |

## 15. Sequence

Protocol-spec-first, as always. Nothing here ships in v1.0; this is the first major parent-side feature for the version after, and it is the parent monetisation the current model lacks.

1. Add a relay-and-distribution section to `PROTOCOL.md` — the normative cryptography and data-flow — before any code is written.
2. Extend the data model: the distribution-consent join, the streaming entitlement, the retention and TTL fields, and the relay storage. (The billing model is already provider-agnostic, which helps.)
3. Write the UX spec for the two-consent screens and the in-app gallery, including the save, expire, and pull-back states.
4. Then implementation — gated on the v1.0 social-Click foundations being solid.
