// MyClick/Review/LightTable/TrackMarkerSmoothing.swift
//
// A92 — the DISPLAY-SIDE smoothing between the sealed Pass-1 timeline and the two Light Table marker
// surfaces. Device build 2410, Carl: the markers now sit on the faces (A39 fixed the timebase) but are
// "still very jittery".
//
// THERE IS NO FILTER IN THIS FILE, AND THAT IS THE POINT. The smoothing is `RectOneEuro` from
// Viewfinder/FaceStabilizer.swift — the One Euro filter this app already ships to calm the LIVE
// viewfinder's recognised-face boxes, at the tunables Carl already tuned on device. This file is only
// the part that was genuinely missing: per-TRACK carry keyed to the replay playhead, and the reset
// events a live camera feed never has (a seek, a loop, a re-render, a teardown).
//
// NOTHING HERE TOUCHES THE SEALED RECORD. Every verdict, every blur box baked into the render, and every
// hit-test id still reads the timeline's own observation rects, unsmoothed. This is applied to the DRAWN
// rect and nowhere else — recomputed from scratch each tick, never written back to `editFaces`, never
// persisted, and no new field enters `VideoTrackObservation`. Smoothing a box the obscuring pipeline
// consumes would move a blur off a face; smoothing the box that DESCRIBES it cannot.

import CoreGraphics
import Foundation

/// The replay-side rules around the shared One Euro filter: which tunables, and when a track's filter
/// must be thrown away rather than resumed.
///
/// WHY ONE EURO AND NOT PLAIN EXPONENTIAL SMOOTHING — measured, not assumed. Replaying the real device
/// dump (10 clips, 39 tracks, 1969 sealed observations, including the crossing clip and the walk toward
/// camera) through both families and reading them AT EQUAL SHIMMER REDUCTION, One Euro costs about
/// two-thirds of the exponential filter's lag at every operating point:
///
///     shimmer cut    exponential lag / worst    One Euro lag / worst
///     30%            0.096w / 0.238w            0.075w / 0.182w
///     35%            0.077w / 0.200w            0.055w / 0.156w
///     45%            0.047w / 0.149w            0.029w / 0.122w     (w = one face width)
///
/// The reason is structural rather than incidental: a fixed-alpha filter picks ONE trade for the whole
/// clip, so the alpha that kills the shimmer of a person standing still is the alpha that drags the
/// marker behind a person walking. One Euro reads the subject's own speed and loosens with it.
///
/// A HYSTERESIS DEADBAND WAS ALSO TRIED AND LOST OUTRIGHT — recorded so it is not re-proposed. At bands
/// from 0.02 to 0.20 face widths it removed essentially NO shimmer (97-100% of the raw figure survived)
/// while adding lag. It does not fail by being too weak; it fails by CHANGING THE SHAPE of the error.
/// Holding the box and then snapping it turns continuous shimmer into discrete pops, and a pop carries
/// the same frame-to-frame reversal the shimmer did, concentrated into fewer frames.
enum TrackMarkerSmoothing {

