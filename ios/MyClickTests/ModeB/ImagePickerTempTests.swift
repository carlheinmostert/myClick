import XCTest
import UIKit
import UniformTypeIdentifiers
@testable import MyClick

/// The Files pickers' temp-copy lifecycle (AN3/OCD60). iOS's `asCopy: true` document picker hands the
/// delegate app-OWNED cleartext copies of every picked original — and never deletes them. These tests
/// pin the holder-side half of the fix without presenting any UI: the coordinators are constructed
/// directly and handed planted files, exactly the URLs a real pick would deliver.
///
///   - `ModeBImportTemp`: mint (owned prefix, no collisions, sweep-recognisable), claim (move +
///     harden), and the failed-move fallback that keeps the DELIVERED URL tracked.
///   - `FilesImportPicker.Coordinator`: claims every copy, `decode` deletes eagerly after the read
///     (success and failure alike), `cleanup` deletes the remainder.
///   - `FilesDataPicker.Coordinator`: drains bytes and deletes every copy before the delegate returns.
///
/// The launch-sweep backstop for a crash-stranded copy is pinned in `LightTablePlaybackTempTests`.
@MainActor
final class ImagePickerTempTests: XCTestCase {
    /// Stands in for the system-owned landing spot a real pick delivers its copies into.
    private var inbox: URL!
    /// Where claimed copies land (production uses `temporaryDirectory`; a private directory per test
    /// here, so the assertions can enumerate it exactly).
    private var claimed: URL!

    override func setUpWithError() throws {
        inbox = FileManager.default.temporaryDirectory
            .appendingPathComponent("modeb-picker-inbox-\(UUID().uuidString)")
        claimed = FileManager.default.temporaryDirectory
            .appendingPathComponent("modeb-picker-claimed-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: claimed, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: inbox)
        try? FileManager.default.removeItem(at: claimed)
    }

    private func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

    /// A real decodable PNG, so `decode` exercises the true read + `ImageDecoding.decode` path.
    private func pngData(side: Int = 8) -> Data {
        let cs = CGColorSpaceCreateDeviceGray()
        let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side,
                            space: cs, bitmapInfo: CGImageAlphaInfo.none.rawValue)!
        ctx.fill(CGRect(x: 0, y: 0, width: side, height: side))
        return UIImage(cgImage: ctx.makeImage()!).pngData()!
    }

    @discardableResult
    private func plant(_ name: String, contents: Data? = nil) throws -> URL {
        let url = inbox.appendingPathComponent(name)
        try (contents ?? pngData()).write(to: url)
        return url
    }

