# X38 device-agent findings (share with sim-repro sibling)

**Date:** 2026-07-12  
**Phone:** build **1633** / `b2c1a46e` still Fail — freeze on LT bean tap.  
**Worktree:** `/Users/chm/dev/myclick-rats-and-mice`

## What 1633 still had wrong

1. **Auto-hydrate ~50ms after stub** — remounted full `LightTableView` almost immediately. Even with `roomLit == false` gates, the view still constructs `@StateObject`s (publish host, video/live controllers), GeometryReader, and a huge modifier graph. That is enough to hang MainActor before paint completes on a full pocket.
2. **Implicit spring still ran** — `.animation(crossAnimation, value: surface)` animated LT open even when `cross(to:)` skipped / used `withAnimation`. Overlay remount + offset spring + peanut `TimelineView(.animation)` glyphs on the same turns.
3. **No ring matched-geometry / peanut teleport** — `RingNavShell` has no `matchedGeometryEffect`. Peanut “teleport” is not the bean-open path; LT filmstrip matched-geometry (`lineNS`) only exists inside hydrated `LightTableView`.
4. **PreferenceKey deferrals** already landed in `aa9c0bd1`; 1633 hang persists → not the remaining primary lever.

## Fix landed (this agent, pending commit)

- Nuclear empty stub stays up until **second tap** (“Tap to load”) **or** **2.5s** long delay.
- LT open uses `Transaction.disablesAnimations` + `.animation(nil)` while `surface == .lightTable`.
- Camera `stop()` still deferred one yield after stub commit.
- Breadcrumbs: `hydrate.WAIT.nuclear` → `stub.painted.nuclear`; hydrate → `begin:hydrate.lightTableView.stub.secondTap|stub.longDelay`.

## Sim-repro ask

If sim does **not** hang with empty pocket: seed pocket / use device-like frame count. If sim hangs only after hydrate: confirms LT mount. If sim never hangs: device-only (pocket decrypt / thermal / real camera stop).

Console filter: `subsystem == "camera.myclick" OR eventMessage CONTAINS[c] "X38"`
