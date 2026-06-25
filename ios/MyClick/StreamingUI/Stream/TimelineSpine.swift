import SwiftUI

// MARK: - TimelineSpine — the left-edge coverage heatmap + draggable scrubber
//
// A projection of per-photo read-state onto a vertical time axis (newest top). On the INBOUND side
// brightness = unseen-ness (bright = not yet seen, cools as photos dwell); on the OUTBOUND side it is
// redefined as time-to-expiry (bright = soonest to its relay TTL). It is a pure projection of the
// view-model's `visible` set + the local read flags — never a positional region fill — so when the feed
// reorders each photo's brightness travels with it (data-model §9.2).
//
// A draggable scrubber handle reflects the viewport and lets the user jump across hours/days.

struct TimelineSpine: View {
    @ObservedObject var model: StreamViewModel
    @Binding var scrollFraction: CGFloat
    @State private var dragging = false

    var body: some View {
        GeometryReader { geo in
            let H = geo.size.height
            let items = model.visible
            ZStack(alignment: .top) {
                StreamingTheme.Palette.panel.opacity(0.4)
                    .overlay(Rectangle().fill(StreamingTheme.Palette.hairline2).frame(width: 1), alignment: .trailing)

                if !items.isEmpty {
                    let segH = max(3, (H - 16) / CGFloat(items.count))
                    ForEach(Array(items.enumerated()), id: \.element.id) { (i, p) in
                        RoundedRectangle(cornerRadius: 2)
                            .fill(brightness(for: p, items: items))
                            .frame(width: 8, height: segH - 1)
                            .shadow(color: isHot(p) ? .white.opacity(0.5) : .clear, radius: 4)
                            .offset(x: 0, y: 8 + CGFloat(i) * segH)
                            .frame(maxWidth: .infinity)
                    }
                    dayTicks(items: items, H: H)
                }

                // The draggable scrubber = current viewport.
                let handleH: CGFloat = 38
                RoundedRectangle(cornerRadius: 7)
                    .fill(Color.white.opacity(dragging ? 0.18 : 0.10))
                    .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(StreamingTheme.Palette.lit, lineWidth: 1))
                    .overlay(DragGrip(horizontal: true, width: 12))
                    .frame(width: 42, height: handleH)
                    .shadow(color: .white.opacity(0.12), radius: 8)
                    .offset(y: 8 + scrollFraction * (H - 16 - handleH))
                    .gesture(
                        DragGesture()
                            .onChanged { v in
                                dragging = true
                                let y = v.location.y - 8 - handleH / 2
                                scrollFraction = max(0, min(1, y / (H - 16 - handleH)))
                            }
                            .onEnded { _ in dragging = false }
                    )
                    .accessibilityIdentifier("stream-spine-scrubber")
            }
        }
    }

    private func isHot(_ p: StreamEntry) -> Bool {
        model.side == .inbound ? !model.readState.isSeen(p.id) : false
    }

    /// Inbound: bright = unseen. Outbound: bright = soonest to expire.
    private func brightness(for p: StreamEntry, items: [StreamEntry]) -> Color {
        if model.side == .inbound {
            return model.readState.isSeen(p.id) ? Color.white.opacity(0.15) : Color.white.opacity(0.95)
        }
        // Outbound: map remaining-life into brightness (soonest-to-expire = brightest).
        let now = Date()
        let remaining = max(0, p.expiresAt.timeIntervalSince(now))
        let maxRemaining = items.map { max(0, $0.expiresAt.timeIntervalSince(now)) }.max() ?? 1
        let frac = maxRemaining > 0 ? remaining / maxRemaining : 0
        // Closer to expiry (small frac) → brighter.
        let alpha = 0.18 + (1 - frac) * 0.72
        return Color.white.opacity(alpha)
    }

    @ViewBuilder private func dayTicks(items: [StreamEntry], H: CGFloat) -> some View {
        let segH = max(3, (H - 16) / CGFloat(items.count))
        let firstOfDay = firstIndexPerDay(items)
        ForEach(Array(firstOfDay), id: \.self) { i in
            Text(StreamViewModel.dayLabel(items[i].uploadedAt) == "Today" ? "T" : "·")
                .font(.system(size: 8.5, weight: .bold))
                .foregroundStyle(StreamingTheme.Palette.ink)
                .shadow(color: .black, radius: 3)
                .offset(x: 16, y: 8 + CGFloat(i) * segH - 4)
        }
    }

    private func firstIndexPerDay(_ items: [StreamEntry]) -> [Int] {
        var out: [Int] = []
        var last: String?
        for (i, p) in items.enumerated() {
            let d = StreamViewModel.dayLabel(p.uploadedAt)
            if d != last { out.append(i); last = d }
        }
        return out
    }
}
