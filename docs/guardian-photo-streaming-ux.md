# myClick — Guardian Photo Streaming: UX and Copy

*DRAFT · 2026-06-07 · Author: design session (autonomous draft for Carl's review)*

> Status: DRAFT, for review. Post-v1.0. The behavioural and copy companion to [docs/myClick_guardian_photo_streaming.md](myClick_guardian_photo_streaming.md) (the *what*) and [docs/guardian-photo-streaming-technical-design.md](guardian-photo-streaming-technical-design.md) (the *how*). Copy here is drafted to the [copy guide](copy-guide.md); the brand sprint owns final wording. No exclamation marks, no marketing-speak, second person, honest about limits.

## Table of Contents

1. [The two-consent screen](#1-the-two-consent-screen)
2. [The gallery and its states](#2-the-gallery-and-its-states)
3. [The trial and the paywall moment](#3-the-trial-and-the-paywall-moment)
4. [Notifications](#4-notifications)
5. [Expiry and saving](#5-expiry-and-saving)
6. [Withdrawing consent](#6-withdrawing-consent)
7. [Distribution defaults, surfaced honestly](#7-distribution-defaults-surfaced-honestly)
8. [Copy drafts in one place](#8-copy-drafts-in-one-place)

---

## 1. The two-consent screen

The single most important surface. Recognition and distribution must read as two separate questions, because a parent will otherwise assume that being recognised means being shared. They are presented as two distinct toggles, each with its own one-line consequence.

- **Recognition** (today's opt-in): *"Keep Sam visible in photos taken in this Click."*
- **Distribution** (new): *"Let other families in this Click receive copies of photos Sam is in."*

The honest consequence line for distribution-off, shown inline when the toggle is off:

> *"Sam stays protected and recognised. In photos other families receive, Sam will appear blurred."*

This is the truthful, non-punitive framing the blur-and-deliver rule makes possible: turning distribution off does not remove the photo from everyone, it blurs your child in the copies others get.

The screen never auto-enables distribution for a non-family Click. The parent turns it on deliberately, per child.

## 2. The gallery and its states

The gallery is per Click ("Class 3B"), showing photos of *your* children that have been relayed to you. It has these states:

| State | What the parent sees | Notes |
|---|---|---|
| **Empty** | *"No photos yet. When someone takes photos of Sam in this Click, they'll arrive here."* | Inviting, not pushy. |
| **Waiting, not entitled** | A count and blurred-out placeholders the parent cannot open: *"18 photos of Sam are waiting."* with a single action: *"Start streaming."* | The honest nudge. The placeholders are *not* the child's blurred face — they are neutral tiles, so this is never a degraded image of Sam used as bait. |
| **Available** | Full-resolution photos, openable, with **Save** and **Decline** on each, and **Save all**. | Entitled (trial or subscription). |
| **Saved** | A subtle saved marker; the photo can be left to expire from the gallery once it is safely in Apple Photos. | |
| **Expiring soon** | A quiet banner: *"These photos leave in 5 days. Save the ones you want."* | Applies to everyone, including subscribers — we forget on a clock. |

The blurred placeholders point is deliberate and worth holding the line on in the brand sprint: the free-tier teaser shows that photos *exist*, never a blurred picture of the child. We do not monetise a degraded image of someone's kid.

## 3. The trial and the paywall moment

The first Click a parent engages streams in full, free. The paywall appears only when they reach into a *second* Click, at the moment of strongest demonstrated value.

- After the trial Click has delivered real photos, and the parent opens a second Click's waiting gallery:

> *"Your first stream was on us — every photo from Class 3B. To keep getting photos from your other Clicks, start a subscription. Cancel anytime."*

- The subscribe screen states plainly what it is and is not:

> *"Streaming brings photos of your children to you, automatically, from the Clicks you choose. One subscription covers your family. Photos are yours to save, and we delete our copy within [a month]."*

No "unlock", no "premium", no countdown timers manufactured for pressure. The only real clock is the retention window, and it is stated as a fact, not a threat.

## 4. Notifications

- Arrival: *"18 new photos of Sam from Class 3B. Open to see them."*
- Gentle reminder (for waiting, not-yet-saved photos): *"You have photos of Sam waiting in Class 3B."*
- Expiry warning: *"Photos of Sam in Class 3B leave in 3 days."*

All streaming notifications are independently switch-off-able in settings, separate from other notification types. A parent who wants the photos but not the pings can have exactly that.

## 5. Expiry and saving

Saving writes the photo to Apple Photos — the parent's permanent library, ours to forget. The gallery makes saving the obvious primary action and is honest that not saving means losing:

> *"Save the photos you want to keep. Anything you don't save leaves when the stream expires."*

This is the one place the retention window has teeth, and the copy owns it rather than hiding it. It applies equally to subscribers; the subscription buys *receiving*, not *storage*.

## 6. Withdrawing consent

When a parent turns distribution off, or opts a child out of a Click, the consequence is stated before they confirm:

> *"New photos won't include Sam in what other families receive. Photos already sent but not yet saved by others will be removed. Photos others have already saved can't be reached — that's true for everyone, always."*

This is the forward-only limit and the pending-window pull-back, said in one honest breath.

## 7. Distribution defaults, surfaced honestly

The default distribution state depends on the kind of Click, and the UI says why:

- **Family Click** — on by default: *"Your family shares photos of each other's children. You can change this."*
- **Class or group Click** — off by default, one tap to enable: *"Turn on to let other families in this group receive photos Sam is in."*
- **School Click** — off, with an audience note: *"This is a large group. Turn on only if you're comfortable other families here receiving photos Sam is in."*

The dial is always per child and always reversible.

## 8. Copy drafts in one place

For the brand sprint to refine. All drafted to the copy guide.

| Moment | Draft |
|---|---|
| Recognition toggle | "Keep Sam visible in photos taken in this Click." |
| Distribution toggle | "Let other families in this Click receive copies of photos Sam is in." |
| Distribution-off consequence | "Sam stays protected and recognised. In photos other families receive, Sam will appear blurred." |
| Gallery empty | "No photos yet. When someone takes photos of Sam in this Click, they'll arrive here." |
| Waiting, not entitled | "18 photos of Sam are waiting." / action: "Start streaming." |
| Trial-to-paywall | "Your first stream was on us — every photo from Class 3B. To keep getting photos from your other Clicks, start a subscription. Cancel anytime." |
| Subscribe explainer | "Streaming brings photos of your children to you, automatically, from the Clicks you choose. One subscription covers your family. Photos are yours to save, and we delete our copy within [a month]." |
| Arrival notification | "18 new photos of Sam from Class 3B. Open to see them." |
| Expiry banner | "These photos leave in 5 days. Save the ones you want." |
| Save prompt | "Save the photos you want to keep. Anything you don't save leaves when the stream expires." |
| Withdraw consequence | "New photos won't include Sam in what other families receive. Photos already sent but not yet saved by others will be removed. Photos others have already saved can't be reached — that's true for everyone, always." |