    /// The replay tunables: the viewfinder's set, with the AT-REST FLOOR on a Feel dial of its own.
    ///
    /// THE COUPLING TO THE VIEWFINDER WAS TRIED FIRST AND JUDGED ON DEVICE. The first ship ran both
    /// surfaces at the identical `OneEuroParams.default`, reasoning that one visual object deserves one
    /// behaviour and one dial. Carl failed it on build 2584 (A-T95/A-T96): the tracking half passed
    /// ("follows the face better") and the at-rest half did not — a basically-still face still jittered,
    /// on the strip and the loupe EQUALLY, which is what discriminated the cause to this floor rather
    /// than plate-scale rounding. The viewfinder's floor is tuned for glass where handheld motion masks
    /// the residual; a replayed clip on a calm screen has no such mask. So the divergence the original
    /// comment reserved ("this constant becomes a Light-Table-specific set") is now exercised: the FLOOR
    /// is Light-Table-specific, live on Settings > Developer > Feel, and the viewfinder's own set is
    /// untouched.
    ///
    /// Both dials diverge now, each on its own evidence. The FLOOR went first (A-T95/96: at rest the
    /// adaptive cutoff sits at the floor, so at-rest shimmer is governed by `minCutoff` alone). BETA
    /// followed once the instrument measured why the floor dial was inert on glass — see the note on
    /// `params` below: replay shimmer moves at motion speed, so a speed channel amplifies exactly what
    /// it was meant to forgive.
    ///
    /// The measured numbers that stand behind the shared half, against the device dump: the viewfinder
    /// point cuts centre shimmer by 67% (65-75% per clip) and the box's WIDTH breathing by 79%, for 0.062
    /// face widths of mean trailing during genuine motion and 0.172 at the 95th percentile. THE OUTLINE IS
    /// SMOOTHED HARDER THAN THE POSITION and that falls out of the filter rather than being asked for:
    /// `RectOneEuro` runs an independent adaptive cutoff per component, and a width changes far more
    /// slowly than a position, so the width channel rides its floor while the x channel opens up.
    /// BETA IS ZERO FOR REPLAY, AND THAT IS A DEVICE-MEASURED VERDICT, NOT A PREFERENCE. The marker
    /// instrument (build 2417, marker-diag.txt) caught the sealed boxes of a basically-still face stepping
    /// 27-50px PER SAMPLE in movie space — ~1,000px/s of shimmer velocity. The speed channel reads that as
    /// genuine motion and opens the cutoff to floor + 0.02x|edx| ≈ 20-30Hz, against which the Feel dial's
    /// whole 0.05-0.5 range is a rounding error: Carl slid it end to end on glass and the drawn box did not
    /// change ("truly identical"), while the same file proved the dial's value WAS in force at draw time and
    /// the filter WAS running (delta ~10px). A speed channel cannot help a signal whose noise moves at motion
    /// speed. With it off, the filter is a pure low-pass: the floor governs everything, the dial becomes fully
    /// effective end to end, and the unit question (movie pixels vs anything else) evaporates — a pure
    /// low-pass is unit-independent. The cost is honest and dialled by Carl himself: a lower floor trails
    /// genuine motion more; the scrub and loop resets already pin the marker wherever the playhead jumps.
    static var params: OneEuroParams {
        var p = OneEuroParams.default
        p.minCutoff = CGFloat(MarkerSmoothingTuning.shared.floor)
        p.beta = 0
        return p
    }

    /// How long a track may be ABSENT before its filter is re-seeded rather than resumed, in seconds.
    ///
    /// MEASURED FROM THE DUMP, FROM BOTH SIDES. Of 1930 consecutive in-track steps only 14 skip a frame at
    /// all, and every ordinary detector dropout is 2 to 4 frames — at most 0.13 s. The one genuine
    /// re-acquisition in the data is a 40-frame gap, 1.33 s. This sits about three times above the largest
    /// ordinary dropout and three times below the re-acquisition, so a blink in the detector keeps its
    /// smoothing and a person who left the frame and came back starts clean.
    static let reseedAfterAbsence: Double = 0.4

    /// The seed step's nominal timestep. Never affects an output — see `advance`.
    static let nominalFrameInterval: CGFloat = 1.0 / 30.0

    /// One track's carry: the filter, the box it last emitted, and the playhead it emitted it at.
    ///
    /// THE LAST BOX IS STORED, NOT DERIVED, and that is what makes a repeated timestamp free (see
    /// `advance`). `RectOneEuro` has no notion of "what did you last return" — it is a pure stepper — so
    /// the carrier holds it.
    struct TrackState {
        var filter: RectOneEuro
        var box: CGRect
        var seconds: Double
    }

