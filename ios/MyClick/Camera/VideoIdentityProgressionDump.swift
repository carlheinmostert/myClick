import Foundation
import os

#if DEBUG
#if MYCLICK_DEVELOPER
/// The on-device half of the identity-progression readout: read every sealed Pass-1 timeline out of the
/// encrypted pocket and write one text file, per track and per observation, that can be pulled off the phone.
///
/// **IT HAS TO RUN ON THE PHONE, and that is the only reason this file exists.** The timelines live inside
/// the encrypted pocket, sealed under a Secure-Enclave-backed store key. Nothing off-device can read them:
/// there is no export, no server copy, and no way to reconstruct one from a rendered movie. The measurement
/// has to happen where the data is.
///
/// **DEV-ONLY, AND DELIBERATELY STRICTER THAN MOST OF ITS NEIGHBOURS: `#if DEBUG` ON TOP OF
/// `#if MYCLICK_DEVELOPER`.** The full argument is in the header of `VideoSweepCadenceDump` and it applies
/// here word for word: this tool decrypts the metadata sidecar of EVERY clip in the pocket in a single action
/// and writes face geometry to a PLAINTEXT file. Being hidden at runtime is not the same as being absent from
/// the binary, so in Release — and in `ReleaseDev`, the dev-TestFlight configuration, which inherits Release
/// and therefore has no `DEBUG` — this type does not exist at all.
///
/// **IT GOES ONE STEP FURTHER THAN THOSE TWO: IT WRITES PEOPLE'S NAMES.** `sweep-cadence-replay.txt` and
/// `association-probe.txt` both state that no name goes into them. This file carries the roster name on every
/// promoted track, because the defect it exists to diagnose IS a name landing on the wrong person and a file
/// that withheld the name could not show which track carried it. Same compile gate, one more reason for it.
///
/// **IT READS. IT DOES NOT WRITE TO THE POCKET.** `EncryptedPocketStore.sealedVideoTimelines()` decrypts
/// sidecars and returns values; no method here mutates a timeline, a record, a verdict or a render.
///
/// **IT CHANGES NOTHING THAT RENDERS.** No code in the render path calls into it, so a render costs exactly
/// what it cost before and produces exactly the boxes it produced before.
///
/// RETRIEVAL — the same recipe as `sweep-cadence-replay.txt`, differing only in the `--source` leaf:
///
///     xcrun devicectl device copy from --device <id> --domain-type appDataContainer \
///       --domain-identifier camera.myclick.ios.dev \
///       --source "Library/Application Support/identity-progression.txt" --destination <local-dir>
enum VideoIdentityProgressionDump {

    private static let log = Logger(subsystem: "camera.myclick", category: "identity-progression")

    /// The file name under `Library/Application Support/`, matching the shape of the render diag, the
    /// sweep-cadence report and the association probe so the retrieval command differs only in the leaf.
    static let fileName = "identity-progression.txt"

    /// What a run produced, so the caller can say something specific instead of "done". `promotedTrackCount`
    /// and `twoPeopleTrackCount` are the two numbers worth reading off the status line without opening the
    /// file: no promoted track means no clip in the pocket has an identity to explain, and a non-zero
    /// two-people count names how many tracks to go and look at first.
    struct Outcome {
        let url: URL
        let clipCount: Int
        let trackCount: Int
        let observationCount: Int
        let promotedTrackCount: Int
        /// Tracks whose box moves further than
        /// `VideoIdentityProgressionReport.twoPeopleJumpThreshold` face widths between two consecutive
        /// observations — the "this track probably holds two people" count.
        let twoPeopleTrackCount: Int
    }

    /// The destination, or nil when Application Support cannot be resolved (which on iOS does not happen).
    static var fileURL: URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent(fileName)
    }

    /// Read every sealed timeline in `store` and OVERWRITE the report file.
    ///
    /// Overwrite, not append: each run prints everything in the pocket, so an appended second run would be
    /// the first run plus more and the file would grow copies of the same clips. One run, one whole answer.
    ///
    /// Throws loud on a store read failure or a write failure — a diagnostic that silently produces nothing
    /// is worse than no diagnostic, because the empty file reads as "no clips".
    @discardableResult
    static func write(store: EncryptedPocketStore,
                      now: Date = Date(),
                      buildNumber: String? = String(BuildInfo.number)) throws -> Outcome {
        let sealed = try store.sealedVideoTimelines()
        let clips = sealed.map {
            VideoIdentityProgressionReport.ClipInput(id: $0.id, createdAt: $0.createdAt, timeline: $0.timeline)
        }
        let text = VideoIdentityProgressionReport.build(clips: clips, generatedAt: now,
                                                        buildNumber: buildNumber)
        guard let url = fileURL else { throw CocoaError(.fileNoSuchFile) }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url, options: .atomic)

        // The status-line numbers come from the SAME reading the file was built from, so the line and the
        // file cannot disagree — the alternative is parsing the text back out, which is how a status line
        // starts contradicting the report it is describing.
        let readings = clips.flatMap { $0.timeline.tracks.map(VideoIdentityProgressionReport.read) }
        let outcome = Outcome(url: url,
                              clipCount: clips.count,
                              trackCount: readings.count,
                              observationCount: readings.reduce(0) { $0 + $1.observationCount },
                              promotedTrackCount: readings.filter(\.isPromoted).count,
                              twoPeopleTrackCount: readings.filter(\.jumpsLikeTwoPeople).count)
        log.error("identity-progression: \(outcome.clipCount, privacy: .public) clip(s), \(outcome.trackCount, privacy: .public) track(s), \(outcome.promotedTrackCount, privacy: .public) promoted, \(outcome.twoPeopleTrackCount, privacy: .public) jumpy -> \(fileName, privacy: .public)")
        return outcome
    }
}
#endif
#endif
