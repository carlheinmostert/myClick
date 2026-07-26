import NotificationCryptoKit
import XCTest
@testable import MyClick

/// A blob sealed under a RETIRED world (a pre-reset dump whose group key still collides) is correctly refused
/// by `StreamEnvelopeCrypto.Error.worldMismatch`. These tests pin that this refusal is classified as its OWN
/// `StreamRelayError.retiredWorld` case with a gentle, accurate line — NOT collapsed into the misleading
/// "couldn't decrypt — wrong or missing key" surface — while a genuine decrypt failure keeps its current copy.
/// This is an error-CLASSIFICATION + copy contract only; no crypto or enforcement behaviour is under test here.
final class StreamRetiredWorldWordingTests: XCTestCase {

    // MARK: - Classification: worldMismatch → .retiredWorld, everything else → .cannotDecrypt

    func test_classifyDecryptFailure_worldMismatch_mapsToRetiredWorld() {
        let classified = StreamRelayError.classifyDecryptFailure(StreamEnvelopeCrypto.Error.worldMismatch)
        XCTAssertEqual(classified, .retiredWorld,
                       "A retired-world refusal must NOT be collapsed into .cannotDecrypt")
    }

    func test_classifyDecryptFailure_genuineDecryptFailure_staysCannotDecrypt() {
        // A real wrong/missing-key or AEAD failure — anything that is NOT worldMismatch — stays .cannotDecrypt.
        XCTAssertEqual(
            StreamRelayError.classifyDecryptFailure(StreamEnvelopeCrypto.Error.authenticationFailed),
            .cannotDecrypt)
        XCTAssertEqual(
            StreamRelayError.classifyDecryptFailure(StreamEnvelopeCrypto.Error.invalidRecord),
            .cannotDecrypt)

        struct SomeOtherError: Error {}
        XCTAssertEqual(StreamRelayError.classifyDecryptFailure(SomeOtherError()), .cannotDecrypt)
    }

    // MARK: - Copy: the retired-world line is gentle + accurate; the wrong-key line is unchanged

    func test_describeDownloadError_retiredWorld_isGentleAndAccurate() {
        let copy = StreamViewModel.describeDownloadError(StreamRelayError.retiredWorld)
        XCTAssertEqual(copy, "from before a reset — no longer viewable")
        // It must NOT accuse the user of a key problem the way the decrypt line does.
        XCTAssertFalse(copy.lowercased().contains("decrypt"))
        XCTAssertFalse(copy.lowercased().contains("key"))
    }

    func test_describeDownloadError_cannotDecrypt_keepsExistingWording() {
        XCTAssertEqual(StreamViewModel.describeDownloadError(StreamRelayError.cannotDecrypt),
                       "couldn't decrypt this photo — wrong or missing key")
    }
}
