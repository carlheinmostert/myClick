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
import Foundation

/// Which surface a pill instance belongs to. Drives BOTH per-surface position persistence (each surface
/// remembers where its pill rests and which edge it snapped to) and tool registration (which tools the
/// surface vends). A `String` raw value so it keys the persisted `[String: PillRest]` dictionary directly.
enum PillSurface: String, CaseIterable {
    case viewfinder
    case table          // Light Table strip (zoomed-out; `inspecting == nil`)
    case loupeAtFit     // loupe, photo at fit (`zoom <= fitZoom`)
    case loupeZoomed    // loupe, photo zoomed in (`zoom > fitZoom`)
    case stream         // the Stream feed — its consolidated chrome rides the same FloatingToolPill (§15.2)

    /// Pure derivation of the Light Table surface from the host's live state. Not inspecting -> the strip;
    /// inspecting at/under fit -> the loupe-at-fit surface; inspecting above fit -> the loupe-zoomed surface.
    /// The boundary is INCLUSIVE of fit (`zoom <= fitZoom` is "at fit"), matching the loupe's own
    /// `zoom <= fitZoom + epsilon` fit test. Pure + testable, so the host's `currentPillSurface` is a thin
    /// call into this.
    static func lightTable(inspecting: Bool, zoom: CGFloat, fitZoom: CGFloat) -> PillSurface {
        guard inspecting else { return .table }
        return zoom > fitZoom ? .loupeZoomed : .loupeAtFit
    }

    /// Collapse memory group (model v14/v15): Viewfinder / Light Table / Stream — loupe contexts share
    /// Light Table memory with the strip.
    var collapseGroup: PillCollapseGroup {
        switch self {
        case .viewfinder: return .viewfinder
        case .table, .loupeAtFit, .loupeZoomed: return .lightTable
        case .stream: return .stream
        }
    }
}

/// Per-surface-family collapse memory key (Viewfinder · Light Table · Stream). Loupe rungs share `.lightTable`.
enum PillCollapseGroup: String, CaseIterable, Equatable {
    case viewfinder
    case lightTable
    case stream
}

/// THE THREE DISCRETE LOUPE ZOOM LEVELS (#17). The loupe no longer zooms continuously from fit to max — it
/// SNAPS between exactly three rungs: `fit` (the whole photo, 1x), `medium` (the midpoint), and `max` (pixel
/// peek). The pinch and the double-tap both resolve to the NEAREST of these three; there is no in-between
/// resting scale. The loupe DEFAULTS to `.medium` on open (a fresh inspect starts one rung in, not at fit).
///
/// THE VIEWFINDER IS NOT A LEVEL. Back-to-camera is the surface tab (the ring), never a zoom-out off the
/// bottom of this ladder — so this enum spans ONLY the in-loupe photo zoom. It drives the loupe's OWN snap /
/// double-tap behaviour; it is NOT read by the bar's depth gauge (F15: the bar reads `PillNavDepth` — the drill
/// ladder — not this loupe-internal zoom rung).
///
/// Pure value type + pure snap math, so the loupe gestures and a test all agree on the three scales and the
/// nearest-rung rule with no SwiftUI host.
enum LoupeZoomLevel: Int, CaseIterable {
    case fit = 0       // the whole photo (1x) — the slide/decision surface
    case medium = 1    // the midpoint rung — the loupe's default on open
    case max = 2       // pixel peek (the deepest rung)

    /// The continuous photo-zoom scale this discrete level maps to, given the loupe's own `fitZoom` (1) and
    /// `maxZoom` (the deepest pinch). `medium` is the GEOMETRIC midpoint between fit and max (a perceptually
    /// even step on a multiplicative zoom axis), so the three rungs feel evenly spaced rather than bunched.
    func scale(fitZoom: CGFloat, maxZoom: CGFloat) -> CGFloat {
        switch self {
        case .fit:    return fitZoom
        case .medium: return (fitZoom * maxZoom).squareRoot()   // geometric midpoint
        case .max:    return maxZoom
        }
    }

    /// The discrete level a raw continuous zoom is NEAREST to, measured on the multiplicative (log) axis so a
    /// pinch that lands halfway between two rungs (perceptually) snaps to the closer one. The pinch tracks
    /// continuously for feel; on release this picks the rung to settle onto. Degenerate inputs clamp to `fit`.
    static func nearest(to raw: CGFloat, fitZoom: CGFloat, maxZoom: CGFloat) -> LoupeZoomLevel {
        guard raw > 0, fitZoom > 0, maxZoom > fitZoom else { return .fit }
        let logRaw = Foundation.log(raw)
        return allCases.min(by: { a, b in
            abs(Foundation.log(a.scale(fitZoom: fitZoom, maxZoom: maxZoom)) - logRaw)
                < abs(Foundation.log(b.scale(fitZoom: fitZoom, maxZoom: maxZoom)) - logRaw)
        }) ?? .fit
    }

    /// The NEXT rung up, wrapping max -> fit. Drives the double-tap cycle (a double-tap steps one rung deeper,
    /// and from the deepest rung returns to fit), so a double-tap is a discrete three-state cycle, not a
    /// two-state fit<->zoom flip.
    var next: LoupeZoomLevel {
        LoupeZoomLevel(rawValue: rawValue + 1) ?? .fit
    }
}

/// The edge a released pill snapped to. Persisted so a reopen restores the dimmed ghost on the same edge
/// (AssistiveTouch-style: a snapped pill auto-dims to a ghost clinging to its edge).
enum PillEdge: String, Codable { case leading, trailing, top, bottom }

/// THE DRILL DEPTH — the three-step ladder the bar's nav cluster expresses: table (the Light Table strip) ·
/// photo (the loupe at fit) · zoom (the loupe zoomed in). The bar shows a three-dot BREADCRUMB with every dot
/// UP TO AND INCLUDING the current depth FILLED (a depth gauge, not a single marker), plus a single OUT handle
/// (loupe only, since F16) that steps one rung back. A pure derivation from `PillSurface` so the bar and a test
/// agree on which dots are lit and how deep we are.
///
/// F15 L1/L2/L3 SEMANTICS (restored):
///   - `.table` (L1) — the strip + streams (the default Light Table band/strip view with streams)
///   - `.photo` (L2) — the loupe at fit (double-tap to fit fullscreen)
///   - `.zoom`  (L3) — the loupe zoomed past fit (pinch beyond fullscreen)
/// The breadcrumb mounts on ALL three Light Table surfaces — standalone on the strip (whose out handle F16
/// removed), beside the out-handle on the loupe. F15 had wrongly been reading `LoupeZoomLevel` (the loupe's
/// internal fit/medium/max zoom rung) as the bar's depth gauge; that is the wrong ladder and was restored to
/// this `PillNavDepth`.
///
/// The old `camera` rung was DROPPED (F15): the Light Table is a swipe surface now, not a drill-in from the
/// camera, so the viewfinder is no longer a rung on this ladder — entering the strip reads as 1-of-3, not 2-of-4.
enum PillNavDepth: Int, CaseIterable {
    case table = 0    // the Light Table strip — the shallowest rung
    case photo = 1    // the loupe at fit (one photo, full-screen)
    case zoom = 2     // the loupe zoomed in past fit

