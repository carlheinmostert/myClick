import Foundation
import RecognitionKit

// MARK: - Probe diagnostic (--probe)
//
// A READ-ONLY, per-person score readout for ONE probe photo. It answers the question the winner-only
// telemetry cannot: "what did this face score against EVERY roster person, not just the one it
// matched?" That full ranking is the number a MARGIN gate — recognise only when the best roster match
// clearly beats the runner-up — has to be designed against. A false-accept whose runner-up sits just
// under the winner is genuinely ambiguous and a margin gate kills it; a false-accept that "clearly
// won" its roster is invisible to a margin gate, and knowing which one you have decides whether the
// gate is worth building.
//
// This file adds NO matching logic. The roster load, detection, cropping, embedding, and the
// per-person scoring all come from the SAME production path the batch run drives (`loadRoster` +
// `runPostShutterPipeline` / `runViewfinderPipeline`, which record each person's `Matcher.ClassBests`
// via `TierRecordingPipeline`). Every cosine printed below was computed by RecognitionKit's own
// `Matcher.classBests`; this file only RANKS and PRINTS what the pipeline already produced. So the
// table describes the shipped matcher exactly — there is no second rule here to drift from the app.
//
// Unlike `BatchRunner`, it writes NOTHING: no run folder, no sidecar, no annotated images, and — the
// one that matters — no `testcases.json` registration, so a diagnostic probe can never renumber the
// permanent test-case registry as a side effect of asking a question.

/// The measured stranger band: the bench calibration behind `Matcher.defaultThreshold` found stranger
/// faces scoring at or below roughly this cosine (see `Matcher.defaultThreshold`'s note: "strangers
/// score <=~0.32, genuine matches >=~0.47"). Cosines against a face-recognition roster do not start at
/// 0 — an unrelated face still lands near this floor simply for being a face — so a RAW ratio of
/// runner-up to winner overstates how close the two are. Subtracting the floor rebases both scores on
/// the headroom that actually carries identity signal, which is the honest denominator for a margin.
private let STRANGER_FLOOR: Double = 0.32

struct ProbeDiagnostic {
    let testbenchRoot: URL

    func run(photoName: String) {
        // Roster: the same loader the batch run uses (prefers fixtures/roster.json, the real device
        // export; falls back to the single-person dev roster from fixtures/embedding.json).
        let devEmbedding: DevEmbedding
        do {
            devEmbedding = try DevEmbedding(testbenchRoot: testbenchRoot)
        } catch {
            fputs("[Probe] ERROR: could not load fixtures/embedding.json: \(error)\n", stderr)
            exit(1)
        }
        let roster = loadRoster(testbenchRoot: testbenchRoot, devEmbedding: devEmbedding)

        guard let photoURL = resolvePhoto(named: photoName) else {
            fputs("[Probe] ERROR: no photo matching '\(photoName)' in input/\n", stderr)
            exit(1)
        }

        print("[Probe] Photo:  \(photoURL.lastPathComponent)")
        print("[Probe] Roster: \(roster.count) person(s) — " + roster.map {
            "\($0.name) (\($0.captures.count) captures)"
        }.joined(separator: ", "))
        print("[Probe] Base threshold (Matcher.defaultThreshold): \(fmt(Matcher.defaultThreshold))")
        print("[Probe] Tier bars: occluded \(fmt(Matcher.defaultOccludedThreshold)), corrected \(fmt(Matcher.defaultCorrectedThreshold))")
        print("")

        // The still path is PRIMARY — it is what the post-shutter review runs, so it is the path that
        // produced the shipped decision under investigation. The live path is printed for comparison
        // (it is a different, faster detector pass and can frame the crop differently).
        for (label, faces) in [("postshutter (primary)", pipeline(runPostShutterPipeline, photoURL, roster)),
                               ("viewfinder", pipeline(runViewfinderPipeline, photoURL, roster))] {
            print(String(repeating: "=", count: 78))
            print("PATH: \(label)")
            print(String(repeating: "=", count: 78))
            guard let faces else {
                print("  pipeline failed for this path")
                continue
            }
            if faces.isEmpty { print("  no faces detected") }
            for (i, face) in faces.enumerated() {
                report(face: face, index: i, faceCount: faces.count)
            }
            print("")
        }
    }

    /// Runs one pipeline path, mapping a thrown failure to `nil` (the caller reports it).
    private func pipeline(_ path: (URL, [EnrolledPerson]) throws -> [FaceResult],
                          _ photoURL: URL,
                          _ roster: [EnrolledPerson]) -> [FaceResult]? {
        try? path(photoURL, roster)
    }

    // MARK: - Reporting

