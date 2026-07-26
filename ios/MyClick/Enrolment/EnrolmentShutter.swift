// MyClick/Enrolment/EnrolmentShutter.swift
//
// The ALWAYS-AUDIBLE shutter cue for voice-led directed-capture enrolment. Each pose that banks plays a
// short camera-shutter click ALONGSIDE the existing success haptic, so the operator gets an unmistakable
// "that one's in" confirmation by ear — even when the phone is on silent.
//
// WHY IT IGNORES THE RINGER SWITCH: the cue plays through an `AVAudioPlayer` over an audio session whose
// category is `.playback` (claimed as an `.audibleCue` demand on `AppAudioSession` since AN4 Part 2, rather
// than set here directly). `.playback` is the OUTPUT-only category iOS treats as "media the user asked
// for", so it sounds regardless of the hardware mute/silent switch — exactly the camera-shutter posture.
// (`AudioServicesPlaySystemSound(1108)`, the system shutter, is SILENCED by the mute switch in most
// regions, which is the opposite of what enrolment wants; the founder asked for an always-audible snap.)
//
// WHY A SYNTHESISED CLICK, NOT A BUNDLED ASSET: the click is generated in memory as a tiny WAV (a short
// band-limited noise burst with a fast attack and exponential decay — a "snap"), so there is no binary
// audio file in git, nothing to licence, and the whole thing is auditable in source. It is ~30 ms, mono,
// 44.1 kHz, and rendered once then cached.
//
// COEXISTENCE WITH THE SPOKEN PROMPT: `EnrolmentVoice` raises its own `.playback` + `.duckOthers` +
// `.mixWithOthers` demand for the spoken pose prompts. Both writers now go through ONE owner
// (`AppAudioSession`), which takes the UNION of the demands in force, so the two coexist by construction
// rather than by both happening to set the same category: the shutter click mixes with (and briefly ducks)
// anything else, just like the voice. We never drop our demand here — `EnrolmentVoice.deactivate()` tears
// the sweep's session down, and the owner's weak references prune this one when the sweep is released.
//
// THREADING: always created and driven from the MAIN queue — the capture commit dispatches its haptic +
// this cue to main (`DispatchQueue.main.async`), matching `EnrolmentVoice`. We never touch the player or the
// shared audio session off main, so a plain (non-actor) class is correct and frees the non-MainActor model
// to hold it directly. `play()` is a no-op if construction failed.

import Foundation
import AVFoundation

/// Plays the always-audible shutter click on each banked pose. Hold one instance for the enrolment
/// session and call `play()` from the capture-commit main hop, next to the success haptic. Always used on
/// the main queue (see the threading note above).
final class EnrolmentShutter {

    /// The decoded, ready-to-fire player, built lazily from the synthesised WAV and reused for every snap
    /// (an `AVAudioPlayer` can be re-triggered by resetting `currentTime` and calling `play()` again).
    /// nil only if the one-time synth/decode failed, in which case `play()` is a quiet no-op (the haptic
    /// still fires — the audio cue is an enhancement, never load-bearing for the capture itself).
    private var player: AVAudioPlayer?

    /// Whether we have raised our audio-session demand at least once. The session is shared with
    /// `EnrolmentVoice` (both go through `AppAudioSession`); raising again is idempotent, but we skip the
    /// redundant call.
    private var sessionConfigured = false

    /// Whether we are running under the XCTest host. A RUNTIME gate (never a `#if`, so the device/app build
    /// is byte-identical — the branch is simply never taken outside a test run), matching
    /// `CameraSession.isHostedTest`. Under hosted tests we DON'T build the `AVAudioPlayer` or touch the shared
    /// `AVAudioSession`: a unit test can't sound the click anyway, and activating a real audio session across
    /// 100+ parallel tests is slow and pollutes shared AV state (it flaked the enrolment model suite). The
    /// pure WAV synthesis (`makeShutterWAV`) is still exercised directly by `RecentreGateTests`.
    static let isHostedTest: Bool = NSClassFromString("XCTestCase") != nil

