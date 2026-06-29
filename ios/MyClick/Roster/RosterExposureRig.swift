#if DEBUG
import SwiftUI
import RecognitionKit

/// DEV-ONLY rig for the FAMILY SCREEN person-card Click-exposure pills (Clicks UX pass item 4). The
/// camera-less simulator can't reach the Family screen with real exposure data (enrolment needs a
/// camera, and `list_my_people_click_exposure` lives only on the Supabase staging branch), so this rig
/// seeds two people through the REAL `RosterStore` and mounts the REAL `RosterListView` with a fake
/// `PeopleExposureReadApi` whose rows reference those exact people — so the pills, the admin marker, the
/// "pending" dashed pill, and the calm "Only in My Family" state are all frame-grabbable on the sim.
///
/// Seeded fixtures (matched by id to the exposure rows):
///   - "Mia" — approved into a school Click I administer (a solid pill + the "admin" marker).
///   - "Leo" — pending into a peer cohort I don't administer (a dashed "· pending" pill).
///   - "Ava" — in NO real Click (the calm "Only in My Family" note — recognised at home, nowhere shared).
///
/// No production path touches it: gated behind `-RosterExposureRig` and `#if DEBUG`, with its own
/// throwaway store. The backend dual-write never fires (the rig doesn't sign in), so the screen renders
/// purely from the seeded roster + the injected exposure fake.
struct RosterExposureRig: View {
    @StateObject private var model = RosterExposureRigModel()
    @StateObject private var settings = AppSettings()
    /// `RosterListView`'s backend dual-write reads the session for an account id; with none it skips the
    /// write (the honest "not signed in yet" path), so the rig renders the roster + pills only.
    @StateObject private var session = AuthSessionModel()

    static var isActive: Bool {
        ProcessInfo.processInfo.arguments.contains("-RosterExposureRig")
    }

    var body: some View {
        Group {
            if let store = model.store {
                NavigationStack {
                    RosterListView(store: store,
                                   pipeline: DefaultRecognitionPipeline(threshold: 0.4),
                                   exposure: PeopleExposureModel(api: model.exposureApi),
                                   onChange: {})
                }
                .environmentObject(settings)
                .environmentObject(session)
                // RosterListView now reads `@EnvironmentObject RosterAuthority` (the delete routes through
                // it). Wrap the rig's own throwaway store in an authority so the screen mounts; the rig
                // never deletes, so the server seam stays unused.
                .environmentObject(model.authority(over: store))
                // NO root `.tint(.white)` here: it would draw RosterListView's plain List buttons (e.g.
                // "Enroll a Person") white-on-white — the exact app-wide empty-card regression the
                // production fix removed from the NavigationStack root. The rig mirrors production: the
                // white chrome tint is scoped to the viewfinder chip cluster, which this rig doesn't mount.
            } else {
                Color(.systemBackground).ignoresSafeArea()
                    .overlay(Text("seeding…").foregroundStyle(.secondary))
            }
        }
        .task { model.seed() }
    }
}

/// Seeds the rig's roster through the real store and builds the exposure fake keyed to the seeded ids.
/// Holds the store strongly so its temp dir survives the rig's lifetime; thrown away on process exit.
@MainActor
private final class RosterExposureRigModel: ObservableObject {
    @Published var store: RosterStore?
    /// Built once the people are seeded, so its rows reference the SAME person ids the roster renders.
    private(set) var exposureApi: any PeopleExposureReadApi = EmptyExposureApi()

