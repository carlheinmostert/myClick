import XCTest
@testable import MyClick

/// The per-photo top-right state mnemonic resolver (`StreamPhotoCornerState.resolve`): unseen → dot,
/// seen → heart, hidden → heart + crossed-eye. Pure logic, no SwiftUI host — the single seam the grid, the
/// feed/1-up, and the thumb all render from, so a photo's state reads identically everywhere.
final class StreamPhotoCornerStateTests: XCTestCase {

    func test_unseen_whenInboundNewAndNotHidden() {
        XCTAssertEqual(StreamPhotoCornerState.resolve(isHidden: false, isUnseen: true), .unseen,
                       "an inbound-unseen photo shows the white dot")
    }

    func test_seen_whenNotUnseenAndNotHidden() {
        XCTAssertEqual(StreamPhotoCornerState.resolve(isHidden: false, isUnseen: false), .seen,
                       "a seen / loved / outbound photo shows the heart in the same slot the dot vacated")
    }

    func test_hidden_wins_overUnseen() {
        XCTAssertEqual(StreamPhotoCornerState.resolve(isHidden: true, isUnseen: true), .hidden,
                       "hidden takes precedence — heart + crossed-eye — even if the unseen flag is stale-true")
    }

    func test_hidden_wins_whenSeen() {
        XCTAssertEqual(StreamPhotoCornerState.resolve(isHidden: true, isUnseen: false), .hidden,
                       "a hidden photo shows the heart + crossed-eye regardless of seen state")
    }

    func test_dotAndHeartAreMutuallyExclusive_shareTheSlot() {
        // The whole point of the mnemonic: for a non-hidden photo the dot shows before seen and the heart after,
        // never both — the resolver returns exactly one of `.unseen` / `.seen`.
        XCTAssertEqual(StreamPhotoCornerState.resolve(isHidden: false, isUnseen: true), .unseen)
        XCTAssertEqual(StreamPhotoCornerState.resolve(isHidden: false, isUnseen: false), .seen)
        XCTAssertNotEqual(StreamPhotoCornerState.resolve(isHidden: false, isUnseen: true),
                          StreamPhotoCornerState.resolve(isHidden: false, isUnseen: false))
    }
}
