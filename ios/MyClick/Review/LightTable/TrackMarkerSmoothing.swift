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

    /// The SAME tunables the live viewfinder overlay runs at, deliberately rather than incidentally.
    ///
    /// A marker over a face at roughly 30 Hz is one visual object, and a person who has watched the
    /// viewfinder outline settle should not meet a differently-behaved outline on the Light Table. Tying
    /// them means there is ONE thing to tune if Carl wants it calmer or livelier, and that a device
    /// verdict on either surface is a verdict on both. It is a real coupling and it is stated here so it
    /// is a decision rather than an accident: should the two ever need to diverge, `RectOneEuro.filtered`
    /// already takes its params per call and this constant becomes a Light-Table-specific set.
    ///
    /// It is also, independently, the best point measured on the Light Table's own data. Against the
    /// device dump the shipped default cuts centre shimmer by 67% (65-75% per clip) and the box's WIDTH
    /// breathing by 79%, for 0.062 face widths of mean trailing during genuine motion and 0.172 at the
    /// 95th percentile. Scanning minCutoff over 0.2 to 2.0 and beta over 0.005 to 0.08 found nothing that
    /// improves both axes; every neighbour trades one for the other.
    ///
    /// THE OUTLINE IS SMOOTHED HARDER THAN THE POSITION, and that falls out of the filter rather than being
    /// asked for. `RectOneEuro` runs an independent adaptive cutoff per component, and a face's WIDTH
    /// changes far more slowly than its position does — a subject walking sideways is not growing — so the
    /// width channel's cutoff stays near its floor while the x channel's opens up. That is why the two cuts
    /// differ (79% against 67%) and it is the right asymmetry: a breathing outline reads as jitter even
    /// when the marker's centre is dead still, and unlike position there is nothing to lag behind.
    static let params = OneEuroParams.default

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

    /// Drop every track's filter. Called for the four events that make a resumed filter a LIE about where
    /// the subject is — see `EmbeddedRenderMovieController` for each call site and why it is one.
    func reset() {
        states.removeAll()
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
            let next = TrackMarkerSmoothing.advance(state: states[id], to: face.rect, seconds: seconds)
            states[id] = next
            var smoothed = face
            smoothed.rect = next.box
            return smoothed
        }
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
