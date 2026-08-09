import CoreGraphics
import Foundation

/// **WHAT A SWEEP CADENCE WOULD HAVE COST, MEASURED ON FOOTAGE THAT ALREADY EXISTS.**
///
/// Pass 1 today runs the still path's full recall ensemble on EVERY frame — a 5x5 tiled detector plus the
/// whole image, times four rotations — which is what makes a video render cost seconds per frame. The
/// proposed fix is to run that ensemble only every Nth frame ("a sweep") and carry people between sweeps on
/// a cheap tracker. The objection to it is the right one: that moves the fail-open from "gaps on people we
/// found" to "people we never found at all", because a child who is consistently small and turned away might
/// never be picked up on a sweep frame and so might never start a track.
///
/// **EVERY CLIP ALREADY RENDERED CONTAINS THE ANSWER.** A sealed `VideoTrackTimeline` records, per track,
/// every frame index the ensemble observed it on and the box it had there. So for any cadence N, a pure
/// offline replay can say — with no re-render, no camera and no model — which tracks would still have been
/// picked up, how many frames later, and, for the ones that would NOT have been, how wide their face was in
/// pixels. That last number is the whole point: it is the question "how small is too small" answered in
/// Carl's own footage, in the unit he asked about.
///
/// **THIS IS A FLOOR, NOT AN ESTIMATE, AND DELIBERATELY SO.** The replay assumes the cheap between-sweep
/// detector contributes NOTHING — no track is ever started by it, only ever by a full-ensemble sweep. A real
/// implementation would have a cheap detector that finds at least some faces between sweeps, so any track
/// this reports as FOUND would have been found regardless, and it would have been found no LATER than the
/// `framesLate` reported here. The losses it reports are therefore an upper bound on losses and the lateness
/// an upper bound on lateness. Reading the output the other way round — treating it as a prediction — is the
/// one way to misuse it.
///
/// **IT MEASURES DETECTION COVERAGE, NOT TRACK CONTINUITY.** The question it answers is "would this person
/// have been picked up at all", which is exactly the objection above. It does NOT model how association
/// would have re-knitted the sparser detections into tracks: under a real cadence, one person might come out
/// as two tracks, or two people as one. Nothing here should be read as a claim about that.
///
/// **IT CHANGES NOTHING THAT RENDERS.** No function here is called from the obscure path, the recognition
/// path, or Pass 2. It reads a sealed timeline and returns numbers.
enum VideoSweepCadenceReplay {

    /// What a single cadence would have done to a single track.
    struct TrackOutcome: Equatable, Sendable {
        let trackID: UUID
        /// Lowest frame index the full-every-frame ensemble observed this track on.
        let firstObservedFrame: Int
        /// Highest frame index it was observed on.
        let lastObservedFrame: Int
        /// How many frames the ensemble actually saw it on (NOT the length of its span).
        let observationCount: Int
        /// Face width in NATIVE MOVIE PIXELS at the track's first observation. Native, not display —
        /// observation rects are stored pre-`preferredTransform` (see `VideoTrackTimeline.blurBoxes`), so on a
        /// portrait clip this is the width of the face in the sideways frame. Face SIZE is unaffected by that
        /// rotation, which is what this number is for.
        let firstObservedWidth: Double
        /// Face height in native movie pixels at the track's first observation.
        let firstObservedHeight: Double
        /// The widest this face ever got across the whole track. "Consistently small" is the actual worry, and
        /// one frame's width cannot distinguish a face that was small once from a face that was never big.
        let widestObservedWidth: Double
        /// Frames between the track's first observation and the first SWEEP frame it was observed on.
        /// `nil` means the track has no observation on any sweep frame at all — it would have been LOST.
        let framesLate: Int?
        /// True when this track is a fail-closed WHOLE-FRAME track rather than a face — the synthetic track
        /// `VideoTrackAnalyser.ingest` mints when the detector returns nil for a frame and the entire picture
        /// is obscured. Its box is the frame, so counting it in a face-width distribution would report a
        /// "1920px face" that never existed. Reported separately, excluded from the face-width stats.
        ///
        /// HEURISTIC, AND NOT A CHEAP ONE ON PURPOSE. The synthetic track has no marker of its own on disk, so
        /// it is recognised by the conjunction of everything that is true of it and of essentially nothing
        /// else: exactly one observation, a box at the origin, the `-1` no-score sentinel, no match, and a box
        /// that contains every other observation in the clip. The last clause is what makes it safe — a real
        /// face detected at (0,0) does not enclose every other face in the clip.
        let isWholeFrameFailClosed: Bool

