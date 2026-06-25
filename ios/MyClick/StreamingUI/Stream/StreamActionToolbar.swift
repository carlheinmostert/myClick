import SwiftUI

// MARK: - StreamActionToolbar — the floating, draggable Action toolbar (the FloatingToolPill analogue)
//
// On-screen with its tools visible (explicitly NOT a tucked-away ellipsis menu). Free-floating,
// draggable by its grip, clamped on-screen. Acts on the selected photo. Its tools are Download (a
// two-tap arm-confirm, because Download crosses the iCloud-leak boundary) and, on OUTBOUND photos only,
// Retract (also two-tap arm-confirm; outbound-only — you can only pull back your own publishes).
// Streaming §15.2 / data-model §4.4.

struct StreamActionToolbar: View {
    @ObservedObject var model: StreamViewModel
    let screenSize: CGSize

    @State private var pos: CGPoint = .zero
    @State private var placed = false
    /// Two-tap arm-confirm: which action is armed (waiting for the confirming tap).
    @State private var armedAction: String?
    @State private var armTask: Task<Void, Never>?

    var body: some View {
        let p = model.selectedEntry()
        HStack(spacing: 2) {
            Text(p.map { "\(model.clickName($0.clickID)) · \(StreamViewModel.fmt($0.uploadedAt))" } ?? "select a photo")
                .font(.system(size: 10.5))
                .foregroundStyle(p == nil ? StreamingTheme.Palette.inkFaint : StreamingTheme.Palette.inkDim)
                .italic(p == nil)
                .lineLimit(1)
                .frame(maxWidth: 124)
                .padding(.leading, 10)

            Rectangle().fill(StreamingTheme.Palette.hairline2).frame(width: 1, height: 30).padding(.horizontal, 4)

            actionButton(key: "dl", label: "Download", systemImage: "square.and.arrow.down",
                         enabled: p != nil) { if let p { model.download(p.id) } }
            actionButton(key: "rt", label: "Retract", systemImage: "arrow.uturn.backward",
                         enabled: p?.side == .outbound) { if let p { model.retract(p.id) } }

            DragGrip(horizontal: true)
                .padding(.horizontal, 9)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(coordinateSpace: .global)
                        .onChanged { v in
                            placed = true
                            pos = CGPoint(
                                x: min(max(v.location.x, 90), screenSize.width - 90),
                                y: min(max(v.location.y, 120), screenSize.height - 40)
                            )
                        }
                )
                .accessibilityIdentifier("stream-toolbar-grip")
        }
        .padding(.vertical, 5).padding(.trailing, 4)
        .background(
            Capsule().fill(StreamingTheme.Palette.panel2.opacity(0.97))
                .overlay(Capsule().strokeBorder(StreamingTheme.Palette.hairline, lineWidth: 1))
                .shadow(color: .black.opacity(0.55), radius: 16, y: 8))
        .position(placed ? pos : CGPoint(x: screenSize.width / 2, y: screenSize.height - 40))
        .accessibilityIdentifier("stream-action-toolbar")
        .onChange(of: model.selectedID) { _, _ in clearArm() }
    }

    private func actionButton(key: String, label: String, systemImage: String, enabled: Bool, commit: @escaping () -> Void) -> some View {
        let isArmed = armedAction == key
        return Button(action: {
            guard enabled else {
                if key == "rt" { model.flash("Retract is outbound-only") }
                return
            }
            if isArmed { commit(); clearArm() } else { arm(key) }
        }) {
            VStack(spacing: 2) {
                Image(systemName: systemImage).font(.system(size: 17))
                Text(isArmed ? "confirm?" : label)
                    .font(.system(size: 9))
                    .foregroundStyle(isArmed ? StreamingTheme.Palette.lit : StreamingTheme.Palette.inkDim)
            }
            .foregroundStyle(StreamingTheme.Palette.ink)
            .frame(minWidth: 54)
            .padding(.vertical, 7).padding(.horizontal, 8)
            .background(RoundedRectangle(cornerRadius: 18)
                .fill(isArmed ? Color.white.opacity(0.08) : .clear)
                .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(isArmed ? StreamingTheme.Palette.lit : .clear, lineWidth: 1)))
            .opacity(enabled ? 1 : 0.3)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("stream-action-\(key)")
    }

    private func arm(_ key: String) {
        armedAction = key
        Haptics.tap()
        armTask?.cancel()
        armTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 2_600_000_000)
            clearArm()
        }
    }
    private func clearArm() { armedAction = nil; armTask?.cancel() }
}
