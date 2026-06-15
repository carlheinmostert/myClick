// MyClick/Review/LightTable/Pill/ToolPillModel.swift
//
// The pure, view-independent model for the FLOATING TOOL PILL — a reusable, draggable, edge-snapping
// overlay that floats ABOVE a surface's content/zoom transform (so it is identical zoomed-out or
// zoomed-in) and presents a small set of mode-aware tools. This file holds ONLY value types and pure
// functions: no SwiftUI views, no gesture state. It is unit-testable with no host and no UserDefaults.
//
// Used on three Light Table surfaces (strip / loupe-at-fit / loupe-zoomed) and is component-ready for the
// viewfinder (which carries zero tools today). The pill is STATELESS about behaviour: a `PillTool` carries
// closures (`isOn`, `activate`) that read/mutate the real session truth LIVE — the pill never caches a bool.

import CoreGraphics

/// Which surface a pill instance belongs to. Drives BOTH per-surface position persistence (each surface
/// remembers where its pill rests and which edge it snapped to) and tool registration (which tools the
/// surface vends). A `String` raw value so it keys the persisted `[String: PillRest]` dictionary directly.
enum PillSurface: String, CaseIterable {
    case viewfinder
    case table          // Light Table strip (zoomed-out; `inspecting == nil`)
    case loupeAtFit     // loupe, photo at fit (`zoom <= fitZoom`)
    case loupeZoomed    // loupe, photo zoomed in (`zoom > fitZoom`)

    /// Pure derivation of the Light Table surface from the host's live state. Not inspecting -> the strip;
    /// inspecting at/under fit -> the loupe-at-fit surface; inspecting above fit -> the loupe-zoomed surface.
    /// The boundary is INCLUSIVE of fit (`zoom <= fitZoom` is "at fit"), matching the loupe's own
    /// `zoom <= fitZoom + epsilon` fit test. Pure + testable, so the host's `currentPillSurface` is a thin
    /// call into this.
    static func lightTable(inspecting: Bool, zoom: CGFloat, fitZoom: CGFloat) -> PillSurface {
        guard inspecting else { return .table }
        return zoom > fitZoom ? .loupeZoomed : .loupeAtFit
    }
}

/// The edge a released pill snapped to. Persisted so a reopen restores the dimmed ghost on the same edge
/// (AssistiveTouch-style: a snapped pill auto-dims to a ghost clinging to its edge).
enum PillEdge: String, Codable { case leading, trailing, top, bottom }

/// The persisted resting state for one surface: a NORMALIZED anchor point (each component 0...1 of the safe
/// frame) plus the snapped edge. Normalized so the rest survives a screen-size / safe-area change between
/// sessions (a different device, a rotation): we store "30% down the trailing edge", not an absolute point
/// that would land off-screen on a different geometry.
struct PillRest: Codable, Equatable {
    var anchorUnit: CGPoint   // each component clamped to 0...1, within the safe frame
    var edge: PillEdge

    /// A layout-safe default resting position per surface, used when nothing is persisted yet. The pill
    /// starts clinging to the TRAILING edge, a third of the way down — clear of the top power/undo band and
    /// the bottom drying-line band on the Light Table, and clear of the viewfinder's bottom control bar.
    static func defaultRest(for surface: PillSurface) -> PillRest {
        switch surface {
        case .viewfinder:   return PillRest(anchorUnit: CGPoint(x: 1, y: 0.34), edge: .trailing)
        case .table:        return PillRest(anchorUnit: CGPoint(x: 1, y: 0.30), edge: .trailing)
        case .loupeAtFit:   return PillRest(anchorUnit: CGPoint(x: 1, y: 0.34), edge: .trailing)
        case .loupeZoomed:  return PillRest(anchorUnit: CGPoint(x: 1, y: 0.34), edge: .trailing)
        }
    }
}

/// The resting identity of the whole pill: a SLIDERS / adjustments glyph (monochrome, single-accent — no
/// multi-colour, the app UI is monochrome). Stable across surfaces; the per-tool glyphs only appear in the
/// fanned-out tray.
enum PillIdentity {
    static let glyph = "slider.horizontal.3"
}