    /// The depth a given pill surface sits at. The breadcrumb fills every dot UP TO AND INCLUDING this one
    /// (a depth gauge, not a single marker), so a glance reads "I am one rung in". Pure + testable. The
    /// viewfinder and Stream surfaces carry no drill-ladder nav (no out handle is mounted there), so they map to
    /// the shallowest rung as an unused placeholder.
    static func from(surface: PillSurface) -> PillNavDepth {
        switch surface {
        case .viewfinder:  return .table   // no drill-ladder nav on the viewfinder; depth is unused
        case .table:       return .table
        case .loupeAtFit:  return .photo
        case .loupeZoomed: return .zoom
        case .stream:      return .table   // the Stream pill carries no drill-ladder nav; depth is unused
        }
    }
}

/// THE OUT-HANDLE ROUTING — what a single press of the bar's drill-OUT handle does on each surface. It steps
/// back exactly one rung WITHIN the loupe. A pure decision so the host wires the closure for the returned case
/// and a test pins the per-surface routing.
///
/// The STRIP (`.table`) no longer carries an out handle (F16): the old power (drill-out) button was removed
/// outright — the left/right surface tabs are now the way in and out of the Light Table, so leaving the strip is
/// a tab, not a bar button. The out handle survives only at the loupe rungs, where it steps back one rung. The
/// VIEWFINDER never had one (its leading slot hosted the drill-IN handle, itself removed earlier).
enum PillOutRoute: Equatable {
    case none           // no out handle here
    case loupeToStrip   // (retained for the host's drillOut switch) loupe -> close back to the strip

    /// The single-press route for a surface. The LONG-PRESS (handled in the view) is always "go straight to the
    /// camera" regardless of depth, so it is not modelled here.
    ///
    /// K36 — the loupe's back-chevron OUT HANDLE is REMOVED. Double-tap at fit/100% now dismisses the loupe back
    /// to the film strip (K32), so the bar's back-chevron is redundant chrome and Carl asked for it gone. NO
    /// surface mounts an out handle any more: the viewfinder/strip/Stream never did (F16), and the loupe now
    /// exits via double-tap (and pinch-out floors at fit). `.loupeToStrip` is kept on the enum only so the host's
    /// `drillOut` switch stays exhaustive if a future affordance re-wires it.
    static func single(for surface: PillSurface) -> PillOutRoute {
        .none
    }

    /// Whether this surface shows an OUT handle at all — NONE now (K36 removed the loupe's back-chevron).
    static func showsOutHandle(for surface: PillSurface) -> Bool {
        single(for: surface) != .none
    }
}

/// The device ORIENTATION a pill rest belongs to (item 13). The pill now remembers its position per
/// orientation as well as per surface: parking it in portrait must NOT move it in landscape, and vice versa
/// — the two layouts have completely different safe frames (the trailing edge a third of the way down lands
/// in different places), so one shared rest would jump the pill on every rotation. Only the COARSE distinction
/// matters (portrait vs landscape); we don't split the two landscape variants — a normalized anchor still
/// survives a left<->right flip within "landscape" because it re-resolves against the current safe frame.
enum PillOrientation: String, CaseIterable {
    case portrait
    case landscape

    /// Derive the coarse orientation from a safe frame's shape. Wider-than-tall (or square) reads as landscape;
    /// taller reads as portrait. Pure + testable so the host's "which orientation am I in" is a thin call into
    /// this, fed the SAME device-true frame the pill snaps inside (never `UIDevice.orientation`, which lies
    /// during transitions and face-up). A degenerate frame defaults to portrait (the app's primary orientation).
    static func from(safeFrame: CGRect) -> PillOrientation {
        guard safeFrame.width > 0, safeFrame.height > 0 else { return .portrait }
        return safeFrame.width >= safeFrame.height ? .landscape : .portrait
    }
}

/// The composite persistence key for one pill rest (item 13) — BOTH the surface AND the orientation. A pure
/// string builder so the instance path (`AppSettings.setPillRest`) and the construction-free statics
/// (`storedSetPillRest`) agree byte-for-byte on the key, and so a test can pin the exact shape. Format is
/// "<surface>.<orientation>", e.g. "table.portrait" / "loupeZoomed.landscape".
///
/// MIGRATION NOTE: the previous shape keyed by `PillSurface.rawValue` alone ("table"). Those legacy entries
/// simply don't match a composite key, so a pill with an old saved rest falls back to its per-surface default
/// once — harmless, a one-time reposition on first launch after this ships. We don't migrate them (the rest is
/// a convenience position, not user data worth a migration path).
enum PillRestKey {
    static func make(surface: PillSurface, orientation: PillOrientation) -> String {
        "\(surface.rawValue).\(orientation.rawValue)"
    }
}

/// The persisted resting state for one surface: a NORMALIZED anchor point (each component 0...1 of the safe
/// frame) plus the snapped edge. Normalized so the rest survives a screen-size / safe-area change between
/// sessions (a different device, a rotation): we store "30% down the trailing edge", not an absolute point
/// that would land off-screen on a different geometry.
struct PillRest: Codable, Equatable {
    var anchorUnit: CGPoint   // each component clamped to 0...1, within the safe frame
    var edge: PillEdge

    /// A layout-safe default resting position, used when nothing is persisted yet. The MERGED TOOLBAR (item A)
    /// free-floats and DEFAULTS TO TOP-CENTRE (Carl): `anchorUnit` is the bar's CENTRE as a 0...1 fraction of
    /// the safe frame, and the bar resolves it via `PillFloat` (both axes, clamped on-screen). `y == 0` clamps
    /// to just below the safe top. `edge` is vestigial for the free-float bar but kept for the persisted struct
    /// shape (and the legacy edge-snap helpers + their tests). Same default on every surface — top-centre, clear
    /// of the LT power/undo band and the viewfinder shutter band (both already inset out of each `pillSafeFrame`).
    static func defaultRest(for surface: PillSurface) -> PillRest {
        // Top-centre, ~9% down — clear of the dynamic island on first launch (AH3 lets the user then drag it
        // anywhere, including over the island). `anchorUnit` is the bar's centre as a fraction of the FULL screen.
        PillRest(anchorUnit: CGPoint(x: 0.5, y: 0.09), edge: .top)
    }
}

/// FREE-FLOAT geometry for the merged toolbar (item A). Unlike the legacy edge-snapping `PillSnap` (which pins
/// one axis to the nearest edge), the bar floats anywhere the user drops it — both axes of its centre are
/// meaningful — clamped only so the whole bar stays on-screen. Pure + host-free so the clamp / normalize /
/// resolve round-trip is unit-testable. All points are in the surface's own space; `safe` is the device-true
/// safe frame the host threads in (already inset out of the shutter / power bands).
enum PillFloat {
    /// L2 expansion direction (X26). Prefer south (grow down from a frozen top edge); fall back to north
    /// (grow up from a frozen bottom edge) when south would clip. Dynamic Island is a north obstruction only.
    enum L2ExpandDirection: Equatable {
        case south
        case north
    }