        var wasFound: Bool { framesLate != nil }
    }

    /// The sweep frames for a cadence over a clip of `frameCount` frames: 0, N, 2N, ... Frame 0 is always a
    /// sweep, which is the only phase worth measuring — a cadence that skipped the first frame would fail to
    /// pick up anyone standing in shot at the start, which no implementation would do.
    static func sweepFrames(cadence: Int, frameCount: Int) -> [Int] {
        precondition(cadence >= 1, "cadence must be >= 1 (N=1 means the ensemble runs on every frame)")
        guard frameCount > 0 else { return [] }
        return stride(from: 0, to: frameCount, by: cadence).map { $0 }
    }

    /// Replay one sealed timeline at one cadence. Pure: no I/O, no clock, no randomness, and it does not
    /// mutate the timeline it is handed.
    ///
    /// `cadence` is a frame stride, not a duration — Pass 1 indices are decode-order frame numbers with no
    /// timestamps attached (the same reason `VideoTrackAnalyser.trackExpiryFrames` is a frame count). At 30
    /// fps, N=15 is half a second.
    ///
    /// A track with no observations cannot be produced by `VideoTrackAnalyser` (every construction site
    /// appends one immediately), but if one ever appeared it is reported LOST with zero widths — the safe
    /// direction, since a track we know nothing about is not evidence that a cadence works.
    static func replay(_ timeline: VideoTrackTimeline, cadence: Int) -> [TrackOutcome] {
        precondition(cadence >= 1, "cadence must be >= 1 (N=1 means the ensemble runs on every frame)")
        let frameCount = (timeline.maxFrameIndex ?? -1) + 1
        let sweeps = Set(sweepFrames(cadence: cadence, frameCount: frameCount))
        let union = unionOfObservationRects(timeline)

        return timeline.tracks.map { track in
            guard let first = track.observations.min(by: { $0.frameIndex < $1.frameIndex }),
                  let last = track.observations.max(by: { $0.frameIndex < $1.frameIndex }) else {
                return TrackOutcome(trackID: track.id, firstObservedFrame: 0, lastObservedFrame: 0,
                                    observationCount: 0, firstObservedWidth: 0, firstObservedHeight: 0,
                                    widestObservedWidth: 0, framesLate: nil, isWholeFrameFailClosed: false)
            }
            // The first sweep frame this track was actually seen on. `min` over the intersection rather than a
            // scan up from `first.frameIndex`, so the cost is one pass over the track's own observations.
            let firstSweepHit = track.observations
                .filter { sweeps.contains($0.frameIndex) }
                .map(\.frameIndex)
                .min()
            return TrackOutcome(
                trackID: track.id,
                firstObservedFrame: first.frameIndex,
                lastObservedFrame: last.frameIndex,
                observationCount: track.observations.count,
                firstObservedWidth: Double(first.rect.width),
                firstObservedHeight: Double(first.rect.height),
                widestObservedWidth: track.observations.map { Double($0.rect.width) }.max() ?? 0,
                framesLate: firstSweepHit.map { $0 - first.frameIndex },
                isWholeFrameFailClosed: isWholeFrameFailClosed(track, clipUnion: union))
        }
    }

    /// The bounding box of every observation in the timeline — the "does this box enclose the whole clip"
    /// input to the fail-closed-track heuristic. Nil for a timeline with no observations.
    static func unionOfObservationRects(_ timeline: VideoTrackTimeline) -> CGRect? {
        var union: CGRect?
        for track in timeline.tracks {
            for obs in track.observations {
                union = union.map { $0.union(obs.rect) } ?? obs.rect
            }
        }
        return union
    }

    /// See `TrackOutcome.isWholeFrameFailClosed` for why each clause is here.
    static func isWholeFrameFailClosed(_ track: VideoTrack, clipUnion: CGRect?) -> Bool {
        guard track.observations.count == 1, let obs = track.observations.first, let clipUnion else { return false }
        guard obs.rect.origin == .zero, obs.similarity == -1, !obs.isMatch, obs.personID == nil else { return false }
        return obs.rect.contains(clipUnion)
    }

    // MARK: - Aggregation

