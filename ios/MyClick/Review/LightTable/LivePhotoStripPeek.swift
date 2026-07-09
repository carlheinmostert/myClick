// MyClick/Review/LightTable/LivePhotoStripPeek.swift
//
// Light Table strip motion peek for Live Photo items (#669). When a Live negative
// scrolls into centre, briefly loop the OBSCURED render movie (muted) so the strip
// shows movement — never the sealed original. Falls back to the poster when the
// movie is unavailable. Reduce Motion → static poster only.

import AVFoundation
import AVKit
import SwiftUI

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
        ZStack {
            Image(decorative: poster, scale: 1, orientation: .up)
                .resizable()
                .scaledToFill()
            if !reduceMotion, isActive, let player {
                VideoPlayer(player: player)
                    .disabled(true)
                    .allowsHitTesting(false)
                    .scaledToFill()
                    .opacity(0.92)
            }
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