    /// Frozen L1 edge for one L2-open session (X26). Direction chosen at open; L1 X/Y stay put until close.
    struct L2ExpandSession: Equatable {
        var direction: L2ExpandDirection
        /// Absolute X of the chrome's leading edge (frozen for the open).
        var frozenLeadingX: CGFloat
        /// Absolute Y of the L1 TOP edge when expanding south, or L1 BOTTOM edge when expanding north.
        var frozenEdgeY: CGFloat
        /// L1-only height at the moment of open (used to keep the frozen edge on the L1 row).
        var l1Height: CGFloat
    }

    /// Clamp a desired CENTRE so the whole bar (half its size + margin) stays inside the safe frame. A
    /// degenerate frame returns its centre, harmlessly.
    static func clampCentre(_ c: CGPoint, in safe: CGRect, size: CGSize, margin: CGFloat) -> CGPoint {
        guard safe.width > 0, safe.height > 0 else { return CGPoint(x: safe.midX, y: safe.midY) }
        let hw = size.width / 2 + margin
        let hh = size.height / 2 + margin
        // If the bar is wider/taller than the frame, fall back to the frame centre on that axis (no valid clamp).
        let x = safe.width  >= hw * 2 ? min(max(safe.minX + hw, c.x), safe.maxX - hw) : safe.midX
        let y = safe.height >= hh * 2 ? min(max(safe.minY + hh, c.y), safe.maxY - hh) : safe.midY
        return CGPoint(x: x, y: y)
    }

    /// Clamp using the full rendered size, then return the corresponding top-leading frame. Keeping the centre
    /// and origin conversion together prevents a multi-row toolbar from being clamped as 86pt tall but positioned
    /// as though it were still the original 46pt single row.
    static func clampedFrame(
        around desiredCentre: CGPoint,
        in safe: CGRect,
        size: CGSize,
        margin: CGFloat
    ) -> CGRect {
        let centre = clampCentre(desiredCentre, in: safe, size: size, margin: margin)
        return CGRect(
            x: centre.x - size.width / 2,
            y: centre.y - size.height / 2,
            width: size.width,
            height: size.height
        )
    }

    /// Normalize a clamped centre to 0...1 of the safe frame for persistence (BOTH axes — free float).
    static func normalize(centre c: CGPoint, in safe: CGRect) -> CGPoint {
        guard safe.width > 0, safe.height > 0 else { return .zero }
        return CGPoint(x: min(max(0, (c.x - safe.minX) / safe.width), 1),
                       y: min(max(0, (c.y - safe.minY) / safe.height), 1))
    }

    /// Resolve a normalized free-float anchor back to a clamped on-screen centre for the current frame + size.
    static func resolve(anchorUnit u: CGPoint, in safe: CGRect, size: CGSize, margin: CGFloat) -> CGPoint {
        guard safe.width > 0, safe.height > 0 else { return CGPoint(x: safe.midX, y: safe.midY) }
        let raw = CGPoint(x: safe.minX + u.x * safe.width, y: safe.minY + u.y * safe.height)
        return clampCentre(raw, in: safe, size: size, margin: margin)
    }

    /// Resolve a persisted centre fraction and return its full, safely clamped rendered frame.
    static func resolveFrame(anchorUnit u: CGPoint, in safe: CGRect, size: CGSize, margin: CGFloat) -> CGRect {
        let centre = resolve(anchorUnit: u, in: safe, size: size, margin: margin)
        return CGRect(
            x: centre.x - size.width / 2,
            y: centre.y - size.height / 2,
            width: size.width,
            height: size.height
        )
    }

    /// Pick L2 expand direction from L1 frame + needed chrome height (X26). Prefers south when the space
    /// below L1 can hold the growth; otherwise north. `northObstructionMaxY` (e.g. Dynamic Island bottom)
    /// reduces available north room — Island in the way ⇒ south, never resize/clamp/scroll.
    static func chooseL2ExpandDirection(
        l1Frame: CGRect,
        expandedHeight: CGFloat,
        in safe: CGRect,
        margin: CGFloat,
        northObstructionMaxY: CGFloat? = nil
    ) -> L2ExpandDirection {
        let growth = max(0, expandedHeight - l1Frame.height)
        let southRoom = max(0, safe.maxY - margin - l1Frame.maxY)
        if growth <= southRoom + 0.5 {
            return .south
        }
        let northCeiling = max(safe.minY + margin, northObstructionMaxY ?? (safe.minY + margin))
        let northRoom = max(0, l1Frame.minY - northCeiling)
        if growth <= northRoom + 0.5 {
            return .north
        }
        // Always room N or S by toolbar position — prefer the side with more free space.
        return southRoom >= northRoom ? .south : .north
    }

    /// The COLUMN COUNT for the L2 caption-tile GRID (2026-07-15 grid redesign). The drilled caption menus
    /// (the Filter items, the Direction options, the Styles families / variants) render as a `LazyVGrid`
    /// rather than one tall single column that ate the whole screen height. TWO columns is the FLOOR — the
    /// founder-approved minimum that roughly halves the menu height; THREE is the CEILING, used only when the
    /// pill is wide enough to seat three `tileWidth` tiles plus their gaps. Pure so BOTH the view
    /// (`PillL2Row.captionBody`) and the panel-height estimate below derive the SAME column count from the
    /// SAME content width and can never disagree (measured height then refines the estimate once laid out).
    static func captionGridColumns(contentWidth: CGFloat, tileWidth: CGFloat = 88, spacing: CGFloat = 6) -> Int {
        let fits = Int((contentWidth + spacing) / (tileWidth + spacing))
        return min(3, max(2, fits))
    }

    /// Conservative L2 panel height for X26 direction choice at open (before layout measures).
    /// Prefer slight over-estimate: under-estimating falsely picks south and clips near the bottom edge.
    static func estimateL2PanelHeight(
        nodeCount: Int,
        chrome: PillL2Chrome,
        canGoBack: Bool,
        hasClear: Bool = false,
        capsuleWidth: CGFloat = 300
    ) -> CGFloat {
        switch chrome {
        case .captionStatus:
            // 2026-07-15 grid redesign — caption menus render as a 2-or-3-column GRID (`captionGridColumns`),
            // and the back chevron (when drilled) / AF23 "Clear" control (Filters root) is the grid's FIRST
            // CELL, not a width-stealing inline header. So it counts toward the cell total, and
            // rows = ceil(cells / columns). `tileH` stays a slight over-estimate (46 glyph + 8 gap + ~28
            // two-line labels + 20 vertical pad ≈ 102); the measured `ChromeL2PanelHeightKey` refines it once
            // laid out. Over-estimating beats under-estimating: under would falsely pick south and clip.
            let tileH: CGFloat = 102
            let tileW: CGFloat = 88
            let spacing: CGFloat = 6
            let lineSpacing: CGFloat = 10
            let hPad: CGFloat = 20
            let contentW = max(tileW, capsuleWidth - hPad)
            let columns = captionGridColumns(contentWidth: contentW, tileWidth: tileW, spacing: spacing)
            let controlCell = (canGoBack || hasClear) ? 1 : 0
            let cells = max(1, max(0, nodeCount) + controlCell)
            let rows = max(1, (cells + columns - 1) / columns)
            return CGFloat(rows) * tileH + CGFloat(max(0, rows - 1)) * lineSpacing
        case .multiSelectCloud:
            // One cloud row baseline; wrapped clouds run taller — over-estimate so we prefer north when tight.
            return 96
        case .formatClouds:
            // Title + hint + two labeled chip clouds + optional lock note. Over-estimate for north preference.
            return 220
        }
    }

