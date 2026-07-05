# Live in-app Stream arrival (Flavor B) — device retest

Scoped to ADR-0029 Flavor B + app-icon badge (#362 v1). Live Activity (Flavor C) is **not** in this build.

## Setup

- **Build:** after commit on `feat/app-notifications-foundation` (simulator-verified)
- **Devices:** two signed-in accounts in the same Click (publisher + receiver)
- **Receiver:** Stream open on inbound feed, app foreground (not backgrounded)

## Checks

1. **Live slide-in:** With Stream open, publisher posts a photo. Receiver sees the new photo appear at the top **without** pull-to-refresh and without leaving Stream.
2. **No spurious reload:** With receiver on Camera (Stream closed), publish does **not** change the visible camera UI (no Stream flash/status).
3. **Foreground banner still works:** Same publish shows the lock-screen/foreground banner (H5 regression).
4. **App-icon badge (#362):** Background myClick with pending approvals + Light Table frames owed. Home-screen badge shows the **sum**. Open app, resolve one owed item, background again — badge decrements (never clears on glance alone).

## Fail signals

- Stream open but photo only appears after manual pull-to-refresh → Flavor B wiring broken.
- Badge shows a number after all owed items resolved → badge clear rule broken.