    init() {
        // No AV under the test host: leave `player` nil so `play()` is a quiet no-op.
        guard !Self.isHostedTest else { return }
        // Synthesise + decode the click ONCE at construction so the first snap has zero render latency.
        if let data = Self.makeShutterWAV() {
            do {
                let p = try AVAudioPlayer(data: data, fileTypeHint: AVFileType.wav.rawValue)
                p.prepareToPlay()
                player = p
            } catch {
                // Loud, content-free log (no PII — this is a synthesised tone). The cue degrades to silent;
                // the haptic still marks the snap, so enrolment is unaffected.
                NSLog("EnrolmentShutter: player init failed: \(error.localizedDescription)")
            }
        }
    }

    /// Fire the shutter click. Claims the `.playback` session (idempotent) so the click sounds over the
    /// silent switch, then (re)plays from the start. A no-op if the player never built.
    func play() {
        guard let player else { return }
        configureSessionIfNeeded()
        // Re-trigger from the top: an already-playing player would otherwise ignore a second `play()`.
        player.currentTime = 0
        player.play()
    }

    /// Claim the ALWAYS-AUDIBLE playback posture for the click: category `.playback` ignores the ringer/mute
    /// switch; `.duckOthers` + `.mixWithOthers` keep any background audio (and the spoken prompt's own
    /// content) alive alongside the click. Lazy + idempotent. Failures are logged, never thrown — a session
    /// that won't activate just means the click may not duck cleanly, which is non-fatal.
    ///
    /// AN4 Part 2 — this no longer sets the category on `AVAudioSession.sharedInstance()` itself. It raises an
    /// `.audibleCue` DEMAND on `AppAudioSession`, the app-wide owner, so this writer and the camera's
    /// microphone posture can no longer silently overwrite each other. The posture is BYTE-FOR-BYTE the one
    /// this method used to set: `AppAudioSessionPlan`'s `audibleCue` row is `.playback` / `.default` /
    /// `[.duckOthers, .mixWithOthers]`. It is a row of its own rather than being folded into the spoken
    /// prompt's precisely because the MODE differed (`.default` here, `.spokenAudio` there) — a 30 ms snap is
    /// not continuous spoken content, and rounding it up would have been a silent behaviour change.
    ///
    /// THE DEMAND IS NEVER DROPPED HERE, which is the same lifetime this method always had: the click shares
    /// the enrolment sweep's session and `EnrolmentVoice.deactivate()` is what tears the sweep down. The owner
    /// holds only a WEAK reference, so when the model releases this object at the end of the sweep the demand
    /// is pruned on the next resolve — a shutter that outlives its sweep cannot pin the category.
    ///
    /// MAIN QUEUE ONLY, which is this class's standing contract (see the threading note at the top of the
    /// file); `AppAudioSession` is `@MainActor`, and `assumeIsolated` states that contract rather than
    /// assuming it.
    private func configureSessionIfNeeded() {
        guard !sessionConfigured else { return }
        MainActor.assumeIsolated {
            if AppAudioSession.shared.raise(.audibleCue, owner: self) {
                sessionConfigured = true
            } else {
                // Loud log lives in `AppAudioSession` (content-free — this is a synthesised tone and an
                // audio-route state error; no PII either side). `sessionConfigured` stays false so the next
                // snap re-attempts, and the click still plays on whatever route is current.
                NSLog("EnrolmentShutter: audio session activate failed")
            }
        }
    }

    // MARK: - Click synthesis

    /// Audio constants for the synthesised click. Mono, CD-rate, ~30 ms. A short, bright "snap": a noise
    /// burst shaped by a near-instant attack and a fast exponential decay, with a touch of high-pass feel
    /// from differentiating the noise so it reads as a mechanical shutter rather than a thud.
    private static let sampleRate = 44_100.0
    private static let durationSeconds = 0.030
    private static let decay = 90.0            // exponential decay rate; higher = snappier
    private static let amplitude = 0.9         // peak amplitude (0...1) before 16-bit scaling

