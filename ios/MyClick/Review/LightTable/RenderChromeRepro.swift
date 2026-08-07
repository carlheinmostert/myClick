#if DEBUG
import SwiftUI

/// THE RENDER-CHROME REPRO (`-RenderChromeRepro`). A simulator surface that mounts the rendering tile's chrome
/// the way the Light Table mounts it, so the ring can be looked at instead of reasoned about.
///
/// WHY IT EXISTS. The progress ring has now been diagnosed wrong twice from reading code — first as an
/// unbounded shape, then as a white-on-white contrast problem — and Carl has reported the same symptom through
/// both fixes: "the line is only visible on the vertical edges". A probe over the bare geometry proved the SHAPE
/// is correct (at 15% the trim spans the right half of the top edge plus part of the right side), so the fault is
/// in how it is DRAWN, not what is drawn. That is a question about a view, and the honest instrument for a view
/// is a rendered picture.
///
/// It reproduces the real mounting deliberately: a plate-sized surface carrying the chrome as an `.overlay`,
/// the chrome framed to the picture aperture and clipped to it. The numbers come from the real layout constants
/// so a wrong constant shows up here too. Three fractions are shown at once because the symptom is about WHICH
/// EDGES appear, and one still frame of three states answers that without waiting for a render.
struct RenderChromeReproHarness: View {
    /// The three interesting fractions: inside the top edge, just past the top-right corner, and a quarter turn.
    private let fractions: [Double] = [0.05, 0.152, 0.25]

    var body: some View {
        VStack(spacing: 10) {
            Text("RENDER CHROME REPRO — plate \(Int(plate.width))x\(Int(plate.height)), aperture \(Int(aperture.width))x\(Int(aperture.height))")
                .font(.caption2.monospaced())
                .foregroundStyle(.white)
            // ROW A — no live frame underneath. This is the control.
            Text("A · no image").font(.caption2.monospaced()).foregroundStyle(.white)
            HStack(spacing: 10) {
                ForEach(fractions, id: \.self) { f in
                    VStack(spacing: 4) {
                        Text(String(format: "%.1f%%", f * 100))
                            .font(.caption2.monospaced()).foregroundStyle(.white)
                        tile(fraction: f, withImage: false)
                    }
                }
            }
            // ROW B — WITH the live rendered frame, mounted exactly as the real tile mounts it
            // (`.resizable().scaledToFill().clipped()`, no frame of its own). This is the ONLY structural
            // difference between this rig and the tile on Carl's phone, so it is the thing to vary.
            Text("B · with image (scaledToFill)").font(.caption2.monospaced()).foregroundStyle(.white)
            HStack(spacing: 10) {
                ForEach(fractions, id: \.self) { f in
                    VStack(spacing: 4) {
                        Text(String(format: "%.1f%%", f * 100))
                            .font(.caption2.monospaced()).foregroundStyle(.white)
                        tile(fraction: f, withImage: true)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.black)
        .accessibilityIdentifier("renderChromeRepro.root")
    }

    /// The plate — the whole film cell, as the strip frames it.
    private var plate: CGSize { CGSize(width: 110, height: 150) }
    /// The picture inside it, from the SAME layout call the Light Table uses.
    private var aperture: CGSize {
        LightTableControlBandLayout.pictureAperture(
            plateSize: plate, gutter: 8, rebate: 12, isCentrePlate: true, bandVisible: false)
    }

    /// A stand-in for the worker's latest rendered frame. WIDE relative to the aperture on purpose: a real clip
    /// is 16:9 or 4:3 landscape inside a tall portrait plate, which is exactly when `scaledToFill` has to
    /// overflow, and overflow is the suspect.
    private var liveFrame: CGImage {
        let w = 320, h = 180
        let cs = CGColorSpaceCreateDeviceRGB()
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                            space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(red: 0.15, green: 0.35, blue: 0.15, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.setFillColor(CGColor(red: 0.9, green: 0.5, blue: 0.1, alpha: 1))
        ctx.fill(CGRect(x: w / 4, y: h / 4, width: w / 2, height: h / 2))
        return ctx.makeImage()!
    }

    /// The real mounting shape: a plate-sized view carrying the chrome as an overlay.
    private func tile(fraction: Double, withImage: Bool) -> some View {
        // A stand-in for the live rendered frame: a bright band at the top and a dark one below, so a line that
        // fails on light ground and a line that fails on dark ground are told apart at a glance.
        LinearGradient(colors: [.white, .white, .brown, .black],
                       startPoint: .top, endPoint: .bottom)
            .frame(width: plate.width, height: plate.height)
            .overlay {
                ZStack {
                    if withImage {
                        Image(decorative: liveFrame, scale: 1, orientation: .up)
                            .resizable()
                            .scaledToFill()
                            .frame(width: aperture.width, height: aperture.height)   // THE FIX
                            .clipped()
                            .grayscale(1)   // still developing — see the tile's own note
                            .allowsHitTesting(false)
                    }
                    Color.black.opacity(0.22)
                    RenderProgressRing(fraction: fraction)
                        .padding(RenderProgressChrome.lineWidth / 2)
                    Text("Processing 29 / 191 frames")
                        .font(.caption2)
                        .foregroundStyle(Color.accentColor)
                        .shadow(color: .black.opacity(0.6), radius: 2, y: 1)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .frame(maxWidth: aperture.width * 0.9)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                        .padding(.top, RenderProgressChrome.captionTopInset)
                }
                .frame(width: aperture.width, height: aperture.height)
                .clipShape(RoundedRectangle(cornerRadius: RenderProgressChrome.cornerRadius,
                                            style: .continuous))
            }
    }
}
#endif

/// THE TRANSPORT REPRO (`-TransportRepro`). Both modes of `LoupeTransportControls` side by side, so the A59
/// claim — "they should be the same control, in fact" — can be LOOKED AT rather than asserted.
///
/// The two used to be separate structs that disagreed: the Live row carried a play button and put sound on the
/// right, the video row had no play button and put sound on the left. If a future change re-introduces a
/// difference between them, it shows up here as two rows that do not match.
#if DEBUG
struct TransportReproHarness: View {
    @StateObject private var videoController = EmbeddedRenderMovieController()
    @StateObject private var liveController = EmbeddedRenderMovieController()

    var body: some View {
        VStack(spacing: 24) {
            Text("TRANSPORT REPRO — the same control, two modes")
                .font(.caption2.monospaced()).foregroundStyle(.white)

            VStack(spacing: 6) {
                Text("video · playback seek").font(.caption2.monospaced()).foregroundStyle(.white.opacity(0.6))
                LoupeTransportControls(controller: videoController,
                                       soundState: .unknown,
                                       onToggleSound: {})
                    .padding(.horizontal, 22)
            }

            VStack(spacing: 6) {
                Text("live · key-frame pick").font(.caption2.monospaced()).foregroundStyle(.white.opacity(0.6))
                LoupeTransportControls(controller: liveController,
                                       soundState: .unknown,
                                       onToggleSound: {},
                                       keyPhoto: .init(currentTimeSeconds: nil,
                                                       isFullResShutter: true,
                                                       onScrubEnded: { _ in }))
                    .padding(.horizontal, 22)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(white: 0.12))
        .accessibilityIdentifier("transportRepro.root")
    }
}
#endif
