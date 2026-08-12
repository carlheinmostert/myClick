import Foundation
import os

#if DEBUG
#if MYCLICK_DEVELOPER
/// The on-device half of the association-metric probe: read every sealed Pass-1 timeline out of the
/// encrypted pocket, re-run association over all of them under a sweep of candidate rules, and write one
/// text file that can be pulled off the phone.
///
/// **IT HAS TO RUN ON THE PHONE, and that is the only reason this file exists.** The timelines live inside
/// the encrypted pocket, sealed under a Secure-Enclave-backed store key. Nothing off-device can read them:
/// there is no export, no server copy, and no way to reconstruct one from a rendered movie. The measurement
/// has to happen where the data is.
///
/// **DEV-ONLY, AND DELIBERATELY STRICTER THAN ITS NEIGHBOURS: `#if DEBUG` ON TOP OF `#if MYCLICK_DEVELOPER`.**
/// The full argument is in the header of `VideoSweepCadenceDump`, and it applies here without a word
/// changed: this tool decrypts the metadata sidecar of EVERY clip in the pocket in a single action and
/// writes face geometry to a PLAINTEXT file, which is a broader read than any of its neighbours in the
/// Settings > Developer section. Being hidden at runtime is not the same as being absent from the binary,
/// so in Release — and in `ReleaseDev`, the dev-TestFlight configuration, which inherits Release and
/// therefore has no `DEBUG` — this type does not exist at all.
///
/// **IT READS. IT DOES NOT WRITE TO THE POCKET.** `EncryptedPocketStore.sealedVideoTimelines()` decrypts
/// sidecars and returns values; no method here mutates a timeline, a record, or a render.
///
/// **IT CHANGES NOTHING THAT RENDERS.** No code in the render path calls into it, so a render costs exactly
/// what it cost before and produces exactly the boxes it produced before.
///
/// RETRIEVAL — the same recipe as `sweep-cadence-replay.txt`, differing only in the `--source` leaf:
///
///     xcrun devicectl device copy from --device <id> --domain-type appDataContainer \
///       --domain-identifier camera.myclick.ios.dev \
///       --source "Library/Application Support/association-probe.txt" --destination <local-dir>
enum VideoAssociationProbeDump {

    private static let log = Logger(subsystem: "camera.myclick", category: "association-probe")

    /// The file name under `Library/Application Support/`, matching the shape of the render diag and the
    /// sweep-cadence report so the retrieval command differs only in the leaf.
    static let fileName = "association-probe.txt"

    /// What a run produced, so the caller can say something specific instead of "done". `controlPassed` is
    /// the one the caller must surface: a run whose control failed produced a file full of numbers that mean
    /// nothing, and it must not read as a successful measurement.
    struct Outcome {
        let url: URL
        let clipCount: Int
        let sealedTrackCount: Int
        let controlTrackCount: Int
        /// Frames where the fail-closed heuristic fired on one observation while OTHER observations existed
        /// on the same frame. Pass 1 cannot produce that, so a non-zero value means the heuristic misfired on
        /// a real face and those frames were replayed differently from how the device ran them.
        let failClosedFrameConflicts: Int
        /// TRUE ONLY WHEN THE WHOLE RUN IS TRUSTWORTHY, which is two conditions and not one.
        ///
        /// A partition match is necessary and NOT sufficient. `failClosedFrameConflicts` counts frames the
        /// replay is known to have run differently from Pass 1 — the fail-closed branch skips association
        /// entirely, so a frame the heuristic misfires on is replayed by minting one track per detection.
        /// On a frame where production ALSO minted (an empty candidate list, say) the partitions still
        /// agree, so `clipsDivergingFromSealed` stays 0 while the report file prints its "those frames were
        /// replayed wrongly" block. Before this was folded in, the status line said "control PASSED" over a
        /// file that said the opposite, and the reader believes the status line.
        let controlPassed: Bool
    }

    /// The destination, or nil when Application Support cannot be resolved (which on iOS does not happen).
    static var fileURL: URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent(fileName)
    }

    /// Replay every sealed timeline in `store` under every rule and OVERWRITE the report file.
    ///
    /// Overwrite, not append: each run is a complete replay of everything in the pocket, so an appended
    /// second run would be the first run plus more and the file would grow copies of the same clips.
    ///
    /// Throws loud on a store read failure or a write failure — a diagnostic that silently produces nothing
    /// is worse than no diagnostic, because the empty file reads as "no clips".
    @discardableResult
    static func write(store: EncryptedPocketStore,
                      rules: [VideoAssociationProbe.Rule] = VideoAssociationProbeReport.defaultRules(),
                      now: Date = Date(),
                      buildNumber: String? = String(BuildInfo.number)) throws -> Outcome {
        let sealed = try store.sealedVideoTimelines()
        let clips = sealed.map {
            VideoAssociationProbeReport.ClipInput(id: $0.id, createdAt: $0.createdAt, timeline: $0.timeline)
        }
        let text = VideoAssociationProbeReport.build(clips: clips, rules: rules,
                                                     generatedAt: now, buildNumber: buildNumber)
        guard let url = fileURL else { throw CocoaError(.fileNoSuchFile) }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url, options: .atomic)

        // Re-run the CONTROL alone for the caller's one-line summary. Cheap (one rule over the same clips)
        // and it keeps the status line's verdict computed by the same code that wrote the file's verdict,
        // rather than by parsing the text back out.
        let control = VideoAssociationProbeReport.run(
            clips: clips, rules: [.iou(threshold: VideoTrackAnalyser.continueIoU)]).first
        let sealedTracks = clips.reduce(0) { $0 + $1.timeline.tracks.count }
        let conflicts = control?.failClosedFrameConflicts ?? 0
        let outcome = Outcome(url: url,
                              clipCount: clips.count,
                              sealedTrackCount: sealedTracks,
                              controlTrackCount: control?.pooled.trackCount ?? 0,
                              failClosedFrameConflicts: conflicts,
                              controlPassed: !clips.isEmpty
                                  && control?.clipsDivergingFromSealed == 0
                                  && conflicts == 0)
        log.error("association-probe: \(clips.count, privacy: .public) clip(s), \(sealedTracks, privacy: .public) sealed track(s), \(conflicts, privacy: .public) fail-closed conflict(s), control \(outcome.controlPassed ? "PASS" : "FAIL", privacy: .public) -> \(fileName, privacy: .public)")
        return outcome
    }
}
#endif
#endif
