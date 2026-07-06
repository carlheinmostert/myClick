# Device QA — H5 Stream notifications (2026-07-04)

## Table of Contents

- [Build under test](#build-under-test)
- [Before you start](#before-you-start)
- [Checklist](#checklist)
- [If something fails](#if-something-fails)

## Build under test

- **App:** myClick dev (`camera.myclick.ios.dev`)
- **Staging:** Supabase `gjwsgizrruxhviuffhqj` (0065 + `send-stream-notifications` cron)
- **Target build:** **1218** @ **`0a788e10`** (branch `feat/app-notifications-foundation`)
- **Confirm on phone:** Settings → About (or dev footer) shows **build 1218**. Home screen icon is the red **DEV** badge.

This slice is **H5 only** — Stream publish poke, Notification Service Extension thumbnail, per-Click push toggle, Stream tap routing. Approval pushes (H1–H4) are a regression pass at the end.

## Before you start

1. **Two signed-in accounts** on the same phone (dev account switcher) *or* a second physical device — you need a **publisher** (`can_capture`) and a **receiver** in the same streaming-enabled Click with group key provisioned.
2. On the **receiver**, open the Click → **Members** → your own row → turn **Push notifications** **On** (Stream push-poke preference).
3. Leave myClick in the background (or locked) for the poke test so iOS runs the NSE path.
4. Note: rich thumbnail depends on the **Notification Service Extension** and the **App Group** key cache (ADR-0030). If the push arrives as text-only, the extension did not run or could not decrypt.

## Checklist

1. **Stream poke (receiver, app backgrounded)** — Publisher posts a new Stream photo to the shared Click. Within about a minute (cron), the receiver gets an APNs notification. **Pass:** notification appears; title/body match the Stream poke copy (no photo bytes in the payload itself).

2. **NSE thumbnail** — On that same notification (or a fresh publish while backgrounded), expand the banner or view it on the Lock Screen. **Pass:** a **thumbnail** of the obscured Stream image appears (mutable-content path). **Fail:** text-only banner — check group-key cache refresh, App Group entitlements, and that the receiver opened the app at least once after install.

3. **Push toggle off** — On the receiver, open the Click → Members → your row → turn **Push notifications** **Off**. Publisher posts again. **Pass:** **no** Stream poke within the cron window. Turn it **On** again and confirm the next publish **does** notify (proves the preference is live, not cached stale).

4. **Tap deep link (Stream)** — With a Stream poke visible, tap it. **Pass:** myClick opens to the **Stream** surface for that Click (Ring nav / Stream route), not a blank hub or wrong Click. Cold start (force-quit first) is worth one extra try.

5. **Foreground banner (Stream)** — Receiver opens myClick, leaves it in the foreground, publisher posts again. **Pass:** banner still shows while the app is open (same as approval lane).

6. **Approval regression — admin poke** — Trigger an approval-required action (e.g. pending member). Admin account gets the approval push; tap opens the **approval** destination (not Stream).

7. **Approval regression — outcome poke** — Approve or reject; requester gets outcome push; tap opens the **requester's Click/status** view.

8. **Approval regression — foreground** — Repeat one approval notification with the app open. **Pass:** banner visible (`willPresent`).

## If something fails

- **No push at all:** Settings → notifications permission; confirm token registered (dev sandbox); check staging cron logs for `send-stream-notifications`.
- **Push but no thumbnail:** NSE not embedded, App Group mismatch, or missing wrapped group key in cache — reopen app on receiver to refresh cache, republish.
- **Wrong screen on tap:** note whether payload was Stream vs approval; file with screenshot and build label.