    /// Build a tiny mono 16-bit PCM WAV holding the click, entirely in memory. Returns nil only on the
    /// (not expected) degenerate case of a non-positive frame count.
    static func makeShutterWAV() -> Data? {
        let frameCount = Int(sampleRate * durationSeconds)
        guard frameCount > 0 else { return nil }

        // Generate the click samples: differentiated white noise (brightens it) under an exponential
        // envelope with a 1 ms linear attack so it starts at zero (no opening pop). Deterministic PRNG so
        // the click is byte-identical every build (and the unit test can assert its shape).
        var rng = SplitMix64(seed: 0x5DEECE66D)
        var samples = [Double](repeating: 0, count: frameCount)
        var prevNoise = 0.0
        let attackFrames = max(1, Int(sampleRate * 0.001))
        for i in 0..<frameCount {
            let t = Double(i) / sampleRate
            let noise = rng.nextUnitBipolar()
            let bright = noise - prevNoise            // crude high-pass: emphasises the transient
            prevNoise = noise
            let envelope = exp(-decay * t)
            let attack = i < attackFrames ? Double(i) / Double(attackFrames) : 1.0
            samples[i] = bright * envelope * attack * amplitude
        }

        return encodeWAV(monoSamples: samples, sampleRate: Int(sampleRate))
    }

    /// Encode mono Double samples (-1...1) as a 16-bit PCM WAV `Data`. Minimal canonical WAV header +
    /// little-endian samples. Kept here (not a general util) because it serves only this click.
    private static func encodeWAV(monoSamples: [Double], sampleRate: Int) -> Data {
        let bitsPerSample = 16
        let channels = 1
        let byteRate = sampleRate * channels * bitsPerSample / 8
        let blockAlign = channels * bitsPerSample / 8
        let dataBytes = monoSamples.count * bitsPerSample / 8

        var d = Data()
        func appendString(_ s: String) { d.append(contentsOf: Array(s.utf8)) }
        func appendU32LE(_ v: UInt32) { d.append(contentsOf: [UInt8(v & 0xff), UInt8((v >> 8) & 0xff),
                                                                UInt8((v >> 16) & 0xff), UInt8((v >> 24) & 0xff)]) }
        func appendU16LE(_ v: UInt16) { d.append(contentsOf: [UInt8(v & 0xff), UInt8((v >> 8) & 0xff)]) }

        // RIFF header
        appendString("RIFF")
        appendU32LE(UInt32(36 + dataBytes))
        appendString("WAVE")
        // fmt chunk
        appendString("fmt ")
        appendU32LE(16)                      // PCM fmt chunk size
        appendU16LE(1)                       // audio format = PCM
        appendU16LE(UInt16(channels))
        appendU32LE(UInt32(sampleRate))
        appendU32LE(UInt32(byteRate))
        appendU16LE(UInt16(blockAlign))
        appendU16LE(UInt16(bitsPerSample))
        // data chunk
        appendString("data")
        appendU32LE(UInt32(dataBytes))
        for s in monoSamples {
            let clamped = max(-1.0, min(1.0, s))
            let v = Int16(clamped * Double(Int16.max))
            appendU16LE(UInt16(bitPattern: v))
        }
        return d
    }
}

/// A tiny deterministic PRNG so the synthesised click is byte-identical across builds (no `arc4random`
/// nondeterminism). SplitMix64 is a well-known minimal generator; we only need uniform noise, not
/// cryptographic quality.
private struct SplitMix64 {
    private var state: UInt64
    init(seed: UInt64) { state = seed }

    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }

    /// A bipolar sample in [-1, 1).
    mutating func nextUnitBipolar() -> Double {
        let u = Double(next() >> 11) / Double(1 << 53)   // [0,1)
        return u * 2.0 - 1.0
    }
}
