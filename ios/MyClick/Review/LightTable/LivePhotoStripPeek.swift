// MyClick/Review/LightTable/LivePhotoStripPeek.swift
//
// Light Table strip motion peek for Live Photo items (#669). Historically: when a Live
// negative scrolled into centre, briefly loop the OBSCURED render movie (muted).
// X37 — idle auto-peek / auto-loop is OFF (`LivePhotoApertureChrome.autoPeekEnabled`);
// long-press (X5 / PHLivePhotoView) is the intentional play affordance. This surface
// remains for chrome-free AVPlayerLayer tests and a possible future re-enable.
//
// IMPORTANT: do NOT use SwiftUI `VideoPlayer` / AVPlayerViewController here. That
// control injects transport chrome (big play button) and layout that escapes the
// plate aperture and garbles the STREAMS band + film-strip compositing (ORTU
// build 1542 / Carl device feedback). Peek is a chrome-free AVPlayerLayer only,
// clipped to the same aperture as StripPicture.

import AVFoundation
import SwiftUI
import UIKit

/// Muted looping peek of an obscured Live Photo movie over the strip plate.
/// Owns a temp decrypt of the render movie for the active peek; shreds it on stop.
struct LivePhotoStripPeek: View {
    let frameID: UUID
    let poster: CGImage
    let session: LightTableSession
    /// True while this plate is the centred negative — starts/stops playback.
    let isActive: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var player: AVPlayer?
    @State private var tempURL: URL?
    @State private var loopObserver: NSObjectProtocol?

    var body: some View {
        GeometryReader { geo in
            let picture = geo.size
            let imageSize = CGSize(width: poster.width, height: poster.height)
            // Same fit-or-fill as StripPicture so Live peeks don't spill into neighbours.
            let fit = StripFaceProjection.usesFit(imageSize: imageSize, picture: picture)
            ZStack {
                Group {
                    if fit {
                        Image(decorative: poster, scale: 1, orientation: .up)
                            .resizable()
                            .scaledToFit()
                    } else {
                        Image(decorative: poster, scale: 1, orientation: .up)
                            .resizable()
                            .scaledToFill()
                    }
                }
                .frame(width: picture.width, height: picture.height)
                .clipped()

                if !reduceMotion, isActive, let player {
                    StripPeekPlayerLayer(player: player, videoGravity: fit ? .resizeAspect : .resizeAspectFill)
                        .frame(width: picture.width, height: picture.height)
                        .clipped()
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                        .opacity(0.92)
                }
            }
            .frame(width: picture.width, height: picture.height)
            .clipped()
        }
        .clipped()
        .onChange(of: isActive) { _, active in
            if active { startIfNeeded() } else { stop() }
        }
        .onChange(of: frameID) { _, _ in
            stop()
            if isActive { startIfNeeded() }
        }
        .onAppear {
            if isActive { startIfNeeded() }
        }
        .onDisappear { stop() }
    }

    private func startIfNeeded() {
        guard LivePhotoApertureChrome.autoPeekEnabled else { return }
        guard !reduceMotion, isActive else { return }
        if player != nil { return }
        let url: URL
        do {
            url = try session.renderMovieTempFileURL(for: frameID)
        } catch {
            return   // poster-only fallback — fail quiet for strip chrome
        }
        tempURL = url
        let item = AVPlayerItem(url: url)
        let p = AVPlayer(playerItem: item)
        p.isMuted = true
        // Hide any residual system transport UI; layer peek has no chrome of its own.
        p.allowsExternalPlayback = false
        player = p
        loopObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak p] _ in
            p?.seek(to: .zero)
            p?.play()
        }
        p.play()
    }

    private func stop() {
        player?.pause()
        player = nil
        if let loopObserver {
            NotificationCenter.default.removeObserver(loopObserver)
            self.loopObserver = nil
        }
        if let tempURL {
            try? FileManager.default.removeItem(at: tempURL)
            self.tempURL = nil
        }
    }
}

/// Chrome-free video surface for the strip peek — AVPlayerLayer only, no AVKit controls.
/// Contained by the caller's frame + clip; never proposes layout outside the aperture.
struct StripPeekPlayerLayer: UIViewRepresentable {
    let player: AVPlayer
    var videoGravity: AVLayerVideoGravity = .resizeAspectFill

    func makeUIView(context: Context) -> StripPeekPlayerUIView {
        let view = StripPeekPlayerUIView()
        view.playerLayer.player = player
        view.playerLayer.videoGravity = videoGravity
        view.isUserInteractionEnabled = false
        view.clipsToBounds = true
        view.backgroundColor = .clear
        return view
    }

    func updateUIView(_ uiView: StripPeekPlayerUIView, context: Context) {
        if uiView.playerLayer.player !== player {
            uiView.playerLayer.player = player
        }
        uiView.playerLayer.videoGravity = videoGravity
        uiView.clipsToBounds = true
    }

    static func dismantleUIView(_ uiView: StripPeekPlayerUIView, coordinator: ()) {
        uiView.playerLayer.player = nil
    }
}

final class StripPeekPlayerUIView: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }

    var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }

    override func layoutSubviews() {
        super.layoutSubviews()
        // Keep the layer bounds identical to the view — no intrinsic size inflation.
        playerLayer.frame = bounds
    }
}
