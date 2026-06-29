#if DEBUG
import SwiftUI
import CoreGraphics
import RecognitionKit

/// DEV-ONLY rig for the COMPASS POSE-GRID PERSON CARD (Carl items 53 + 54) — the permanent sim-visible
/// seed for the card the camera-less simulator can otherwise never reach (enrolment fatal-asserts with no
/// camera, so the only way onto a person card is through a real enrolment). This rig stands a person card
/// up directly from seeded data, so the compass layout, the greyed uncaptured slots, the look-switcher
/// chips, the dashed "Add a look" chip, and the per-tile recapture tap are all frame-grabbable and
/// real-tappable on the sim.
///
/// It seeds through the REAL `RosterStore` + REAL `CaptureSidecarStore` (a throwaway temp dir, real crypto,
/// real JPEG codec — the device persist path), with DEVICE-SHAPED crops (`DeviceShapedImage`), so what the
/// card decrypts and draws is exactly what the device would. No production code path touches it: it is
/// gated behind the `-CompassCardRig` launch argument and `#if DEBUG`, and it mints its own isolated store.
///
/// Seeded fixtures:
///   - Person X ("Compass X"): ONE look (the bare base set) with SEVERAL poses captured and a few MISSING,
///     so the compass shows captured tiles in their geometric slots and GREYED tiles for the holes (no
///     re-flow). The rig lands on X's card.
///   - Person Y ("Compass Y"): TWO looks (the bare base set plus a "reading glasses" variant), so the
///     look-switcher chips have something to switch between when the rig taps onto Y.
///
/// Launch args:
///   `-CompassCardRig`         show this rig instead of the camera; lands on Person X's card (one partial
///                             look — captured + greyed slots).
///   `-CompassCardRigPersonY`  land on Person Y's card instead (TWO looks), so a rig can switch the
///                             look-switcher chips between the bare and "reading glasses" sets.
struct CompassCardRig: View {
    @StateObject private var model = CompassCardRigModel()
    /// The app settings the pushed surfaces read as an `@EnvironmentObject` — `PersonDetailView` (the
    /// responsibility-version state) and, below it, `EnrolmentView` (the gated developer readout + the live
    /// capture threshold). Production injects this over the whole nav stack in `MyClickApp.mainScene`; the rig
    /// must do the SAME, or the first real-tap push into a recapture / add-a-look surface fatal-errors with
    /// "No ObservableObject of type AppSettings found." This is a rig parity fix, not a product change.
    @StateObject private var settings = AppSettings()
    /// `PersonDetailView` reads `@EnvironmentObject AuthSessionModel` (biometric re-sync) and, since the
    /// "delete must purge the server" fix, `@EnvironmentObject RosterAuthority` (its "Remove from roster"
    /// now routes through the authority). The rig injects both so the card mounts; it never signs in or
    /// deletes, so both stay inert.
    @StateObject private var session = AuthSessionModel()

    /// Whether the rig is requested (read at the app root so the production scene is otherwise untouched).
    static var isActive: Bool {
        ProcessInfo.processInfo.arguments.contains("-CompassCardRig")
            || ProcessInfo.processInfo.arguments.contains("-CompassCardRigPersonY")
    }

    /// Which seeded person the rig lands on: Person Y (two looks) under `-CompassCardRigPersonY`, else
    /// Person X (one partial look).
    private var landsOnPersonY: Bool {
        ProcessInfo.processInfo.arguments.contains("-CompassCardRigPersonY")
    }

    var body: some View {
        Group {
            if let store = model.store, let person = landsOnPersonY ? model.personY : model.personX {
                NavigationStack {
                    PersonDetailView(person: person,
                                     store: store,
                                     pipeline: DefaultRecognitionPipeline(threshold: 0.4),
                                     onChange: {})
                }
                // Inject app settings over the whole rig nav stack so a push into the recapture / add-a-look
                // EnrolmentView (which reads @EnvironmentObject AppSettings) resolves it — mirroring production
                // (`MyClickApp.mainScene`). Without it the first such push fatal-errors on the camera-less sim.
                .environmentObject(settings)
                .environmentObject(session)
                // The authority `PersonDetailView` reads for its (rig-inert) "Remove from roster" route.
                .environmentObject(model.authority(over: store))
            } else {
                Color(.systemBackground).ignoresSafeArea()
                    .overlay(Text("seeding…").foregroundStyle(.secondary))
            }
        }
        .task { model.seed() }
    }
}

/// Seeds the rig's roster through the real stores. Holds the store strongly so its temp dir survives the
/// rig's lifetime; everything is thrown away when the process exits.
@MainActor
private final class CompassCardRigModel: ObservableObject {
    @Published var store: RosterStore?
    @Published var personX: EnrolledPerson?
    @Published var personY: EnrolledPerson?

    /// A `RosterAuthority` over the rig's throwaway store, cached so the same instance feeds the
    /// environment on every body re-eval. No-op server seams (the rig never signs in or deletes).
    private var cachedAuthority: RosterAuthority?
    func authority(over store: RosterStore) -> RosterAuthority {
        if let cachedAuthority { return cachedAuthority }
        let authority = RosterAuthority(
            store: store,
            tombstone: DeletionTombstone(fileURL: FileManager.default.temporaryDirectory
                .appendingPathComponent("compass-card-rig-tombstone-\(UUID().uuidString).json")),
            deleteApi: CompassRigNoopDeletionApi())
        cachedAuthority = authority
        return authority
    }

