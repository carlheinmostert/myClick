// MyClick/StreamingUI/Stream/StreamBeansDiagnostic.swift
//
// TEMPORARY device-debug harness for E2/E7/E9/E10 (build 1175+ third failure). Toggle in Settings
// (Developer) -> "Stream beans diagnostic HUD". Shows live state on-screen without Xcode attached;
// flips also log to os_log (subsystem camera.myclick, category stream-beans).
//
// BEAN RENDER SITE INVENTORY (complete as of integ @ cd268d8c + #592 fix):
//   1. FloatingToolPill (toolbar pill) — StreamView.pillOverlay, mounted as `.overlay { pillOverlay }` on
//      streamContent AFTER peek overlay, BEFORE focus overlay. Gated: `if !model.streamBeansHidden`.
//      Single instance; surface `.stream`; no ToolPillModel global bypass.
//   2. Metadata capsules (per-photo bottom labels) — THREE code paths:
//      a) StreamGridCellMetadataBean (UICollectionView cells, default grid path) — click-name chip +
//         ViewTime chip + timestamp row (Carl's "stack/jar + 0" / "camera + 0" read = click + ViewTime at 0.0s).
//         #590/#591 tried gating inside one `UIHostingConfiguration` body; device still painted ghost capsule
//         pixels even when HUD read hidden=1 (build 1186). #592: TWO cell registrations + `StreamGridCellCore`
//         (no metadata subtree) when beans hidden — metadata never enters the hosting tree.
//      b) BigPhotoRow.photoMetadataBean (legacy eager LazyVStack feed) — reactive gate. UNREACHABLE in practice:
//         the eager feed only renders the entitlement-gate / heart-empty / constraint-empty screens now, which
//         carry no photos, so this path paints no beans. Listed for completeness, not as a suspect.
//      c) No feed-level capsule row; capsules are per-cell only.
//   3. RingNavShell stream peanut handles (Light Table wrap + back-to-camera) — gated by `streamBeansHidden`
//      (`streamPeanutHandlesVisible`). Carl's left "folder+0" / right "camera+0" during spine-expanded grid
//      were these edge tabs, not FloatingToolPill or metadata capsules. Inset still reads timelineSpine*ForRingNav.
//   4. StreamToolPillContent — presentational content INSIDE FloatingToolPill when card open; no independent mount.
//   5. No duplicate pill instances found outside StreamView.pillOverlay.
//
// SIMULATOR REPRO STEPS (manual — no automated UI test yet):
//   1. Settings -> Developer -> ON "Stream beans diagnostic HUD". (There is NO "Stream grid (UICollectionView)"
//      toggle to check — it was retired and the grid is now the only render path. Do not go hunting for it.)
//   2. Open Stream tab; badge top-trailing shows hidden=0, spine vis/exp from model.
//   3. Grid -> tap left edge to expand spine -> expect hidden=1; if pill/capsules still visible -> RENDER PATH bug.
//   4. Collapse spine -> hidden=0.
//   5. Single-tap photo (peek) -> hidden=1; pill should unmount.
//   6. Double-tap photo (Focus) -> hidden=1, focus=1.
//   7. If hidden=1 on badge while beans visible -> state machine OK, fix render path (UIHostingConfiguration).
//   8. If hidden=0 while beans should hide -> state machine bug (publish/sync deferred one tick — fixed build 1178).
//   Headless sim screenshot (DEBUG): launch `-StreamingUIStream -StreamE2SimVerify`, wait ~4s, screenshot —
//   expect expanded spine + no bottom metadata capsules on feed photos (#592).

import OSLog
import SwiftUI

enum StreamBeansDiagnostic {
    private static let log = Logger(subsystem: "camera.myclick", category: "stream-beans")

    /// Log every `streamBeansHidden` flip (and the inputs that drive it).
    static func logFlip(hidden: Bool,
                        peeked: Bool,
                        focus: Bool,
                        spineVisible: Bool,
                        spineExpanded: Bool,
                        vmID: ObjectIdentifier) {
        log.info("""
            streamBeansHidden=\(hidden, privacy: .public) \
            peek=\(peeked, privacy: .public) focus=\(focus, privacy: .public) \
            spineVis=\(spineVisible, privacy: .public) spineExp=\(spineExpanded, privacy: .public) \
            vm=\(String(describing: vmID), privacy: .public)
            """)
    }

    /// One-line summary for the on-screen badge.
    static func badgeLine(hidden: Bool,
                          modelPeek: Bool,
                          focus: Bool,
                          spineVisible: Bool,
                          spineExpanded: Bool,
                          localSpineExpanded: Bool,
                          localPeek: Bool,
                          localFocus: Bool,
                          useGrid: Bool,
                          vmID: ObjectIdentifier) -> String {
        let mismatch = (localPeek != modelPeek) || (localFocus != focus) || (localSpineExpanded != spineExpanded)
        let grid = useGrid ? "CV" : "Lazy"
        let warn = mismatch ? " DESYNC" : ""
        let overlays = hidden
            ? "mounts: spine,heart (meta+pill+peanut OFF)"
            : "mounts: meta,pill,peanut,spine,heart"
        return """
        hidden=\(hidden ? 1 : 0) peek=\(modelPeek ? 1 : 0) focus=\(focus ? 1 : 0) \
        spine=\(spineVisible ? 1 : 0)/\(spineExpanded ? 1 : 0) locSpine=\(localSpineExpanded ? 1 : 0) \
        \(grid) vm=\(String(describing: vmID).suffix(6))\(warn)
        \(overlays)
        """
    }
}

/// On-screen HUD — top-trailing, monospace, high contrast. Reads model + local view state every render.
struct StreamBeansDiagnosticBadge: View {
    @ObservedObject var model: StreamViewModel
    let localSpineExpanded: Bool
    let localPeek: Bool
    let localFocus: Bool
    let useGridFeed: Bool

    var body: some View {
        let line = StreamBeansDiagnostic.badgeLine(
            hidden: model.streamBeansHidden,
            modelPeek: model.peekedID != nil,
            focus: model.streamFocusActive,
            spineVisible: model.timelineSpineVisibleForRingNav,
            spineExpanded: model.timelineSpineExpandedForRingNav,
            localSpineExpanded: localSpineExpanded,
            localPeek: localPeek,
            localFocus: localFocus,
            useGrid: useGridFeed,
            vmID: ObjectIdentifier(model)
        )
        VStack(alignment: .trailing, spacing: 2) {
            Text("BEANS DEBUG")
                .font(.system(size: 9, weight: .bold))
            Text(line)
                .font(.system(size: 8, weight: .medium, design: .monospaced))
                .multilineTextAlignment(.trailing)
            if model.streamBeansHidden {
                Text("expect pill+capsules+peanuts GONE")
                    .font(.system(size: 8, weight: .semibold))
                    .foregroundStyle(.yellow)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(Color.black.opacity(0.72))
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.orange.opacity(0.8), lineWidth: 1))
        .foregroundStyle(.white)
        .padding(.top, 52)
        .padding(.trailing, 6)
        .allowsHitTesting(false)
        .accessibilityIdentifier("stream-beans-diagnostic")
    }
}
