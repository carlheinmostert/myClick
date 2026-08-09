import Foundation
import os

#if DEBUG
#if MYCLICK_DEVELOPER
/// The on-device half of the sweep-cadence replay: read every sealed Pass-1 timeline out of the encrypted
/// pocket, run `VideoSweepCadenceReplay` over all of them at a set of cadences, and write one text file that
/// can be pulled off the phone.
///
/// **IT HAS TO RUN ON THE PHONE, and that is the only reason this file exists.** The timelines live inside the
/// encrypted pocket, sealed under a Secure-Enclave-backed store key. Nothing off-device can read them: there
/// is no export, no server copy, and no way to reconstruct one from a rendered movie. The measurement has to
/// happen where the data is.
///
/// **DEV-ONLY, AND DELIBERATELY STRICTER THAN ITS NEIGHBOURS: `#if DEBUG` ON TOP OF `#if MYCLICK_DEVELOPER`.**
/// Every other tool in the Settings > Developer section is gated on `MYCLICK_DEVELOPER` alone, which under
/// ADR-0047 SHIPS in Release — those tools are hidden at runtime behind the triple-tap-on-Build reveal, not
/// compiled out. This one is different on purpose, and the inconsistency with its neighbours is the decision,
/// not an oversight:
///
/// - It decrypts the metadata sidecar of EVERY clip in the pocket in a SINGLE action, and writes face geometry
///   to a PLAINTEXT file. That is a broader read than any neighbouring dev tool — the others read one record,
///   one journal line, or one counter.
/// - The product's entire promise is that this data does not leave the device in the clear. A tool whose whole
///   job is to put a bulk projection of it into a readable file is the one place where "hidden at runtime" is
///   not a strong enough guarantee: being hidden is not the same as being ABSENT FROM THE BINARY.
/// - So for this one, the stronger guarantee is worth the inconsistency. In Release — and in `ReleaseDev`, the
///   dev-TestFlight configuration, which inherits Release and therefore has no `DEBUG` — this type does not
///   exist at all. The measurement runs from a local Debug device build, which is where it was always going to
///   be run from.
///
/// Beyond the compile gate it is still reached only from the Settings > Developer section, itself collapsed
/// behind a triple-tap on the Build row and re-collapsed every time Settings is reopened. Nothing in the app
/// calls it on its own; there is no timer, no launch hook, and no automatic run.
///
/// **IT READS. IT DOES NOT WRITE TO THE POCKET.** `EncryptedPocketStore.sealedVideoTimelines()` decrypts
/// sidecars and returns values; no method here mutates a timeline, a record, or a render. The only thing
/// written anywhere is the one diagnostic text file below.
///
/// **IT ADDS NOTHING TO THE RENDER.** The replay runs on demand over already-sealed timelines. No code in the
/// render path calls into it, so a render costs exactly what it cost before.
///
/// RETRIEVAL — the same recipe as `videorender-diag.txt`, deliberately unchanged:
///
///     xcrun devicectl device copy from --device <id> --domain-type appDataContainer \
///       --domain-identifier camera.myclick.ios.dev \
///       --source "Library/Application Support/sweep-cadence-replay.txt" --destination <local-dir>
enum VideoSweepCadenceDump {

    private static let log = Logger(subsystem: "camera.myclick", category: "sweep-cadence")

    /// The file name under `Library/Application Support/`, matching the shape of the render diag so the
    /// retrieval command differs only in the `--source` leaf.
    static let fileName = "sweep-cadence-replay.txt"

    /// What a run produced, so the caller can say something specific instead of "done".
    struct Outcome {
        let url: URL
        let clipCount: Int
        let trackCount: Int
    }

    /// The destination, or nil when Application Support cannot be resolved (which on iOS does not happen).
    static var fileURL: URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent(fileName)
    }

    /// Replay every sealed timeline in `store` and OVERWRITE the report file.
    ///
    /// Overwrite, not append (the render diag appends): each run is a complete replay of everything in the
    /// pocket, so an appended second run would be the first run plus more, and the file would grow copies of
    /// the same clips. One run, one whole answer.
    ///
    /// Throws loud on a store read failure or a write failure — a diagnostic that silently produces nothing
    /// is worse than no diagnostic, because the empty file reads as "no clips".
    @discardableResult
    static func write(store: EncryptedPocketStore,
                      cadences: [Int] = VideoSweepCadenceReport.defaultCadences,
                      now: Date = Date(),
                      buildNumber: String? = String(BuildInfo.number)) throws -> Outcome {
        let sealed = try store.sealedVideoTimelines()
        let clips = sealed.map {
            VideoSweepCadenceReport.ClipInput(id: $0.id, createdAt: $0.createdAt, timeline: $0.timeline)
        }
        let text = VideoSweepCadenceReport.build(clips: clips, cadences: cadences,
                                                 generatedAt: now, buildNumber: buildNumber)
        guard let url = fileURL else { throw CocoaError(.fileNoSuchFile) }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url, options: .atomic)
        let trackCount = clips.reduce(0) { $0 + $1.timeline.tracks.count }
        log.error("sweep-cadence: wrote \(clips.count, privacy: .public) clip(s), \(trackCount, privacy: .public) track(s) to \(fileName, privacy: .public)")
        return Outcome(url: url, clipCount: clips.count, trackCount: trackCount)
    }
}
#endif
#endif