    /// Advance one track's filter to `seconds` against its raw observed box.
    ///
    /// THREE ARMS, EVERY ONE A REQUIREMENT RATHER THAN A GUARD:
    ///
    ///   NO STATE — the track is new, or was just re-seeded. A fresh `RectOneEuro` passes its first sample
    ///     through verbatim, so the marker snaps onto the face rather than easing in from somewhere. That
    ///     behaviour belongs to the shared filter and is relied on here.
    ///
    ///   dt <= 0 — the same timestamp, fed twice. SwiftUI re-evaluates a body freely and both surfaces
    ///     resolve their face set inside one, so a tick genuinely does arrive more than once; stepping
    ///     again would smooth harder than measured and make the drawn position depend on how many times
    ///     the view happened to redraw. Returning the held box makes the whole thing IDEMPOTENT in the
    ///     timestamp, which is the property the surfaces actually need. A time that goes BACKWARDS lands
    ///     here too, correctly: a backwards jump is a seek, the seek resets at source, and holding until
    ///     that reset arrives beats integrating a negative timestep.
    ///
    ///   dt > reseedAfterAbsence — the track was gone long enough to have moved anywhere. Re-seed.
    static func advance(state: TrackState?, to raw: CGRect, seconds: Double) -> TrackState {
        func seeded() -> TrackState {
            var filter = RectOneEuro()
            // A fresh `ScalarOneEuro` primes and returns its first sample verbatim, so `primed` IS `raw`
            // and this `dt` is provably unused. It is the nominal frame interval rather than zero so the
            // call still reads honestly if that priming behaviour ever changes.
            let primed = filter.filtered(raw, dt: nominalFrameInterval, params: params)
            return TrackState(filter: filter, box: primed, seconds: seconds)
        }
        guard let state else { return seeded() }
        let dt = seconds - state.seconds
        guard dt > 0 else { return state }
        guard dt <= reseedAfterAbsence else { return seeded() }
        var filter = state.filter
        let box = filter.filtered(raw, dt: CGFloat(dt), params: params)
        return TrackState(filter: filter, box: box, seconds: seconds)
    }
}

/// A92 — the Light Table markers' AT-REST FLOOR, live-tunable on Settings > Developer > Feel.
///
/// THE SHAPE MIRRORS `GlazeTuning` EXACTLY (the AF80 idiom): the default lives here ONCE, `AppSettings`
/// persists an override under a `feel.*` key and writes through on every slider move, and the consumer
/// (`TrackMarkerSmoothing.params`) reads the shared instance at each tick so the slider applies live —
/// no rebuild, no re-open, the jitter visibly dies (or swims) under Carl's thumb while a clip plays.
/// An install where Feel was never opened reads the seeded default and behaves bit-identically.
///
/// LOWER IS CALMER. At rest the One Euro cutoff sits at this floor, so the residual shimmer on a still
/// face is governed by this one number; too low and a slowly drifting face starts to swim behind its
/// marker. That trade is a FEEL call, which is why it is a dial rather than a constant: the first shipped
/// value (the viewfinder's 0.4) was measured best on the dump and still failed Carl's eye on glass
/// (A-T95/96, build 2584).
final class MarkerSmoothingTuning: ObservableObject {
    static let shared = MarkerSmoothingTuning()

    /// THE SHIPPED VALUE — CARL'S, PICKED ON GLASS: 1.25, dialled live on the 12 mini, build 2418,
    /// 2026-08-14 ("1.25 feels optimal for now"), with the speed channel off so the floor governs
    /// everything. It began life derived from the viewfinder's 0.4; that number was measured best on the
    /// dump and still failed A-T95/96 at rest, which is the whole reason this is a dial. The dial stays —
    /// this default is where a fresh install starts, and "for now" is recorded as said.
    static let defaultFloor: Double = 1.25

    /// The live floor `TrackMarkerSmoothing.params` reads. Seeded by `AppSettings` at launch.
    @Published var floor: Double = MarkerSmoothingTuning.defaultFloor
}

