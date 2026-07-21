# myClick — v1.0 UX Specification

*Consolidated from the front-end design grilling · v1.4, 2026-07-10 · Author: Carl-Hein Mostert · §2.5, §9.4 and §9.6 corrected 2026-07-21: every media type seals an encrypted original into the pocket, so "the original is never written" is retired in favour of "no recoverable cleartext original ever persists" (see [ADR-0005](adr/0005-capture-on-disk-posture.md)).*

This document is the durable engineering reference for myClick v1.0's user-facing surfaces. It captures every locked design decision from the 2026-05-27 evening grilling session, organised surface-by-surface rather than branch-by-branch. The companion documents are:

- `docs/myClick_founding_brief.md` — the *what* (product thesis, data model, business model, legal posture)
- `docs/copy-guide.md` — the *voice* (tone calibration, anti-patterns, locked phrasing)

This doc is the *how-it-looks-and-behaves*. Copy decisions defer to the copy guide; structural and behavioural decisions live here.

A final section enumerates every extrapolation made autonomously by the sub-agent that drafted this spec, so Carl can confirm or push back surface-by-surface.

## Revision history

**v1.4 (2026-07-10)** — Mode B context is automatic and frozen; Normal Mode remains planned:

1. **No Mode B Click picker.** Imports resolve the signed-in photographer's accepted `can_capture` union automatically, filtered by active premises and including unrestricted Clicks. The union freezes when the batch starts. (§6.1–§6.2; normative mechanism: `myclick-protocol` §7.9, [PR #11](https://github.com/carlheinmostert/myclick-protocol/pull/11).)
2. **Normal Mode is not a current control.** Historical discussion of the intended override remains product intent, but current builds fail closed and current Help must not direct users to a Normal Mode control.

**v1.3 (2026-06-26)** — text colour follows its surface (§1.5):

1. **Grey on frosted/transparent, white on solid.** Text on a frosted Material surface, or directly over the transparent live-camera backdrop with no panel of its own, uses grey (`.secondary`); text on a solid opaque card or pill stays white (`.primary`). App-wide rule; no new colours. (§1.5; held-stack item 5.)
2. **Carve-out: live-camera HUD stays white.** The viewfinder's active-Clicks pill and nav chips and the enrolment countdown numeral are designed-together high-contrast units over the moving camera scene and remain white. (§1.5.)

**v1.2 (2026-05-28)** — v1 authentication locked to email + Supabase magic link only:

1. **No federated logins in v1.** Sign in with Apple is dropped; v1 authenticates via an email identifier and a Supabase magic link. App Store Review Guideline 4.8 only compels offering Sign in with Apple where a third-party or social login is offered — because myClick offers no federated login at all, that requirement does not apply. (§3.1 step 1, §3.3 step 1, §9.2 frameworks.)
2. **Login is separate from platform cryptography.** The email magic-link path authenticates the account; it does not touch the biometric key material, which lives in the Secure Enclave with iCloud Keychain escrow. An email compromise exposes metadata and Click membership but never a biometric embedding.
3. **Spec is now markdown-only.** The companion PDF is retired; this document is maintained as markdown only, consistent with the other engineering references (`docs/data-model.md`, `docs/PROTOCOL.md`).

**v1.1 (2026-05-28)** — three corrections from Carl's morning review of the autonomous decisions:

