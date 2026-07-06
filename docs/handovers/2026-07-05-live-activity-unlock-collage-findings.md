# Live Activity Unlock Collage — Findings and Decision Brief

Overnight investigation (2026-07-05, autonomous). Companion to
[2026-07-05-live-activity-external-session-brief.md](./2026-07-05-live-activity-external-session-brief.md).
Written for Carl's morning decision and the parent coordinator session.

## Table of contents

- [TL;DR](#tldr)
- [What we proved works](#what-we-proved-works)
- [Confirmed root cause of the stuck tile](#confirmed-root-cause-of-the-stuck-tile)
- [The overnight question: can the tile reveal on unlock by itself?](#the-overnight-question-can-the-tile-reveal-on-unlock-by-itself)
- [The hard iOS constraint (evidence)](#the-hard-ios-constraint-evidence)
- [What this means for the reveal options](#what-this-means-for-the-reveal-options)
- [Recommendation](#recommendation)
- [Why I did not blind-build overnight](#why-i-did-not-blind-build-overnight)
- [Implementation + device test per option](#implementation--device-test-per-option)
- [Sources](#sources)

## TL;DR

The Live Activity pipeline is healthy end to end. The remaining issue (issue #2, the
unlock collage) is that the tile does not swap from its locked look to the photo grid when
you Face-ID unlock. Overnight I proved the cause and then hit a wall that changes the plan:

- **Root cause (confirmed): the unlock reveal is done by the app, and the app is asleep.** A
  push-started tile lit while the phone was locked means the app never ran; unlocking the
  phone does not wake it, so the code that swaps in the photos never fires. It works the
  moment you open the app — which you confirmed on device.
- **The linchpin for the chosen fix (Option 1) does not hold reliably.** iOS gives a Live
  Activity widget **no dependable way to know it is locked vs unlocked.** The one sanctioned
  mechanism (`redactionReasons.privacy` / `.privacySensitive()`) is, per Apple's own
  developer forums, **flaky and gated by a user setting** — not by lock state.
- Because this is a privacy-critical surface (it renders obscured children's photos) and I
  cannot verify Live Activity behaviour without the device, I did **not** ship a blind,
  hacky reveal. This is now a product/design fork that needs your call.

**One decision needed from you** (see [Recommendation](#recommendation)).

## What we proved works

Do not reopen these — they are device- and evidence-confirmed as of build 1321 / edge v18:

- **Server dispatch is correct.** The cron logs its own verdict (`net._http_response`). Your
  test burst returned: `claimed:3, streamPokeSuppressed:3, liveActivitySent:1,
  liveActivityFailed:0, liveActivitySkipReasons:{}`. Zero banners, one accepted Live Activity
  push. The `ea432d91` fix is deployed (edge v18) and is **server-only** — no device rebuild
  needed to test server behaviour.
- **The tile lights on a locked phone** (push-to-start), shows the correct locked spec
  (Click name + count + dev icon), and the count is right.
- **Tapping the tile already opens the Stream** in-app via `.widgetURL`
  (`myclick://stream?click_id=...`) — i.e. "tap to see the real photos" is already live today.

## Confirmed root cause of the stuck tile

The lock-screen view decides text-vs-grid from an **app-set** flag:

```swift
// StreamLiveActivityWidget.swift
if context.state.showThumbnail, !context.state.recentBlobIDs.isEmpty {
    unlockedCollageLayout   // the grid
} else {
    lockedTextLayout        // name + count  <- stuck here
}
```

`showThumbnail` is only set true by the app, on the unlock notification
(`handleProtectedDataBecameAvailable` -> `backfillThumbnailsForUnlock` in
`StreamLiveActivityManager.swift`) or on a cold app launch that adopts the tile. Both require
the app to be **running**. For a tile push-started while the phone was locked, the app is
suspended, and **Face-ID unlocking the phone does not wake a suspended app** — so the flip
never fires. This is exactly the risk the foundation brief flags under issue #2
("may still fail when the app was background-suspended"). Confirmed on device: the collage
appears the instant the app is opened.

## The overnight question: can the tile reveal on unlock by itself?

The only way to make the reveal reliable is to move it **out of the sleeping app** — i.e. let
the widget itself notice the unlock and switch to the grid. That was the whole premise of
Option 1. So the make-or-break question is: **can a Live Activity widget detect locked vs
unlocked?**

Answer, after checking Apple docs and developer forums: **not reliably.**

## The hard iOS constraint (evidence)

- **No lock-state API in a widget/extension.** `UIApplication.isProtectedDataAvailable` (the
  signal the *app* uses) is unavailable to app extensions. `\.isLuminanceReduced` is
  Always-On-Display only, not lock.
- **The sanctioned privacy mechanism is unreliable and setting-gated.** `redactionReasons`
  `.privacy` / `.privacySensitive()` are supposed to hide sensitive content on the Lock
  Screen, but Apple's forums document that they **do not reliably hide/reveal**, and that the
  behaviour is controlled by **Settings -> Face ID & Passcode -> Allow Access When Locked ->
  Lock Screen Widgets**, i.e. a per-user toggle, not the lock state. One reporter escalated to
  Apple DTS with no reliable answer.
- **Consequence:** a widget-side reveal built on redaction can fail **both** ways — never
  revealing on unlock (still broken), or *not* redacting while locked (showing obscured photos
  on the lock screen, violating the locked spec). Neither is acceptable on this surface, and
  neither is verifiable without the physical device.
- A home-grown lock oracle (e.g. probing a `NSFileProtectionComplete` file, readable only
  while unlocked) *would* be deterministic, but it means **hand-rolling a lock detector iOS
  deliberately withholds** — a direct violation of the project's "framework-first, never
  reinvent" rule, and still unverifiable tonight.

## What this means for the reveal options

| Option | Reliable on iOS? | Real photos on unlock w/o tapping? | Notes |
| --- | --- | --- | --- |
| **1. Auto grid on unlock (your pick)** | **No** — depends on the flaky redaction API or a hand-rolled hack | No (placeholders only; real photos still need the app to run) | Linchpin does not hold; unverifiable without device |
| **2. One quiet banner + prefetch** | Prefetch yes; **reveal still flaky** | Only if the flaky reveal works | The banner lets the notification extension cache thumbs while locked, but the *reveal* has the same lock-detection problem |
| **3. Tap the tile to open the grid** | **Yes** — already works today | Real photos in-app on one tap | Framework-idiomatic, fail-closed, zero new risk |

Key realisation: even in the best case, Option 1 gives **placeholder tiles** on unlock — the
real obscured photos still cannot appear until the app runs (only the app can fetch and
decrypt them). So the practical delta of Option 1 over Option 3 is "a grid of blur
placeholders on the lock screen before you tap," bought with an unreliable, unverifiable,
privacy-critical mechanism.

## Recommendation

**Lean into Option 3 (tap-to-open), which already works, and treat any automatic reveal as a
best-effort enhancement — not a guarantee.**

Concretely, my recommended ship is:

1. **Keep the clean locked tile** (name + count + icon) — it is correct and fail-closed.
2. **Make the tap obvious.** Small copy/affordance so the locked tile reads as "tap to view"
   (the deep link already lands on the Stream grid). One-line, safe, verifiable.
3. **Keep the existing app-driven reveal as a bonus** for the common case where the app *is*
   alive at unlock (recently used) — it already works there. Do not promise it for the
   suspended case.
4. If you still want the automatic on-lock-screen grid, we do it **eyes-open** as a follow-up:
   accept the redaction API's flakiness, build it behind the existing content-state, and
   **device-test it as the very first step** — with tap-to-open as the guaranteed floor
   underneath.

This is the honest, fail-closed, framework-idiomatic path. It also reframes foundation issue
#2: the "reliable automatic unlock collage" appears to be chasing something iOS does not
robustly support, while the robust behaviour (tap -> real photos) is already shipped.

## Why I did not blind-build overnight

- The reveal mechanism is unverifiable without the physical device, and I do not have
  device-install permission this session (standing rule; "go autonomous" does not override it).
- Shipping an unverified reveal onto a screen that renders obscured children's photos violates
  "fail-closed" and "privacy is the product."
- A hand-rolled lock detector violates "framework-first, never reinvent."
- The correct next step is a product decision, not code — so I surfaced it rather than pick
  silently or ship something flaky.

No code was changed. Branch `feat/app-notifications-foundation` is untouched except this doc.

## Implementation + device test per option

**If you choose Option 3 (recommended):**
- Change: a small copy/affordance tweak in `StreamLiveActivityWidget.swift` locked layout
  (e.g. a subtle "Tap to view" line). The deep link already exists.
- Device test: lock receiver -> burst -> tile lights -> tap tile -> app opens to the Stream
  grid with the obscured photos. Re-lock -> tile back to name + count.

**If you choose to still attempt Option 1 (auto reveal, accepted-as-flaky):**
- Change: switch the widget's layout decision to `@Environment(\.redactionReasons)` (treat
  absence of `.privacy` as unlocked), size the grid by `photoCount` with blur placeholders,
  and keep tap-to-open as the floor. Also set collage thumbnails to `NSFileProtectionComplete`
  so photos are OS-unreadable while locked (hard fail-closed backstop).
- **Device test FIRST, before trusting it:** lock receiver -> burst -> unlock. Does the grid
  appear? Does it stay hidden while locked with "Allow Access When Locked -> Lock Screen
  Widgets" both ON and OFF? If it misbehaves either way, fall back to Option 3.

**Server/suppression:** unchanged in every option. Banner stays suppressed (Option 1/3) or
one banner returns (Option 2 only).

## Sources

- Apple Developer Forums — "WidgetKit does not hide sensitive information on lock screen":
  <https://developer.apple.com/forums/thread/741465>
- Apple Developer Forums — "redacted(reason: .privacy) not working":
  <https://developer.apple.com/forums/thread/716031>
- Apple Developer Forums — "how to detect the locked/unlocked state":
  <https://developer.apple.com/forums/thread/70079>
- SwiftUI `RedactionReasons.privacy`:
  <https://developer.apple.com/documentation/swiftui/redactionreasons/privacy>
- Hacking with Swift — `privacySensitive()`:
  <https://www.hackingwithswift.com/quick-start/swiftui/how-to-mark-content-as-private-using-privacysensitive>