/// The live filter state for ONE marker surface, keyed by TRACK id.
///
/// KEYED BY TRACK ID, WHICH IS THE ONLY KEY THAT WORKS HERE. A track id is stable across the frames it is
/// observed on and unique within a clip, so two people crossing keep separate filters and neither
/// inherits the other's momentum. Note this is a genuine simplification over the live viewfinder, which
/// has no ids at all and has to re-derive the correspondence every frame in
/// `FaceStabilizer.bestMatchIndex` (name first, nearest centre as tie-break). Replay does not need that
/// machinery: Pass 1 already decided who is who and sealed it.
///
/// ONE INSTANCE PER SURFACE, OWNED BY `EmbeddedRenderMovieController`. The film strip and the loupe run
/// separate controllers over separate players with separate playheads, so they must not share filter
/// state; hanging it off the controller gives each exactly one, and hands the reset events to the object
/// that already knows them (load, seek, loop restart, teardown).
///
/// A CLASS, NOT A STRUCT, AND MUTATED FROM A VIEW BODY. Both surfaces resolve their face set inside a
/// SwiftUI body, so the carry has to survive body evaluation without being view state. It publishes
/// nothing — a `@Published` here would re-enter the update it is being read from. The redraw it needs
/// already happens: the controller publishes `currentSeconds` from its 30 Hz time observer, which is what
/// re-evaluates the body in the first place.
@MainActor
final class TrackMarkerSmoother {

    private var states: [UUID: TrackMarkerSmoothing.TrackState] = [:]

    init() {}

    #if MYCLICK_DEVELOPER
    // A92 INSTRUMENT — the dial moved on device and the drawn box did not, while the sim proves the filter
    // responds and every draw site routes through here. Four code-reading theories died (unit-dependent beta,
    // per-tick seek resets, slider echo, track fragmentation — the clip is tracks=1, whole), so the device
    // answers directly: what floor is IN FORCE at draw time, how often a filter re-seeds, and how far the
    // output actually sits from the input. One MKS line plus one MKSW line every ~2 seconds while markers
    // draw, to `Library/Application Support/marker-diag.txt` — same retrieval recipe as
    // `videorender-diag.txt`.
    //
    //   <ts> MKS[floor=<f> calls=<n> faces=<n> seeds=<n> reseeds=<n> held=<n> rawStep=<px> delta=<px>]
    //   MKSW[inst=<4hex> shown=<k>/<tracks> <id4> w=<mean>(<min>-<max>) step=<mean> r=<ratio> n=<n>; ...]
    //
    //   floor    the minCutoff `params` returned at flush — a stuck dial prints here
    //   seeds    fresh filters (first sample passes RAW) — ≈calls would be a reset storm
    //   held     the idempotent dt<=0 arm (same-timestamp re-evals)
    //   rawStep  mean |raw midX step| between consecutive samples — the input shimmer itself
    //   delta    mean |smoothed - raw| midX — 0 at a low floor means the filter's output IS the input
    //
    // The MKSW section (G6) is the same shimmer, PER TRACK, against that track's own box width:
    //
    //   inst     4 hex chars from `ObjectIdentifier(self)` — tells the strip's smoother from the loupe's
    //            in a shared file
    //   shown    k of the tracks seen this window; at most 6 print, by n descending, so any omission
    //            is explicit
    //   id4      first 4 chars of the track's UUID
    //   w        mean raw `face.rect` width, min-max in parens — min-max exposes windows where the
    //            subject moved in depth
    //   step     that track's mean |raw midX step|, from the SAME `face.rect` as w; the per-track
    //            steps sum exactly to the aggregate rawStep
    //   r        step mean / width mean — the shimmer in face widths, the answer variable
    //   n        that track's step sample count
    //
    // Gated MYCLICK_DEVELOPER (present in ReleaseDev), display-inert, touches nothing sealed.
    private var diagCalls = 0, diagFaces = 0, diagSeeds = 0, diagReseeds = 0, diagHeld = 0
    private var diagRawStepSum: CGFloat = 0; private var diagRawStepN = 0
    private var diagDeltaSum: CGFloat = 0; private var diagDeltaN = 0
    private var diagRawPrev: [UUID: CGFloat] = [:]
    // G6 — per-track accumulation for the MKSW section. A stat exists only for tracks sampled this
    // flush window; width accumulates on EVERY sample, step only where the aggregate takes one.
    private struct DiagTrackStat {
        var wSum: CGFloat = 0, wMin: CGFloat = .infinity, wMax: CGFloat = 0
        var wN = 0
        var stepSum: CGFloat = 0
        var stepN = 0
    }
    private var diagTrackStats: [UUID: DiagTrackStat] = [:]
    private var diagLastFlush = Date()

