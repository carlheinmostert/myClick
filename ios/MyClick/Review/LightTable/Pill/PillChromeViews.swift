// MyClick/Review/LightTable/Pill/PillChromeViews.swift
//
// L1 icon-only chips and L2 captionStatus / multiSelectCloud / formatClouds for the redesigned Floating Tool Pill.
// Mirrors floating-toolbar-l2-mockup.html / clicks-pills mock / styles-effects mock. No bottom card.
// L2 never widens past L1 (l2-no-widen) — content wraps and grows vertically inside a fixed width.

import SwiftUI

/// L1 icon-only chip — glyph in a circular well; filled when on / branch open / constrained (X20).
struct PillL1Chip: View {
    let node: PillNode
    let size: CGFloat
    var branchOpen: Bool = false
    var isRecording: Bool = false
    let onTap: () -> Void

    var body: some View {
        // Branches: open = accent disc; constrained (isOn or badge while closed) = filled white.
        let constrained = node.kind == .branch && !branchOpen
            && (node.isOn() || (node.badge?() ?? 0) > 0)
        let on = node.kind == .branch ? (branchOpen || constrained) : node.isOn()
        let accent = node.kind == .branch && branchOpen
        Button(action: onTap) {
            ZStack(alignment: .topTrailing) {
                ZStack {
                    Circle()
                        .fill(on ? (accent ? Color.accentColor : Color.white) : Color.white.opacity(0.12))
                        .overlay(Circle().stroke(.white.opacity(on ? 0 : 0.35), lineWidth: 1))
                    glyphContent(on: on, accent: accent)
                }
                .frame(width: size, height: size)
                if let badge = node.badge?(), badge > 0 {
                    let constrainedBadge = node.kind == .branch && !branchOpen
                    Text("\(min(badge, 99))")
                        .font(.system(
                            size: 10, weight: .bold,
                            design: constrainedBadge ? .monospaced : .default))
                        .foregroundStyle(constrainedBadge ? Color.white : Color.black)
                        .padding(.horizontal, badge > 9 ? 4 : 5)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(constrainedBadge ? Color.black : Color.white))
                        .offset(x: 4, y: -4)
                        .opacity(node.kind == .branch && branchOpen ? 0 : 1)
                }
            }
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("toolbar.l1.\(node.id)")
        .accessibilityLabel(a11yLabel(on: on, constrained: constrained))
    }

    @ViewBuilder
    private func glyphContent(on: Bool, accent: Bool) -> some View {
        let tint: Color = on ? (accent ? .white : .black) : .white
        // Face / Face blur / Face markers fill ~75% of the disc; other glyphs keep the tighter 0.82 inset.
        let scale: CGFloat = isFaceCustomGlyph ? 0.75 : 0.82
        PillGlyphView(glyph: node.glyph, on: on, tint: tint, size: size * scale, isRecording: isRecording)
    }

    private var isFaceCustomGlyph: Bool {
        switch node.glyph {
        case .custom(.faces), .custom(.manualObscure), .custom(.faceMarkers): return true
        default: return false
        }
    }

    private func a11yLabel(on: Bool, constrained: Bool) -> String {
        switch node.kind {
        case .toggle: return "\(node.label), \(on ? "on" : "off")"
        case .branch:
            if branchOpen { return "\(node.label), open" }
            if constrained, let badge = node.badge?(), badge > 0 {
                return "\(node.label), constrained, \(badge)"
            }
            if constrained { return "\(node.label), applied" }
            return "\(node.label), closed"
        case .action: return node.label
        case .navigate: return node.label
        }
    }
}

/// Shared glyph renderer for L1 / L2 — SF Symbol, custom, shutter, effect swatch, sticker, or ellipsis (Misc only).
struct PillGlyphView: View {
    let glyph: PillGlyph
    var on: Bool = false
    var tint: Color = .white
    var size: CGFloat
    var isRecording: Bool = false

