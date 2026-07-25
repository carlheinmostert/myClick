import SwiftUI

/// Yellow focus reticle + AE/AF LOCK chip. Overlay only — never baked into saved media.
///
/// Leaf observation of `FocusController` so reticle / lock publishes do not invalidate
/// `ViewfinderView` / `RingNavShell` (AF99c).
struct FocusReticleOverlay: View {
    @ObservedObject var focus: FocusController

    var body: some View {
        GeometryReader { _ in
            ZStack {
                if let point = focus.reticleDisplayPoint, focus.isChromeVisible {
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .stroke(Color(red: 1, green: 0.839, blue: 0.039), // #ffd60a
                                lineWidth: focus.mode == .locked ? 2.5 : 2)
                        .frame(width: FocusMath.reticleSide, height: FocusMath.reticleSide)
                        .shadow(color: .black.opacity(0.25), radius: 0, x: 0, y: 0)
                        .position(point)
                        .allowsHitTesting(false)
                        .accessibilityIdentifier("viewfinder.focus-reticle")
                }

                if focus.mode == .locked {
                    Text("AE/AF LOCK")
                        .font(.system(size: 11, weight: .bold))
                        .tracking(0.4)
                        .foregroundStyle(Color(red: 0.11, green: 0.11, blue: 0.12))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(Color(red: 1, green: 0.839, blue: 0.039)))
                        .padding(.top, 58)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                        .allowsHitTesting(false)
                        .accessibilityIdentifier("viewfinder.ae-af-lock")
                }
            }
        }
        .allowsHitTesting(false)
    }
}