    private static let diagStamp: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(secondsFromGMT: 0)
        f.dateFormat = "yyyy-MM-dd'T'HH:mm:ss'Z'"
        return f
    }()

    private func diagFlushIfDue() {
        guard Date().timeIntervalSince(diagLastFlush) >= 2, diagCalls > 0 else { return }
        let rawStep = diagRawStepN > 0 ? diagRawStepSum / CGFloat(diagRawStepN) : 0
        let delta = diagDeltaN > 0 ? diagDeltaSum / CGFloat(diagDeltaN) : 0
        let line = String(format: "%@ MKS[floor=%.3f calls=%d faces=%d seeds=%d reseeds=%d held=%d rawStep=%.2fpx delta=%.2fpx]\n",
                          Self.diagStamp.string(from: Date()),
                          Double(TrackMarkerSmoothing.params.minCutoff),
                          diagCalls, diagFaces, diagSeeds, diagReseeds, diagHeld,
                          Double(rawStep), Double(delta))
        // G6 — the per-track MKSW section, appended AFTER the MKS line, whose bytes stay identical.
        // `inst` distinguishes the strip's smoother instance from the loupe's in the shared file; both
        // write here, and without it two interleaved MKSW lines would read as one incoherent surface.
        let inst = String(format: "%04x", UInt(bitPattern: ObjectIdentifier(self).hashValue) & 0xFFFF)
        let ranked = diagTrackStats.sorted { a, b in
            a.value.stepN != b.value.stepN ? a.value.stepN > b.value.stepN
                                           : a.key.uuidString < b.key.uuidString
        }
        let entries = ranked.prefix(6).map { entry -> String in
            let s = entry.value
            let wMean = s.wN > 0 ? s.wSum / CGFloat(s.wN) : 0
            let stepMean = s.stepN > 0 ? s.stepSum / CGFloat(s.stepN) : 0
            let ratio = wMean > 0 ? stepMean / wMean : 0
            return String(format: "%@ w=%.1f(%.1f-%.1f) step=%.2f r=%.3f n=%d",
                          String(entry.key.uuidString.prefix(4)),
                          Double(wMean), Double(s.wMin), Double(s.wMax),
                          Double(stepMean), Double(ratio), s.stepN)
        }
        let trackLine = String(format: "MKSW[inst=%@ shown=%d/%d%@%@]\n",
                               inst, entries.count, ranked.count,
                               entries.isEmpty ? "" : " ",
                               entries.joined(separator: "; "))
        let payload = line + trackLine
        if let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let url = dir.appendingPathComponent("marker-diag.txt")
            if let handle = try? FileHandle(forWritingTo: url) {
                defer { try? handle.close() }
                _ = try? handle.seekToEnd()
                if let data = payload.data(using: .utf8) { try? handle.write(contentsOf: data) }
            } else {
                try? payload.data(using: .utf8)?.write(to: url)
            }
        }
        diagCalls = 0; diagFaces = 0; diagSeeds = 0; diagReseeds = 0; diagHeld = 0
        diagRawStepSum = 0; diagRawStepN = 0; diagDeltaSum = 0; diagDeltaN = 0
        diagTrackStats.removeAll()
        diagLastFlush = Date()
    }
    #endif

    /// Drop every track's filter. Called for the four events that make a resumed filter a LIE about where
    /// the subject is — see `EmbeddedRenderMovieController` for each call site and why it is one.
    func reset() {
        states.removeAll()
        #if MYCLICK_DEVELOPER
        // G6 — the instrument's raw-step baseline resets with the filters. reset() fires on load, seek,
        // loop restart and teardown; the first sample after any of them sits wherever the new playhead
        // landed, so differencing it against the pre-reset raw would inject one huge spurious step per
        // track — a wrap spike is a measurement artefact, not shimmer. Clearing here slightly lowers
        // aggregate rawStep versus the build-2417 baseline (27-50px) by dropping wrap spikes —
        // accepted 2026-08-15. The deliberate NON-clear across ordinary flushes in `diagFlushIfDue()`
        // stands: a flush is not a discontinuity, so the cross-flush step is real data.
        diagRawPrev.removeAll()
        diagTrackStats.removeAll()
        #endif
    }

    /// Whether any track is currently carrying filter state. Test seam: it is how a reset is observed
    /// without reaching into private storage, and nothing in the app reads it.
    var isSeeded: Bool { !states.isEmpty }

    /// Smooth this tick's track boxes.
    ///
    /// - Parameters:
    ///   - faces: the raw track-backed records for the frame on screen, in the MOVIE's upright extent.
    ///   - seconds: the surface playhead the frame was resolved from. NOT the frame index — a frame index
    ///     cannot express the interval between two ticks on a clip that is not 30 fps, and the filter's
    ///     whole adaptation is per second.
    /// - Returns: the same records, in the same order, carrying smoothed rects.
    ///
    /// SMOOTHED IN MOVIE SPACE, BEFORE EITHER SURFACE SCALES INTO ITS OWN PIXELS. Both callers apply their
    /// own poster scale to the result. That ordering is what lets ONE set of tunables serve both: the
    /// loupe's poster and the strip's plate are different extents, and filtering after the scale would
    /// make the tuning a property of whichever surface it was measured on.
    ///
    /// FACES WITHOUT A TRACK ID PASS THROUGH UNTOUCHED. Every record from `faces(onFrame:)` carries one,
    /// so this is not a live branch today; it stays because the alternative — inventing a key — would
    /// silently merge two unkeyed faces into one filter.
    func smoothed(_ faces: [FaceRecord], seconds: Double) -> [FaceRecord] {
        guard seconds.isFinite else { return faces }
        let out = faces.map { face -> FaceRecord in
            guard let id = face.id else { return face }
            #if MYCLICK_DEVELOPER
            if let prior = states[id] {
                let dt = seconds - prior.seconds
                if dt <= 0 { diagHeld += 1 }
                else if dt > TrackMarkerSmoothing.reseedAfterAbsence { diagReseeds += 1 }
            } else {
                diagSeeds += 1
            }
            // G6 — width on EVERY sample; per-track step only where the aggregate takes one, so the
            // per-track steps sum exactly to rawStep. Width and step read the SAME `face.rect`.
            var stat = diagTrackStats[id] ?? DiagTrackStat()
            stat.wSum += face.rect.width
            stat.wMin = min(stat.wMin, face.rect.width)
            stat.wMax = max(stat.wMax, face.rect.width)
            stat.wN += 1
            if let previousRaw = diagRawPrev[id] {
                let step = abs(face.rect.midX - previousRaw)
                diagRawStepSum += step; diagRawStepN += 1
                stat.stepSum += step; stat.stepN += 1
            }
            diagTrackStats[id] = stat
            diagRawPrev[id] = face.rect.midX
            #endif
            let next = TrackMarkerSmoothing.advance(state: states[id], to: face.rect, seconds: seconds)
            states[id] = next
            #if MYCLICK_DEVELOPER
            diagDeltaSum += abs(next.box.midX - face.rect.midX); diagDeltaN += 1; diagFaces += 1
            #endif
            var smoothed = face
            smoothed.rect = next.box
            return smoothed
        }
        #if MYCLICK_DEVELOPER
        diagCalls += 1
        diagFlushIfDue()
        #endif
        // Forget tracks that are no longer on screen. Not housekeeping for its own sake: a track absent
        // longer than `reseedAfterAbsence` is re-seeded when it returns anyway, so dropping it here is
        // exactly equivalent in behaviour and bounds the map to the tracks actually being drawn.
        //
        // NO "SEEN THIS TICK" SET IS NEEDED, and leaving one out is not an oversight. Every track just
        // advanced above carries `seconds` (or, on the idempotent repeat-timestamp arm, a value no older
        // than it), so its age is zero or negative and this predicate keeps it. Only tracks that were
        // absent can age out at all.
        states = states.filter { _, state in
            seconds - state.seconds <= TrackMarkerSmoothing.reseedAfterAbsence
        }
        return out
    }
}