    private func report(face: FaceResult, index: Int, faceCount: Int) {
        let decision = face.decision == "recognised"
            ? "RECOGNISED as \(face.name ?? "?") (\(fmt(face.score)))"
            : "stranger"
        print("")
        print("--- Face \(index) of \(faceCount) — shipped decision: \(decision)")
        print("    eyes-aligned crop: \(face.eyesAligned.map(String.init(describing:)) ?? "unknown")")

        guard let tiers = face.tierScores, !tiers.isEmpty else {
            print("    NO per-person scores (embed failed — a fail-closed stranger at every threshold)")
            return
        }

        // Rank every roster person by their best cosine, bars ignored, so the table shows the full
        // field the probe was scored against — not just whoever cleared a bar.
        let ranked: [(name: String, score: Double, klass: String)] = tiers.compactMap { p in
            guard let best = bestClass(p.bests) else { return nil }
            return (p.name, best.score, best.label)
        }.sorted { $0.score > $1.score }

        guard !ranked.isEmpty else {
            print("    NO scoreable roster people (every person is capture-less)")
            return
        }

        print("")
        print("    rank  person          best cosine  tier class   clears 0.40?")
        for (i, r) in ranked.enumerated() {
            let name = r.name.padding(toLength: 15, withPad: " ", startingAt: 0)
            let klass = r.klass.padding(toLength: 12, withPad: " ", startingAt: 0)
            let clears = r.score >= Matcher.defaultThreshold ? "YES" : "no"
            print("    \(i + 1).    \(name) \(fmt(r.score))        \(klass) \(clears)")
        }

        // The margin numbers. With a single-person roster there is no runner-up and therefore no
        // margin to speak of — say so rather than printing a fabricated one.
        guard ranked.count >= 2 else {
            print("")
            print("    MARGIN: n/a — a single-person roster has no runner-up")
            return
        }
        let best = ranked[0].score
        let second = ranked[1].score
        let gap = best - second
        let rawRatio = second / best
        // Rebase both scores on the identity-carrying headroom above the stranger floor. A runner-up
        // at or below the floor contributes no signal at all, so clamp its numerator to 0 rather than
        // letting a negative make the ratio look artificially good.
        let correctedNumerator = max(0, second - STRANGER_FLOOR)
        let correctedDenominator = best - STRANGER_FLOOR
        let floorRatio = correctedDenominator > 0 ? correctedNumerator / correctedDenominator : Double.nan

        print("")
        print("    MARGIN (best '\(ranked[0].name)' vs runner-up '\(ranked[1].name)')")
        print("      gap  = best - second            = \(fmt(best)) - \(fmt(second)) = \(fmt(gap))")
        print("      raw ratio = second / best       = \(fmt(rawRatio))")
        print("      floor-corrected ratio          = (\(fmt(second)) - \(fmt(STRANGER_FLOOR))) / (\(fmt(best)) - \(fmt(STRANGER_FLOOR))) = \(fmt(floorRatio))")

        reportWinnerPoses(face: face, winner: ranked[0].name)
    }

    /// The winning person's cosine against EACH of their own captures. The matcher ranks a person by
    /// the MAX over their captures, so a person's whole set rides on its single best capture: every
    /// capture added for recall is another chance for a stranger to spike. This breakdown separates
    /// the two mechanisms behind a false-accept — ONE outlier capture spiking while the rest of the
    /// set stays at the floor (which a COHESION gate, "several captures must agree", would catch), vs
    /// the whole set genuinely liking the probe (which only an absolute-threshold move catches).
    /// Diagnostic only: `poseScores` never feeds a decision.
    private func reportWinnerPoses(face: FaceResult, winner: String) {
        guard let poses = face.poseScores?.filter({ $0.person == winner }), !poses.isEmpty else { return }
        let sorted = poses.sorted { $0.cosine > $1.cosine }
        let cosines = sorted.map { $0.cosine }
        let mean = cosines.reduce(0, +) / Double(cosines.count)
        let clearing = cosines.filter { $0 >= Matcher.defaultThreshold }.count

        print("")
        print("    WINNER'S OWN CAPTURES ('\(winner)') — the matcher takes the MAX of these")
        for p in sorted {
            let pose = (p.variant.map { "\(p.pose)/\($0)" } ?? p.pose)
                .padding(toLength: 12, withPad: " ", startingAt: 0)
            let flag = p.cosine >= Matcher.defaultThreshold ? "  <-- clears 0.40" : ""
            print("      \(pose) \(fmt(p.cosine))\(flag)")
        }
        print("      captures clearing 0.40: \(clearing) of \(cosines.count)   mean \(fmt(mean))   max \(fmt(cosines.max() ?? -1))")
    }

    /// The person's single best cosine and which tier class produced it. Mirrors
    /// `Matcher.ClassBests.rawBest` (the max over present classes) while also naming the class, which
    /// `rawBest` discards. `nil` for a capture-less person.
    private func bestClass(_ b: Matcher.ClassBests) -> (score: Double, label: String)? {
        let present: [(Double, String)] = [
            (b.bare, "bare"),
            (b.occluded, "occluded"),
            (b.corrected, "corrected"),
            (b.occludedCorrected, "occl+corr")
        ].compactMap { score, label in score.map { ($0, label) } }
        return present.max { $0.0 < $1.0 }.map { (score: $0.0, label: $0.1) }
    }

    // MARK: - Input resolution

    /// Finds `name` in input/, accepting it with or without its extension.
    private func resolvePhoto(named name: String) -> URL? {
        let inputDir = testbenchRoot.appendingPathComponent("input")
        guard let items = try? FileManager.default
            .contentsOfDirectory(at: inputDir, includingPropertiesForKeys: nil) else { return nil }
        let wanted = name.lowercased()
        return items.first {
            $0.lastPathComponent.lowercased() == wanted
                || $0.deletingPathExtension().lastPathComponent.lowercased() == wanted
        }
    }

    private func fmt(_ v: Double) -> String { String(format: "%.4f", v) }
}