    /// Freeze an L2-open session from the current L1-only frame (X26). Call once when a branch opens.
    static func beginL2ExpandSession(
        l1Frame: CGRect,
        expandedHeight: CGFloat,
        in safe: CGRect,
        margin: CGFloat,
        northObstructionMaxY: CGFloat? = nil
    ) -> L2ExpandSession {
        let direction = chooseL2ExpandDirection(
            l1Frame: l1Frame,
            expandedHeight: expandedHeight,
            in: safe,
            margin: margin,
            northObstructionMaxY: northObstructionMaxY
        )
        return L2ExpandSession(
            direction: direction,
            frozenLeadingX: l1Frame.minX,
            frozenEdgeY: direction == .south ? l1Frame.minY : l1Frame.maxY,
            l1Height: l1Frame.height
        )
    }

    /// Place the full chrome while an L2 session is frozen — L1 edge stays put; height grows south or north.
    /// X is never recentred. Does not clamp under Island or scroll L2.
    static func resolveFrame(
        session: L2ExpandSession,
        size: CGSize
    ) -> CGRect {
        let y: CGFloat
        switch session.direction {
        case .south:
            y = session.frozenEdgeY
        case .north:
            y = session.frozenEdgeY - size.height
        }
        return CGRect(x: session.frozenLeadingX, y: y, width: size.width, height: size.height)
    }
}

/// The resting identity of the whole pill: a TOOLS glyph (wrench + screwdriver — monochrome, single-accent — no
/// multi-colour, the app UI is monochrome). Stable across surfaces; the per-tool glyphs only appear inside
/// the TOOL CARD the pill now opens. The pill telegraphs "opens a panel" with a subtle chevron-up badge
/// (`chevronGlyph`) layered over the identity — see `FloatingToolPill`.
enum PillIdentity {
    static let glyph = "wrench.and.screwdriver"
    /// The chevron badge telegraphing "tapping me opens the card". It points DOWN (AH2, Carl): the card rises
    /// from the BOTTOM of the screen, so the arrow points toward where the card lives, not away from it. A small
    /// SF Symbol on the tool button — monochrome, like everything else.
    static let chevronGlyph = "chevron.down"
}

/// A RICH, CUSTOM-DRAWN CARD GLYPH (items D / H / M / N). The status HUD + the merged toolbar render a toggle
/// with its small, crisp SF Symbol (`onGlyph`/`offGlyph`) — those read at status-strip size. The TOOL CARD,
/// which is the "teacher" surface with room to breathe, instead draws a bespoke illustrative glyph for the
/// tools Carl called out: a face being blurred under a fingertip (manual obscure), a face boxed by a marker
/// under a fingertip (face markers), photos pegged to a washing line (keep all), and a photo fed up through a
/// dotted laser into strips (shred all). One enum names them; `ToolIconView` draws them. A tool with no
/// `cardIcon` falls back to its SF Symbol on the card too, so this is purely additive.
///
/// CARD vs HUD is a DESIGNED relationship, not drift: both still resolve from ONE catalogue entry (the
/// `ToggleSpec` owns BOTH its `onGlyph`/`offGlyph` for the small surfaces AND its `cardIcon` for the card), so
/// renaming or re-iconing a toggle still touches exactly one place.
enum ToolIconKind: Equatable {
    case faces           // shared FaceGlyph only (no frame) — L1 Faces branch (#49)
    case manualObscure   // a face being blurred under a fingertip / Face blur (#13)
    case faceMarkers     // a face inside a marker box, under a fingertip / Face markers (#14)
    case keepAll         // RETIRED (#20) — photos pegged to a washing line; case kept for exhaustiveness only
    case shredAll        // a photo fed up through a dotted laser into strips
    case developAll      // RETIRED (#20) — a pegged print released DOWN off the line into the developing tray; case kept for exhaustiveness only
}

/// THE SINGLE SOURCE OF TRUTH FOR A TOGGLE'S IDENTITY (item 8 — the structural fix behind the Markers/HUD
/// drift). Before this, the HUD (`StatusGlyph`) and the card (`PillTool`) each defined their OWN glyph + label
/// for the same toggle, so they silently drifted (HUD Markers = dashed rectangle; card Markers = viewfinder).
/// Now every toggle is defined ONCE here — its id, its name, its ON/OFF glyph pair, and the plain-English
/// MEANING of each state — and BOTH surfaces read this table, so they can never disagree again.
///
/// MONOCHROME / NO COLOUR (item 7). There is NO `isAccent` here on purpose: after this wave, NOTHING in the
/// card or the HUD uses the brand accent to encode a toggle's state. The single, consistent rule is structural,
/// applied to EVERY toggle on BOTH surfaces:
///   - ON  -> the FILLED symbol variant, drawn at full strength (card: white chip fill + dark glyph; HUD: the
///            filled glyph at full opacity).
///   - OFF -> the OUTLINE symbol variant, drawn normal (card: hollow chip + white glyph; HUD: the outline glyph).
/// "True always looks one way, false always the other, everywhere" — the words (`meaning`) carry the state too,
/// so the colour-free design is never ambiguous.
///
/// The SF Symbol names remain provisional placeholders (the brand sprint finalises them); the point of this
/// type is that there is ONE place to change them and both surfaces follow. Markers is standardised on the
/// dashed rectangle (reads as the obscuring "footprint"), retiring the card's old `viewfinder` glyph.
struct ToggleSpec: Equatable {
    /// Stable id, shared with the tool + the HUD glyph ("manualObscure" / "markers" / "mic").
    let id: String
    /// The short control NAME shown on the card tile and used as the HUD's accessibility name root.
    let name: String
    /// The SF Symbol for the ON state — by convention the FILLED variant (item 7: ON = filled/inverted).
    let onGlyph: String
    /// The SF Symbol for the OFF state — by convention the OUTLINE variant (item 7: OFF = outline/normal).
    let offGlyph: String
    /// Plain-English meaning of the ON state, e.g. "On — footprint shown". Drives the card tile's second line
    /// (item 9: the tile shows the current STATE, not just the name) AND the HUD glyph's accessibility label.
    let onMeaning: String
    /// Plain-English meaning of the OFF state, e.g. "Off". Same two consumers as `onMeaning`.
    let offMeaning: String
    /// The rich, custom-drawn CARD glyph for this toggle (items D / H), or nil to fall back to the SF Symbol on
    /// the card too. The small surfaces (HUD / merged toolbar) ignore this and always use `onGlyph`/`offGlyph`.
    var cardIcon: ToolIconKind? = nil

    /// PANEL-OPEN toggles (the Styles rack) mark their ON state with the blue action ACCENT instead
    /// of the monochrome white fill — per the Obscure Styles spec ("icon-only, blue when active"):
    /// this chip's ON means "a panel is open", an action-mode, not a data state. Every ordinary
    /// toggle leaves this false and keeps the one monochrome rule.
    var accentWhenOn: Bool = false

