import SwiftUI

/// THE GENERIC SOUTH-GROWING MULTI-LEVEL SELECT TOOLBAR (`MultiLevelSelectBar`). A thin SwiftUI
/// renderer over the pure `MultiLevelSelectModel<Value>`: it draws ONE cohesive floating panel docked
/// near the TOP that grows SOUTH — a base action row at the top, then one cascade row per active
/// drill level APPENDED BELOW it, seamlessly (same backing, no gaps, only the outer corners rounded).
/// It reproduces `toolbar-proto-3.html` natively.
///
/// It is DOMAIN-FREE: it knows nothing about styles. The host supplies
///   - the `model` (the tree + navigation state),
///   - a `baseButtons` view (the always-visible action row incl. the palette toggle),
///   - a `chipContent` provider that turns one chip (`value` + `isLeaf`) into its round disc art,
///   - and the callbacks `onSelect` (single-tap a leaf) / `onCommit` (double-tap a leaf) / `onDrill`.
/// A single tap on a leaf fires `onSelect` and keeps the panel open; a double tap (two same-target
/// taps within 320ms, or a trackpad double-click) fires `onCommit`; a tap on a parent drills. On any
/// leaf selection a transient ~1.8s label ("Variant · Category") flashes below the panel; the timer
/// resets on every re-select. Monochrome chrome; the single blue accent marks the active/selected chip.
struct MultiLevelSelectBar<Value: Equatable, Base: View, Chip: View>: View {
    /// The live navigation state. The bar mutates it on drill/select; the host seeds + reads it.
    @Binding var model: MultiLevelSelectModel<Value>
    /// True while the cascade is shown (the palette is toggled on). When false only `baseButtons` shows.
    let isOpen: Bool
    /// The always-visible base action row (top of the panel), including the host's palette toggle.
    @ViewBuilder let baseButtons: () -> Base
    /// The round-disc art for one chip, given its display model. The host renders style swatches /
    /// glyph discs here; the bar only frames it (44pt round) + overlays the accent + "more inside" mark.
    @ViewBuilder let chipContent: (MultiLevelSelectChip<Value>) -> Chip
    /// Single-tap a leaf: apply live, keep the panel open.
    let onSelect: (Value) -> Void
    /// Double-tap a leaf: apply + collapse (the host untoggles the palette).
    let onCommit: (Value) -> Void

    /// The transient label ("Variant · Category") flashed on each apply; nil while hidden.
    @State private var toastText: String?
    /// Token bumped on every apply so the toast replays its fade-in + resets its auto-dismiss.
    @State private var toastToken = 0

    private static var chipDiameter: CGFloat { 44 }
    private static var toastDwell: TimeInterval { 1.8 }
    private static var animDuration: Double { 0.18 }