1. **0-active-Clicks camera state corrected from "Normal mode" to fail-closed.** When no Click is active, the camera now obscures every detected face, consistent with the brief's fail-closed principle. (§2.7 fail-closed note, §8.2 display rules, autonomous decisions #14 and #20.)
2. **Join-screen context chip de-counted.** "Captured by school staff (N photographers)" becomes "Captured by school staff only" — the numeric count read surveillance-y at scale. (§4.3, autonomous decision #17.)
3. **6-second post-shutter auto-commit confirmed.** Previously flagged "open to push-back"; now confirmed with a settings toggle for explicit-commit-always. (§2.7, autonomous decision #4.)

**v1.0 (2026-05-27)** — initial consolidation from the evening design grilling.

## Table of Contents

1. [Brand and aesthetic foundations](#1-brand-and-aesthetic-foundations)
2. [The camera (Mode A)](#2-the-camera-mode-a)
3. [Onboarding flows](#3-onboarding-flows)
4. [The invite and join flow](#4-the-invite-and-join-flow)
5. [The admin's daily surfaces](#5-the-admins-daily-surfaces)
6. [Mode B — batch photo processing](#6-mode-b--batch-photo-processing)
7. [Notifications and edge cases](#7-notifications-and-edge-cases)
8. [Reference: the active-Clicks chip behaviour matrix](#8-reference-the-active-clicks-chip-behaviour-matrix)
9. [Implementation notes for engineering](#9-implementation-notes-for-engineering)
10. [Decisions made autonomously by this sub-agent](#10-decisions-made-autonomously-by-this-sub-agent)

---

## 1. Brand and aesthetic foundations

### 1.1 Aesthetic direction

myClick uses **Apple-native idioms as the backbone** — iOS conventions for gestures, navigation, modal presentation, system sheets, share-sheet integration. We do not reinvent platform patterns; we lean into them so the app feels native from the first tap.

On top of that backbone, **three twists** distinguish myClick from generic-iOS-minimal:

1. **A premium display face** for headings and key moments. Candidate set: Fraunces, Söhne, Tiempos Headline, Reckless Neue. Final pick is TBD via Cat's brand sprint. SF Pro (system) for body copy throughout. Throughout this spec the heading face is referred to as *"the premium display face (TBD)"*.
2. **A single distinctive accent colour.** Surfaces the colour appears on: the ring drawn around an unrecognised face during the obscuring motion; primary button fills and selected states; the wordmark accent; marketing surfaces. Constraints locked: NOT coral (homefit's), NOT teal (Carl rejected), NOT iOS-default-blue, and distinctive enough to read as deliberate rather than AI-default. Final pick is TBD via Cat's brand sprint. Throughout this spec the accent is referred to as *"the brand accent (TBD)"*; charcoal (#2A2A2E) is the temporary placeholder if a value is needed for prototyping.
3. **The signature obscuring motion.** A three-beat micro-animation (described in §2.4) is the brand-defining moment in the camera. It is not just visual confirmation that recognition fired; it is the product's signature gesture. Users see it dozens of times per session — it has to feel deliberate, never noisy.

### 1.2 Spatial system

- **Generous whitespace.** Comfortable density, not information-dense. Settings rows have ~56pt height; section gutters are 24pt+.
- **Restrained motion.** Easings are eased-out, durations are short (most transitions 200-300ms; the obscuring ritual is the deliberate exception at ~850-1000ms).
- **Sharp shadows over flat planes** rather than soft elevations stacked deep. One shadow layer per surface.
- **Reference apps for calibration**: Things 3 (information density, restraint), Day One (premium body content surfaces), Stripe iOS apps (modal hygiene, button states).

### 1.3 Typographic system

| Role | Face | Notes |
|---|---|---|
| Display / headings (H1, H2 on key surfaces) | Premium display face (TBD) | Used sparingly; reserved for Click names, screen titles, hero moments |
| Body | SF Pro (system) | Default for all running copy |
| Body-emphasis | SF Pro semibold | Inline emphasis only |
| Monospace (timestamps, IDs in audit views) | SF Mono | Used only where alignment matters |
| Numerals in data displays | SF Pro tabular | Member counts, licence counts, batch totals |

The premium display face does *not* appear on body copy, button labels, settings rows, or anything below an H2. It is reserved for the moments where the brand should sing.

### 1.4 Colour system

| Role | Value | Notes |
|---|---|---|
| Brand accent | TBD (placeholder: #2A2A2E charcoal) | Ring colour, primary buttons, wordmark accent, marketing |
| Background, light | iOS system background | Standard |
| Background, dark | iOS system background dark | Standard |
| Text, primary | iOS label | Standard |
| Text, secondary | iOS secondary label | Standard |
| Status — recognised | iOS systemGreen | Ring colour on review screen for visible faces |
| Status — obscured | iOS systemRed | Ring colour on review screen for obscured faces |
| Status — ambiguous | iOS systemYellow | Ring colour on review screen for flagged faces |
| Destructive action | iOS systemRed | Delete buttons, withdraw consent |

Status colours are iOS-system colours deliberately — they read instantly to any iOS user and they adapt automatically to light/dark mode. We do not invent custom status palettes.

### 1.5 Text colour follows its surface (frosted vs solid)

Text colour is set by the surface the text sits on, not by the screen as a whole:

| Surface | Text colour |
|---|---|
| Frosted Material (`.ultraThinMaterial` / `.thinMaterial` / `.regularMaterial` / `.thickMaterial`) | Grey (`.secondary`) |
| A clear/transparent surface that lets the scene show through, with no opaque panel of its own (e.g. text over the frosted viewfinder backdrop) | Grey (`.secondary`) |
| A solid opaque card or pill (a dark-grey `CardSurfacePalette` panel, a `CardPlate`, any solid pill) | White (`.primary`) |

When a label sits inside a hollow (stroke-only) capsule over a transparent surface, tone the stroke to match so the affordance reads as one grey unit. Spinners and progress indicators are not text and keep their existing tint.

**Carve-out — live-camera HUD stays white.** Text and glyphs rendered directly over the *live camera* as deliberate high-contrast HUD — the viewfinder's active-Clicks pill and nav chips, and the enrolment "get ready" countdown numeral — stay white. These are designed-together units (fill, stroke, and glyph tuned as one) where white is the legibility choice over a moving scene; the grey rule targets frosted *panel* chrome and static frosted/transparent surfaces, not over-camera HUD. This carve-out was a deliberate decision; revisit it if the HUD chips should also go grey.

The app stays monochrome / single-accent — this rule introduces no new colours. Grey is always `.secondary` (or an established Theme grey token, if one is later added).

---

## 2. The camera (Mode A)

### 2.1 Purpose

The camera is myClick's centre of gravity. It is the default home (after onboarding), the surface users return to most often, and the surface that demonstrates the product's privacy claim viscerally on every capture. It must feel like Apple Camera in terms of speed and idiom — with the obscuring motion as the single distinctive layer on top.

### 2.2 Viewfinder layout

```
+-----------------------------------------------+
|                                               |
|        [Family . Greenfield 3B]               |   <- Active-Clicks chip
|                                Photo | Video  |   <- Mode tab (top right)
|                                               |
|                                               |
|                                               |
|              [ LIVE VIEWFINDER ]              |   <- ~80% vertical
|                                       (0.5x)  |
|                                       ( 1x )  |   <- Lens pills
|                                       ( 2x )  |
|                                       ( 3x )  |
|                                               |
|                                               |
|                                               |
|   [thumb]            (O)              [norm]  |   <- Library | Shutter | Normal-mode
|                                               |
|       Photo  |  Video  |  Import  |  Manage   |   <- Mode picker
+-----------------------------------------------+
```

| Element | Position | Behaviour |
|---|---|---|
| Active-Clicks chip | Top center | Tap to open the Click toggle sheet (§2.3); contents recompute live as the user moves |
| Mode tab (Photo / Video) | Top right | Apple Camera convention; swipe also switches |
| Live viewfinder | Center, ~80% of vertical space | Standard AVFoundation preview at 15-20fps with obscuring overlay |
| Lens pills | Right edge, vertical stack | 0.5x / 1x / 2x / 3x depending on device; Apple Camera convention |
| Library peek | Bottom left | Latest photo from myClick's output, tap opens Photos at that item |
| Shutter | Bottom center, large white circle | Standard Apple Camera shutter size and feel |
| Normal-mode toggle | Bottom right, small icon | Toggles obscuring off for the *next single capture only*; auto-reverts |
| Mode picker | Below shutter, horizontal | Photo / Video / Import / Manage |

### 2.3 The active-Clicks chip

The chip is the most distinctive single primitive in the UI. It always tells the user, in human-readable terms, which Clicks are contributing to the recognition set right now.

**Visual:**
- Compact pill, ~16pt height, ~120-280pt width depending on contents
- Semi-transparent dark fill (rgba 0,0,0,0.45) with white text — readable against any viewfinder content
- Premium display face for Click names (this is one of the rare body-position places the display face appears — justified because it is the brand-defining moment that says "we know who you are right now")
- Click names separated by thin centred dot characters (·)
- Names truncate at ~12 characters with an ellipsis (e.g., *"Greenfield 3..."*)
- With 4+ active Clicks, shows the first two and *"+N more"* (e.g., *"Family · Greenfield 3B · +2 more"*)

**Tap behaviour:**

A tap opens a slide-up sheet (Apple modal presentation, medium detent). The sheet lists every Click the user has `can_capture` in, regardless of whether currently active. Each row shows:

| Column | Content |
|---|---|
| Toggle (right) | On/off; defaults to on for currently-active Clicks |
| Click name (large) | Premium display face |
| Premises (small) | e.g., *"Greenfield grounds"* or *"No premises"* |
| Member count | e.g., *"247 members"* |
| Role chip | *Admin* / *Capturer* / *Member* |

**Interaction:**
- Toggling off excludes that Click from the next capture's recognition set
- The sheet auto-dismisses on toggle change
- The chip updates immediately to reflect the new state
- Toggle state **persists through the next capture only**, then resets to "all on"
- This deliberate ephemerality matches the chip's purpose: it is for *exclusion under specific intent*, not for ongoing configuration. Ongoing capturer ACL changes happen in Click settings, not here.

**Live recompute:**

The chip's contents update live as the user moves through space:
- Walking out of a premises polygon → the affected Click's name animates out of the chip (200ms cross-fade)
- Walking back in → animates back in
- A new event premises activating mid-session → animates in
- An event premises auto-deactivating at its end datetime → animates out

The animation is subtle. Users should not be distracted by chip changes while framing a shot.

### 2.4 The signature obscuring motion

The motion has **three beats**, total ~850-1000ms for the default blur mode.

| Beat | Duration | Behaviour |
|---|---|---|
| 1. Detection | ~150ms | Thin brand-accent ring draws around an unrecognised face. Feels like a viewfinder confirming focus. |
| 2. Decision | ~200ms | Ring pulses once — subtle scale-and-fade, ~6% scale-up, eased. |
| 3. Obscuring | ~500-650ms | Gaussian blur ramps from 0 to full simultaneously with the ring fading out. |

**Icon mode variant** (when the Click is configured for icon obscuring instead of blur):

| Beat | Duration | Behaviour |
|---|---|---|
| 1. Detection | ~150ms | Same ring |
| 2. Decision | ~200ms | Same pulse |
| 3. Obscuring | ~300ms | Blur ramps briefly |
| 4. Icon | ~450ms cross-fade | Configured icon (emoji-style or simple shape) fades in over the blur |

Total ~1100ms for icon mode.

**Animate first appearance only.** Faces that are already obscured stay obscured in subsequent frames without re-animating. The motion is for the *moment of recognition*, not for ongoing tracking. A reasonable window for "first appearance" is ~5 seconds; a face leaving the frame and re-entering within 5 seconds is treated as the same face for animation purposes.

**Settings toggle: "Subtle obscuring transitions"** — reduces the entire motion to a 200ms straight fade with no ring. Default off. The full ritual is the brand default.

### 2.5 Shutter performance — load-bearing rule

The obscuring motion is **live-preview-only**. It never gates the shutter.

| Concern | Rule |
|---|---|
| Shutter latency | Same as Apple Camera (sub-100ms from tap to capture). The full-resolution frame is captured to memory the instant the shutter fires. |
| Mid-animation shutter | The recognition decision for each detected face is already resolved when the shutter event arrives — the live-preview animation reflects that decision but doesn't gate it. |
| Output frame | The captured frame is processed at full resolution against the resolved recognition decision. The user never sees a mid-transition frame in their committed output. |
| Memory hygiene | The unobscured full-resolution frame is obscured in memory and the working buffer zeroed the instant the obscured output is written. An encrypted copy of the original is sealed into the pocket at the same moment — ciphertext under a device-only key, kept for the Light-Table dwell so a missed face can be re-rendered, crypto-shredded on publish or discard. (Brief §6; [ADR-0005](adr/0005-capture-on-disk-posture.md).) |

This rule is the price of admission. If the obscuring animation ever blocks the shutter, the camera fails its primary value-comparison against Apple Camera, and the brand promise about responsiveness collapses.

### 2.6 Per-capture Click exclusion

Available in two places:

**Pre-shutter:** tap the active-Clicks chip → toggle a Click off in the slide-up sheet → take the photo.

**Post-shutter (review screen):** the review screen surfaces which Clicks contributed; tap to drop one for this specific capture before commit.

### 2.7 Post-shutter review screen

Briefly visible after every Mode A shutter press. Default duration: review screen presents and waits for user action; **auto-commits after 6 seconds if untouched**, with a settings toggle for explicit-commit-always. This is safe because the pipeline already fail-closes — if the user doesn't review, the worst case is over-obscuring, never under.

**Fail-closed when no Click is active.** When no Click is active, the camera fails closed — every detected face is obscured. This is consistent with the brief's fail-closed principle (when the pipeline can't decide, it obscures). Note this state is rare in practice: the user's home Click (their family) has no premises and is therefore always active for its owner, so the 0-active state only arises for a non-owner photographer standing outside every premises they have capture rights in. The viewfinder shows a brief hint such as *"No active Clicks here — all faces will be obscured"* so the photographer understands why everything is blurring.

```
+-----------------------------------------------+
|  < Back                              [...]    |
|                                               |
|        +-------------------------------+      |
|        |                               |      |
|        |     [ CAPTURED PHOTO ]        |      |
|        |   (with detection rings:      |      |
|        |    green = recognised         |      |
|        |    red   = obscured           |      |
|        |    yellow = ambiguous)        |      |
|        |                               |      |
|        +-------------------------------+      |
|                                               |
|   Active Clicks contributing:                 |
|   [x] Family       [x] Greenfield 3B          |
|                                               |
|        [ Retake ]         [ Commit ]          |
+-----------------------------------------------+
```

| Behaviour | Detail |
|---|---|
| Detection rings | Drawn around every detected face; colour-coded by status |
| Tap a face | Opens a small popover with override options ("Mark as recognised — expose this face" / "Mark as obscured" / "Re-enrol [name]" if known person) |
| Per-Click toggles | Same toggle behaviour as the active-Clicks chip; affects this capture only |
| Commit | Writes the obscured output to Photos and (if configured) to the Click's audit log |
| Retake | Discards the capture; returns to the viewfinder |
| Fail-closed | If any face is unresolved after the review timeout, default is to obscure it |

---

## 3. Onboarding flows

There are two onboarding flows: **generic** (fresh install, no invite link) and **abbreviated** (fresh install arriving via an invite link). They share the same screen library but differ in screen count and copy framing.

### 3.1 Generic onboarding (5 screens)

For a user who downloads the app from the App Store with no invite-link context. **One human = one account always** — no fork at signup based on personal vs school; the category fork happens at first-Click creation instead.

| Step | Screen | Notes |
|---|---|---|
| 1 | Email + magic link | Email-identifier sign-in via a Supabase magic link; no federated logins in v1. |
| 2 | Permissions | Combined explanation page: *"myClick needs Camera, Photos, and Location-when-using to work. We'll ask in three quick steps."* Then individual iOS system prompts in sequence. |
| 3 | Face ID app-lock | Standard iOS LAContext prompt; "set up later" available |
| 4 | Optional self-enrol biometric | Skip is prominent (full-width text button). Soft recommendation copy: *"Enrol your face if you want to be recognised in your own Clicks' photos. You can skip and add this later."* |
| 5 | Create your first Click → Click-creation fork | Triggers the category fork below |

After step 5, the user lands on the camera. From this point onward, the camera is the default home for every subsequent launch.

### 3.2 The Click-creation fork

A single question — *"What is this Click for?"* — with three category defaults. The category is a **defaults-presetter, not a lock**. All settings remain editable per Click.

| Category | Premises | Capturer ACL | Recognition scope | Symmetric/asymmetric |
|---|---|---|---|---|
| **My family** | None required | All adult members default to `can_capture` | Active anywhere | Symmetric |
| **A school or organisation** | Required | Admin + admin-selected staff only | Gated to inside premises | Asymmetric; audit log surfaced in UI |
| **A peer cohort** (class, team, friend circle) | Optional | All adult members default to `can_capture` | Active inside premises if set; else anywhere | Symmetric; open invite link as default distribution mode |

**No special "institutional account" type exists.** A school is just an account whose first Click is in the "School or organisation" category. Volume pricing is self-enforcing through the photographer-licence model; no manual approval gate sits between an individual signing up and a school setting up.

### 3.3 Abbreviated onboarding (invite-link landing)

When a user arrives via a Universal Link from an invite (typically tapped from WhatsApp, iMessage, or email), the onboarding is **5 screens** but stripped of generic Click-creation friction. Every screen carries a **persistent context chip at the top**:

```
[ < Joining: Greenfield Admin Photos ]
```

| Step | Screen | Notes |
|---|---|---|
| 1 | Email + magic link | Same as generic |
| 2 | Permissions | Same combined explanation + sequence |
| 3 | Face ID app-lock | Same |
| 4 | Add your children (skippable) | Inline 15-second face-sweep per child. Contextual copy: *"We need to set up the face of each child you want to opt into this Click. You can add more later."* Skip lands on step 5 with the "no children enrolled" state. |
| 5 | Join screen (§4.3) | Auto-presents with enrolled children listed as toggles |

**Deliberately stripped:**
- No "create your first Click" step (the user already has a Click they're joining)
- No optional adult self-enrol step (irrelevant to the consent moment; adults can self-enrol later from Settings)
- No welcome/explainer screens (the `/join` landing page already previewed what the user is opting into — §4.1)

**Edge cases:**
- Already-installed user opens an invite link: skips steps 1-3, lands on step 4 (or step 5 if children already enrolled)
- User with no children: step 5 shows an empty-state with inline *"Add Child"* affordance
- Apple Family Sharing relationships: licence inheritance applies, but consent does NOT inherit — each parent opts in their own children explicitly

---

## 4. The invite and join flow

This is the consent moment that anchors the school use case. Legal load-bearing; brand load-bearing (the school's brand is associated with myClick's by composition); copy load-bearing (see copy guide §5).

### 4.1 The link preview (OG card)

The link preview that appears in WhatsApp / iMessage / email when an invite link is shared.

**Server-blind constraint** (see the canonical invite design, [`superpowers/specs/2026-06-28-universal-link-invite-design.md`](superpowers/specs/2026-06-28-universal-link-invite-design.md) §8): the Click name and inviter name travel only inside the link's own `c` / `i` query parameters and are **never sent to myClick's server**. So the OG card is **not** rendered per-Click server-side — a dynamic card would require the server to read the Click / school names, which would break server-blindness. The OG card is a **static, generic, brand-level card** carrying no Click or school data.

The **personalised** "*&lt;inviter&gt; invited you to &lt;Click&gt;*" preview is rendered **client-side on the `/join` landing page** (§4.2) by decoding the `c` / `i` params in the browser — no server call. That is where the recipient sees the school and Click names, not in the OG card.

| OG field | Content (static template — no dynamic Click data) |
|---|---|
| `og:title` | *"You've been invited to a Click on myClick"* |
| `og:description` | *"Privacy-first photography — the children you opt in are recognised, everyone else stays anonymous. Free for parents. Tap to open."* |
| `og:image` | Brand-led card: myClick wordmark, neutral background with a single brand line, *"Free for parents"* pill. No school or Click name (server-blind). |
| `og:url` | `myclick.camera/join?code=<token>&c=<clickName>&i=<inviterName>` (the `c` / `i` values are opaque to the server; decoded only in the browser or the app) |

**Image rendering constraints:**
- Must render legibly at ~80px height (WhatsApp's mobile preview)
- Wordmark and *"Free for parents"* pill must be legible at that scale
- The card is fully static — there is no dynamic per-Click content to render

### 4.2 The Universal Link landing

One link is shared: `https://myclick.camera/join?code=<token>&c=<clickName>&i=<inviterName>`.

- **App installed.** iOS routes the tap straight to the app via the `applinks:myclick.camera` Universal Link association — no browser, no extra tap — and the app opens the join screen (§4.3).
- **App not installed.** iOS opens `myclick.camera/join` in the browser. The page previews the invite client-side from the link's params (§4.1), offers a **"Get myClick"** button (a public TestFlight link pre-launch, the App Store URL at launch), and a small "Already have myClick? Tap to join" `myclick://join` fallback. After installing, the recipient **taps the same link again** and it opens in the app.

**That second tap is a deliberate, honest cost, not an oversight.** iOS does not carry a link's parameters through an App Store install, so a fresh install cannot remember which Click the user came from. The two zero-tap shortcuts that would avoid it are both rejected: **cookie / clipboard deferred-deep-link bridges** (clunky, and for a privacy product they read as creepy) and **fingerprint-matching SDKs** like Branch / Adjust (third-party tracking — disqualified outright). The accepted zero-tap path is a **deferred App Clip**, which removes the last tap for brand-new recipients but only works once the app is live on the App Store; it is sequenced to launch. See the canonical invite design [`superpowers/specs/2026-06-28-universal-link-invite-design.md`](superpowers/specs/2026-06-28-universal-link-invite-design.md) §3–§4 and §9.

> **Superseded note.** An earlier draft of this section described a cookie-based deferred deep link and a server-rendered per-Click OG card. Both were walked back: cookies / clipboard are disqualified above, and a per-Click server-rendered card would break server-blindness (§4.1). The current design is one server-blind universal link with a second tap, App Clip to follow.

### 4.3 The join screen (the consent moment)

The screen presented at the end of abbreviated onboarding (or immediately if the user is already installed and signed in).

```
+-----------------------------------------------+
|  < Joining: Greenfield Admin Photos           |
|                                               |
|  Join Greenfield Admin Photos                 |   <- H1, premium display face
|  Invited by Greenfield Primary School         |   <- subtitle
|                                               |
|  [icon] School Click                          |
|  [icon] Premises: Greenfield grounds          |   <- context strip
|  [icon] Captured by school staff only         |
|                                               |
|  Greenfield Primary School wants to           |
|  recognise your children in photos taken      |   <- consent headline (H2)
|  on school grounds, so they appear            |   <- premium display face
|  visible in school photos while other         |
|  children are kept anonymous.                 |
|                                               |
|  +---------------------------------------+    |
|  | Your role: subject contributor        |    |
|  | [do]  Your children appear in the     |    |
|  |       school's photos                 |    |
|  | [avoid] You don't take photos under   |    |   <- "Your role" card
|  |         this Click                    |    |
|  | [do]  You can withdraw consent for    |    |
|  |       any child at any time           |    |
|  +---------------------------------------+    |
|                                               |
|  There's no cost to opt your children in      |
|  - the school covers their photographers.     |
|                                               |
|  [ ] Sam (Grade 3) - include Sam in this Click|
|  [ ] Lily (Grade 1) - include Lily in this... |
|  [ ] Carl (myself) - include me as a subject  |
|                                               |
|  +-----------------------------------------+  |
|  | By accepting, you're letting Greenfield |  |
|  | Primary School recognise Sam in photos  |  |
|  | taken on Greenfield Primary School      |  |   <- 5s read-back
|  | grounds. You can change your mind at    |  |
|  | any time.                               |  |
|  | -----------------------                 |  |   <- progress line
|  +-----------------------------------------+  |
|                                               |
|  > How myClick handles these photos           |   <- expandable
|                                               |
|  [          Accept and join          ]        |   <- primary CTA
|                                               |
|  Or decline - your child won't be in this... |   <- secondary text link
+-----------------------------------------------+
```

**Sections, top to bottom:**

| Block | Behaviour |
|---|---|
| Header (H1, premium display face) | *"Join Greenfield Admin Photos"* |
| Subtitle | *"Invited by Greenfield Primary School"* |
| Context strip (three chips with icons) | School Click \| Premises: Greenfield grounds \| Captured by school staff only |
| Consent headline (H2, premium display face, two lines max) | *"Greenfield Primary School wants to recognise your children in photos taken on school grounds, so they appear visible in school photos while other children are kept anonymous."* |
| Your role card (bordered) | Three-line role explanation with do/avoid markers (see copy guide for the symbol convention) |
| Reassurance line (small, below role card) | *"There's no cost to opt your children in — the school covers their photographers."* |
| Per-child consent toggles | One row per enrolled child + one row for the adult themselves. **All default OFF**; user must affirmatively tick. |
| 5-second read-back | Appears once at least one toggle is on. Names the consented children dynamically. Updates dynamically as toggles flip. Accept button is disabled until the 5-second line completes. |
| Expandable section (collapsed by default) | *"▸ How myClick handles these photos"* — plain-English explanation of no-storage, encryption, forward-only revocation, no resale |
| Accept button (full width, primary) | *"Accept and join"* |
| Decline link (small text below button) | *"Or decline — your child won't be in this Click"* |

**The 5-second read-back mechanics:**
- A horizontal line under the read-back text fills from left to right over exactly 5000ms
- During fill, the Accept button is disabled (visible but greyed)
- After fill completes, the Accept button enables with a subtle pulse (one cycle, ~400ms)
- If the user changes any toggle during the fill, the line resets to zero and refills
- This produces the audit-loggable consent moment per Brief Decision #14

### 4.4 Per-child consent toggle ordering

Children are listed in the order they were enrolled on this account. The adult-themselves row, when shown, is always last and labelled *"[Name] (myself) — include me as a subject too"*.

### 4.5 Empty state: no children enrolled

If the user reached the join screen via the abbreviated flow but skipped step 4 (or has no children enrolled yet), the toggle area shows:

```
You haven't added any children yet.
[ + Add a child ]   [ Continue without enrolling ]
```

"Add a child" launches an inline enrolment sheet; the join screen state is preserved underneath. "Continue without enrolling" allows the adult to join as authenticated-only (their own toggle becomes the only one shown).

---

## 5. The admin's daily surfaces

This section covers the school admin's primary working surfaces: the approval queue, the Click detail page, settings, and event-premises management.

### 5.1 The admin approval queue (deferred — optional strict gate)

> **Model note (ADR-0018, 2026-06-27).** Guardian opt-in is now **immediate and authoritative** — a guardian opting their own child into a Click does **not** wait behind an admin approval gate, and the admin curates the roster by **removal** after the fact (the new `admin_remove_person`), not by pre-approval. The approval queue below describes an **optional, off-by-default, per-Click "require approval for new children" gate** that is **deferred** (not built in v1.0) for institutions that genuinely need to vet before a child appears. It is *not* the default for organisation Clicks. The mocks here are the design for that deferred gate; the live default is curate-by-removal. See [ADR-0018](adr/0018-guardian-optin-immediate-admin-curates-by-removal.md).

When the optional approval gate is enabled on a Click, incoming opt-ins land here. Admins navigate via the pending-state badge on the Manage tab → Click detail page → pending approvals banner.

```
+--------------------------------------------------+
|  < Pending approvals - Greenfield Admin Photos   |
|  47 awaiting your review                         |
|                                                  |
|  [ Select all ] [Approve sel] [Reject sel] ...   |
|  Sort: Most recent v       Filter: All v         |
|  -------------------------------------------     |
|  [x] Anna Hendriks            2 hours ago   ... |
|      Opting in: Sam (Gr 3), Lily (Gr 1)         |
|  -------------------------------------------     |
|  [ ] Pieter Botha   [!] Name not in roster   ...|
|      Opting in: Jana (Gr 5)                     |
|  -------------------------------------------     |
|  [x] Suzanne Marais           5 hours ago    ... |
|      Opting in: Hugo (Gr 2)                     |
|  -------------------------------------------     |
|  ...                                             |
+--------------------------------------------------+
```

| Element | Behaviour |
|---|---|
| Header | Click name + count badge |
| Action bar | Select all / Approve selected / Reject selected; Sort dropdown (Most recent / Oldest / Flagged first); Filter dropdown (All / Flagged / Unflagged / Stale) |
| Per-row checkbox | Multi-select for bulk actions |
| Parent name + time ago | Primary row content |
| Warning indicator | [!] on outlier rows; tap the indicator for the flag reason |
| Children indented | *"Opting in: Sam (Gr 3), Lily (Gr 1)"* |
| ⋯ menu (right) | Per-row Approve / Reject / View detail |

**Outlier flags surfaced automatically:**

| Flag | Trigger |
|---|---|
| *Name not in roster* | Only if an optional parent-roster CSV has been uploaded (v1.1 feature; v1.0 silently skips this check) |
| *Multiple joins from same account in 24h* | More than 3 join requests from the same account ID across all the school's Clicks within 24h |
| *Account < 1 day old* | The opting-in account was created within the last 24 hours |
| *No flags* | Bulk-approve candidate; not surfaced visually |

**Bulk action flow:**

1. Tap *"Select all"* → all rows selected
2. The header chip updates: *"47 selected"*
3. Optionally tap *"Unflagged only"* in Filter → flagged rows deselect
4. Tap *"Approve selected"* → confirmation sheet: *"Approve 41 opt-ins? Parents will be notified."*
5. Confirm → admin returns to the queue, now showing the 6 remaining flagged rows for individual review

**Per-row detail view** (tap a row, not the checkbox):

- Parent contact (name, email if available)
- Children being opted in (name, grade)
- Account age
- Other Clicks this parent has joined within the school
- Approve / Reject buttons with reason templates

**Reject mechanics:**

Three template reasons with soft framing (per copy guide):

- *"Couldn't verify you as a current parent at our school"*
- *"Child not enrolled at our school"*
- *"Please contact the school office for verification"*

Plus a free-text *"Other"* option. The reason is sent to the parent via push + email along with the rejection notification, and includes a *"Resubmit"* path.

**Stale-join surfacing:**

Items pending for >7 days surface in the school's dashboard as a separate count: *"3 opt-ins waiting longer than a week"*. This is informational; no automatic action.

### 5.2 The Click detail page

The admin's primary working surface for any Click. Long-scroll-with-sections layout (Apple-native idiom), with sections ordered by daily-rhythm frequency — most-frequent at the top.

```
+--------------------------------------------------+
|  <                                          ...  |
|  Greenfield Admin Photos                         |   <- H1, premium display
|  Institutional Click - 247 members - Admin       |
|                                                  |
|  [!] 3 pending approvals >                       |   <- banner (if any)
|                                                  |
|  [Import] [Add event] [Invite] [Capturers]       |   <- quick actions
|                                                  |
|  Members (247)                                >  |
|  Anna Hendriks, Pieter Botha, +245 more          |
|                                                  |
|  Premises                                        |
|  Permanent: Greenfield grounds                   |
|  Upcoming events:                                |
|    Sports Day at Crestwood - 30 May              |
|    Year 7 Camp - 12-16 Sep                       |
|  [ + Add event premises ]                        |
|                                                  |
|  Capturers (5)                                >  |
|  Susan Volkmer, James Pieters, +3 more           |
|                                                  |
|  Recent activity                                 |
|  Anna H. opted Sam in - 2h ago                   |
|  Sports Day premises added - yesterday           |
|  3 photos processed (Mode B) - yesterday         |
|                                                  |
|  Settings                                     >  |
+--------------------------------------------------+
```

| Section | Behaviour | Notes |
|---|---|---|
| Header | Back arrow + Click name (premium display face) + ⋯ menu | Subline shows category, member count, user's role |
| Pending approvals banner | Only present if count > 0; full-width strip with brand accent border; tap drills into queue (§5.1) | Highest visual priority on the page |
| Quick actions row | Four buttons: Import photos / Add event premises / Invite a member / Manage capturers | Most-frequent actions surfaced |
| Members section | Header with chevron; collapsed shows first 2 names + "+N more"; tap drills to full list with search/filter | Long-press a name for quick remove/role change |
| Premises section | Lists permanent premises first, then upcoming events with dates; *"+ Add event premises"* affordance inline | Tap a premises to edit/view |
| Capturers section | Lists names; tap drills to capturer ACL screen with licence assignment | Two-sided grant flow lives here |
| Recent activity | Last 3-5 events with timestamps and human-readable phrasing | Tap to drill into full activity feed (§5.4) |
| Settings | Bottom of page (low-traffic but findable) | Tap drills to settings panel (§5.3) |

### 5.3 Settings + danger zone

Sits at the bottom of the Click detail page. Standard iOS settings idiom.

```
< Settings: Greenfield Admin Photos

BASICS
Click name                   Greenfield Admin Photos >
Description                  Whole-school marketing >
Category                     School or organisation
                             (set at creation; read-only)

BEHAVIOUR
Admin approval               [On]
Invite link expiry           30 days >
Default per-event consent    [Opt-in by default] >

CAPTURERS
Default can_capture policy   Admin + selected staff >

DANGER ZONE
Archive this Click           >
Delete this Click            >
```

| Setting | Behaviour |
|---|---|
| Click name | Editable inline; tap to open keyboard sheet |
| Description | Optional; same edit pattern |
| Category | **Read-only after creation** (categorical defaults can't be re-rolled; individual settings remain editable) |
| Admin approval | Toggle; default ON for Organisation, OFF for others |
| Invite link expiry | Picker: 1 day / 7 days / 30 days / Never |
| Default per-event consent | Picker: Opt-in by default / Opt-out by default (advanced; defaults to Opt-in for the implicit-consent-extension model) |
| Default can_capture policy | Picker: Admin only / Staff-selected / Open to all members |
| Archive Click | Reversible but pauses recognition + stops captures; preserves audit log; **2-tap confirm** |
| Delete Click | Terminal after 30-day soft-delete; **3-tap confirm + typed Click-name confirmation** as final gate |

**Archive vs Delete:**

| Action | Reversible | What happens | Confirm gate |
|---|---|---|---|
| Archive | Yes (unarchive in settings) | Recognition pauses; captures rejected; members can still view the Click and audit log | Two-tap: tap *"Archive"*, then tap *"Confirm archive"* |
| Delete | No (terminal after 30-day soft-delete window) | Click enters soft-delete; members see *"Click archived by admin — will be permanently removed in 30 days"*; admin sees a *"Restore"* option for 30 days; after 30 days, all encrypted data is wiped and the Click is gone | Three-tap: tap *"Delete"*, tap *"Confirm delete"*, type the Click name exactly to enable a final *"Delete forever"* button |

### 5.4 The activity feed

Tap *"Recent activity"* on the Click detail page → full chronological audit log.

| Element | Behaviour |
|---|---|
| Default scroll | Newest events at top; scrolls back over time |
| Per-event row | Actor + action + target + timestamp (relative for last 24h, absolute thereafter) |
| Filters (chip row at top) | All / Just consent events / Just captures / Just admin actions |
| Export to CSV | Available for Organisation Clicks only; lands as a .csv in Files via share sheet |
| Retention | 7 years (Organisation Clicks) / 2 years (My Family + Peer cohort Clicks) |

Per copy guide: events read in plain English. *"Anna Hendriks opted Sam in"* rather than *"User_8472 created consent_record c-3a91"*.

### 5.5 Adding an event premises

Tap *"+ Add event premises"* in the Premises section → wizard, 5 steps:

| Step | Field |
|---|---|
| 1 | Event name (free text). *"e.g., Sports Day at Crestwood"* placeholder. |
| 2 | Start date + time + End date + time (date pickers; default start = next 8:00am, default end = same day 18:00) |
| 3 | Draw polygon on map. MapKit view; tap to add vertices; minimum 3 vertices to confirm. Search bar for venue lookup (*"Crestwood Primary"* → centres map). |
| 4 | Review parent notification copy (templated, editable). Default text per copy guide: *"Greenfield Admin Photos extended for [event name] on [date]. Your child's opt-in covers this event. Tap to manage."* |
| 5 | Confirm summary screen: event name, window, polygon preview, notification preview, parent count to be notified. Single *"Add event premises and notify"* button. |

On confirm: the event premises activates immediately if its window is current, or activates at the start datetime if future. Push notifications fire to all Click members within 30 seconds.

**Editing or extending an existing event premises:**

Tap an event in the Premises section → detail view with edit options. Extending the end datetime triggers a re-notification: *"Sports Day at Crestwood extended to 19:00. Tap to manage."*

---

## 6. Mode B — batch photo processing

This is the school workflow's primary surface. Schools commission professional photographers (DSLR shoots, often hundreds of photos per event); the photographer hands over a batch; the school's marketing officer processes the batch through myClick to produce obscured output for publication.

### 6.1 Entry points

Four supported entry paths, in priority order:

| Priority | Entry | Notes |
|---|---|---|
| Primary | Share-sheet from Files / Photos / AirDrop | Most school workflows; photographer AirDrops or hands over via Files |
| Secondary | Bottom mode picker on home screen → *"Import"* | The visible-from-camera path |
| Secondary | Inside a Click's detail page → quick action *"Import photos"* | Opens the same automatic-context importer; the page does not pre-select or constrain the recognition union |
| Tertiary | Files app long-press → *"Open in myClick"* | Standard iOS Open-In pattern |

For the primary path: when myClick is selected as the share-sheet destination, the app launches directly into Mode B's import warm-up (skipping the home screen entirely). All entry paths use the same automatic context resolution.

### 6.2 Automatic recognition context — batch snapshot

When the operator starts the batch, myClick resolves the recognition context from:

- the signed-in photographer's Click memberships;
- only `can_capture` grants the photographer has accepted;
- only Clicks active at the device's current premises; and
- every unrestricted Click covered by an accepted grant.

There is no manual Click picker, suggestion dropdown, or per-photo context override. EXIF GPS and timestamps may be preserved as source metadata, but they do not select or expand the recognition roster.

The resolved union is frozen when the batch starts. Moving premises or changing membership or capture grants during processing does not alter the in-progress batch; the next batch resolves a fresh snapshot.

If myClick cannot establish a safe premises context or load the required roster snapshot, processing does not start. The error names the missing context and offers retry or cancel; it never falls back to a partial or manually selected roster.

### 6.3 Processing UX

Once started, processing runs in the background.

| Element | Behaviour |
|---|---|
| Progress bar | Pinned to the top of the app (visible across navigation); shows percentage + count |
| Foreground vs background | Admin can navigate elsewhere in the app while processing continues |
| App-backgrounding | iOS background-execution window (~30s) honoured; if exceeded, processing pauses cleanly and resumes on next open |
| Per-photo errors | Flagged inline in the eventual review; corruption / unsupported format / hardware failures |
| Completion | Push notification: *"132 photos processed — 5 need review"* (or *"all processed cleanly"* if no flags) |

### 6.4 Review-by-grid

After processing completes, the admin lands on a grid view of all processed photos.

```
+--------------------------------------------------+
|  < Greenfield Admin Photos - 132 processed       |
|                                                  |
|  Filter: [ Flagged only v ]    Sort: Newest v    |
|                                                  |
|  [thumb] [thumb] [thumb] [thumb] [thumb]         |
|   [!]            [!]                             |
|  [thumb] [thumb] [thumb] [thumb] [thumb]         |
|                  [!]    [!]                      |
|  ...                                             |
|                                                  |
|  [ Select all ] [Accept sel] [Skip] [Re-process] |
+--------------------------------------------------+
```

| Element | Behaviour |
|---|---|
| Default filter | *"Flagged only"* — typically 5-20 thumbnails out of hundreds |
| Filter options | All / Flagged only / By status (recognised / obscured / error) |
| Thumbnail status indicators | Green tick = clean; yellow flag = ambiguity; red flag = error |
| Bulk action bar | Select all / Accept selected / Skip selected / Mark for re-process |

**Flag reasons** (shown when tapping a flagged thumbnail):

- *Low-confidence detection*
- *Known-opted-in child not recognised*
- *No face detected in frame but body-segment-detected motion*
- *Multiple ambiguous matches*

### 6.5 Single-photo review

Tap any thumbnail → full-screen photo with obscuring applied.

| Element | Behaviour |
|---|---|
| Photo display | Full-bleed; pinch-zoom enabled |
| Face-detection rings | Overlaid on every detected face, colour-coded by status |
| Tap a face | Override popover: *"Mark as recognised — expose [child name]"* / *"Mark as obscured"* / *"Re-enrol [name]"* |
| Tap undetected face area | Affordance: *"Add manual obscure here"* → draw oval/rect → applied to output |
| Override audit log | Every override logged with admin's user-id + timestamp + before/after status; survives into the EXIF stamp |

After all flagged photos are resolved (or explicitly skipped), the admin returns to the grid. A persistent *"Export 132 photos"* CTA at the bottom of the grid bulk-commits.

### 6.6 Output destinations

The completion screen lets the admin route output to one or more destinations simultaneously.

```
+--------------------------------------------------+
|  132 photos processed                            |
|                                                  |
|  [do] 127 photos completed cleanly               |
|  [!]  5 photos need review                       |
|                                                  |
|  Export to:                                      |
|  [x] Files: /myClick Exports/Greenfield...       |
|  [ ] Photos: "Greenfield Admin Photos" album     |
|  [ ] Share sheet                                 |
|                                                  |
|       [      Export 127 photos      ]            |
|       [    Review 5 flagged photos    ]          |
+--------------------------------------------------+
```

| Destination | Default | Path | GPS metadata |
|---|---|---|---|
| **Files folder** (primary) | On | `/myClick Exports/<Click name>/<event premises name OR yyyy-mm-dd>/<original filename>_myClick.jpg` | **Preserved** (audit context) |
| Apple Photos album per Click (secondary) | Off | Album name = Click name; sub-album per event premises | **Stripped** (consumer-facing default) |
| iOS share sheet (tertiary) | Off | User picks routing (AirDrop, email, etc.) at export time | **Preserved** (user takes responsibility) |

All three can run simultaneously by ticking multiple boxes.

### 6.7 EXIF audit stamp

Embedded in `user-comment` and `ImageDescription` EXIF fields on every output file:

```
Processed via myClick · Click: <click-uuid-prefix> · v1.0
Premises: Sports Day at Crestwood (event)
Date: 2026-05-30T14:23:18Z
Recognised: 3 children opted in
```

When any face was manually overridden during single-photo review, a second line appends:

```
Overrides: 1 face exposed by override
```

This audit trail survives into the school's CMS (Squarespace, WordPress, custom newsletter tools) without modification.

---

## 7. Notifications and edge cases

### 7.1 Push notifications

The notification surface is the brand's voice reaching users when the app is closed. Per copy guide: brief, factual, no exclamation marks.

| Trigger | Title | Body | Tap action |
|---|---|---|---|
| Opt-in approved | *"You're in: Greenfield Admin Photos"* | *"Sam and Lily are now part of the school's photo recognition. Tap to see."* | Open Click detail page |
| Opt-in rejected | *"Greenfield Admin Photos: not approved"* | Reason text + *"Tap to see options"* | Open Click status page with Resubmit |
| Event premises added | *"Greenfield Admin Photos extended for Sports Day at Crestwood, 30 May"* | *"Your child's opt-in covers this event. Tap to manage."* | Open event premises detail with per-child toggle |
| Capturer grant offered | *"Anna at Greenfield wants you to be a photographer"* | *"You'll need a photographer licence. Tap to review."* | Open capturer grant acceptance screen |
| Batch processing complete | *"132 photos processed"* | *"5 need review."* OR *"All processed cleanly."* | Open Mode B review grid |
| Co-parent claim filed | *"A co-parent claim was filed on Sam"* | *"Recognition is paused while the school office reviews. Tap for details."* | Open Sam's profile with claim status |
| Re-enrolment reminder | *"Time to re-enrol Sam's face"* | *"Kids' faces change. A 15-second re-enrol keeps recognition reliable."* | Open enrolment sheet for Sam |
| Trial expiring | *"Your photographer licence trial ends in 3 days"* | *"Tap to keep capturing in your shared Clicks."* | Open subscription screen |

### 7.2 In-app post-approval toast

When an approval push fires while the app is open, in addition to the push notification, a subtle in-app toast appears on the next view-transition:

> *"You're in. Greenfield Admin Photos."*

| Detail | Spec |
|---|---|
| Duration | ~3 seconds |
| Dismiss | Tap-to-dismiss or auto-dismiss |
| Position | Top of screen, below status bar |
| Style | Brand-accent border, white fill, premium display face for "You're in." |

### 7.3 Post-join Click status states (parent-facing)

In the Manage tab, the Click row shows different status text depending on state:

| State | Status text shown on Click row |
|---|---|
| Approved | *"Member · Sam, Lily opted in"* |
| Pending | *"Pending approval since [date]"* (with badge after 7 days) |
| Pending >7 days | Same row + soft nudge: *"Still waiting? You can contact the school office to follow up."* |
| Rejected | *"Not approved — tap to see reason"* |

### 7.4 Edge cases

Each edge case below has been considered explicitly and a behaviour locked.

| Case | Behaviour |
|---|---|
| Already a member of the Click, tap invite link again | Routes to the Click detail page with a soft message: *"You're already in this Click."* No re-onboarding. |
| Expired invite link | Lands on a static page: *"This invite has expired. Contact the school office for a new link."* |
| Declined an invite, then reconsidered | The original invite link is still valid (unless explicitly revoked by admin). Re-tap takes the user back through the join flow. |
| Multiple invites from the same school | Each Click invite is independent; the user joins each separately. The Manage tab groups them under the school's name. |
| Multi-Apple-ID household | Each Apple ID is a separate myClick account. Two parents with two Apple IDs each opt in independently. |
| No children enrolled (arrived at join screen) | Empty-state with inline *"Add a child"* affordance (§4.5). |
| Apple Family Sharing applies to licence inheritance | Yes — a single paid photographer licence extends to up to 6 iCloud-Family members per Apple's standard mechanism. |
| Apple Family Sharing applies to opt-in consent | **No** — each parent opts in their own children explicitly. Consent does not inherit through Family Sharing. |
| Click admin offline when admin-approval is required | Queue piles up; pending-state badge on admin's Manage tab; stale-join surfacing after 7 days. No automatic approval, ever. |
| User loses phone (lost-device recovery) | Sign in on new device with Apple ID → iCloud Keychain restores encryption keys → encrypted embeddings sync down → user re-enrols Face ID app-lock on new device. |
| Co-parent claim filed | Recognition for the affected child pauses globally; new captures reject; user notified via push + email; manual email-to-support resolution in v1.0 (self-service portal in v2). |

---

## 8. Reference: the active-Clicks chip behaviour matrix

The active-Clicks chip is the most distinctive UI primitive in myClick. This reference table consolidates every behaviour that affects it across the app.

### 8.1 What contributes to chip contents

For each Click the user has `can_capture` in, the system evaluates whether the Click is "active right now":

| Click condition | Active? | Notes |
|---|---|---|
| Has at least one permanent premises AND user is inside one of those polygons | **Yes** | Standard institutional case |
| Has at least one event premises currently within its time window AND user is inside that polygon | **Yes** | Sports day, camp, eisteddfod |
| Has no premises (unrestricted scope) | **Yes** | Typical family Click |
| Has premises but user is outside all of them | **No** | School Click when user is at home |
| Has only event premises and user is inside one but it's outside the time window | **No** | E.g., walking past Crestwood the day before the event |
| User has manually toggled this Click off in the chip's slide-up sheet | **No** (for next capture only) | Resets after capture |

The chip shows the **union** of all currently-active Clicks the user has `can_capture` in.

### 8.2 Display rules

| Active Click count | Chip displays |
|---|---|
| 0 | Chip hidden; the camera **fails closed** — every detected face is obscured. Viewfinder shows a subtle hint instead: *"No active Clicks here — all faces will be obscured"* |
| 1 | Single Click name |
| 2 | Both names separated by · |
| 3 | All three names separated by · (only if total chip width ≤ ~280pt; else falls through to "+N more") |
| 4+ | First two names + *"+N more"* |
| Any | Names truncate at ~12 chars with ellipsis |

### 8.3 Live behaviour

| Trigger | Chip behaviour |
|---|---|
| User walks into a permanent premises | Click name fades in (200ms cross-fade) |
| User walks out of a permanent premises | Click name fades out |
| Event premises window opens (admin set start datetime hits) | Click name fades in if user is inside its polygon |
| Event premises window closes (end datetime hits) | Click name fades out |
| Admin grants user `can_capture` in a new Click (and user accepts) | Click name appears if currently active |
| Admin revokes user's `can_capture` | Click name disappears immediately |
| User taps chip → toggles a Click off in the sheet | Click name disappears (greyed in sheet) until next capture commits, then re-evaluates |
| User dismisses sheet without changes | Chip unchanged |

### 8.4 Performance constraints

| Constraint | Spec |
|---|---|
| Chip recompute frequency | At most once per 1000ms (GPS polling cadence) plus on app-open and on capture |
| Animation budget | 200ms per name fade; never block input |
| GPS accuracy | iOS *Best for Navigation* equivalent only while the camera is foreground; falls back to *Best* when in other views |

---

## 9. Implementation notes for engineering

### 9.1 Platform targets

| Constraint | Spec |
|---|---|
| Platform | Native Swift + SwiftUI, iOS only at v1.0 |
| Minimum device | iPhone 12 / iOS 17+ (per Brief §9; older devices: *"app not compatible"*) |
| iPad support | Yes, for the institutional Mode B workflow (the marketing-officer's working surface) |
| Frame rate target (viewfinder) | 15-20fps live preview with obscuring overlay (per Brief) |
| Shutter latency target | Sub-100ms tap-to-capture, matching Apple Camera |

### 9.2 Frameworks

| Concern | Framework |
|---|---|
| Camera capture | AVFoundation |
| Face detection | Vision (VNDetectFaceRectanglesRequest + VNDetectFaceLandmarksRequest) |
| Face embedding / matching | Apple's on-device Neural Engine via Core ML or Apple's higher-level Vision face APIs as appropriate |
| Map rendering (premises drawing) | MapKit |
| Universal Links | iOS Associated Domains via apple-app-site-association on myclick.camera |
| Email magic link | Supabase Auth |
| Face ID app-lock | LocalAuthentication (LAContext) |
| StoreKit (licences) | StoreKit 2 |
| Background processing | BackgroundTasks (BGProcessingTaskRequest for Mode B batch resume) |
| Encrypted key storage | Keychain Services + Secure Enclave key generation; iCloud Keychain for escrow |

### 9.3 Performance budgets

| Surface | Budget |
|---|---|
| Camera launch from cold | ≤ 800ms (matches Apple Camera's perceived launch) |
| Camera launch from background | ≤ 200ms |
| First face detection ring drawn after viewfinder activates | ≤ 200ms after first eligible frame |
| Shutter latency | ≤ 100ms tap-to-capture |
| Mode B per-photo processing (HEIC / JPEG, average ~12MP) | ≤ 2 seconds on iPhone 12 baseline |
| Mode B batch of 200 photos | Should complete within typical school marketing session (< 8 minutes target) |
| Active-Clicks chip GPS recompute | At most every 1000ms |

### 9.4 State and persistence

| Concern | Spec |
|---|---|
| Mode A original frame | Obscured in memory, working buffer zeroed; an encrypted copy of the original is sealed into the pocket for the Light-Table dwell (unbounded — no age expiry) and crypto-shredded on publish or discard |
| Mode B imported original | The source file stays where it is (Files, Photos, etc.); myClick obscures in memory and seals its own encrypted copy of the original into the same pocket a capture uses, on the identical seal path, crypto-shredded on publish or discard |
| Output files | Per §6.6 destinations |
| Face embeddings | Encrypted in Secure Enclave-derived keys; synced via E2EE to server as opaque ciphertext |
| Audit log | Encrypted on device; synced to server for Organisation Clicks (per retention table §5.4) |
| Active-Clicks chip state (per-capture toggles) | In-memory only; reset on capture commit |

### 9.5 Accessibility

| Surface | Affordance |
|---|---|
| VoiceOver | All surfaces; specific labels for the active-Clicks chip *"Active Clicks: Family, Greenfield 3B. Double-tap to manage."* |
| Dynamic Type | Body copy scales; H1 / H2 in the premium display face also scales (test at largest accessibility size) |
| Reduce Motion | Honoured: obscuring motion falls back to the same 200ms straight fade as the "Subtle obscuring transitions" setting; chip cross-fades fall back to instant swap |
| Increase Contrast | Status colours shift to higher-contrast variants; brand accent darkens by ~15% |
| Hearing accessibility | Audio disclosure banner in viewfinder remains visible (not audio-only) |

### 9.6 Privacy guarantees enforced at code-level

These are not UI affordances — they are invariants the codebase has to enforce.

| Guarantee | Enforcement |
|---|---|
| No recoverable cleartext original ever persists (Mode A) | Single code path from AVCapturePhotoOutput → in-memory obscuring → encrypted write of the obscured output. The unobscured original is written only through the pocket's seal path — AES-GCM under a per-item key wrapped by a non-syncing, device-only Keychain key, `NSFileProtectionComplete`, excluded from backup. No unencrypted write of the unobscured frame anywhere in the call graph; it is never handed to a caching system service and never reaches Photos; crypto-shredded on publish or discard ([ADR-0005](adr/0005-capture-on-disk-posture.md)) |
| No recoverable cleartext original ever persists (Mode B) | The importer calls the *identical* seal function the camera calls — there is no separate Mode B persistence path to audit. We never write a cleartext copy of the source into our sandbox; the sealed original never leaves the device, never reaches Photos, and is crypto-shredded on publish or discard |
| No persistent biometric for unconsented faces | Embedding computation for a face is in-memory; if no match in active rosters, the embedding buffer is zeroed before the function returns |
| Server cannot decrypt embeddings | Per-account Secure Enclave key; per-Click ratchet for group keys; server never sees plaintext |

---

## 10. Decisions made autonomously by this sub-agent

This section enumerates every extrapolation made beyond the explicit decisions Carl locked during the grilling. Each item is flagged for Carl to confirm, push back on, or refine in the next session.

1. **Charcoal placeholder for brand accent.** Used *#2A2A2E* as a working colour wherever a value was needed in this doc. Final pick TBD via Cat's brand sprint; charcoal is purely a prototyping stand-in.
2. **Specific opacity for the active-Clicks chip background** (*rgba 0,0,0,0.45*). Carl locked the visual treatment ("semi-transparent dark") but not a numeric value. Inferred from typical iOS overlay readability.
3. **Specific chip name truncation at ~12 chars.** Carl said "truncate at ~12 chars"; I made that ~12 a hard pixel-budget rather than a character count. Worth reviewing once we have real Click names from the closed-beta school.
4. **6-second auto-commit on the post-shutter review screen.** The grilling didn't specify whether the review screen auto-commits or requires explicit tap. I defaulted to 6-second auto-commit with a settings toggle to require explicit commit always. **CONFIRMED (Carl, 2026-05-28): 6-second auto-commit, with a settings toggle for explicit-commit-always. Safe because the pipeline already fail-closes — if the user doesn't review, the worst case is over-obscuring, never under.**
5. **Status colour palette mapped to iOS system colours.** Carl said "green / red / yellow" — I bound those to iOS systemGreen / systemRed / systemYellow rather than inventing custom values, on the principle that status semantics should read instantly to any iOS user.
6. **Premium display face used in body position on the active-Clicks chip.** Carl said the chip uses the heading font for the names. I noted this is one of the rare body-position appearances of the display face. Worth confirming this isn't a typographic mistake — the font choice was deliberate per the grilling notes.
7. **App-backgrounding behaviour during Mode B processing — 30-second window with clean pause.** Carl mentioned "30sec iOS background-execution window then pauses cleanly; resumes on next open." I made this explicit but didn't specify whether a notification fires when the pause happens. Defaulted to no notification (silent pause; visible only on next open as a "resume" affordance). Open to: should we push-notify on pause?
8. **Mode B Files-path schema** (`/myClick Exports/<Click name>/<event premises name OR yyyy-mm-dd>/<original filename>_myClick.jpg`). Carl gave the high-level structure; I specified the date format and the filename suffix. Worth confirming `_myClick.jpg` is the suffix we want (vs `_processed`, `_obscured`, or none).
9. **EXIF stamp specific structure.** Carl gave the four lines verbatim; I added a fifth line for override audit when manual overrides occurred. Open to: should overrides land in a separate EXIF field rather than appending to the same one?
10. **Activity feed retention split** (7 years Organisation / 2 years Personal). Carl said *"7 years (institutional) / 2 years (personal)"*. I mapped these to "Organisation Clicks" and "My Family + Peer cohort Clicks" respectively. Open to: should peer-cohort Clicks have a longer retention since they may be school-adjacent (a class WhatsApp parent group)?
11. **Performance budgets for Mode B** (≤2s per ~12MP photo; ≤8min for a 200-photo batch). Carl didn't specify performance targets for Mode B. I extrapolated from typical iPhone 12 Neural Engine capability + the school workflow's tolerance window. Worth validating against the closed-beta school's actual photographer-batch volumes.
12. **Specific microcopy choices in §5.3 settings labels** (e.g., *"Default per-event consent"* / *"Default can_capture policy"*). Where the grilling didn't specify exact labels, I drafted plain-English ones aligned with the copy guide. Cat may want to revise during the brand sprint.
13. **Sort and filter options on the admin queue and review-by-grid.** Carl specified "filter chip default: Flagged only" for review-by-grid; I extrapolated full filter and sort dropdowns (Most recent / Oldest / Flagged first; All / Flagged / Unflagged / Stale). These are conventional iOS list patterns.
14. **The "0 active Clicks" chip-hidden state.** Carl didn't specify what happens when no Click is active. I initially defaulted to: chip hidden, viewfinder shows a subtle hint *"No Clicks active here — Normal mode"*. **RESOLVED (Carl, 2026-05-28): fail-closed, obscure every face.** Normal mode was the wrong default — it is the *opposite* of fail-closed. When no Click is active, every detected face is obscured, consistent with the brief's fail-closed principle. This state is rare in practice (the home Click has no premises and is always active for its owner, so 0-active only arises for a non-owner photographer outside every premises they have capture rights in). The viewfinder hint is now *"No active Clicks here — all faces will be obscured"*. See §2.7 and §8.2.
15. **Accessibility specifications** (§9.5). Carl didn't address accessibility in the grilling. I included a baseline (VoiceOver, Dynamic Type, Reduce Motion, Increase Contrast, hearing) aligned with iOS conventions and the obscuring-motion's Reduce Motion fallback. Worth a dedicated accessibility pass before launch.
16. **Specific notification copy for re-enrolment reminders, trial expiring, and co-parent claims.** The grilling covered the main notification triggers but not every text string. I drafted copy aligned with the copy guide for each. Cat owns final versions per the v1.0 high-stakes copy checklist.
17. **"Captured by school staff (N photographers)" context chip on the join screen** — I phrased N as the live count of capturers in the Click. The count could feel surveillance-y if it shows "247 photographers" for a large school. **RESOLVED (Carl, 2026-05-28): drop the count, use *"Captured by school staff only"*.** The word "only" carries the reassurance the chip is meant to provide. See §4.3.
18. **Post-shutter review screen layout details** (specifically: where the per-Click toggles sit relative to the photo, and that detection rings are drawn on the photo itself rather than in a separate inspector). Carl described the components but not the layout. I drafted a vertical stack: photo at top, Click toggles below, action buttons at the bottom.
19. **Apple Family Sharing opt-in consent — explicitly does NOT inherit.** Carl said "Apple Family Sharing applies to capturer-licence inheritance but NOT opt-in consent." I made this explicit in the edge-cases table. Worth a final legal check that this is the right posture under POPIA (each parent must opt in their own children separately).
20. **"0 active Clicks" wording placeholder.** I drafted *"No Clicks active here — Normal mode"* but this suggested Normal mode is auto-applied, which is the opposite of what we want. **RESOLVED (Carl, 2026-05-28): fail-closed, obscure every face.** The wording is now *"No active Clicks here — all faces will be obscured"*, and the camera obscures every detected face rather than applying Normal mode. Companion to #14. See §2.7 and §8.2.
