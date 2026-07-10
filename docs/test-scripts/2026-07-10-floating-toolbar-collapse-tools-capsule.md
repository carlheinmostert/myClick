# Floating toolbar X2/X17/X18/X19 + Tools Capsule — device QA (2026-07-10)

## Table of contents

- [Test record](#test-record)
- [Device matrix](#device-matrix)
- [Fixture setup](#fixture-setup)
- [A. My Clicks Hub and Misc](#a-my-clicks-hub-and-misc)
- [B. Collapse, expand, drag, and memory](#b-collapse-expand-drag-and-memory)
- [C. Face icon scale](#c-face-icon-scale)
- [D. Narrow L1 and X1 landscape](#d-narrow-l1-and-x1-landscape)
- [E. Shared glass, accessibility, and beans](#e-shared-glass-accessibility-and-beans)
- [F. Light Table provenance and non-bake](#f-light-table-provenance-and-non-bake)
- [Reset](#reset)

Covers implemented X1/X2/X17/X18/X19 behavior. Run on a Debug build of `camera.myclick.ios.dev`. Do not substitute a different logical width or Display Zoom setting and record it as equivalent.

## Test record

Fill this before testing:

- Tester:
- Date/time:
- Branch:
- Git SHA (`git rev-parse HEAD`):
- Build number shown in-app:
- Configuration:
- App bundle path / install source:
- Device or simulator model:
- OS/runtime:
- UDID:
- Logical portrait size:
- Display Zoom / scaling:
- Test account A (admin):
- Test account B (fixture actor/receiver):
- Result / notes:

## Device matrix

Run the complete script on one primary target and repeat checks 14–18, 20–22, and 24–26 on every width:

- **375pt:** iPhone 13 mini simulator, portrait, default display scaling (`375 × 812pt`).
- **390pt:** iPhone 14 simulator, portrait, default display scaling (`390 × 844pt`).
- **402pt:** iPhone 16 Pro simulator, portrait, default display scaling (`402 × 874pt`).

Use the same iOS runtime version for all three simulators. A physical device may supplement but does not replace its exact-width simulator row.

## Fixture setup

1. **Clean preference baseline.** On Simulator, uninstall the bundle (`xcrun simctl uninstall <UDID> camera.myclick.ios.dev`), reinstall the recorded `.app`, and launch. On device, delete and reinstall the same build. This resets the persisted Provenance preference; do not restore app data.
2. **Accounts and Click.** Sign account A into the test build. Create/use a non-family test Click named `QA Toolbar`; enable streaming and add account B on a second simulator/device as the receiving member.
3. **Exactly one owed action.** From account B, submit one pending member admission or child opt-in that account A administers. Do not resolve it. On A, foreground/reload once while online and confirm the Hub owed-action count is exactly `1`.
4. **Offline state.** While still online, open the Hub once so cached state exists. For physical device use Airplane Mode with Wi-Fi disabled. For Simulator apply a Network Link Conditioner **100% Loss** profile to the host. Do not use status-bar icon overrides; they do not make the app offline. Return online after the offline checks.
5. **Two provenance-distinct photos.** Put at least two items on the Light Table: photo A from Mode A with one known style/aggregate set and photo B from Mode B import with a different style, timestamp, and aggregate/Click-name set. Record the expected summaries without person names or IDs.
6. **Mandatory crowded L1.** On Light Table photo A, make one reversible edit so Undo has a non-zero badge; keep the owed-action count at `1`; expose the full Light Table surface tool set. This combined `all base tools + Undo badge + Hub badge + collapse` state is mandatory for width checks.
7. **Save prerequisite.** Grant add-only Photos permission. Record the pre-test latest asset in **Photos → Recents**; that album is the save/develop output path.
8. **Publish prerequisite.** Arm only `QA Toolbar` as the publish destination. Keep account B signed in on the receiving device and record the pre-test latest item in **Stream → Inbound → QA Toolbar**; that feed is the publish output path.
9. **Reduce Transparency control.** Confirm where to toggle **Settings → Accessibility → Display & Text Size → Reduce Transparency** on each target. Begin OFF.

## A. My Clicks Hub and Misc

- [ ] 1. On Viewfinder, Light Table, and Stream, expanded L1 ends in **My Clicks Hub immediately followed by collapse chevron**. No control appears between them.
- [ ] 2. Open each surface’s Misc. My Clicks Hub is absent; Settings is present and opens Settings. Viewfinder retains its own Misc tools; Stream retains Download/Retract; Light Table retains its own tools plus Provenance.
- [ ] 3. Tap direct-L1 My Clicks Hub from each surface. It opens the Hub and follows the same collapse/navigation behavior each time; returning restores the originating surface safely.
- [ ] 4. With the owed-action fixture online, the direct Hub control shows count `1`. Opening/looking does not clear it; resolving the action is the only terminal clear.
- [ ] 5. Apply the offline fixture. The same direct Hub control shows the offline state without moving out of the Hub-chevron pair or losing its accessibility identifier. Reconnect and verify owed count `1` returns.

## B. Collapse, expand, drag, and memory

- [ ] 6. Tap collapse. The whole toolbar becomes the shared-glass **Tools** capsule with label + chevron and no grip dots.
- [ ] 7. Tap anywhere on the Tools capsule, including its visible edge. It expands to L1 only.
- [ ] 8. Drag from the centre and then the visible edge of the Tools capsule. The whole capsule repositions; drop persists after expand/collapse.
- [ ] 9. Open an L2 branch, collapse, then expand. L2 is discarded and does not restore.
- [ ] 10. Collapse Viewfinder, switch to Light Table/Stream, then return. Each surface restores its independent expanded/collapsed memory.
- [ ] 11. Drag the expanded collapse chevron from its centre and visible edge. The whole expanded toolbar repositions; a short tap still collapses.

## C. Face icon scale

- [ ] 12. Light Table Faces L1 glyph fills about 75% of its disc: smaller than the former ~90% treatment but not the old tiny inset.
- [ ] 13. Faces L2 Face blur and Face markers glyphs use the same ~75% scale.

## D. Narrow L1 and X1 landscape

- [ ] 14. At **375pt / iPhone 13 mini**, load the mandatory crowded L1. It wraps/reflows without horizontal clipping or sideways scroll; every row remains fully inside top/bottom safe bounds.
- [ ] 15. Repeat the same unchanged crowded state at **390pt / iPhone 14**. No control disappears and no row hangs below the safe area.
- [ ] 16. Repeat at **402pt / iPhone 16 Pro**. Layout may use fewer rows, but tool order and action semantics remain unchanged.
- [ ] 17. At all three widths, My Clicks Hub + collapse behave as one atomic pair: adjacent, in that order, on the same row after every reflow and after opening/closing L2.
- [ ] 18. Drag a two-row crowded toolbar to both the top and bottom limits at all three widths. The complete measured frame remains visible; single-row placement remains unchanged.
- [ ] 19. X1 Viewfinder: rotate to both landscape orientations. Both Camera beans disappear and cannot intercept touches; return to portrait and both reappear. Light Table/Stream behavior is unchanged.

## E. Shared glass, accessibility, and beans

- [ ] 20. With Reduce Transparency OFF, expanded shell, collapsed Tools capsule, collapse chevron, and all visible beans use the same material/tint/wash/stroke/highlight language.
- [ ] 21. Inspect high-contrast content with L2 closed and open. Each glass role has exactly one unclipped outer shadow; the expanded shell never gains a second halo when L2 opens.
- [ ] 22. Turn Reduce Transparency ON. Every role switches to the same explicit opaque dark fill + clear hairline; blur/material is absent, text/glyphs remain readable, and each role still has one outer shadow. Turn it OFF and parity returns.
- [ ] 23. Tools capsule, collapse chevron, and every bean accept taps across their full visible surfaces, not only over the label/glyph. VoiceOver exposes one meaningful control per role.
- [ ] 24. Camera portrait inventory: leading `ring-handle-camera-to-stream` and trailing `ring-handle-camera-to-lighttable` both tap to route and accept their inward edge cross-drag; count/glyph, off-edge fraction, and active state remain correct.
- [ ] 25. Stream inventory: trailing `ring-handle-stream-to-camera` taps + edge-drags; leading `ring-handle-stream-to-lighttable` taps as a handle-only wrap. Exercise Stream’s hide-beans control/state and verify both become non-interactive, then restore.
- [ ] 26. Light Table inventory: leading `ring-handle-lighttable-to-camera` and trailing `ring-handle-lighttable-to-stream` both tap as handle-only routes. Horizontal strip/loupe gestures retain ownership; there is no edge cross-drag collision.

## F. Light Table provenance and non-bake

- [ ] 27. From the clean install, Light Table Misc shows Provenance **Off**. It is absent from direct L1 and absent from Viewfinder/Stream Misc.
- [ ] 28. Turn Provenance ON. Photo A shows the compact watermark inside the photo aperture; chrome/outside-photo areas do not.
- [ ] 29. Page to photo B and back. The displayed summary changes to B’s expected values and returns to A’s; no stale summary flashes or follows the wrong photo.
- [ ] 30. Open each photo in loupe, then zoom and pan through fit and zoomed states. The watermark remains bound to/transformed with that photo, never floats as toolbar chrome, never steals gestures, and remains readable.
- [ ] 31. Inspect both summaries. Only known mode (unknown omitted), style, aggregate kept/obscured/removed counts, locally resolved Click names, and timestamp may appear. No person ID, embedding, stranger identity, crop, raw UUID fallback, or location appears.
- [ ] 32. Terminate and relaunch with Provenance ON; it restores ON. Turn it OFF, terminate/relaunch, and verify it restores OFF and disappears from strip and loupe.
- [ ] 33. Turn Provenance ON and **save/develop** photo A. In **Photos → Recents**, open the newly written asset and zoom in: no watermark pixels are present.
- [ ] 34. With Provenance still ON, **publish** photo B to `QA Toolbar`. On account B, open the new item in **Stream → Inbound → QA Toolbar** and zoom in: no watermark pixels are present. Local strip/loupe presentation on A may remain ON.

## Reset

1. Return online and disable Network Link Conditioner/Airplane Mode.
2. Resolve or cancel the one owed action and confirm the Hub count returns to zero.
3. Set Provenance OFF and relaunch once.
4. Unarm `QA Toolbar`, remove test publications from the test feed where policy permits, and delete generated Photos assets from Recents and Recently Deleted.
5. Record any retained fixture IDs and failures in the Test record; do not leave an ambiguous pending action for the next run.
