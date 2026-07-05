# Device test script — ADR-0029 Flavor C Live Activity (foundation slice)

**Branch:** `feat/app-notifications-foundation` (merged to `integ/light-table-wave-july`)  
**Build:** **1284+** — Live Activity polish retest (app icon, banner suppression, unlock collage) @ 2026-07-05  
**Prior build:** **1283** — device feedback: gray icon, redundant Flavor A during burst, no unlock collage  
**Requires:** physical device (Live Activity Lock Screen / Dynamic Island; simulator partial only)

## Prerequisites

1. Staging migration `0068_live_activity_push_tokens.sql` applied.
2. Edge function `send-stream-notifications` redeployed (Live Activity push + burst-window Flavor A suppression @ 2026-07-05 build 1284+).
3. Dev app installed with **Live Activities** enabled in iOS Settings > myClick dev.
4. Two accounts in the same Click; recipient has NSE cache warm (open Stream once).
5. Photographer publishes **3+ photos within 5 minutes** to the same Click (burst threshold = 3).

## Tests

1. **Token registration** — Sign in on recipient device; confirm no RPC error in logs for `upsert_live_activity_push_token` (push-to-start on launch; update token after first activity starts).

2. **Tile appears on burst** — After the 3rd publish, recipient Lock Screen shows **one tile** for that Click: count + **myClick dev app icon** (40pt rounded rect, same as notification icon) while locked (Click name if locally resolved; remote push-to-start may show **"Photos arriving"** until unlock — privacy by design).

3. **Count ticks up** — Publish a 4th photo within the live window; tile count increments without opening the app.

4. **Unlock reveals collage** — With phone **locked** during push-to-start burst, unlock after tile appears; within a few seconds tile must switch to **2×2 collage** of last four obscured thumbs (fetched via list_stream on unlock) with name/count overlay and "Live" badge. Lock again; collage must disappear (name + count + app icon only).

5. **Dynamic Island expanded strip** — On iPhone with Dynamic Island, long-press the compact pill; expanded view shows Click name, count, and horizontal strip of up to four obscured thumbs.

6. **Tap opens Stream** — Tap the tile; app opens to that Click's Stream deep link.

7. **One tile per Click** — Two photographers publish to the same Click; still **one** tile, merged count.

8. **Quiet gap end** — Stop publishing for **15+ minutes**; tile winds down / ends (client-side timer in foundation slice).

9. **Remote update path (optional)** — Kill app on recipient; publish 3+ photos; push-to-start should light tile if server holds push-to-start token (may need device-only verify).

10. **No redundant Flavor A during burst (1284+)** — Lock recipient phone; publish 3+ photos within 5 minutes. Expect **one Live Activity tile only** — **no** grouped "New photos" NSE alerts below it (including no stale count=2 alert alongside count=3 tile). Publishes 1–2 **outside** an active burst window should still show individual Flavor A alerts.

## Known gaps (foundation — not Fail)

- Photographer **"go live"** control + inline event rename (ADR-0029 §2.3 override).
- Server-driven **end** push after quiet gap (client ends locally today).
- Mode B **"156 of 240"** import progress copy.
- Per-Click notification **mute** UI.
- Apple Developer: register **StreamLiveActivityExtension** App ID + provisioning profile before TestFlight.

## Simulator (smoke)

- `xcodebuild -scheme MyClick -destination 'platform=iOS Simulator,name=iPhone 17' build` — compiles extension + app.
- Live Activity UI on Lock Screen is **not** reliable in Simulator; use device for sign-off.
