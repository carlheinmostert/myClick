# X38 — Simulator hang repro (tip `a716d66e`)

**Can reproduce on Simulator: YES**

**Worktree:** `/Users/chm/dev/myclick-rats-and-mice`  
**Tip SHA:** `a716d66e15bc22a27e96dd5190b5f98748716253`  
**Sim:** iPhone 17 Pro (`BF2067FD-3C05-4EDE-BCA8-F4CBE079E9CF`), iOS 26.5  
**Phone:** build **1633** still Fail (do not install from this doc)

---

## What fails

MainActor / UI event loop freezes. XCTest reports:

```text
Unable to monitor event loop
Failed to get matching snapshot: Application camera.myclick.ios.dev is not running
```

App then dies or becomes unreachable to AX. Same class as Carl’s phone freeze on LT bean.

---

## A. Automated repro (preferred — reliable)

From worktree tip **`a716d66e`** (no WIP fix stash applied):

```bash
cd /Users/chm/dev/myclick-rats-and-mice/ios
UDID=BF2067FD-3C05-4EDE-BCA8-F4CBE079E9CF
xcrun simctl boot "$UDID" 2>/dev/null || true

xcodebuild test \
  -project MyClick.xcodeproj \
  -scheme MyClick \
  -destination "platform=iOS Simulator,id=$UDID" \
  -only-testing:'MyClickUITests/LightTableBeanHangUITests/testOpenLightTableViaBeanHandle' \
  -derivedDataPath DerivedDataX38TipA716 \
  -parallel-testing-enabled NO \
  2>&1 | tee /tmp/x38-tip-a716-uitest.log
```

**Pass criterion:** stub `lighttable.open.stub` appears &lt; 8s and app stays `.runningForeground`.  
**Fail (tip today):** `** TEST FAILED **` with `Unable to monitor event loop`.

### Evidence captured 2026-07-12 ~09:36 (tip `a716d66e`)

| Artefact | Path |
| --- | --- |
| Full UITest log | `/tmp/x38-tip-a716-uitest.log` |
| Hang snippet | `.cursor/x38-tip-a716-hang-snippet.txt` |
| xcresult | `ios/DerivedDataX38TipA716/Logs/Test/Test-MyClick-2026.07.12_09-31-19-+0200.xcresult` |
| Post-run sim screenshot | `.cursor/x38-tip-a716-after-hang.png` |

Key lines (timeline):

```text
t =    23.14s Setting device orientation to Portrait
t =    23.16s     Wait for camera.myclick.ios.dev to idle
t =    47.26s Unable to monitor event loop          ← MainActor wedged (~24s idle wait)
t =    48.69s Waiting 10.0s for ring-handle-camera-to-lighttable
… peanut never appears (event loop already dead) …
error: Application camera.myclick.ios.dev is not running
Test Case '…testOpenLightTableViaBeanHandle' failed (85.771 seconds).
** TEST FAILED **
```

Exit code from `xcodebuild test`: **65**.

Interpretation: under `-uiTesting`, tip `a716d66e` wedges the event loop during camera settle (before AX can see the LT bean). Same failure class Carl hits on phone bean→LT (`Unable to monitor event loop` / lost connection). Peanut never mounts because MainActor is already stuck.

Console filter while reproducing:

```text
subsystem == "camera.myclick" OR eventMessage CONTAINS[c] "X38"
```

---

## B. Manual repro (Simulator UI)

**Prefer A (UITest).** Cold `simctl launch` without `-uiTesting` often lands on the **Account** gate (see `.cursor/x38-manual-before-tap.png`) — no camera peanuts. UITest passes `-uiTesting` so it reaches camera.

Manual path that reaches camera:

1. Boot **iPhone 17 Pro** (`BF2067FD-3C05-4EDE-BCA8-F4CBE079E9CF`).
2. Install tip app from `DerivedDataX38TipA716/.../MyClick.app`.
3. Launch with UITesting flag (or sign in first):

```bash
xcrun simctl launch "$UDID" camera.myclick.ios.dev -uiTesting
```

4. Portrait only. Dismiss Continue / permission alerts if any.
5. Wait for viewfinder + **right-edge peanut** (`ring-handle-camera-to-lighttable`).
6. Tap right peanut (or `idb ui tap --udid $UDID 395 437`).
7. **Hang:** freeze / stub never paints / process pegs CPU; Console quiet after tap.

Screenshot: `xcrun simctl io $UDID screenshot .cursor/x38-manual-hang.png`

---

## Notes on tip nuclear stub (`a716d66e`)

Tip already keeps an empty LT stub until second tap / 2.5s, disables LT open animation, defers camera `stop()`.  
**Sim still hangs** → remaining cause is beyond PreferenceKey defer + nuclear stub (size feedback / preview publish storm / peanut TimelineView remount — see WIP stash `x38-wip-fix`).

---

## Stack X38 (open)

| ID | What | Status | Build | Needs Carl? |
| --- | --- | --- | --- | --- |
| X38 | Bean→LT freezes MainActor (sim + phone) | **Sim Fail reproduced** on `a716d66e`; phone **1633 Fail** | Tip `a716d66e` / phone 1633 | No install yet — fix on sim first |
| X38-repro | UITest `LightTableBeanHangUITests` | Fail = hang present | Sim | — |
| X38-fix | WIP stash `x38-wip-fix` (freeze glass, pause preview publishes, no ignoresSafeArea on stub) | Not yet verified Pass | — | After sim Pass, Carl installs |

---

## Next (after this recipe)

1. `git stash pop` → `x38-wip-fix`
2. Re-run the same UITest until **Pass**
3. Commit; report tip SHA for phone install (Carl asks)
