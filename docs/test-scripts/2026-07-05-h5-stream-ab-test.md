# Device QA — H5 Stream A/B test (2026-07-05)

Two phones, one streaming Click, Stream poke end-to-end. Carl picks which physical device is **A** and which is **B** — keep the labels consistent through the run.

## Build under test

- **App:** myClick dev (`camera.myclick.ios.dev`) — red **DEV** badge on the home screen
- **Staging:** Supabase `gjwsgizrruxhviuffhqj` (migration 0065 + `send-stream-notifications` cron)
- **Build:** **1239** @ **`f20fb4f2`** (branch `feat/app-notifications-foundation`)
- **Confirm on both phones:** Settings → About (or dev footer) shows **1239**

Replaces the earlier **1238** script — same H5 slice, nuclear NSE cache warm fix.

## One-time setup

Do this once before the numbered steps:

1. **Same Click on both phones** — both accounts are members with **`can_capture`** and Stream is working (you can already publish and see photos in Stream on each device).
2. **Assign roles for round 1:** pick **Phone A** = publisher first, **Phone B** = receiver first. Write it down if helpful.
3. **On Phone B (receiver):** open the Click → **Members** → your own row → **Push notifications** **On**. Also confirm iOS Settings → myClick → Notifications is allowed.
4. **Open myClick on Phone B at least once** after install so the notification group-key cache can refresh (needed for the thumbnail step).
5. For background poke tests (steps 2–4), **background or lock Phone B** — do not leave myClick in the foreground until step 6.

**Publish tip:** post a **new Stream photo** from the publisher phone. Allow up to about a minute for the staging cron to deliver the poke.

## Checklist

Mark **Pass** or **Fail** in the last column.

| # | Step | Pass / Fail |
| --- | --- | --- |
| 1 | **Push toggle (receiver)** — On **Phone B**, open the Click → Members → your row. **Pass:** **Push notifications** toggle is visible and **On**. | |
| 2 | **A publishes → B gets poke (background)** — Background or lock **Phone B**. On **Phone A**, publish a new Stream photo to the shared Click. Within ~1 minute, **Phone B** gets an APNs notification. **Pass:** poke appears; title/body match Stream poke copy (no photo in the payload itself). | |
| 3 | **NSE thumbnail** — On that notification (or publish again while **B** is still backgrounded), expand the banner or check the Lock Screen. **Pass:** thumbnail of the obscured Stream image appears. **Fail:** text-only — reopen myClick on B once, republish, retry. | |
| 4 | **Toggle off blocks poke** — On **Phone B**, turn **Push notifications** **Off** (same Members row). **Phone A** publishes again. **Pass:** **no** poke within the cron window. Turn **On** again; next publish **does** notify (proves the preference is live). | |
| 5 | **Tap opens Stream** — With a Stream poke on **Phone B**, tap it. **Pass:** myClick opens to **Stream** for that Click (not hub, not wrong Click). The **new photo renders without a long spinner** (prefetch + priority load). Optional: force-quit first, tap again — still lands on Stream with photo visible. | |
| 6 | **Foreground banner** — **Phone B** opens myClick and leaves it in the foreground. **Phone A** publishes again. **Pass:** banner still appears while the app is open. | |
| 7 | **Swap roles** — **Phone B** publishes; **Phone A** is receiver (backgrounded, push toggle **On** on A). **Pass:** **Phone A** gets the Stream poke within ~1 minute. | |
| 8 | **Tap-after-background prefetch** — **Phone B** backgrounded; **Phone A** publishes. Wait for poke + NSE thumbnail. **Before tapping**, wait ~10 s (prefetch window). Tap poke. **Pass:** Stream opens with the new photo visible immediately (no spinner on that tile). | |

## If something fails

- **No push:** check iOS notification permission and that the receiver opened myClick after install (token registration).
- **Push, no thumbnail:** Settings → triple-tap Build → **Warm NSE cache now** — alert should show `wraps=N unwrapped=N exists=true entries=N`. If `unwrapped=0`, the red Stream banner shows the exact unwrap error.
- **Wrong screen on tap:** note which phone and whether the app was cold-started; keep the build label (**1239**).
- **Stream opens but photo spins:** confirm staging has redeployed `send-stream-notifications` with `content-available: 1`; receiver must have opened myClick once (crypto bootstrapped). Retry after ~10 s on lock screen before tap.