    /// The glyph to draw for a given state — filled when on, outline when off (the one consistent rule).
    func glyph(on: Bool) -> String { on ? onGlyph : offGlyph }
    /// The compact STATUS for the tile's second line (AH17) — just "On" / "Off".
    func status(on: Bool) -> String { on ? "On" : "Off" }
    /// The transient HINT shown as a brief pop-up when the toggle is flipped (AH17) — what the toggle does in
    /// that state ("Tap a photo to place a blur"). Empty -> no pop-up. Also the HUD/bar accessibility root.
    func meaning(on: Bool) -> String { on ? onMeaning : offMeaning }

    // MARK: the catalogue — every toggle defined exactly once

    /// The microphone / mute toggle. ON = the mic is claiming audio; OFF = muted (other audio keeps playing).
    /// Shared by the viewfinder card, the Light Table card (item 5), and the status HUD on both surfaces.
    ///
    /// `onMeaning` IS THE HONESTY SENTENCE (PROTOCOL §8.18, workline AN4). It used to read "Microphone live", which
    /// cost nothing while no clip could carry sound. Now that one can, a bystander's voice or a child's name spoken
    /// aloud survives into a published clip, straight past a face obscure that worked perfectly — so the moment the
    /// photographer reaches for the microphone is the moment the product has to say plainly that it obscures faces
    /// and does not remove sound. §8.18 requires the copy to say it rather than let the clip imply the result is
    /// fully anonymised.
    ///
    /// WHERE IT ACTUALLY RENDERS (A11): the Format sheet's Audio section reads THIS string into a full-width inline
    /// note beside the mic chip (`PillL2Row.formatCloudsBody`), visible the whole time the section is open, in both
    /// toggle states. It is deliberately NOT left to the transient-hint mechanism the other specs use: `onMeaning`
    /// has exactly one production-reachable renderer, `PillTool.stateMeaning`, and `PillTool` is the retired model
    /// that neither production mount uses — so for the whole of the chrome era this sentence rendered NOWHERE. It
    /// stays defined here, once, so the note and any future renderer can never drift apart.
    static let mic = ToggleSpec(
        id: "mic",
        name: "Microphone",
        onGlyph: "mic.fill",
        offGlyph: "mic.slash.fill",
        onMeaning: "Recording sound — myClick obscures faces, not voices",
        offMeaning: "Muted — other audio keeps playing")

    /// The Light Table "Manual obscure" toggle (default OFF). ON makes a tap-on-photo drop a manual mask.
    static let manualObscure = ToggleSpec(
        id: "manualObscure",
        name: "Face blur",               // renamed from "Blur" (#20) — pairs with "Face markers" below
        onGlyph: "hand.draw.fill",
        offGlyph: "hand.draw",
        onMeaning: "Tap a photo to place a blur",   // the transient pop-up shown on toggle (AH17)
        offMeaning: "Blur off",
        cardIcon: .manualObscure)        // card draws the face in a round dashed box (AH19)

    /// The Light Table "Markers" toggle (default ON). Standardised on the dashed rectangle (the obscuring
    /// FOOTPRINT), retiring the card's old `viewfinder` glyph so the HUD and the card finally agree (item 8).
    static let markers = ToggleSpec(
        id: "markers",
        name: "Face markers",                 // sentence case (#20) — these are the recognised-face boxes
        onGlyph: "rectangle.dashed",          // ON: footprint shown (the "filled"/active variant for this pair)
        offGlyph: "rectangle.slash",          // OFF: footprint hidden
        onMeaning: "Tap a face to fix who it is",   // the transient pop-up shown on toggle (AH17)
        offMeaning: "Markers hidden",
        cardIcon: .faceMarkers)               // card draws the face in a square solid box (AH19)

    /// The Light Table's local, presentation-only provenance pill (As Taken–style chrome). It is deliberately
    /// in Misc rather than Faces: it describes the reviewed photo; it neither changes face visibility nor writes pixels.
    static let provenance = ToggleSpec(
        id: "provenance",
        name: "Provenance",
        onGlyph: "checkmark.seal.fill",
        offGlyph: "checkmark.seal",
        onMeaning: "Photo provenance shown",
        offMeaning: "Provenance hidden")

    /// The Light Table STYLES rack toggle (Obscure Styles v2). ON = the style rack is open, grown
    /// from the pill; the rack restyles the CURRENT photo's strangers live, pre-develop.
    static let styles = ToggleSpec(
        id: "styles",
        name: "Styles",
        onGlyph: "paintpalette.fill",
        offGlyph: "paintpalette",
        onMeaning: "Pick how strangers look in this photo",
        offMeaning: "Styles closed",
        accentWhenOn: true)

    /// The Light Table DEPTH-OF-FIELD option toggle (Obscure Styles spec section 4.1). A
    /// deliberate PER-PHOTO OPTION — never a default, never cascaded (spec section 2): ON
    /// re-renders THIS photo with recognised people tack sharp over a lens-bokeh scene; stranger
    /// heads keep anonymity-grade obscuring regardless (PROTOCOL.md section 7.10). Blue when ON
    /// (`accentWhenOn`) — an option-active accent alongside Styles' panel-open accent, per the
    /// spec's "icon-only toggles alongside the Styles button". `camera.aperture` has no filled
    /// variant, so one glyph serves both states and the accent fill carries the state.
    static let depthOfField = ToggleSpec(
        id: "depthOfField",
        name: "Depth of field",
        onGlyph: "camera.aperture",
        offGlyph: "camera.aperture",
        onMeaning: "Background melted — your people stay sharp",
        offMeaning: "Depth of field off",
        accentWhenOn: true)

    /// The Light Table REMOVE tool-mode toggle (Obscure Styles design spec section 4.2, Apple Clean-Up style).
    /// A pill-TOGGLED tool mode — never a per-stranger long-press (rejected at the workshop): ON puts the
    /// inspected photo into removal mode (removable strangers highlight; tapping one erases them via LaMa
    /// inpaint), OFF just browses. Blue when ON (`accentWhenOn`) — a tool-mode accent alongside Styles' panel-
    /// open accent, per the spec's "icon-only toggles alongside the Styles button". `person.slash` has no
    /// distinct filled variant, so one glyph serves both states and the accent fill carries the state. Per-
    /// photo, never cascaded, never a default (spec section 2).
    static let remove = ToggleSpec(
        id: "remove",
        name: "Remove",
        onGlyph: "person.slash",
        offGlyph: "person.slash",
        onMeaning: "Brush over a stranger to remove them",
        offMeaning: "Remove off",
        accentWhenOn: true)

    // The flat "Refine focus" toggle spec (`refineFocus`) was RETIRED in the 2026-07-08 redesign (item 3): the
    // touch-up brush is no longer a flat, always-visible pill chip. It now lives ONLY inside the Depth-of-field
    // and Remove contextual sub-menus (`BrushSubMenu`), as a menu button the user taps to arm. The DoF brush
    // armed state is still `LightTableSession.dofBrushMode`; only its surfacing changed from a pill chip to the
    // sub-menu button, so no spec catalogue entry is needed for it any more.
}

