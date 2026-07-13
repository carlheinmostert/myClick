# Rats and mice — device QA (2026-07-10)

Branch `feat/rats-and-mice` (tip `19323171` + UI wave `f4106288`). PROTOCOL main stills-only + STOP-only (PR #12); APNs §12.2 gate-order follow-up landed (PR #13 — delivery RPC before rich-media short-circuit). Stream video publish/receive remains measurement-gated and fail-closed. X5 long-press Live preview and X11 pre-roll are queued (not on this build).

## A. Camera / navigation (X1, X19)

- [ ] 1. Open Camera in portrait — peanut (bean) handles visible on both edges; glass matches toolbar chevron.
- [ ] 2. Rotate to landscape — beans disappear; shutter/chrome still usable.
- [ ] 3. Rotate back to portrait — beans return; can navigate to Stream / Light Table.
- [ ] 4. On Stream and Light Table (portrait) — beans still behave; glass treatment matches toolbar.



## B. Light Table provenance (X2)

- [ ] 5. Expand **TOOLS** if collapsed → L1 **Misc** (ellipsis) → L2 **Provenance** toggle present.
- [ ] 6. Toggle ON — As Taken–style popup pill on the centred photo or video (mode/style/kept-obscured/Click names/time only). Plain video omits bottom **Lens: As Taken**; provenance pill still shows when ON.
- [ ] 7. Scroll film strip — pill updates for each centred photo (not only when nothing is focused).
- [ ] 8. Loupe / pinch zoom / pan — pill stays as chrome over the current photo (not baked into pixels).
- [ ] 9. Toggle OFF — pill gone. Develop a photo — JPEG in Photos has no baked-in provenance overlay.



## C. Live Photo spine (X4) + strip peek polish

- [ ] 10. Select Live capture mode — single press captures ~1.5s; does NOT behave like Video start/stop; no Video timer chrome.
- [ ] 11. Item appears on Light Table as Live; centre strip may auto-peek motion (Reduce Motion → poster).
- [ ] 12. Loupe key-photo scrub available on Live only; scrubbed key survives develop.
- [ ] 13. Develop → Apple Photos — real Live Photo (long-press plays motion); still + paired movie both obscure strangers consistently.



## D. Light Table video playback (X8)

- [ ] 14. Mode A video: play/pause inside centred plate aperture — no sheet / fullScreen / VideoPlayer.
- [ ] 15. Loupe: play + scrub in loupe aperture; face markers stay; no detached player.
- [ ] 16. Double-tap plate still opens loupe while video ready/playing; horizontal strip drag still pages.
- [ ] 17. Reduce Motion: no auto motion loop. Temps shredded on leave centre / dismiss loupe.



## E. Hub (X12, X14)

- [ ] 18. My Clicks Hub — Refresh | Add on the left; Done on the right.
- [ ] 19. Scroll Hub with several Clicks (include streaming rows) — smooth, no rain-clock stutter.



## F. Floating toolbar glass / Hub placement (X17–X19)

- [ ] 20. Level one — My Clicks Hub immediately next to the collapse chevron (primary).
- [ ] 21. Expanded toolbar glass matches collapsed toolbar and chevron.
- [ ] 22. Bean handles across Camera / Light Table / Stream match that same glass.



## G. Known gated — should NOT work as Stream video (confirm fail-closed)

- [ ] 23. Attempting to publish a video/Live item to a Click Stream fails loud / is unavailable — stills publish still works.
- [ ] 24. X5 long-press Live preview (PHLivePhotoView on press-hold) — not on this build (strip auto-peek only).
- [ ] 25. X11 pre-roll (moment before shutter) — not on this build; Live is post-shutter ~1.5s only.