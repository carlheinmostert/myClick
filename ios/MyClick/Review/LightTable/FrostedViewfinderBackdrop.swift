import SwiftUI

/// The frosted live-viewfinder backdrop the Light Table plate floats over. It draws the current live
/// frame (`ViewfinderModel.displayImage`) blurred, with a soft top/bottom edge glow, so the table reads
/// as resting on the camera the photographer just shot from. Opaque (`blur(opaque:)` + a black base) so
/// the plate's shadow lands on something solid; when there is no live frame it is plain black.
struct FrostedViewfinderBackdrop: View {
    let frame: CGImage?

    var body: some View {
        ZStack {
            Color.black
            if let frame {
                Image(decorative: frame, scale: 1, orientation: .up)
                    .resizable()
                    .scaledToFill()
                    .blur(radius: 16, opaque: true)
                    .brightness(0.06)
                    .saturation(0.85)
                    .overlay(Color(white: 0.92).opacity(0.18))
            }
            VStack {
                LinearGradient(colors: [Color.white.opacity(0.30), .clear],
                               startPoint: .top, endPoint: .bottom).frame(height: 150)
                Spacer()
                LinearGradient(colors: [.clear, Color.white.opacity(0.30)],
                               startPoint: .top, endPoint: .bottom).frame(height: 150)
            }
        }
        .ignoresSafeArea()
    }
}
