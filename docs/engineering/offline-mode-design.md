# Offline Mode (Feature K14) — Design

## Table of contents

1. [The problem, in Carl's words](#the-problem-in-carls-words)
2. [The promise](#the-promise)
3. [What already exists](#what-already-exists)
4. [The state machine](#the-state-machine)
5. [Entry: when we go offline](#entry-when-we-go-offline)
6. [Exit: re-engaging online mode](#exit-re-engaging-online-mode)
7. [Allowed offline vs blocked offline](#allowed-offline-vs-blocked-offline)
8. [The publish-vs-develop decision (for Carl)](#the-publish-vs-develop-decision-for-carl)
9. [The UI](#the-ui)
10. [How it reuses the existing cache](#how-it-reuses-the-existing-cache)
11. [Named types touched](#named-types-touched)
12. [What this first cut does not do](#what-this-first-cut-does-not-do)

---

## The problem, in Carl's words

> "If I log into my phone and it won't log in, currently I can't use it. It must go into
> offline mode, like aeroplane mode. There should be a UI button under those conditions to
> try to log in again. At the top, on the myClick button, surface an indicator that we're in
> offline mode; tapping it re-engages online mode. We can't just be unable to log in and unable
> to use the phone. It must fail and say 'Offline mode engaged', and warn that you won't be able
> to do certain things — you won't be able to publish, you won't be able to stream. You must
> ALWAYS be able to take photos using the last known set of Click data."

Today a cold launch with a saved session but no network runs `AuthSessionModel.refreshAndProvision()`,
which throws (offline), and the root sign-in gate flips to `.timedOut` — a full-screen "Sign-in timed
out / Try again" card (`SignInGateView.timedOutCard`). That card sits OVER the camera and blocks the
whole app. There is no way through except a successful network round-trip. That is the exact trap
K14 removes.

## The promise

When we hold a usable local session (a saved account) but cannot reach the server, we do NOT trap the
user. We **engage offline mode**: dismiss the blocking gate, run the camera on last-known Click data,
and clearly block the things that genuinely need the server. The user can always take photos and
develop them to their own Photos library. Publishing and streaming to other Click members — which
require the server — fail loud with a plain message, not a silent no-op.

Offline mode is only entered when there IS a saved session to fall back on. A first-ever launch with
no saved session and no network still shows the normal signed-out "Sign in" prompt — there is no
cached identity to run offline against, and we do not invent one.

## What already exists

K14 is mostly a matter of wiring, not new caching. The caches Carl refers to are already built:

- **`RosterStore`** (`Store/`, owned by `RosterAuthority`) — the device's local recognition roster.
  Encrypted at rest, device-bound key. This is what the camera's recognition pipeline reads. It is
  populated by enrolment and healed from the server on sign-in (`RosterAuthority.rehydrateFromServerIfNeeded`).
  It persists across launches and needs no network to read.
- **`ClicksHubSnapshot`** + **`ClicksHubSnapshotStore`** (`Store/`) — the encrypted, per-account
  offline bundle: the account's Clicks, resolved Click names, premises, actionable counts, and
  **`perClickCapture`** (`ClickCaptureCache`: the per-Click group-key wraps + encrypted roster
  ciphertext needed to decrypt the recognition set offline). Its own doc comment says it holds
  "everything the hub list and offline capture context need".
- **`ClicksHubSyncCoordinator`** (`Clicks/`) — hydrates the snapshot from disk on launch
  (`hydrateFromDisk`) BEFORE any network, exposes `isStale`, and fails soft on a failed `sync()`
  (keeps the last snapshot, flips `isStale = true`, never blanks). It already has an
  `adminActionsAllowed` freshness gate.
- **`ClicksHubFreshnessGate`** (`Clicks/ClicksHubSyncCoordinator.swift`) — the established pattern for
  blocking a server-dependent action when data is stale, throwing a plain `LocalizedError`. Offline
  publish/stream gating follows this exact pattern.
- **`ActionableCountsModel`** — already models `isStale` and refuses to show a confident fresh `0`
  offline (it renders the owed badge greyed/hollow instead).

So the recognition roster and the capture context are ALREADY cached and ALREADY read without a
network on cold launch (see `MyClickApp.task`, which calls `hydrateFromDisk` before provisioning).
What is missing is: (1) not trapping the user behind the timed-out gate when a saved session exists,
and (2) a single, honest, app-level "we are offline" signal that the top button surfaces and that the
publish/stream paths consult.

## The state machine

A new `@MainActor` observable, **`ConnectivityModel`**, owns one published enum:

```
enum Mode {
    case online            // normal — server reachable, session live
    case offlineEngaged    // saved session held, server unreachable; running on cache
    case retrying          // a re-engage attempt is in flight
}
```

Transitions:

```
                 auth/provision fails, saved session exists
   online  ───────────────────────────────────────────────►  offlineEngaged
      ▲                                                             │
      │  re-engage succeeds                       tap top button /  │
      │                                           tap "Try again"   ▼
      └──────────────────────────  retrying  ◄───────────────────────
                 re-engage fails (back to offlineEngaged)
```

- `online` is the default and the resting state.
- `offlineEngaged` is entered from the launch/sign-in failure seam (below) ONLY when a saved session
  exists. It is durable — it stays until a successful re-engage, so the user is never bounced in and
  out on every failed background request.
- `retrying` is transient, entered by the retry affordance; it re-runs the idempotent provision +
  roster refresh, then resolves to `online` (success) or back to `offlineEngaged` (still failing).

The model exposes `var isOffline: Bool { mode != .online }` for gate call sites.

## Entry: when we go offline

The single entry point is the existing launch/sign-in failure seam. In `AuthSessionModel`:

- On a **cold-launch restore** where a saved session exists (`beginLaunchGate` raised `.restoring`)
  but `refreshAndProvision()` throws or resolves no live server account: instead of flipping the
  root gate to `.timedOut` (the blocking card), we **dismiss the gate** and set
  `ConnectivityModel.mode = .offlineEngaged`. The camera comes up on the hydrated snapshot + local
  roster.
- The `.timedOut` gate state is retained ONLY for the genuine no-fallback case: a saved session blob
  that cannot be restored AND for which no usable cache exists. In practice, if `hydrateFromDisk`
  found a snapshot (or the `RosterStore` is non-empty), we prefer offline mode over the blocking card.

The distinction is: **"can't sign in" is no longer "can't use the app"** — provided we have something
cached to run on. The gate's blocking `.timedOut` card becomes a fallback of last resort, not the
default offline outcome.

Precise wiring (see `refreshAndProvision` catch and the `guard let accountID` fast-fail):
where the code currently does `gate = .timedOut`, it now asks the connectivity model to engage
offline mode (which dismisses the gate) whenever a fallback session/cache is present; only if there is
genuinely nothing to fall back on does it keep the loud `.timedOut` card.

## Exit: re-engaging online mode

Two affordances, both calling `ConnectivityModel.reengage()`:

1. **Tapping the offline indicator on the top My Clicks button** — Carl's "tapping it re-engages
   online mode".
2. **A "Try again" control** in the offline banner / message.

`reengage()` sets `mode = .retrying`, then runs the SAME idempotent path the existing retry uses:
`session.refreshAndProvision()` → `viewfinder.refreshRoster()` → `ClicksHubSyncCoordinator.sync()`.
On success it sets `mode = .online`; on failure it returns to `mode = .offlineEngaged` and logs loudly
(never a silent success). Because the underlying provision + sync are all idempotent, re-engaging is
safe to tap repeatedly, and `retrying` guards against overlapping attempts.

A successful background `sync()` (e.g. the network returns on its own while the app is foregrounded)
also clears offline mode: the coordinator flips `isStale = false`, and the connectivity model observes
that to return to `online`. So the user does not HAVE to tap — but the tap is always available.

## Allowed offline vs blocked offline

**Allowed (works entirely on-device, from last-known Click data):**

- Local capture with the myClick camera (Mode A).
- On-device face recognition, matched against the cached `RosterStore` + the snapshot's
  `perClickCapture` group-key wraps / roster ciphertext. Fail-closed still holds: an undecidable
  face is obscured.
- **Develop to My Photos** — writing the obscured photo to the local Apple Photos library. This is a
  purely on-device save (`LightTablePublishModel`'s `isMyPhotos` band, explicitly "a local Apple
  Photos save, no network"). This is the core promise: you can always take the photo and keep it.

**Blocked (needs the server; fails loud):**

- **Streaming-publish to Clicks** — sealing + uploading a blob to other members via the relay
  (`SupabaseStreamRelayApiClient.publishStreamBlob` and friends). This is the "publish / stream" Carl
  names.
- Any governance / admin action (admit, remove, rotate, approve) — already gated by
  `ClicksHubFreshnessGate`; offline is a strict superset of stale.
- Joining a Click, provisioning, key distribution, and other RPC round-trips.

Blocking is honest: the streaming-publish arm and server actions throw a plain `LocalizedError`
("You're offline — myClick can't send photos to your Click until you're back online. You can still
take photos and save them to your Photos.") rather than pretending to succeed.

## The publish-vs-develop decision (for Carl)

**This is the one decision that needs Carl's explicit sign-off.** Carl said "you won't be able to
publish, you won't be able to stream." In myClick those two words map to the SAME thing — sending a
photo to other Click members via the server — and that is correctly blocked offline.

But there is a second, easily-confused action that shares the word "develop"/"save": writing the
obscured photo to the user's OWN Apple Photos library. That is purely on-device. Blocking it would
break Carl's other, louder promise: "You must ALWAYS be able to take photos using the last known set
of Click data." A photo you take but cannot keep is not "being able to take photos."

**This design reads it as:** offline blocks streaming-publish-to-Clicks and every server action, but
KEEPS local capture, on-device recognition, and develop-to-My-Photos fully working. In the Light Table
publish rack this is exactly the existing split — the `isMyPhotos` band stays live; the per-Click
stream bands are disabled with an offline reason.

If Carl instead wants develop-to-My-Photos ALSO blocked offline (i.e. "publish" means any develop at
all), that is a one-line change to the gate — but it contradicts the "always be able to take photos"
promise, so we implement the safe reading and flag this for his call.

## The UI

Three surfaces, all monochrome / single-accent, blue only for the action:

1. **Offline indicator on the top My Clicks button** (`ViewfinderView.clicksPill`). When
   `ConnectivityModel.isOffline`, the button carries a small offline marker (an
   `wifi.slash`-style SF Symbol in the existing white chrome, NOT a new colour). The existing
   `myClicksOwedBadge` already renders greyed/hollow when stale, so the two read consistently:
   remembered, not fresh. VoiceOver label gains " — offline mode".
2. **"Offline mode engaged" message + limits warning.** On ENTRY, a brief, dismissible banner /
   card states plainly: "Offline mode engaged. You can take photos and save them to your Photos using
   your last-known Clicks. You won't be able to publish or stream to your Click until you're back
   online." One blue **"Try again"** action re-engages. Honest about the limit, warm in tone.
3. **Tapping the top button re-engages.** When offline, tapping the My Clicks button offers
   "Try to reconnect" (in addition to opening the hub) — Carl's "tapping it re-engages online mode".
   The retry affordance also lives in the banner so it is reachable without the hub.

The blocking `.timedOut` gate card is downgraded to the true last-resort case (no cache at all);
the normal offline outcome is the running camera plus this indicator, not a full-screen block.

## How it reuses the existing cache

Nothing new is cached. Offline mode is a thin coordinator over what launch already does:

- `MyClickApp.task` already calls `ClicksHubSyncCoordinator.hydrateFromDisk(accountID:)` BEFORE
  provisioning, and `viewfinder.refreshRoster()` already "uses cached snapshot when offline" (its own
  comment). Recognition already reads `RosterStore` with no network.
- `ClicksHubSnapshot.perClickCapture` (`ClickCaptureCache`: group-key wraps + roster ciphertext) is
  the "last known set of Click data" Carl means — it is what lets recognition run offline.
- The connectivity model simply (a) prevents the blocking gate when this cache is present, and
  (b) is consulted by the publish/stream gate to fail loud. It does not duplicate any store.

## Named types touched

- New: `ConnectivityModel` (`Store/` or `Backend/`) — the `@MainActor` observable state machine.
- `AuthSessionModel` — the launch/sign-in failure seam sets `.offlineEngaged` instead of the blocking
  `.timedOut` when a fallback exists; gains a reference (or callback) to the connectivity model.
- `MyClickApp` — constructs `ConnectivityModel`, injects it as an `environmentObject`, and lets a
  successful background `sync()` clear offline mode.
- `ViewfinderView.clicksPill` / `navChips` — the offline indicator + tap-to-reconnect.
- `LightTablePublishModel` / the stream-publish arm + `SupabaseStreamRelayApiClient` call sites — the
  offline gate on streaming-publish (mirrors `ClicksHubFreshnessGate`). `isMyPhotos` stays live.
- A small "Offline mode engaged" banner view.

## What this first cut does not do

- It does not add live network-reachability monitoring (NWPathMonitor). Offline mode is entered from
  an actual failed auth/provision, and exited by an explicit or background retry — not by polling the
  radio. Reachability-driven auto-entry is a clean follow-up and is flagged, not faked.
- Where a server boundary can only be fully honoured with keys/RPCs we do not hold offline, the gate
  fails loud with a clear message and a `TODO` — it never fabricates a success.
- Admin/governance offline gating already exists via `ClicksHubFreshnessGate`; this cut does not
  re-implement it, it composes with it.