/// System routes shared by every floating-toolbar surface. Redesigned chrome renders My Clicks directly on L1
/// immediately before collapse and places Settings under Misc L2. Reachable legacy bars may still render both.
///
/// A pure value type carrying only display state + closures, so the pill stays decoupled from the viewfinder
/// model, the connectivity machine, and the navigation stack — everything is Int / Bool / closures. The myClick
/// button preserves ALL four behaviours the viewfinder button carried: the member/contributing
/// COUNT, opening the Clicks hub, the K14 OFFLINE indicator (a `wifi.slash` glyph), and the tap-to-reconnect
/// route (a tap while offline offers reconnect instead of opening the hub — the host wires `onMyClick` to branch).
struct PillSystemControls {
    /// The live contributing / member COUNT shown beside the myClick glyph.
    var clicksCount: Int
    /// Whether that count is the calm 0-state (everyone blurred) — drawn muted, not alarming.
    var clicksIsEmpty: Bool
    /// K14 OFFLINE indicator: when true the myClick glyph becomes `wifi.slash` and the tap offers reconnect.
    var isOffline: Bool
    /// The summed owed-approvals count riding the myClick button's corner (0 -> no badge). White-on-red via the
    /// shared `CountBadge` — the one sanctioned non-monochrome exception (actionable counts only).
    var owedCount: Int
    /// Whether the owed count is last-known-stale (offline / failed reload) — drives the badge's hollow treatment.
    var owedIsStale: Bool
    /// VoiceOver label for the myClick button (folds the count, offline state, and owed total into one phrase).
    var myClickAccessibilityLabel: String
    /// Tap the myClick button. The host branches: online -> open the Clicks hub; offline (K14) -> present the
    /// reconnect dialog. The pill just calls this — it never decides the branch.
    var onMyClick: () -> Void
    /// Tap the Settings button — the host opens Settings (the same control the viewfinder top menu carried).
    var onSettings: () -> Void
}

/// One tool the pill presents inside the TOOL CARD. The pill/card is STATELESS about behaviour — it only
/// presents the tool and routes the gesture to it. Two kinds:
///   - `.toggle`  — a single TAP flips a reversible on/off state. Reads `isOn` LIVE (a closure, never a cached
///                  bool) so a shared toggle (manual-obscure / markers / mic, shared across surfaces and with
///                  the status HUD) always reflects the one source of truth. Lives ABOVE the card's divider.
///   - `.action`  — a DESTRUCTIVE / irreversible finalizer (delete-all, develop-all). A single tap is NEVER
///                  enough: the first tap ARMS the tile (it fills/inverts, a ring races a ~3s countdown), and
///                  ONLY a SECOND tap within that window CONFIRMS and runs it; the window expiring auto-
///                  DISARMS (it never fires on its own). `confirmCuePrefix` + `confirmCueCount` build the
///                  "Tap again to develop all 3 to Photos" hint shown while armed. Lives BELOW the divider.
///                  This REPLACES the retired press-and-hold-ring `.holdToCommit` UX; the underlying `activate`
///                  closures (shred / develop logic) are preserved unchanged — only the confirm UX changed.
struct PillTool: Identifiable {
    enum Kind: Equatable { case toggle, action }

    let id: String                    // stable id: "shred" / "manualObscure" / "develop" / "markers" / "mic"
    /// The toggle's single-source-of-truth identity (item 8), or nil for an ACTION. When present, the tile's
    /// glyph + name + state meaning ALL resolve from it (and the HUD reads the SAME spec), so the card and the
    /// HUD can never drift. Nil for actions, which carry their own static `glyph` + `label`.
    let spec: ToggleSpec?
    private let staticGlyph: String   // the action's fixed SF Symbol; toggles override via `spec`
    private let staticLabel: String   // the action's fixed name; toggles override via `spec.name`
    /// The rich custom CARD glyph (items D / H / M / N), or nil to draw the SF Symbol. For a toggle this is
    /// copied from its `ToggleSpec.cardIcon`; an action sets it directly. The HUD / toolbar ignore it.
    let cardIcon: ToolIconKind?
    let kind: Kind
    /// Whether this tool renders a CHIP on the merged bar (the always-on shortcut). TRUE by default — most
    /// toggles are both the live status read AND a one-tap shortcut on the bar. Set FALSE for a tool that
    /// should live ONLY inside the tool card (the labelled long-form), not on the bar: the mic is the first
    /// such tool (the bar's leading slot now hosts the drill-in / drill-out nav, so the mic chip would crowd it).
    /// The bar filters its chips on this flag; the CARD renders ALL tools regardless, so a card-only tool is
    /// still fully reachable. Ignored for actions (actions never render a bar chip — they live below the card's
    /// divider behind the arm-confirm gate), but defaulted TRUE so the flag is meaningful only where it is read.
    let showsBarChip: Bool
    /// Whether an ACTION needs the two-tap arm-confirm gate before it fires. TRUE for destructive / irreversible
    /// finalizers (Shred all crypto-shreds; develop crossed the leak boundary) — the default. FALSE for a SAFE,
    /// reversible action that fires on a single tap (Keep all formerly used this; it was removed in #20 with the
    /// drying line). Ignored for toggles.
    let requiresConfirm: Bool
    let isOn: () -> Bool              // LIVE read for toggles (on/off state cue); ignored for actions
    let isEnabled: () -> Bool         // LIVE read — a DISABLED action is inert (cannot arm, no confirm hint)
    let confirmCuePrefix: String?     // "Tap again to develop all " -> the live armed hint; nil for toggles
    let confirmCueSuffix: String?     // " to Photos" trailer after the count; nil when no trailer
    let confirmCueCount: (() -> Int)? // LIVE N woven into the confirm hint (the stakes count); nil for toggles
    let activate: () -> Void          // toggle: flip the state. action: run it (called ONLY on the 2nd/confirm tap).

    /// The SF Symbol to draw for this tile RIGHT NOW. A toggle resolves it LIVE from its spec (item 7: ON =
    /// filled, OFF = outline); an action uses its fixed glyph. So a toggle's icon flips with its state and the
    /// HUD's matching glyph (same spec) flips identically — one rule, both surfaces.
    var glyph: String { spec?.glyph(on: isOn()) ?? staticGlyph }
    /// The human NAME under the tile. A toggle reads its spec's name (so renaming a toggle touches one place);
    /// an action uses its fixed label.
    var label: String { spec?.name ?? staticLabel }
    /// The plain-English CURRENT-STATE line shown under a toggle's name (item 9), e.g. "On — footprint shown".
    /// nil for an action (actions show no state line — they carry an armed confirm hint instead). Reads the
    /// SAME `ToggleSpec.meaning` the HUD uses for its accessibility label, so words + HUD never disagree.
    var stateMeaning: String? { spec.map { $0.meaning(on: isOn()) } }
    /// The compact "On" / "Off" status for the tile's SECOND LINE (AH17). nil for an action. `stateMeaning`
    /// above is now the transient pop-up hint, NOT the permanent second line.
    var statusLabel: String? { spec.map { $0.status(on: isOn()) } }