/// One tool the pill presents. The pill is STATELESS about behaviour — it only presents the tool and routes
/// the gesture to it. Two kinds:
///   - `.toggle`        — a single TAP flips a reversible on/off state. Reads `isOn` LIVE (a closure, never a
///                        cached bool) so a shared toggle (manual-obscure / markers, shared across strip +
///                        loupe) always reflects the one source of truth.
///   - `.holdToCommit`  — a DESTRUCTIVE / irreversible finalizer (shred, develop). A single tap is NEVER
///                        enough: the user presses and holds while a ring sweeps the pill; the action commits
///                        ONLY at the full ring (release early cancels). `holdCuePrefix` + `holdCueCount`
///                        build the "shred 7?" / "develop 3?" cue shown during the hold.
struct PillTool: Identifiable {
    enum Kind: Equatable { case toggle, holdToCommit }

    let id: String                  // stable id: "shred" / "manualObscure" / "develop" / "markers"
    let glyph: String               // SF Symbol shown for this tool when the pill is fanned into a tray
    let swipeGlyph: String?         // the up/down swipe indicator next to SHRED/DEVELOP only; nil for toggles
    let kind: Kind
    let isOn: () -> Bool            // LIVE read for toggles (on/off state cue); ignored for holdToCommit
    let isEnabled: () -> Bool       // LIVE read — a DISABLED finalizer is inert (no hold starts, no cue shows)
    let holdCuePrefix: String?      // "shred " -> "shred 7?" during the hold; nil for toggles
    let holdCueCount: (() -> Int)?  // LIVE N for the hold cue; nil for toggles
    let activate: () -> Void        // toggle: flip the state. holdToCommit: commit (called ONLY at full ring).

    init(id: String,
         glyph: String,
         swipeGlyph: String? = nil,
         kind: Kind,
         isOn: @escaping () -> Bool = { false },
         isEnabled: @escaping () -> Bool = { true },
         holdCuePrefix: String? = nil,
         holdCueCount: (() -> Int)? = nil,
         activate: @escaping () -> Void) {
        self.id = id
        self.glyph = glyph
        self.swipeGlyph = swipeGlyph
        self.kind = kind
        self.isOn = isOn
        self.isEnabled = isEnabled
        self.holdCuePrefix = holdCuePrefix
        self.holdCueCount = holdCueCount
        self.activate = activate
    }

    /// The live hold cue string ("shred 7?"), or nil for a toggle, a hold tool with no count prefix, OR a
    /// DISABLED finalizer (Fix 4a — nothing to develop / shred shows no "develop 0?" cue: the cue is inert when
    /// `isEnabled()` is false). Pure assembly of `holdCuePrefix` + `holdCueCount()` + "?", so the view just reads it.
    var holdCue: String? {
        guard isEnabled() else { return nil }
        guard let prefix = holdCuePrefix else { return nil }
        let n = holdCueCount?() ?? 0
        return "\(prefix)\(n)?"
    }
}

/// Whether a single TAP may invoke a tool of this kind. The destructive guard, expressed purely: a tap can
/// only fire a `.toggle`; a `.holdToCommit` finalizer NEVER fires on a tap (it requires the full hold ring).
enum PillTapDispatch {
    static func activatesOnTap(kind: PillTool.Kind) -> Bool {
        switch kind {
        case .toggle:       return true
        case .holdToCommit: return false
        }
    }
}

/// The hold-to-commit progress law: the destructive action commits ONLY when the ring sweep reaches full.
/// Release-early-cancels is structural here — anything below 1.0 is a cancel, exactly 1.0 (or beyond) commits.
enum HoldCommit {
    static func committed(progress: CGFloat) -> Bool { progress >= 1.0 }
}

/// Pure snapping / persistence geometry for the pill. Kept free of SwiftUI so the snap law and the
/// normalize<->resolve round-trip are unit-testable with no host. All points are in the surface's own
/// coordinate space; `safe` is the device-true safe frame the host threads in (never a nested-reader lie).
enum PillSnap {
    /// Given a RELEASE point and the safe frame, return the nearest edge and the clamped resting point ON
    /// that edge. "Nearest edge" is decided by the smallest distance to each of the four edges; the resting
    /// point pins the pill's CENTRE a `margin` in from that edge, and clamps the free axis so the whole pill
    /// (half its size + margin) stays inside the safe frame. A degenerate (empty) safe frame snaps to its
    /// origin on the leading edge, harmlessly.
    static func snap(point: CGPoint, in safe: CGRect, pillSize: CGSize, margin: CGFloat) -> (edge: PillEdge, point: CGPoint) {
        guard safe.width > 0, safe.height > 0 else { return (.leading, CGPoint(x: safe.minX, y: safe.minY)) }
        let distLeading = point.x - safe.minX
        let distTrailing = safe.maxX - point.x
        let distTop = point.y - safe.minY
        let distBottom = safe.maxY - point.y
        let minDist = min(distLeading, distTrailing, distTop, distBottom)

        let halfW = pillSize.width / 2
        let halfH = pillSize.height / 2
        // Clamp the FREE axis (the one not pinned to the edge) so the pill stays fully inside the safe frame.
        func clampX(_ x: CGFloat) -> CGFloat { min(max(safe.minX + halfW + margin, x), safe.maxX - halfW - margin) }
        func clampY(_ y: CGFloat) -> CGFloat { min(max(safe.minY + halfH + margin, y), safe.maxY - halfH - margin) }

        let edge: PillEdge
        let resting: CGPoint
        if minDist == distLeading {
            edge = .leading
            resting = CGPoint(x: safe.minX + halfW + margin, y: clampY(point.y))
        } else if minDist == distTrailing {
            edge = .trailing
            resting = CGPoint(x: safe.maxX - halfW - margin, y: clampY(point.y))
        } else if minDist == distTop {
            edge = .top
            resting = CGPoint(x: clampX(point.x), y: safe.minY + halfH + margin)
        } else {
            edge = .bottom
            resting = CGPoint(x: clampX(point.x), y: safe.maxY - halfH - margin)
        }
        return (edge, resting)
    }