    private func claimedNames() throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: claimed.path).sorted()
    }

    /// A picker VC for the delegate call's first argument; never presented.
    private func pickerVC() -> UIDocumentPickerViewController {
        UIDocumentPickerViewController(forOpeningContentTypes: [.image], asCopy: true)
    }

    // MARK: - ModeBImportTemp: mint / claim / harden

    func test_mint_usesTheOwnedPrefix_neverCollides_andIsSweepRecognisable() {
        let names = (0..<64).map { _ in
            ModeBImportTemp.url(pathExtension: "jpg", in: claimed).lastPathComponent
        }
        XCTAssertEqual(Set(names).count, names.count, "a minted Mode B temp path repeated")
        XCTAssertTrue(names.allSatisfy { $0.hasPrefix(ModeBImportTemp.filenamePrefix) })
        // The whole point of the owned prefix: a copy stranded by a crash must be RECOGNISABLE to the
        // one launch reaper.
        XCTAssertTrue(names.allSatisfy { LightTablePlaybackTemp.isOurs($0) },
                      "the launch sweep would not recognise a stranded Mode B copy")
    }

    func test_claim_movesTheCopyIntoTheOwnedNamespace() throws {
        let original = try plant("holiday.png")
        let tracked = ModeBImportTemp.claim(original, in: claimed)
        XCTAssertFalse(exists(original), "the delivered copy must not stay behind at the delivered path")
        XCTAssertTrue(exists(tracked))
        XCTAssertTrue(tracked.lastPathComponent.hasPrefix(ModeBImportTemp.filenamePrefix))
        XCTAssertEqual(tracked.pathExtension, "png")
    }

    func test_claim_hardensTheClaimedCopy() throws {
        let original = try plant("a.png")
        let tracked = ModeBImportTemp.claim(original, in: claimed)
        let values = try tracked.resourceValues(forKeys: [.isExcludedFromBackupKey])
        XCTAssertEqual(values.isExcludedFromBackup, true,
                       "a cleartext picked copy must never ride a backup")
        // Complete file protection is ALSO set by `claim` (`FileManager.setAttributes`, `.protectionKey`),
        // but the simulator's host filesystem does not carry iOS content-protection classes: a read-back
        // under XCTest reports the default class (`completeUntilFirstUserAuthentication`) regardless of
        // what was set. Asserting on it here would pin the simulator's limitation, not the behaviour —
        // device-only truth, and deliberately not asserted weakly (accepting either class proves nothing).
    }

    func test_claim_failedMove_keepsTheDeliveredURLTracked() throws {
        let original = try plant("stubborn.png")
        let missing = claimed.appendingPathComponent("no-such-dir")
        let tracked = ModeBImportTemp.claim(original, in: missing)
        XCTAssertEqual(tracked, original,
                       "a failed move must fall back to tracking the DELIVERED URL — never an untracked cleartext copy")
        XCTAssertTrue(exists(original))
    }

    // MARK: - FilesImportPicker coordinator lifecycle (no UI presented)

    func test_filesImportPicker_claimsEveryCopy_decodeDeletesEagerly_cleanupDeletesTheRest() async throws {
        let a = try plant("a.png")
        let b = try plant("b.png")
        let c = try plant("c.png")
        var batch: ModeBImportBatch?
        let coordinator = FilesImportPicker.Coordinator(onPicked: { batch = $0 }, movingInto: claimed)
        coordinator.documentPicker(pickerVC(), didPickDocumentsAt: [a, b, c])
        let picked = try XCTUnwrap(batch)
        XCTAssertEqual(picked.count, 3)
        // Every delivered copy is claimed out of the delivered location, into the owned namespace.
        XCTAssertFalse(exists(a))
        XCTAssertFalse(exists(b))
        XCTAssertFalse(exists(c))
        XCTAssertEqual(try claimedNames().count, 3)
        XCTAssertTrue(try claimedNames().allSatisfy { $0.hasPrefix(ModeBImportTemp.filenamePrefix) })
        // Decode index 0: hands the importer a real image AND deletes that one copy — read once, gone.
        let image = await picked.decode(0)
        XCTAssertNotNil(image, "decode must still hand the importer the picked image")
        XCTAssertEqual(try claimedNames().count, 2,
                       "the decoded photo's copy must be deleted the moment it is read")
        // Cleanup: the remainder (photos never reached — a blocked gate, a cancel) goes too.
        picked.cleanup()
        XCTAssertEqual(try claimedNames(), [], "cleanup left tracked copies behind")
    }

    func test_filesImportPicker_decodeDeletesTheCopy_evenWhenTheBytesDoNotDecode() async throws {
        let junk = try plant("junk.png", contents: Data("not an image".utf8))
        var batch: ModeBImportBatch?
        let coordinator = FilesImportPicker.Coordinator(onPicked: { batch = $0 }, movingInto: claimed)
        coordinator.documentPicker(pickerVC(), didPickDocumentsAt: [junk])
        let picked = try XCTUnwrap(batch)
        let image = await picked.decode(0)
        XCTAssertNil(image)   // that one photo fails closed, as ever
        XCTAssertEqual(try claimedNames(), [],
                       "a failed decode must still delete the copy — it served its one purpose")
    }

    func test_filesImportPicker_failedClaim_stillDeletesTheOriginalOnCleanup() throws {
        let original = try plant("kept.png")
        let missing = claimed.appendingPathComponent("no-such-dir")
        var batch: ModeBImportBatch?
        let coordinator = FilesImportPicker.Coordinator(onPicked: { batch = $0 }, movingInto: missing)
        coordinator.documentPicker(pickerVC(), didPickDocumentsAt: [original])
        let picked = try XCTUnwrap(batch)
        XCTAssertEqual(picked.count, 1)
        XCTAssertTrue(exists(original),
                      "pre-cleanup, the failed-move copy is still on disk at its delivered URL (tracked)")
        picked.cleanup()
        XCTAssertFalse(exists(original),
                       "a failed move must never mean an undeleted cleartext copy")
    }

    // MARK: - FilesDataPicker (provenance report): drain and delete before the delegate returns

    func test_filesDataPicker_readsTheBytes_thenDeletesEveryCopy_beforeTheDelegateReturns() throws {
        let a = try plant("a.png")
        let b = try plant("b.bin", contents: Data("raw bytes, still readable".utf8))
        var datas: [Data]?
        let coordinator = FilesDataPicker.Coordinator(onPicked: { datas = $0 })
        coordinator.documentPicker(pickerVC(), didPickDocumentsAt: [a, b])
        XCTAssertEqual(datas?.count, 2)   // the report reads raw bytes, not decoded images
        XCTAssertFalse(exists(a), "the report picker's copy outlived the delegate")
        XCTAssertFalse(exists(b), "the report picker's copy outlived the delegate")
    }
}