    /// The poses Person X has on file — a deliberately PARTIAL bare set so the compass shows both captured
    /// and greyed slots: the cardinals, one diagonal, AND the frontal smile are filled; the other three
    /// diagonals are MISSING (greyed). The smile is included so the rig shows the dedicated row-4-centre smile
    /// tile FILLED (its own tile now, no longer peeking behind the centre).
    private static let xPoses: [EnrolmentPose] = [.straight, .left, .right, .up, .down, .downLeft, .smile]

    /// Person Y's bare set and its "reading glasses" variant set — enough of each to make the two-look chip
    /// switch meaningful when the rig taps onto Y.
    private static let yBasePoses: [EnrolmentPose] = [.straight, .left, .right, .up]
    private static let yGlassesPoses: [EnrolmentPose] = [.straight, .left, .down]

    func seed() {
        guard store == nil else { return }
        do {
            // Isolated stores in a throwaway temp dir: real roster crypto, real sidecar crypto + JPEG codec.
            // A bare (non-Enclave) roster key keeps the rig deterministic on the sim.
            let dir = FileManager.default.temporaryDirectory
                .appendingPathComponent("compass-card-rig-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let sidecars = try CaptureSidecarStore(
                directory: dir.appendingPathComponent("sidecars", isDirectory: true),
                keyProvider: InMemoryStoreKeyProvider())
            let roster = RosterStore(
                fileURL: dir.appendingPathComponent("roster.json"),
                cryptoKey: RosterCryptoKey(account: "compass-rig." + UUID().uuidString, forceBareKey: true),
                sidecars: sidecars)

            // The device-shaped crop every capture's sidecar carries — the exact portrait pixel shape the
            // camera persists, so the card decrypts and draws a real device-shaped picture.
            let crop = DeviceShapedImage.portrait()
            let jpeg = try ImageCodec.encodeJPEG(crop)

            // Person X: one (bare) look, partial poses.
            let xCaptures = Self.xPoses.enumerated().map { idx, pose in
                Self.capture(pose: pose, variant: nil, seed: Float(idx + 1))
            }
            let x = EnrolledPerson(name: "Compass X", captures: xCaptures)

            // Person Y: bare set + a "reading glasses" variant set.
            let yBase = Self.yBasePoses.enumerated().map { idx, pose in
                Self.capture(pose: pose, variant: nil, seed: Float(idx + 1))
            }
            let yGlasses = Self.yGlassesPoses.enumerated().map { idx, pose in
                Self.capture(pose: pose, variant: "reading glasses", seed: Float(idx + 20))
            }
            let y = EnrolledPerson(name: "Compass Y", captures: yBase + yGlasses)

            try roster.add(x)
            try roster.add(y)

            // Seal a device-shaped sidecar for every seeded capture (1:1, keyed by capture id), with the
            // matcher rect centred so the card's dashed marker lands on the subject.
            let rect = Self.centredMatcherRect(in: crop)
            for capture in (x.captures + y.captures) {
                try sidecars.put(jpeg, forCaptureID: capture.id, matcherRect: rect)
            }

            // Reload both from the store so each card opens on exactly what persisted.
            let stored = roster.all()
            self.store = roster
            self.personX = stored.first(where: { $0.id == x.id }) ?? x
            self.personY = stored.first(where: { $0.id == y.id }) ?? y
        } catch {
            print("[CompassCardRig] seed failed: \(error)")
        }
    }

    /// One seeded capture: a real 512-d embedding (a single non-zero so the L2 norm is well-defined), a
    /// passing score, and the given pose/variant. ids are minted so each carries its own sidecar.
    /// `try!` is honest here — `values` is a statically-built 512-element array, so the dimension
    /// check can never fail; this is a dev-only card-preview rig.
    private static func capture(pose: EnrolmentPose, variant: String?, seed: Float) -> QualityCapture {
        var values = [Float](repeating: 0, count: Embedding.dimension)
        values[0] = seed
        return QualityCapture(pose: pose.name, embedding: try! Embedding(values: values), score: 0.8,
                              yaw: 0, pitch: 0, variant: variant)
    }

    /// A centred square matcher rect inside the device-shaped crop, ~40% of the shorter side, so the card's
    /// dashed marker reads clearly on the subject in a screenshot.
    private static func centredMatcherRect(in image: CGImage) -> CGRect {
        let w = CGFloat(image.width), h = CGFloat(image.height)
        let side = min(w, h) * 0.4
        return CGRect(x: (w - side) / 2, y: (h - side) / 2, width: side, height: side)
    }
}

/// A no-op server purge for the rig (the rig never deletes; this just keeps it off `Backend.api`).
private final class CompassRigNoopDeletionApi: PersonDeletionApi, @unchecked Sendable {
    func deletePerson(personID: UUID) async throws {}
}
#endif