    /// Convert an absolute resting point + its snapped edge into a NORMALIZED `PillRest` for persistence: the
    /// anchor's components are expressed as 0...1 fractions of the safe frame (clamped), so a different
    /// geometry on the next session resolves them back to a valid on-screen point. A degenerate safe frame
    /// normalizes to the origin (0,0).
    static func normalize(point: CGPoint, edge: PillEdge, in safe: CGRect) -> PillRest {
        guard safe.width > 0, safe.height > 0 else { return PillRest(anchorUnit: .zero, edge: edge) }
        let ux = (point.x - safe.minX) / safe.width
        let uy = (point.y - safe.minY) / safe.height
        let clamped = CGPoint(x: min(max(0, ux), 1), y: min(max(0, uy), 1))
        return PillRest(anchorUnit: clamped, edge: edge)
    }

    /// Convert a persisted normalized `PillRest` into an absolute resting point for a given safe frame + pill
    /// size. The pinned axis is recomputed from the edge (so the pill always rests a `margin` in from its
    /// snapped edge, even if the geometry changed); only the FREE axis comes from the stored fraction, clamped
    /// so the pill stays fully inside. This is the inverse of `normalize` for the free axis and authoritative
    /// for the pinned axis.
    static func resolve(_ rest: PillRest, in safe: CGRect, pillSize: CGSize, margin: CGFloat) -> CGPoint {
        guard safe.width > 0, safe.height > 0 else { return CGPoint(x: safe.minX, y: safe.minY) }
        let halfW = pillSize.width / 2
        let halfH = pillSize.height / 2
        let freeX = safe.minX + rest.anchorUnit.x * safe.width
        let freeY = safe.minY + rest.anchorUnit.y * safe.height
        func clampX(_ x: CGFloat) -> CGFloat { min(max(safe.minX + halfW + margin, x), safe.maxX - halfW - margin) }
        func clampY(_ y: CGFloat) -> CGFloat { min(max(safe.minY + halfH + margin, y), safe.maxY - halfH - margin) }
        switch rest.edge {
        case .leading:  return CGPoint(x: safe.minX + halfW + margin, y: clampY(freeY))
        case .trailing: return CGPoint(x: safe.maxX - halfW - margin, y: clampY(freeY))
        case .top:      return CGPoint(x: clampX(freeX), y: safe.minY + halfH + margin)
        case .bottom:   return CGPoint(x: clampX(freeX), y: safe.maxY - halfH - margin)
        }
    }
}

/// The pure "should this empty-image placement actually drop a mask?" gate. The fix for the existing
/// browse-time accidental-manual-obscure bug: placement only happens when the shared manual-obscure MODE is
/// ON. While OFF, an empty-space tap is a no-op (browse/pan/zoom only); selecting / toggling an EXISTING
/// region stays mode-independent (harmless and useful). Pure so the real `handlePhotoTap` calls into it and
/// the test covers the exact code path.
enum ManualPlacementGate {
    /// `true` only for the add-a-new-mask action AND with the mode on. Every other action is unaffected by
    /// the mode (returns its natural allow): the gate is specifically about NOT placing a stray mask while
    /// browsing.
    static func shouldPlace(action: PhotoTapRouter.Action, modeOn: Bool) -> Bool {
        switch action {
        case .addManual: return modeOn
        default:         return true
        }
    }
}