    var body: some View {
        switch glyph {
        case .custom(let kind):
            ToolIconView(kind: kind, on: on, tint: tint, size: size)
        case .sfSymbol(let onName, let offName):
            Image(systemName: on ? onName : (offName ?? onName))
                .font(.system(size: size * 0.56, weight: .semibold))
                .foregroundStyle(tint)
        case .shutter(let mode):
            ShutterModeIcon(mode: mode, size: size * 0.88, isRecording: isRecording)
        case .selfTimer(let delay):
            SelfTimerIcon(delay: delay, size: size * 0.92, tint: tint)
        case .effectSwatch(let style):
            effectSwatch(style)
        case .stickerGlyph(let sticker):
            ZStack {
                Color(red: 0.24, green: 0.24, blue: 0.255)
                StickerGlyphDisc(glyph: sticker).padding(size * 0.18)
            }
            .clipShape(Circle())
            .frame(width: size, height: size)
        case .unset:
            Image(systemName: "ellipsis")
                .font(.system(size: size * 0.51, weight: .semibold))
                .foregroundStyle(tint)
        }
    }

    @ViewBuilder
    private func effectSwatch(_ style: ObscureStyle) -> some View {
        if case .sticker(let sticker) = style {
            ZStack {
                Color(red: 0.24, green: 0.24, blue: 0.255)
                StickerGlyphDisc(glyph: sticker).padding(size * 0.18)
            }
            .clipShape(Circle())
            .frame(width: size, height: size)
        } else if let cg = StyleSwatchCache.shared.swatch(for: style) {
            Image(decorative: cg, scale: 1)
                .resizable()
                .interpolation(.none)
                .scaledToFill()
                .frame(width: size, height: size)
                .clipShape(Circle())
        } else {
            Circle().fill(Color(red: 0.23, green: 0.23, blue: 0.24))
                .frame(width: size, height: size)
        }
    }
}

/// L2 captionStatus tile — icon + caption + status (ToolCard-style).
struct PillL2Tile: View {
    let node: PillNode
    var armed: Bool = false
    var armProgress: CGFloat = 0
    var isRecording: Bool = false
    /// Whether the caption + status lines draw beneath the disc. Always true in the grid. The loupe's bespoke
    /// one-row brush panel (`PillL2Row.accessoryBody`) turns it OFF when a caption would starve the slider
    /// beside it — the disc, its on/off fill, its arm ring and its VoiceOver label are all unchanged, so the
    /// chip is still the same control, just without the drawn word. See `LoupeBrushRowLayout`.
    var captioned: Bool = true
    let onTap: () -> Void

    private let glyphSize: CGFloat = 46

    var body: some View {
        let on = node.isOn() || armed
        Button(action: onTap) {
            VStack(spacing: 8) {
                ZStack(alignment: .topTrailing) {
                    ZStack {
                        // Effect / sticker swatches fill the circle themselves — no hollow well behind them.
                        if !isSwatchGlyph {
                            Circle()
                                .fill(on || armed ? Color.white : Color.white.opacity(0.10))
                                .overlay(
                                    Circle().stroke(.white.opacity(on || armed ? 0 : 0.40), lineWidth: 1)
                                )
                        } else {
                            Circle()
                                .stroke(.white.opacity(on || armed ? 0.85 : 0.35), lineWidth: on || armed ? 2 : 1)
                        }
                        if armed {
                            Circle()
                                .trim(from: 0, to: armProgress)
                                .stroke(Color.black.opacity(0.55), style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                                .rotationEffect(.degrees(-90))
                                .padding(2)
                        }
                        PillGlyphView(
                            glyph: node.glyph,
                            on: on || armed,
                            tint: on || armed ? .black : .white,
                            size: glyphSize * glyphScale,
                            isRecording: isRecording
                        )
                    }
                    .frame(width: glyphSize, height: glyphSize)
                    .clipShape(Circle())
                    if let badge = node.badge?(), badge > 0 {
                        Text("\(min(badge, 99))")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(.black)
                            .padding(.horizontal, badge > 9 ? 4 : 5)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(.white))
                            .offset(x: 4, y: -4)
                    }
                }

                if captioned {
                    VStack(spacing: 2) {
                        Text(node.label)
                            .font(.system(size: LoupeBrushRowLayout.captionPointSize, weight: .medium))
                            .foregroundStyle(.white.opacity(0.92))
                            .lineLimit(1)
                        Text(node.statusLine(armed: armed))
                            .font(.system(size: LoupeBrushRowLayout.statusPointSize, weight: .regular))
                            .foregroundStyle(.white.opacity(0.55))
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity)
                }
            }
            // 2026-07-15 grid redesign — the tile FILLS its grid cell (the `LazyVGrid` track sets the width)
            // rather than pinning a fixed 88pt; the glyph disc stays centred and the caption gets the cell's
            // full width. Two columns is the floor, so a cell is always at least ~88pt wide (see
            // `PillFloat.captionGridColumns`).
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.plain)
        // A disabled ACTION stays SwiftUI-`disabled` (it is inert — `ActionGate` ignores it anyway). A disabled
        // BRANCH or TOGGLE keeps its button live on purpose: the tap is refused in `FloatingToolPill`, which
        // then floats the node's `disabledHint` — a control that swallows the touch silently could not teach
        // the user why it is off. Both dim, so "off" reads before the finger lands.
        .disabled(!node.isEnabled() && node.kind == .action)
        .opacity(node.isEnabled() ? 1 : 0.4)
        .accessibilityIdentifier("toolbar.l2.\(node.id)")
        .accessibilityLabel(accessibilityLabel)
        .accessibilityHint(node.disabledHint ?? "")
    }