    /// The general initializer — used by ACTIONS (and by tests that build bare toggles). A toggle built this way
    /// carries no spec and shows no state line; production toggles use `PillTool.toggle(spec:...)` below.
    init(id: String,
         glyph: String,
         label: String,
         kind: Kind,
         spec: ToggleSpec? = nil,
         cardIcon: ToolIconKind? = nil,
         showsBarChip: Bool = true,
         requiresConfirm: Bool = true,
         isOn: @escaping () -> Bool = { false },
         isEnabled: @escaping () -> Bool = { true },
         confirmCuePrefix: String? = nil,
         confirmCueSuffix: String? = nil,
         confirmCueCount: (() -> Int)? = nil,
         activate: @escaping () -> Void) {
        self.id = id
        self.staticGlyph = glyph
        self.staticLabel = label
        self.kind = kind
        self.spec = spec
        self.cardIcon = cardIcon
        self.showsBarChip = showsBarChip
        self.requiresConfirm = requiresConfirm
        self.isOn = isOn
        self.isEnabled = isEnabled
        self.confirmCuePrefix = confirmCuePrefix
        self.confirmCueSuffix = confirmCueSuffix
        self.confirmCueCount = confirmCueCount
        self.activate = activate
    }

    /// The TOGGLE factory — the only way production builds a toggle, so every toggle carries its `ToggleSpec`
    /// (item 8) and so the card's icon/name/state-line and the HUD's glyph/label come from the ONE catalogue.
    /// `isOn` reads the live session truth; `activate` flips it. The id comes from the spec (one id, both
    /// surfaces). No glyph/label argument exists here on purpose — they are NOT a call-site choice any more.
    static func toggle(spec: ToggleSpec,
                       showsBarChip: Bool = true,
                       isOn: @escaping () -> Bool,
                       activate: @escaping () -> Void) -> PillTool {
        PillTool(id: spec.id,
                 glyph: spec.offGlyph,           // unused fallback; `glyph`/`label` resolve through `spec`
                 label: spec.name,
                 kind: .toggle,
                 spec: spec,
                 cardIcon: spec.cardIcon,        // the rich card glyph travels with the spec (items D / H)
                 showsBarChip: showsBarChip,     // false -> card-only (the mic); the bar omits its chip
                 isOn: isOn,
                 activate: activate)
    }

    /// The live CONFIRM HINT shown while this action is armed ("Tap again to develop all 3 to Photos"), or nil
    /// for a toggle, an action with no prefix, OR a DISABLED action (nothing to act on shows no hint — the tile
    /// can't arm either, see `startArm`). Pure assembly of prefix + count + suffix, so the view just reads it.
    /// The COUNT and STAKES are named here on purpose: develop crosses the privacy-leak boundary (photos leave
    /// the on-device pocket for Apple Photos / iCloud, irretrievably), so its hint must state how many and where.
    var confirmCue: String? {
        guard isEnabled() else { return nil }
        guard let prefix = confirmCuePrefix else { return nil }
        // A COUNT-FREE cue (no `confirmCueCount`) is just the prefix + optional suffix — used by an action whose
        // stakes are NOT a number (person-removal's "Tap again to remove Alex", X54). The counted actions
        // (develop / shred) still weave their LIVE N in; a nil count must NOT stamp a stray "0".
        guard let count = confirmCueCount else { return prefix + (confirmCueSuffix ?? "") }
        return "\(prefix)\(count())\(confirmCueSuffix ?? "")"
    }
}

/// THE STREAM SURFACE'S CONSOLIDATED CHROME (§15.2 / #494). When a `FloatingToolPill` is handed this, it
/// renders the Stream's controls — the Inbound|Outbound direction, the per-Click display filters (overflowing
/// to a "+N" affordance), the Feed/5-min/30-min/Day zoom, and the selected-photo Download / Retract actions —
/// INSTEAD of the toggle/action `tools` set, reusing the SAME free-float / drag / clamp / persist geometry and
/// capsule chrome the camera and Light Table pills use. This is the locked decision: the Stream has NO top app
/// bar and NO bottom action bar; all chrome lives in this one floating pill.
///
/// It is a pure value type carrying closures into the live `StreamViewModel`, so the pill stays decoupled from
/// the streaming types — everything is String / Int / Bool / closures, no `StreamZoom` / `ClickID` import. Every
/// camera / Light Table call site leaves the pill's `streamChrome` nil and renders exactly as before.
struct StreamPillChrome {
    /// The DIRECTION button's current single glyph (item 5 — the tri-state button: Both / In / Out). The bar
    /// shows the glyph ALONE; the card pairs it with `directionWord`.
    var directionGlyph: String
    /// The direction button's word for the card (Both / In / Out).
    var directionWord: String
    /// Advance the direction one step in its `Both -> In -> Out -> Both` cycle (one tap = one step).
    var cycleDirection: () -> Void

    /// SELECT MODE (item 5 — the toolbar toggle). OFF: a single tap on a photo PEEKS it; ON: a single tap
    /// MULTI-SELECTS. The bar shows it as an icon-only chip; the card pairs the icon with the word "Select".
    var selectOn: Bool
    var setSelectMode: (Bool) -> Void
    /// How many photos are picked right now (drives the card's batch-download enablement + the confirm count).
    var selectionCount: Int
    /// Whether BATCH DOWNLOAD can fire (≥1 photo selected). Develop crosses the iCloud-leak boundary -> two-tap
    /// arm-confirm, EXACTLY like the single-photo Download.
    var canBatchDownload: Bool
    /// Fire the batch develop of every selected photo (after the arm-confirm).
    var onBatchDownload: () -> Void

    /// One per-Click display-filter chip. `on` = the Click's photos are shown; a tap toggles it. A PURE display
    /// filter — it never changes what is received. `id` is the Click's opaque UUID string.
    struct ClickChip: Identifiable, Equatable {
        let id: String
        let name: String
        let on: Bool
    }
    var clicks: [ClickChip]
    /// Toggle one Click's display filter by id.
    var toggleClick: (String) -> Void

    /// The HEART display FILTER (Heart Slice A): false = show all, true = show only effectively-hearted photos.
    /// `setHeartFilter` flips it (the model filters `visible` + persists). A pure display filter, like the Click
    /// pills.
    var heartFilterOn: Bool
    var setHeartFilter: (Bool) -> Void

    /// SHOW HIDDEN PHOTOS (Row E): when true, photos hidden from the timeline reappear dimmed for unhide.
    var showHiddenPhotos: Bool
    var setShowHiddenPhotos: (Bool) -> Void

    /// UNSEEN FILTER (notification accumulation #51): when true, show only inbound photos still unseen.
    /// `unseenCount` is the destination rollup (all inbound unseen), shown as a count circle on the control.
    var unseenFilterOn: Bool
    var unseenCount: Int
    var setUnseenFilter: (Bool) -> Void

    // TRULY-CONTINUOUS ZOOM (2026-06-30): the zoom ladder labels + index + `setZoom` were REMOVED from the chrome.
    // The Stream zoom is a continuous size axis driven only by the pinch — there is no discrete level to surface in
    // the pill, so the card no longer carries a zoom segment (and this struct no longer needs the `StreamZoom`
    // bridge fields).