    func seed() {
        guard store == nil else { return }
        do {
            let dir = FileManager.default.temporaryDirectory
                .appendingPathComponent("roster-exposure-rig-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let sidecars = try CaptureSidecarStore(
                directory: dir.appendingPathComponent("sidecars", isDirectory: true),
                keyProvider: InMemoryStoreKeyProvider())
            let roster = RosterStore(
                fileURL: dir.appendingPathComponent("roster.json"),
                cryptoKey: RosterCryptoKey(account: "roster-exposure-rig." + UUID().uuidString, forceBareKey: true),
                sidecars: sidecars)

            let mia = EnrolledPerson(name: "Mia", captures: [Self.capture(seed: 1)])
            let leo = EnrolledPerson(name: "Leo", captures: [Self.capture(seed: 2)])
            let ava = EnrolledPerson(name: "Ava", captures: [Self.capture(seed: 3)])
            try roster.add(mia)
            try roster.add(leo)
            try roster.add(ava)

            // Mia approved into a school I admin; Leo pending into a peer cohort I don't; Ava in nothing.
            let school = UUID(); let peer = UUID()
            // Names are E2EE at rest (migration 0020): the read carries ciphertext or a
            // nameNeedsBackfill flag. The rig seeds legacy rows (nameNeedsBackfill: true, nil
            // ciphertext) so the model resolves names from the LOCAL roster it seeded above.
            // Click names are also E2EE at rest (migration 0023). The rig has no crypto, so it seeds the
            // readable name into the non-PII placeholder field, which the model falls back to when its
            // decrypt yields nil (the rig's clean-screenshot path) — so the pills show the real names.
            let rows = [
                PersonClickExposureRow(personID: mia.id, personNameCiphertextBase64: nil, nameNeedsBackfill: true,
                                       clickID: school, clickNamePlaceholder: "Greenfield 3B",
                                       clickNameCiphertextBase64: nil, clickNameNeedsBackfill: true,
                                       clickCategory: .school, optinState: .approved, iAdmin: true),
                PersonClickExposureRow(personID: leo.id, personNameCiphertextBase64: nil, nameNeedsBackfill: true,
                                       clickID: peer, clickNamePlaceholder: "Saturday football",
                                       clickNameCiphertextBase64: nil, clickNameNeedsBackfill: true,
                                       clickCategory: .peer, optinState: .pending, iAdmin: false),
            ]
            exposureApi = SeededExposureApi(rows: rows)
            store = roster
        } catch {
            print("[RosterExposureRig] seed failed: \(error)")
        }
    }

    /// A `RosterAuthority` over the rig's throwaway store, cached so the same instance is handed to the
    /// environment on every body re-eval (a new one each time would thrash `@EnvironmentObject`). The
    /// server seams are no-ops: the rig never signs in, never rehydrates, and never deletes, so the
    /// authority just republishes the seeded store.
    private var cachedAuthority: RosterAuthority?
    func authority(over store: RosterStore) -> RosterAuthority {
        if let cachedAuthority { return cachedAuthority }
        let authority = RosterAuthority(
            store: store,
            tombstone: DeletionTombstone(fileURL: FileManager.default.temporaryDirectory
                .appendingPathComponent("roster-exposure-rig-tombstone-\(UUID().uuidString).json")),
            deleteApi: NoopDeletionApi())
        cachedAuthority = authority
        return authority
    }

    /// One seeded capture: a real 512-d embedding (a single non-zero so the L2 norm is well-defined).
    /// `try!` is honest here — `values` is a statically-built 512-element array, so the dimension
    /// check can never fail; this is a dev-only seeding rig.
    private static func capture(seed: Float) -> QualityCapture {
        var values = [Float](repeating: 0, count: Embedding.dimension)
        values[0] = seed
        return QualityCapture(pose: EnrolmentPose.straight.name,
                              embedding: try! Embedding(values: values), score: 0.8,
                              yaw: 0, pitch: 0, variant: nil)
    }
}

/// A deterministic fake exposure read returning the seeded rows.
private final class SeededExposureApi: PeopleExposureReadApi, @unchecked Sendable {
    let rows: [PersonClickExposureRow]
    init(rows: [PersonClickExposureRow]) { self.rows = rows }
    func listMyPeopleClickExposure() async throws -> [PersonClickExposureRow] { rows }
}

/// The placeholder before seeding completes (returns nothing).
private final class EmptyExposureApi: PeopleExposureReadApi, @unchecked Sendable {
    func listMyPeopleClickExposure() async throws -> [PersonClickExposureRow] { [] }
}

/// A no-op server purge for the rig (the rig never deletes; this just keeps it off `Backend.api`).
private final class NoopDeletionApi: PersonDeletionApi, @unchecked Sendable {
    func deletePerson(personID: UUID) async throws {}
}
#endif