    /// What one cadence did across a set of tracks — the row of the table a human reads.
    struct CadenceSummary: Equatable, Sendable {
        let cadence: Int
        /// Clips that contributed at least one track.
        var clipCount = 0
        /// Frames Pass 1 saw, summed across clips (`maxFrameIndex + 1` per clip). Under-counts by however
        /// many trailing frames had no detection on any track — the timeline records observations, not a
        /// frame count, so a clip whose last second is empty ends at its last detection.
        var frameCount = 0
        /// Face tracks — whole-frame fail-closed tracks are NOT in here.
        var trackCount = 0
        /// Face tracks with no observation on any sweep frame.
        var lostCount = 0
        /// First-observation face widths (px) of the LOST face tracks, ascending.
        var lostWidths: [Double] = []
        /// Widest-ever face widths (px) of the LOST face tracks, ascending.
        var lostWidestWidths: [Double] = []
        /// Frames-late of the FOUND face tracks, ascending.
        var framesLate: [Int] = []
        /// Whole-frame fail-closed tracks seen (counted, never mixed into the face stats).
        var failClosedTrackCount = 0
        /// Whole-frame fail-closed tracks that no sweep frame would have landed on.
        var failClosedLostCount = 0
    }

    /// Fold a set of per-clip outcomes into one row. `clipOutcomes` is one entry per clip so `clipCount` and
    /// `frameCount` are real rather than inferred.
    ///
    /// A clip with NO tracks still counts toward `clipCount`. It was examined, and understating how much
    /// footage a run looked at is the one direction that flatters the result: "we replayed 12 clips and lost
    /// nobody" means something different from "we replayed 4 clips and lost nobody".
    static func summarise(cadence: Int, clipOutcomes: [(frameCount: Int, outcomes: [TrackOutcome])]) -> CadenceSummary {
        var s = CadenceSummary(cadence: cadence)
        for clip in clipOutcomes {
            s.clipCount += 1
            s.frameCount += clip.frameCount
            for o in clip.outcomes {
                if o.isWholeFrameFailClosed {
                    s.failClosedTrackCount += 1
                    if !o.wasFound { s.failClosedLostCount += 1 }
                    continue
                }
                s.trackCount += 1
                if let late = o.framesLate {
                    s.framesLate.append(late)
                } else {
                    s.lostCount += 1
                    s.lostWidths.append(o.firstObservedWidth)
                    s.lostWidestWidths.append(o.widestObservedWidth)
                }
            }
        }
        s.lostWidths.sort()
        s.lostWidestWidths.sort()
        s.framesLate.sort()
        return s
    }

    // MARK: - Distribution helpers

    /// Median of an ALREADY-SORTED array: the middle value, or the mean of the two middles for an even count.
    /// Nil for empty, which the report prints as "-" rather than as a zero — an absent distribution and a
    /// distribution of zeroes are not the same fact.
    static func median(sorted values: [Double]) -> Double? {
        guard !values.isEmpty else { return nil }
        let mid = values.count / 2
        return values.count.isMultiple(of: 2) ? (values[mid - 1] + values[mid]) / 2 : values[mid]
    }

    /// Nearest-rank percentile of an ALREADY-SORTED array (index `ceil(p * n) - 1`, clamped). Nearest-rank
    /// rather than interpolated so every value reported is a value that actually occurred.
    static func percentile(sorted values: [Double], _ p: Double) -> Double? {
        guard !values.isEmpty else { return nil }
        let rank = Int((p * Double(values.count)).rounded(.up))
        return values[min(max(rank - 1, 0), values.count - 1)]
    }

    /// Histogram edges for the lost-face-width buckets, in native movie pixels. Chosen around the size a face
    /// has to be before a detector reliably sees it at all, so the buckets separate "too small to expect" from
    /// "should have been found".
    static let widthBucketEdges: [Double] = [20, 40, 60, 100]

    /// Counts per bucket: `< 20`, `20-40`, `40-60`, `60-100`, `>= 100`. Always `widthBucketEdges.count + 1`
    /// entries, so an all-zero histogram still prints every bucket.
    static func widthHistogram(_ widths: [Double]) -> [Int] {
        var counts = [Int](repeating: 0, count: widthBucketEdges.count + 1)
        for w in widths {
            let bucket = widthBucketEdges.firstIndex(where: { w < $0 }) ?? widthBucketEdges.count
            counts[bucket] += 1
        }
        return counts
    }

    /// Human-readable bucket labels, in the same order as `widthHistogram`.
    static var widthBucketLabels: [String] {
        var labels = ["<\(Int(widthBucketEdges[0]))px"]
        for i in 1..<widthBucketEdges.count {
            labels.append("\(Int(widthBucketEdges[i - 1]))-\(Int(widthBucketEdges[i]))px")
        }
        labels.append(">=\(Int(widthBucketEdges[widthBucketEdges.count - 1]))px")
        return labels
    }
}