    /// AK9 — an ARMED action speaks its CONSEQUENCE, not just "Tap again". VoiceOver users get exactly what
    /// the floating `PillArmedCueCapsule` shows sighted users; the capsule itself is a11y-hidden so the cue is
    /// announced once, from the control it belongs to.
    private var accessibilityLabel: String {
        let base = "\(node.label), \(node.statusLine(armed: armed))"
        guard armed, let cue = node.confirmCue else { return base }
        return "\(base). \(cue)"
    }

    /// Face custom glyphs fill ~75% of the L2 disc; swatches fill 100%; other glyphs keep 0.60.
    private var glyphScale: CGFloat {
        if isSwatchGlyph { return 1.0 }
        switch node.glyph {
        case .custom(.faces), .custom(.manualObscure), .custom(.faceMarkers): return 0.75
        default: return 0.60
        }
    }

    private var isSwatchGlyph: Bool {
        switch node.glyph {
        case .effectSwatch, .stickerGlyph: return true
        default: return false
        }
    }
}

/// AK9 — THE ARMED CONSEQUENCE CAPSULE. While a `requiresConfirm` L2 action is armed, this floats its
/// `PillNode.confirmCue` — plain-English copy naming what the confirming tap will actually DO (Retract
/// crypto-shreds the wrapped key; Apply brush paints a person out; Shred all destroys every undecided shot).
///
/// It is a FLOATING capsule, mirroring the tool-card `ActionTile`'s hint (fixed 150pt text column +
/// `fixedSize` so a full sentence WRAPS instead of truncating). The tile's own status line cannot carry this:
/// it is `lineLimit(1)` inside a grid cell. Horizontal padding matches the pill's existing transient-hint
/// capsule (`FloatingToolPill.barTransient`) so a multi-line block's first and last lines stay clear of the
/// capsule's rounded ends — at 10pt the corners of a five-line cue would spill off the black backing.
///
/// Inert and a11y-hidden: it is pure signage, and the armed tile's own accessibility label already speaks the
/// same cue (`PillL2Tile.accessibilityLabel`), so exposing it twice would just repeat it to VoiceOver.
struct PillArmedCueCapsule: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.white)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .frame(width: 150)
            .padding(.horizontal, 14).padding(.vertical, 7)
            .background(.black.opacity(0.9), in: Capsule())
            .overlay(Capsule().stroke(.white.opacity(0.16), lineWidth: 1))
            // C24 — INERT IS NOT THE SAME AS ABSENT. `allowsHitTesting(false)` keeps the confirming tap with the
            // armed tile (a capsule that swallowed it in SwiftUI would strand the user mid-gate), but the Light
            // Table loupe's tap observer is a WINDOW-level recogniser that ignores `allowsHitTesting` entirely —
            // so without a claim, a tap on this 90%-black capsule ALSO placed a mask on the photo behind it.
            // The claim refuses that tap at the loupe's gate without giving it to this view.
            .claimsChromeTouches("toolbar.chrome.armedCue")
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// Name-only contrast capsule for multiSelectCloud (black-on-white = on, white-on-black = off).
struct PillL2CloudChip: View {
    let node: PillNode
    let onTap: () -> Void