    var body: some View {
        // THE SEAMLESS PANEL — base row at the top, cascade rows appended below. One backing, no
        // gaps, only the outer corners rounded; the height animates as rows unroll south.
        VStack(spacing: 0) {
            HStack(spacing: 8) { baseButtons() }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)

            if isOpen {
                ForEach(model.rows) { row in
                    Divider().overlay(Color.white.opacity(0.07))
                    cascadeRow(row)
                }
            }
        }
        .background(panelBackground)
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .stroke(Color.white.opacity(0.14), lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.4), radius: 11, y: 6)
        // TRANSIENT SELECTION LABEL — attached as an OVERLAY on the panel (NOT a sibling in a
        // layout-flow VStack, which the previous build let the height animation collapse/clip). It is
        // z-raised and offset just below the panel's bottom edge via `alignment: .bottom` + a downward
        // offset, so it floats free of the cascade's height tween and can never be clipped by it. The
        // label is the only text near the toolbar; chips stay text-free. Its VISIBILITY is opacity-
        // driven so a fresh apply fades it back in reliably; `allowsHitTesting(false)` keeps it inert.
        .overlay(alignment: .bottom) { toastOverlay }
        .animation(.timingCurve(0.2, 0.9, 0.3, 1.02, duration: Self.animDuration), value: model.rows)
        .animation(.timingCurve(0.2, 0.9, 0.3, 1.02, duration: Self.animDuration), value: isOpen)
        .accessibilityIdentifier("multiLevelSelect")
    }

    /// The transient "Variant · Category" label, floated below the panel as a z-raised overlay so the
    /// cascade's height animation can never clip it. Present only when there is text to show.
    @ViewBuilder
    private var toastOverlay: some View {
        if let text = toastText {
            Text(text)
                .font(.system(size: 12.5))
                .foregroundStyle(Color(white: 0.95))
                .padding(.horizontal, 13)
                .padding(.vertical, 6)
                .background(Capsule().fill(Color(white: 0.08).opacity(0.9)))
                .overlay(Capsule().stroke(Color.white.opacity(0.14), lineWidth: 1))
                .shadow(color: .black.opacity(0.4), radius: 4, y: 1)
                .fixedSize()
                .alignmentGuide(.bottom) { d in d[.top] - 8 }  // sit 8pt BELOW the panel's bottom edge
                .transition(.opacity)
                .allowsHitTesting(false)
                .accessibilityIdentifier("multiLevelSelect.toast")
        }
    }

    private var panelBackground: some View {
        RoundedRectangle(cornerRadius: 22, style: .continuous)
            .fill(.ultraThinMaterial)
            .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).fill(Color(white: 0.08).opacity(0.9)))
    }

    // MARK: cascade row

    @ViewBuilder
    private func cascadeRow(_ row: MultiLevelSelectRow<Value>) -> some View {
        HStack(spacing: 8) {
            ForEach(row.chips) { chip in
                chipButton(chip, atLevel: row.level)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .accessibilityIdentifier("multiLevelSelect.row.\(row.level)")
    }

    @ViewBuilder
    private func chipButton(_ chip: MultiLevelSelectChip<Value>, atLevel level: Int) -> some View {
        let accent = chip.isSelected || chip.isActivePath
        ZStack(alignment: .bottomTrailing) {
            chipContent(chip)
                .frame(width: Self.chipDiameter, height: Self.chipDiameter)
                .clipShape(Circle())
                .overlay(
                    Circle().stroke(
                        accent ? Color.accentColor : Color.white.opacity(0.35),
                        lineWidth: chip.isSelected ? 3 : (chip.isActivePath ? 2 : 1.5))
                )
                .shadow(color: .black.opacity(0.4), radius: 1.5, y: 1)

            // "more inside" affordance on drillable chips — a small dot, blue when it is the active path.
            if !chip.isLeaf {
                Circle()
                    .fill(chip.isActivePath ? Color(red: 0.62, green: 0.77, blue: 0.95) : Color(white: 0.94))
                    .frame(width: 9, height: 9)
                    .overlay(Circle().stroke(Color(white: 0.08).opacity(0.9), lineWidth: 1.5))
                    .offset(x: 1, y: 1)
                    .accessibilityHidden(true)
            }
        }
        .contentShape(Circle())
        // Double tap must be declared BEFORE single so SwiftUI waits to disambiguate the second tap.
        .onTapGesture(count: 2) { handleDouble(chip, atLevel: level) }
        .onTapGesture(count: 1) { handleSingle(chip, atLevel: level) }
        .accessibilityIdentifier("multiLevelSelect.chip.\(chip.id)")
        .accessibilityLabel("\(chip.label)\(chip.isSelected ? ", selected" : "")\(chip.isLeaf ? "" : ", more inside")")
    }

    // MARK: gesture handling

    private func handleSingle(_ chip: MultiLevelSelectChip<Value>, atLevel level: Int) {
        switch model.tapIntent(nodeID: chip.id, atLevel: level) {
        case .drill:
            model.drill(nodeID: chip.id, atLevel: level)
        case .select(let value):
            model.select(nodeID: chip.id, atLevel: level)
            flashToast(forLeaf: chip.id)
            onSelect(value)
        case .none:
            break
        }
    }

    private func handleDouble(_ chip: MultiLevelSelectChip<Value>, atLevel level: Int) {
        // Double only commits on a LEAF; on a parent it degrades to a (harmless) drill.
        guard case .select(let value) = model.tapIntent(nodeID: chip.id, atLevel: level) else {
            handleSingle(chip, atLevel: level)
            return
        }
        model.select(nodeID: chip.id, atLevel: level)
        flashToast(forLeaf: chip.id)
        onCommit(value)
    }

    private func flashToast(forLeaf nodeID: String) {
        guard let text = model.transientLabel(forLeaf: nodeID) else { return }
        toastToken += 1
        withAnimation(.easeOut(duration: 0.16)) { toastText = text }
        let firedToken = toastToken
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.toastDwell) {
            // Only clear if no newer flash superseded this one (the timer reset rule).
            guard firedToken == toastToken else { return }
            withAnimation(.easeOut(duration: 0.3)) { toastText = nil }
        }
    }
}
