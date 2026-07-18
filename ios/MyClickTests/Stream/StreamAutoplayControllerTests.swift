import XCTest
@testable import MyClick

/// S1 — the CONTROLLER wiring for the tap-to-play gate. `StreamAutoplayPolicy` already has the pure contract
/// pinned (a forced tap with autoplay off plays ONLY that cell); this exercises the REAL controller path
/// (`requestPlay`), which must carry the SAME `autoplayEnabled` gate `updateCandidates` computes into the
/// policy. Without the wiring the policy defaults `autoplayEnabled: true` and its idle-slot-fill clause adds a
/// neighbour video — a second player starting when autoplay is off. This test FAILS if `requestPlay` drops the
/// `autoplayEnabled:` argument.
@MainActor
final class StreamAutoplayControllerTests: XCTestCase {

    // `StreamViewModel.autoplayEnabled`'s didSet PERSISTS to UserDefaults.standard (the Settings toggle is a
    // standing preference). So `model.autoplayEnabled = false` below leaks `stream.autoplay = false` into the
    // shared defaults; without this restore it poisons every later test that builds a model expecting the
    // default-on (e.g. StreamGridViewTests' autoplay-slot preconditions). Reset to the default around each test.
    override func setUp() {
        super.setUp()
        AppSettings.storeStreamAutoplay(AppSettings.streamAutoplayDefault)
    }

    override func tearDown() {
        AppSettings.storeStreamAutoplay(AppSettings.streamAutoplayDefault)
        super.tearDown()
    }

    private func makeModel() -> StreamViewModel {
        StreamViewModel(api: CountingFakeRelay(entries: []), readState: ReadStateStore())
    }

    func test_requestPlay_autoplayOff_playsOnlyTheTappedCell_noNeighbour() {
        let model = makeModel()
        model.autoplayEnabled = false
        let controller = StreamAutoplayController()
        controller.model = model

        let tapped = UUID()
        let neighbour = UUID()

        // Enter an autoplay zone with two on-screen motion candidates. Autoplay is OFF, so no cell earns a slot
        // from visibility alone — the grid stays still.
        controller.updateCandidates([.init(id: tapped, visibility: 1.0, isVideo: true),
                                     .init(id: neighbour, visibility: 0.9, isVideo: true)],
                                    zoneActive: true)
        XCTAssertTrue(controller.currentTarget.isEmpty,
                      "autoplay off ⇒ visibility earns no slot; nothing is targeted before the tap")

        // A deliberate tap forces exactly the tapped cell. With autoplay off it must be the ONLY target — slot 2
        // stays idle (no neighbour video is filled in beside it).
        controller.requestPlay(tapped)
        XCTAssertEqual(controller.currentTarget, [tapped],
                       "a forced tap with autoplay off plays ONLY the tapped cell; the neighbour is NOT started")
    }
}