    var body: some View {
        let on = node.isOn()
        Button(action: onTap) {
            Text(node.label)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(on ? Color.black : Color.white)
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(
                    Capsule().fill(on ? Color.white : Color.white.opacity(0.10))
                )
                .overlay(
                    Capsule().stroke(.white.opacity(on ? 0 : 0.40), lineWidth: 1)
                )
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("toolbar.l2.cloud.\(node.id)")
        .accessibilityLabel("\(node.label), \(on ? "on" : "off")")
    }
}

/// Format sheet (#72) cloud chip — same contrast language as multiSelectCloud; longer quality labels.
struct FormatCloudChip: View {
    let label: String
    let isOn: Bool
    var isEnabled: Bool = true
    /// VoiceOver hint when disabled — recording lock vs device-unavailable (fail loud, no silent downgrade).
    var disabledHint: String = "Unavailable on this camera"
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            Text(label)
                .font(.system(size: 12.5, weight: isOn ? .semibold : .medium))
                .foregroundStyle(isOn ? Color.black : Color.white)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(
                    Capsule().fill(isOn ? Color.white : Color.white.opacity(0.07))
                )
                .overlay(
                    Capsule().stroke(.white.opacity(isOn ? 0 : 0.16), lineWidth: 1)
                )
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .opacity(isEnabled ? 1 : 0.42)
        .accessibilityLabel("\(label), \(isOn ? "selected" : "not selected")")
        .accessibilityHint(isEnabled ? "" : disabledHint)
    }
}

/// AS6 — Format sheet Audio (microphone) control. Unlike the label-only `FormatCloudChip` used for
/// Aspect / Quality, the mic shows its GLYPH (`mic.fill` / `mic.slash.fill`) plus an explicit On / Muted
/// word, so a muted mic reads at a glance. Tapping toggles it; the Format sheet stays open. The video/live
/// gate lives on the Audio section node, not here — this view just renders the mic node it is handed.
struct FormatAudioToggleChip: View {
    let glyph: PillGlyph
    let isOn: Bool
    var isEnabled: Bool = true
    let onTap: () -> Void

    private var symbolName: String {
        if case .sfSymbol(let on, let off) = glyph {
            return isOn ? on : (off ?? on)
        }
        return isOn ? "mic.fill" : "mic.slash.fill"
    }

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 6) {
                Image(systemName: symbolName)
                    .font(.system(size: 12.5, weight: .semibold))
                Text(isOn ? "On" : "Muted")
                    .font(.system(size: 12.5, weight: isOn ? .semibold : .medium))
            }
            .foregroundStyle(isOn ? Color.black : Color.white)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(
                Capsule().fill(isOn ? Color.white : Color.white.opacity(0.07))
            )
            .overlay(
                Capsule().stroke(.white.opacity(isOn ? 0 : 0.16), lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .opacity(isEnabled ? 1 : 0.42)
        .accessibilityLabel("Microphone, \(isOn ? "on" : "muted")")
    }
}

/// L2 multiSelectCloud — wrapping chip cloud capped to `maxWidth` (l2-no-widen).
struct PillL2MultiSelectCloud: View {
    let nodes: [PillNode]
    var maxWidth: CGFloat
    let onTap: (PillNode) -> Void

    var body: some View {
        PillFlowLayout(spacing: 8, lineSpacing: 8) {
            ForEach(nodes) { node in
                PillL2CloudChip(node: node, onTap: { onTap(node) })
            }
        }
        .frame(maxWidth: maxWidth, alignment: .leading)
        .padding(.horizontal, 10)
        .padding(.vertical, 10)
    }
}

/// THE OPEN BRANCH'S BESPOKE L2 ROW, resolved for the view layer: which accessory it asked for, plus the value
/// seam its control reads and writes. Built by `FloatingToolPill` from the branch `PillNode`'s plain closures —
/// the model never sees a `Binding`, and this never becomes part of the testable chrome tree.
struct PillL2AccessorySpec {
    let kind: PillL2Accessory
    let value: () -> Double
    let bounds: ClosedRange<Double>
    let onValue: (Double) -> Void
}