    /// The selected photo's short label ("<Click> · <time>"), or nil when nothing is selected.
    var selectedLabel: String?
    /// Whether Download can fire (a photo is selected). Download crosses the iCloud-leak boundary -> two-tap arm.
    var canDownload: Bool
    /// Whether Retract can fire (a selected OUTBOUND photo — you can only pull back your own publishes) -> two-tap.
    var canRetract: Bool
    var onDownload: () -> Void
    var onRetract: () -> Void
}

/// Whether a single TAP may invoke a tool of this kind. The destructive guard, expressed purely: a tap can
/// flip a `.toggle` directly; an `.action` NEVER fires on a single tap (the first tap only ARMS it — the
/// arm-confirm gate, see `ActionGate`, is what eventually fires it on the second tap).
enum PillTapDispatch {
    static func activatesOnTap(kind: PillTool.Kind) -> Bool {
        switch kind {
        case .toggle: return true
        case .action: return false
        }
    }
}

/// The pure split of a surface's tool set into the tool card's two sections — TOGGLES (above the divider) and
/// ACTIONS (below). Order WITHIN each section is preserved from the vended array. Pure so the card just reads
/// it and the surface compositions are testable with no SwiftUI host.
enum ToolCardSections {
    static func toggles(_ tools: [PillTool]) -> [PillTool] { tools.filter { $0.kind == .toggle } }
    static func actions(_ tools: [PillTool]) -> [PillTool] { tools.filter { $0.kind == .action } }
    /// The TOGGLES the merged BAR renders as chips — the card's toggles MINUS any flagged card-only
    /// (`showsBarChip == false`, e.g. the mic). The card itself still renders ALL toggles; this is the bar's
    /// stricter subset so a card-only tool never paints a chip in the bar's leading cluster. Pure so the bar
    /// reads it and a test can pin "the mic has no bar chip, the others keep theirs".
    static func barToggles(_ tools: [PillTool]) -> [PillTool] {
        toggles(tools).filter { $0.showsBarChip }
    }
    /// The divider is drawn only when BOTH sections are non-empty (a toggles-only viewfinder card has nothing
    /// to divide).
    static func showsDivider(_ tools: [PillTool]) -> Bool {
        !toggles(tools).isEmpty && !actions(tools).isEmpty
    }
}

/// THE ARM-CONFIRM GATE — the pure state machine behind a card ACTION tile (develop-all / delete-all). It
/// REPLACES the retired press-and-hold ring (`HoldCommit`): instead of holding while a ring sweeps, the user
/// TAPS to arm and TAPS AGAIN within a countdown window to confirm. The action NEVER fires on its own — only
/// the second (confirm) tap fires it; the window elapsing auto-DISARMS. The view owns the wall-clock timer +
/// the racing ring + the haptics + reduce-motion; this enum owns only the pure decisions, so it is testable
/// with no host.
///
/// INVARIANTS (each load-bearing, mirrored by the tests):
///   - Only ONE action may be armed at a time. Arming a different tile, flipping a toggle, or closing the card
///     all DISARM (the view enforces single-arm by tracking one `armedID`; `armResult` decides the transition).
///   - A DISABLED action cannot arm (nothing to develop / delete is inert).
///   - The window expiring fires NOTHING — it only returns to idle (`.disarm`).
enum ActionGate {
    /// The default arm window (seconds) — how long an armed action stays confirmable before it auto-disarms,
    /// and the exact span the ring races over. ~3s, per the spec. The view drives the ring + the timeout off
    /// this so the ring reaching full and the window closing are the same instant.
    static let armWindowSeconds: Double = 3.0

    /// What a TAP on an action tile should do, given whether THIS tile is the currently-armed one and whether
    /// it is enabled. Pure: the view passes its live state in and acts on the returned transition.
    enum TapResult: Equatable {
        case ignore   // disabled action — inert, no arm, no fire
        case arm      // first tap on an idle (or different) tile — arm it, start the countdown + light haptic
        case fire     // second tap on the already-armed tile — run `activate`, firm haptic, return to idle
    }

    /// The transition for a tap on an action tile. A disabled tile is inert; tapping the already-armed tile
    /// CONFIRMS (fires); tapping any other (idle / different) enabled tile ARMS it (which implicitly disarms
    /// whatever was armed — single-arm is the caller's job, but the decision is the same: arm this one).
    static func tap(isArmed: Bool, isEnabled: Bool) -> TapResult {
        guard isEnabled else { return .ignore }
        return isArmed ? .fire : .arm
    }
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

/// The pure tap-routing gate for the manual-obscure MODE — it transforms the raw `PhotoTapRouter` action into
/// the EFFECTIVE one given whether the mode is on. Its jobs, mirroring the toggle's own promise ("On — tap a
/// photo to place a mask") while keeping a detected face's identity menu always reachable:
///   - MODE OFF (browsing): the router's action stands, EXCEPT an empty-space `.addManual` is suppressed to
///     `.none` so no stray mask drops while you pan / zoom. (The original browse-time guard.)
///   - MODE ON (placing): a tap on EMPTY picture places a manual mask (`.addManual`), so "tap a photo to place a
///     mask" holds across the background; a tap on an EXISTING MANUAL mask still SELECTS it (so you can move /
///     resize / delete a mask you already placed); and an OFF-picture `.none` stays a no-op.
///
/// AH29 SUPERSEDES AH5 FOR DETECTED FACES. A tap that lands INSIDE a detected-face marker ALWAYS opens the
/// "Who is this?" identity menu — REGARDLESS of Blur mode. Earlier (AH5) a detected-face tap while Blur was ON
/// was rewritten to `.addManual`, dropping a manual mask over the recognised face instead of offering to manage
/// who it is. That made the identity menu unreachable whenever Blur happened to be on, which Carl flagged: a
/// detected marker is the affordance for "fix who this is", and that must not depend on a mode the user may not
/// even realise is active. So `.toggleDetected` now passes straight through in BOTH modes (the menu opens); you
/// still place a manual mask anywhere there ISN'T a detected face by tapping empty picture with Blur on.
/// Pure so `handlePhotoTap` calls straight into it and the test covers the exact routing.
///
/// THIS GATE IS MEDIA-BLIND. It answers "what does Blur MODE make of this tap?" and nothing else. Whether the
/// photo underneath accepts a manual-blur edit AT ALL is the separate, per-photo question
/// `StillOnlyEditAvailability` answers (stills only, founder decision 2026-07-27); the loupe applies it in
/// `applyTapAction` on the `.addManual` and `.selectManual` arms, AFTER this resolve. Keeping the two apart is
/// deliberate — this one is a pure mode law with its own routing tests, and folding a media term into it would
/// make every one of those cases need a media axis it has nothing to say about.
enum ManualPlacementGate {
    static func resolve(_ action: PhotoTapRouter.Action, modeOn: Bool) -> PhotoTapRouter.Action {
        guard modeOn else {
            return action == .addManual ? .none : action
        }
        switch action {
        // A detected-face tap ALWAYS opens its identity menu, even with Blur ON (AH29) — never silently masked.
        case .toggleDetected:      return action
        case .selectManual, .none: return action     // edit an existing mask / off-picture no-op
        default:                   return .addManual  // place a mask on empty picture (the deselect/add cases)
        }
    }
}