/// L2 row: optional back chevron + captionStatus tiles OR multiSelectCloud OR Format clouds.
/// Width is capped to `maxWidth` — content wraps / stacks vertically (l2-no-widen).
struct PillL2Row: View {
    let nodes: [PillNode]
    var canGoBack: Bool
    var chrome: PillL2Chrome = .captionStatus
    var maxWidth: CGFloat
    var armedActionID: String?
    var armProgress: CGFloat
    var isRecording: Bool = false
    /// Format sheet (#72) — title / mode hint / recording lock. Ignored for other chrome.
    var formatTitle: String = "Format"
    var formatHint: String = ""
    var formatLocked: Bool = false
    let onBack: () -> Void
    let onTap: (PillNode) -> Void
    /// AF23 — optional "Clear all filters" action for the top-left slot of this L2 (Stream Filters). Shown
    /// only at the un-drilled captionStatus L2 (where there's no back button); nil = no such control.
    var onClear: (() -> Void)? = nil
    /// The BESPOKE ROW this branch is asking for instead of its tile grid (`PillL2Accessory`), or nil for the
    /// grid. Only `captionStatus` branches vend one.
    var accessory: PillL2AccessorySpec? = nil

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        Group {
            switch chrome {
            case .multiSelectCloud:
                cloudBody
            case .captionStatus:
                captionStatusBody
            case .formatClouds:
                formatCloudsBody
            }
        }
        .frame(width: maxWidth, alignment: .topLeading)
    }

    /// The default caption GRID, unless the branch asked for a bespoke row AND that row's own budget says it
    /// can be drawn. The `fits` check is the fail-safe, not a formality: if a future text size or a longer
    /// caption ever left the slider below `LoupeBrushRowLayout.minimumSliderWidth`, the panel falls back to the
    /// grid — the tiles are all still there and still work — rather than drawing a stub slider nobody can aim.
    @ViewBuilder
    private var captionStatusBody: some View {
        if let resolved = resolvedAccessory {
            accessoryBody(spec: resolved.spec, plan: resolved.plan)
        } else {
            captionBody
        }
    }

    /// The accessory and its resolved width budget, or nil when the grid should be drawn.
    private var resolvedAccessory: (spec: PillL2AccessorySpec, plan: LoupeBrushRowLayout.Plan)? {
        guard let accessory, accessory.kind == .brushSize else { return nil }
        let plan = LoupeBrushRowLayout.plan(
            contentWidth: max(0, maxWidth - 20),        // 20 = the .horizontal padding the row applies below
            chips: nodes.map {
                LoupeBrushRowLayout.Chip(label: $0.label,
                                         status: $0.statusLine(armed: armedActionID == $0.id))
            },
            showsBack: canGoBack,
            sizeCategory: LoupeBrushRowLayout.contentSizeCategory(for: dynamicTypeSize))
        guard plan.fits, plan.chipWidths.count == nodes.count else { return nil }
        return (accessory, plan)
    }

    /// THE BESPOKE ONE-ROW BRUSH PANEL (Carl, 2026-07-28). Back chevron, the branch's chips, and the brush-size
    /// slider — on ONE line, in the loupe's Remove branch while the erase brush is armed.
    ///
    /// It is a hand-laid `HStack` and not grid cells because `LazyVGrid` has no column spanning: a slider
    /// dropped into the caption grid would be handed one ~92pt track and about 46pt of usable track, which is
    /// not a control. Everything to the left of the slider is a fixed or MEASURED width (`LoupeBrushRowLayout`)
    /// and the slider takes `maxWidth: .infinity`, so it absorbs whatever is left rather than pushing the row
    /// onto a second line as the text size grows.
    private func accessoryBody(spec: PillL2AccessorySpec, plan: LoupeBrushRowLayout.Plan) -> some View {
        HStack(spacing: LoupeBrushRowLayout.spacing) {
            if canGoBack { backButton(glyphSize: 20.8) }
            ForEach(nodes) { node in
                PillL2Tile(
                    node: node,
                    armed: armedActionID == node.id,
                    armProgress: armProgress,
                    isRecording: isRecording,
                    captioned: plan.showsCaptions,
                    onTap: { onTap(node) }
                )
                .frame(width: chipWidth(for: node, in: plan))
            }
            brushSizeAssembly(spec: spec, plan: plan)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 10)
        .accessibilityIdentifier("toolbar.l2.brushRow")
    }

    /// The width the plan budgeted for this chip. Looked up by node id (rather than by enumerating alongside
    /// the `ForEach`) so the tiles keep their own identity for SwiftUI's diffing when Apply brush appears and
    /// disappears. Falls back to the bare disc, which is the narrowest form and so can never overspend.
    private func chipWidth(for node: PillNode, in plan: LoupeBrushRowLayout.Plan) -> CGFloat {
        guard let index = nodes.firstIndex(where: { $0.id == node.id }),
              plan.chipWidths.indices.contains(index) else { return LoupeBrushRowLayout.discDiameter }
        return plan.chipWidths[index]
    }

    /// The slider and its two magnitude dots. No capsule background and no padding of its own — it used to
    /// float over the PHOTO and needed to draw itself a plate to be legible; inside the panel the panel is the
    /// plate, and dropping that chrome is also where ~32pt of the row's width came from.
    ///
    /// The dots are drawn at the point sizes the PLAN already scaled, so the subtree pins `dynamicTypeSize` to
    /// the neutral `.large` — otherwise SwiftUI would scale an already-scaled number a second time and the
    /// drawn row would be wider than the row that was budgeted.
    private func brushSizeAssembly(spec: PillL2AccessorySpec,
                                   plan: LoupeBrushRowLayout.Plan) -> some View {
        let binding = Binding<Double>(get: spec.value, set: spec.onValue)
        return HStack(spacing: LoupeBrushRowLayout.sliderGlyphSpacing) {
            sizeDot(pointSize: plan.smallGlyphPointSize, width: plan.smallGlyphWidth)
            Slider(value: binding, in: spec.bounds)
                .tint(.white)
                .frame(maxWidth: .infinity)
                .accessibilityIdentifier("toolbar.l2.brushSize")
                .accessibilityLabel("Brush size")
            sizeDot(pointSize: plan.largeGlyphPointSize, width: plan.largeGlyphWidth)
        }
        .frame(maxWidth: .infinity)
    }

    private func sizeDot(pointSize: CGFloat, width: CGFloat) -> some View {
        Image(systemName: "circle.fill")
            .font(.system(size: pointSize))
            .foregroundStyle(.white.opacity(0.8))
            .frame(width: width)
            .dynamicTypeSize(DynamicTypeSize.large)
            .accessibilityHidden(true)
    }

    /// Format variant B — title + hint, then Aspect / Quality labeled chip clouds.
    /// `nodes` are section branches whose children are the cloud chips.
    private var formatCloudsBody: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text(formatTitle)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white)
                Spacer(minLength: 8)
                if !formatHint.isEmpty {
                    Text(formatHint)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.white.opacity(0.38))
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, 4)

            VStack(alignment: .leading, spacing: 12) {
                ForEach(nodes) { section in
                    VStack(alignment: .leading, spacing: 7) {
                        Text(section.label.uppercased())
                            .font(.system(size: 11, weight: .semibold))
                            .tracking(0.6)
                            .foregroundStyle(.white.opacity(0.38))
                            .padding(.horizontal, 4)
                        PillFlowLayout(spacing: 6, lineSpacing: 6) {
                            ForEach(section.children) { chip in
                                let chipEnabled = chip.isEnabled() && !formatLocked
                                // AS6 — a `.toggle` child in the Format sheet (the Audio/microphone entry) is
                                // shown as a GLYPH + On/Muted state control, not a label-only radio chip, so a
                                // muted mic reads at a glance. Aspect / Quality stay `.action` label chips.
                                if chip.kind == .toggle {
                                    FormatAudioToggleChip(
                                        glyph: chip.glyph,
                                        isOn: chip.isOn(),
                                        isEnabled: chipEnabled,
                                        onTap: { onTap(chip) }
                                    )
                                    .accessibilityIdentifier("toolbar.l2.cloud.\(chip.id)")
                                } else {
                                    FormatCloudChip(
                                        label: chip.label,
                                        isOn: chip.isOn(),
                                        isEnabled: chipEnabled,
                                        disabledHint: formatLocked
                                            ? "Locked while recording"
                                            : "Unavailable on this camera",
                                        onTap: { onTap(chip) }
                                    )
                                    .accessibilityIdentifier("toolbar.l2.cloud.\(chip.id)")
                                }
                            }
                        }
                    }
                }
            }
            .opacity(formatLocked ? 0.55 : 1)

            if formatLocked {
                Text("Recording — Format is locked until you stop.")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(Color(red: 0.94, green: 0.75, blue: 0.75))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(Color(red: 0.91, green: 0.36, blue: 0.36).opacity(0.12))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .stroke(Color(red: 0.91, green: 0.36, blue: 0.36).opacity(0.28), lineWidth: 1)
                    )
                    .accessibilityIdentifier("toolbar.format.lockNote")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 12)
        .accessibilityIdentifier("toolbar.format.sheet")
    }

    private var cloudBody: some View {
        // X47 — back chevron inline at the leading edge of the chip cloud (shares the row band), not a
        // lonely row above it. The cloud's width budget shrinks by the chevron column (10 lead + 34 chip
        // + 6 spacing) so it never widens past L1 (l2-no-widen).
        HStack(alignment: .top, spacing: 6) {
            if canGoBack { backButton() }
            PillL2MultiSelectCloud(
                nodes: nodes,
                maxWidth: canGoBack ? max(0, maxWidth - 50) : maxWidth,
                onTap: onTap
            )
        }
        .padding(.leading, canGoBack ? 10 : 0)
    }

    private var captionBody: some View {
        // 2026-07-15 grid redesign — the caption tiles render as a 2-or-3-column `LazyVGrid` instead of the
        // single tall column that ate the whole screen height (X47's inline chevron stole a width column,
        // which is what forced one tile per row). The back chevron (when drilled) / AF23 "Clear" control
        // (Filters root) is now the grid's FIRST CELL, so the option tiles flow AFTER it (row 1 col 2, row 2
        // col 1, ...) with the full width available to the grid. Two columns is the founder floor; a wide
        // pill (e.g. the Light Table) opens a third (`captionGridColumns`). l2-no-widen holds: the grid fills
        // the L1 width and never exceeds it.
        let spacing: CGFloat = 6
        let contentWidth = max(0, maxWidth - 20)   // 20 = the .horizontal padding below (10 + 10)
        let columnCount = PillFloat.captionGridColumns(contentWidth: contentWidth, spacing: spacing)
        // R6 — `.center` so the FIRST-CELL control sits CENTRED both axes in its grid cell rather than pinned
        // top-left with dead space below it (device feedback: R1C1 read empty next to R1C2). AF45 — the "Clear"
        // control is now a full `PillL2Tile` (disc + label + status), the same height as the option tiles, so
        // centring is a no-op for it too; only the shorter drilled back-chevron cell is actually re-centred.
        let tracks = Array(
            repeating: GridItem(.flexible(), spacing: spacing, alignment: .center),
            count: columnCount)
        return LazyVGrid(columns: tracks, alignment: .center, spacing: 10) {
            // The FIRST CELL: the back chevron when drilled, else AF23's "Clear" control when this branch
            // declares one (Stream Filters). At most one occupies the cell; when neither, the tiles start at
            // cell one (a freshly-opened, un-drilled non-Filters branch has no control cell).
            if canGoBack {
                // R6 — enlarged glyph (20.8 = 16 × 1.3) so the back cell reads at parity with the tile glyph discs;
                // the grid's `.center` alignment (above) centres it both axes in the cell.
                backButton(glyphSize: 20.8).frame(maxWidth: .infinity)
            } else if let onClear {
                clearCell(onClear)
            }
            ForEach(nodes) { node in
                PillL2Tile(
                    node: node,
                    armed: armedActionID == node.id,
                    armProgress: armProgress,
                    isRecording: isRecording,
                    onTap: { onTap(node) }
                )
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 10)
    }

    /// The back chevron for a drilled L2. `glyphSize` defaults to 16 (the cloud chrome's inline chevron); the
    /// captionStatus GRID passes a larger glyph (R6) so the back cell reads at parity with the tile glyph discs.
    private func backButton(glyphSize: CGFloat = 16) -> some View {
        Button(action: onBack) {
            Image(systemName: "chevron.backward")
                .font(.system(size: glyphSize, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 34, height: 34)
                .background(Circle().fill(.white.opacity(0.12)))
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("toolbar.l2.back")
        .accessibilityLabel("Back")
    }

    /// AF45 — the Filters-root "Clear all filters" control is now STRUCTURALLY IDENTICAL to an option tile
    /// (e.g. Direction in R1C2): it reuses the shared `PillL2Tile`, so it renders a 46pt round icon disc with
    /// the clear-all glyph (`arrow.counterclockwise`) and the word "Clear" as a LABEL BENEATH the circle, plus
    /// a "filters" status line that keeps its cell height in lock-step with its neighbours. Reusing the tile
    /// (rather than hand-rolling a disc) guarantees the diameter, weight, caption and baseline all match the
    /// option tiles — R1C1 is now a peer of R1C2, superseding round-3's centre-only text pill. The word beneath
    /// the disc resolves the old "reads as reload" ambiguity that made round-3 drop the icon. The a11y
    /// identifier is inherited from the node id; the label is restored to the full "Clear all filters".
    private func clearCell(_ action: @escaping () -> Void) -> some View {
        let node = PillNode(
            id: "clearFilters",
            kind: .action,
            label: "Clear",
            glyph: .sfSymbol(on: "arrow.counterclockwise", off: nil),
            statusKind: .action,
            statusExample: "filters",
            activate: action
        )
        return PillL2Tile(node: node, onTap: action)
            .accessibilityLabel("Clear all filters")
    }
}

/// Wrapping flow layout — children left-to-right, wrap when exceeding proposed width.
/// Used by multiSelectCloud and captionStatus L2 so the pill grows vertically, never sideways.
/// `rowAlignment: .center` centres each wrapped row inside the proposed width (X26 — L2 tiles
/// share L1 capsule width under l2-no-widen; centering avoids a left-biased tile strip on spare glass).
struct PillFlowLayout: Layout {
    var spacing: CGFloat = 8
    var lineSpacing: CGFloat = 8
    var rowAlignment: HorizontalAlignment = .leading

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        let rows = rowsThatFit(maxWidth: maxWidth, subviews: subviews)
        var width: CGFloat = 0
        var height: CGFloat = 0
        var isFirstRow = true
        for row in rows {
            var rowWidth: CGFloat = 0
            var rowHeight: CGFloat = 0
            for subview in row {
                let size = subview.sizeThatFits(.unspecified)
                rowWidth += size.width
                if size.height > rowHeight { rowHeight = size.height }
            }
            rowWidth += spacing * CGFloat(max(row.count - 1, 0))
            if rowWidth > width { width = rowWidth }
            if !isFirstRow { height += lineSpacing }
            height += rowHeight
            isFirstRow = false
        }
        // When centering inside a wider L1 capsule, report the full proposed width so the row
        // can actually centre (otherwise the parent hugs content and centering is a no-op).
        let cappedContent = min(width, maxWidth.isFinite ? maxWidth : width)
        let reportedWidth: CGFloat
        if rowAlignment == .center, maxWidth.isFinite {
            reportedWidth = max(cappedContent, maxWidth)
        } else {
            reportedWidth = cappedContent
        }
        return CGSize(width: reportedWidth, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let rows = rowsThatFit(maxWidth: bounds.width, subviews: subviews)
        var y = bounds.minY
        for row in rows {
            let sizes = row.map { $0.sizeThatFits(.unspecified) }
            let rowHeight = sizes.map(\.height).max() ?? 0
            let rowWidth = sizes.reduce(0) { $0 + $1.width }
                + spacing * CGFloat(max(row.count - 1, 0))
            var x = bounds.minX
            if rowAlignment == .center {
                x = bounds.minX + max(0, (bounds.width - rowWidth) / 2)
            } else if rowAlignment == .trailing {
                x = bounds.minX + max(0, bounds.width - rowWidth)
            }
            for (subview, size) in zip(row, sizes) {
                subview.place(at: CGPoint(x: x, y: y), anchor: .topLeading, proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
            y += rowHeight + lineSpacing
        }
    }

    private func rowsThatFit(maxWidth: CGFloat, subviews: Subviews) -> [[LayoutSubviews.Element]] {
        var rows: [[LayoutSubviews.Element]] = []
        var currentRow: [LayoutSubviews.Element] = []
        var currentWidth: CGFloat = 0
        for subview in subviews {
            let width = subview.sizeThatFits(.unspecified).width
            let needed = currentRow.isEmpty ? width : currentWidth + spacing + width
            if !currentRow.isEmpty && needed > maxWidth {
                rows.append(currentRow)
                currentRow = [subview]
                currentWidth = width
            } else {
                currentRow.append(subview)
                currentWidth = needed
            }
        }
        if !currentRow.isEmpty { rows.append(currentRow) }
        return rows
    }
}
