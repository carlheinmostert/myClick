import XCTest
import CoreGraphics
import CryptoKit
import RecognitionKit
@testable import MyClick

final class RosterStoreTests: XCTestCase {
    /// Each test gets its own keychain account so the keychain-stored roster key is isolated
    /// and removed in tearDown — no cross-test bleed, no leftover keychain items.
    private var cryptoKeys: [RosterCryptoKey] = []

    override func tearDown() {
        cryptoKeys.forEach { $0.deleteStoredKey() }
        cryptoKeys.removeAll()
        super.tearDown()
    }

    private func isolatedCryptoKey() -> RosterCryptoKey {
        // Force the bare-key path: the simulator has no Secure Enclave, and these tests
        // deliberately exercise the keychain-key path (the SE-wrapping path is device-only).
        let k = RosterCryptoKey(account: "test." + UUID().uuidString, forceBareKey: true)
        cryptoKeys.append(k)
        return k
    }

    private func tempURL() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json")
    }

    private func tempStore(at url: URL? = nil) -> RosterStore {
        RosterStore(fileURL: url ?? tempURL(), cryptoKey: isolatedCryptoKey())
    }

    private func capture(_ value: Float, pose: String = "straight") -> QualityCapture {
        QualityCapture(pose: pose, embedding: try! Embedding(values: (0..<512).map { _ in value }),
                       score: -1, yaw: 0, pitch: 0)
    }

    private func person(_ name: String) -> EnrolledPerson {
        EnrolledPerson(name: name, captures: [capture(0.1)])
    }

    func test_persistsAndReloads() throws {
        let url = tempURL()
        let crypto = isolatedCryptoKey()
        let s1 = RosterStore(fileURL: url, cryptoKey: crypto)
        try s1.add(person("A"))
        // A second instance over the same file + same keychain key must decrypt it back.
        let s2 = RosterStore(fileURL: url, cryptoKey: crypto)
        XCTAssertEqual(s2.all().map(\.name), ["A"])
    }

    func test_renameAndDelete() throws {
        let s = tempStore()
        let p = person("A")
        try s.add(p)
        try s.rename(p.id, to: "Annie")
        XCTAssertEqual(s.all().first?.name, "Annie")
        try s.delete(p.id)
        XCTAssertTrue(s.all().isEmpty)
    }

    func test_replaceTemplates_overwritesInPlaceKeepingIdAndName() throws {
        let s = tempStore()
        let p = person("A")
        try s.add(p)
        let fresh = (0..<6).map { i in capture(Float(i)) }
        try s.replaceTemplates(p.id, with: fresh)
        let stored = s.all().first
        XCTAssertEqual(stored?.id, p.id, "recapture keeps the same person id")
        XCTAssertEqual(stored?.name, "A", "recapture leaves the name untouched")
        XCTAssertEqual(stored?.captures.count, 6, "the captures were replaced wholesale")
    }

    func test_replaceTemplates_unknownIdIsNoOp() throws {
        let s = tempStore()
        try s.add(person("A"))
        // No exception-driven control flow: replacing an unknown id silently does nothing.
        try s.replaceTemplates(UUID(), with: [capture(0.2)])
        XCTAssertEqual(s.all().count, 1)
        XCTAssertEqual(s.all().first?.captures.count, 1, "the existing person is untouched")
    }

    // MARK: - renameVariant (the person card's inline look rename, item 53)

    private func variantCapture(_ value: Float, pose: String, variant: String?) -> QualityCapture {
        QualityCapture(pose: pose, embedding: try! Embedding(values: (0..<512).map { _ in value }),
                       score: 0.8, yaw: 0, pitch: 0, variant: variant)
    }

    func test_renameVariant_retagsOnlyThatSet_keepingIdsAndOtherSets() throws {
        let s = tempStore()
        let glassesID = UUID()
        let p = EnrolledPerson(name: "A", captures: [
            variantCapture(0.1, pose: "straight", variant: nil),                       // bare
            QualityCapture(id: glassesID, pose: "straight",
                           embedding: try! Embedding(values: (0..<512).map { _ in Float(0.2) }),
                           score: 0.8, yaw: 0, pitch: 0, variant: "New look"),         // the look to rename
        ])
        try s.add(p)
        try s.renameVariant(personID: p.id, from: "New look", to: "Reading glasses")
        let stored = s.all().first
        XCTAssertEqual(stored?.eyewearVariants, ["Reading glasses"], "the look's label moved")
        let renamed = stored?.captures.first { $0.id == glassesID }
        XCTAssertEqual(renamed?.variant, "Reading glasses", "the captured look kept its id, only the label changed")
        XCTAssertEqual(renamed?.score, 0.8, "the capture's other fields are untouched")
        XCTAssertTrue(stored?.captures.contains { $0.variant == nil } ?? false, "the bare set rides untouched")
    }

    func test_renameVariant_clashWithAnotherLook_throwsAndTouchesNothing() throws {
        let s = tempStore()
        let p = EnrolledPerson(name: "A", captures: [
            variantCapture(0.1, pose: "straight", variant: "Reading glasses"),
            variantCapture(0.2, pose: "straight", variant: "Sunglasses"),
        ])
        try s.add(p)
        XCTAssertThrowsError(
            try s.renameVariant(personID: p.id, from: "Sunglasses", to: "Reading glasses"),
            "renaming a look onto another existing look's name must fail loud, never merge two looks"
        ) { error in
            XCTAssertTrue(error is RosterStore.VariantNameClashError)
        }
        XCTAssertEqual(s.all().first?.eyewearVariants.sorted(), ["Reading glasses", "Sunglasses"],
                       "the failed rename touched nothing")
    }

    func test_renameVariant_toOwnName_isIdempotentNoOp() throws {
        let s = tempStore()
        let p = EnrolledPerson(name: "A", captures: [
            variantCapture(0.1, pose: "straight", variant: "Reading glasses"),
        ])
        try s.add(p)
        // Renaming a look to its own current name is a no-op, never a self-clash.
        try s.renameVariant(personID: p.id, from: "Reading glasses", to: "Reading glasses")
        XCTAssertEqual(s.all().first?.eyewearVariants, ["Reading glasses"])
    }

    func test_renameVariant_unknownPerson_isNoOp() throws {
        let s = tempStore()
        try s.add(person("A"))
        try s.renameVariant(personID: UUID(), from: "x", to: "y")   // no throw, no change
        XCTAssertEqual(s.all().count, 1)
    }

    // MARK: - Upsert (idempotent enrolment auto-save)

    func test_upsert_newIdAppends() throws {
        let s = tempStore()
        let p = person("A")
        try s.upsert(p)
        XCTAssertEqual(s.all().map(\.name), ["A"], "upsert with a new id appends the person")
        XCTAssertEqual(s.all().count, 1)
    }

    func test_upsert_existingIdReplacesCapturesAndNameInPlace_noDuplicate() throws {
        let s = tempStore()
        let original = EnrolledPerson(name: "A", captures: [capture(0.1)])
        try s.upsert(original)

        // Same id, different name + a fuller capture set: replace in place, no second record.
        let fresh = (0..<6).map { i in capture(Float(i)) }
        let updated = EnrolledPerson(id: original.id, name: "Annie", captures: fresh)
        try s.upsert(updated)

        XCTAssertEqual(s.all().count, 1, "upsert by an existing id never creates a duplicate")
        let stored = s.all().first
        XCTAssertEqual(stored?.id, original.id, "the id is preserved")
        XCTAssertEqual(stored?.name, "Annie", "the name is replaced in place")
        XCTAssertEqual(stored?.captures.count, 6, "the captures are replaced wholesale")
    }

    func test_upsert_repeatedSameIdYieldsSingleRecord() throws {
        // Mirrors the auto-save triggers: completion, Next, leave all commit the same stable id.
        let s = tempStore()
        let p = EnrolledPerson(name: "A", captures: [capture(0.1)])
        try s.upsert(p)
        try s.upsert(EnrolledPerson(id: p.id, name: "A", captures: [capture(0.2), capture(0.3)]))
        try s.upsert(EnrolledPerson(id: p.id, name: "A", captures: [capture(0.4)]))
        XCTAssertEqual(s.all().count, 1, "committing the same person three times leaves one record")
        XCTAssertEqual(s.all().first?.captures.count, 1, "the latest commit wins")
    }

    func test_upsert_persistsAcrossInstances() throws {
        let url = tempURL()
        let crypto = isolatedCryptoKey()
        let s1 = RosterStore(fileURL: url, cryptoKey: crypto)
        let p = person("A")
        try s1.upsert(p)
        // A fresh instance over the same file + key reads the upserted person back.
        let s2 = RosterStore(fileURL: url, cryptoKey: crypto)
        XCTAssertEqual(s2.all().map(\.name), ["A"])
    }

    #if MYCLICK_DEVELOPER
    /// BUG 2: `usePerAccountFile` swaps the store to a DIFFERENT account's roster file and re-reads
    /// `people` from it synchronously, so a switch shows the NEW account's people — never the previous
    /// account's stale set. Two files in the same directory under the same device key (the dev rig's
    /// per-account partition is the FILE, not the key); switching between them must flip `all()`.
    func test_usePerAccountFile_reloadsFromTheNewFile_immediately() throws {
        let crypto = isolatedCryptoKey()
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let fileA = dir.appendingPathComponent("roster-A.json")
        let fileB = dir.appendingPathComponent("roster-B.json")

        // Seed account A's and account B's files with distinct people.
        let seedA = RosterStore(fileURL: fileA, cryptoKey: crypto)
        try seedA.add(person("Account A person"))
        let seedB = RosterStore(fileURL: fileB, cryptoKey: crypto)
        try seedB.add(person("Account B person"))

        // Start the shared store on A, then re-point to B: `all()` must flip at once (no stale A).
        let shared = RosterStore(fileURL: fileA, cryptoKey: crypto)
        XCTAssertEqual(shared.all().map(\.name), ["Account A person"])
        shared.usePerAccountFile(named: "roster-B.json")
        XCTAssertEqual(shared.all().map(\.name), ["Account B person"],
                       "After re-pointing, the store must reflect the NEW account's people immediately — no stale read.")
        // And back to A is symmetric (a switch BACK shows A again).
        shared.usePerAccountFile(named: "roster-A.json")
        XCTAssertEqual(shared.all().map(\.name), ["Account A person"])
    }
    #endif

    func test_upsert_refusesWhenLoadFailureIsSet_failLoud() throws {
        // The fail-loud guard is preserved: an unreadable-but-present roster must never be clobbered by an
        // upsert. Seal under one key, reopen under a stranger key (loadFailure set), then upsert must throw.
        let url = tempURL()
        let writer = RosterStore(fileURL: url, cryptoKey: isolatedCryptoKey())
        try writer.add(person("Original"))
        let originalBytes = try Data(contentsOf: url)

        let store = RosterStore(fileURL: url, cryptoKey: isolatedCryptoKey())
        XCTAssertTrue(store.hasUnreadableRoster, "the present-but-undecodable roster is flagged")
        XCTAssertThrowsError(try store.upsert(person("WouldClobber")),
                             "upsert over an unreadable roster must fail loud, not silently overwrite it")
        XCTAssertEqual(try Data(contentsOf: url), originalBytes,
                       "after the refused upsert the original bytes are still intact")

        // Clean up the preserved-aside copy this test created.
        let asideFiles = try FileManager.default
            .contentsOfDirectory(at: url.deletingLastPathComponent(), includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.contains(".unreadable-") }
        for f in asideFiles { try? FileManager.default.removeItem(at: f) }
    }

    // MARK: - Append correction (PROTOCOL §4.7, deliberate-correction enrolment / slice d1)

    /// A 512-d embedding seeded so distinct seeds give distinct vectors (mirrors the matcher tests' helper).
    private func embedding(_ seed: Float) -> Embedding {
        try! Embedding(values: (0..<512).map { sin(Float($0) * 0.01 + seed) })
    }

    func test_appendCorrection_appendsTaggedCorrectionToExistingPerson() throws {
        let s = tempStore()
        let p = person("A")  // one base capture
        try s.add(p)
        try s.appendCorrection(toPersonID: p.id, embedding: embedding(1.0),
                               pose: "left", score: 0.8, yaw: 0.3, pitch: 0, variant: nil, occludesEyes: false)
        let stored = try XCTUnwrap(s.all().first)
        XCTAssertEqual(stored.captures.count, 2, "the correction is appended to the existing capture set")
        let correction = try XCTUnwrap(stored.captures.first { $0.pose == "left" })
        XCTAssertTrue(correction.isCorrection, "the appended capture is stamped as a correction")
        XCTAssertEqual(correction.score, 0.8, accuracy: 1e-9)
    }

    func test_appendCorrection_stampsIsCorrectionEvenIfPassedFlagWereWrong() throws {
        // The method ALWAYS stamps isCorrection = true (it builds the capture from pieces), so a correction
        // can never be smuggled in as a sweep capture and dodge the stricter matcher bar.
        let s = tempStore()
        let p = person("A")
        try s.add(p)
        try s.appendCorrection(toPersonID: p.id, embedding: embedding(2.0),
                               pose: "right", score: 0.9, yaw: 0, pitch: 0, variant: nil, occludesEyes: false)
        let correction = try XCTUnwrap(s.all().first?.captures.first { $0.pose == "right" })
        XCTAssertTrue(correction.isCorrection)
    }

    func test_appendCorrection_unknownPersonThrows_neverMints() throws {
        // §4.7: correction can NEVER mint a new person. An unknown id must throw and leave the roster untouched.
        let s = tempStore()
        try s.add(person("A"))
        let countBefore = s.all().count
        XCTAssertThrowsError(
            try s.appendCorrection(toPersonID: UUID(), embedding: embedding(3.0),
                                   pose: "straight", score: 0.9, yaw: 0, pitch: 0, variant: nil, occludesEyes: false),
            "a correction targeting an unknown person id must throw, never create a person"
        ) { error in
            XCTAssertTrue(error is RosterStore.UnknownPersonError, "the error names the no-mint invariant")
        }
        XCTAssertEqual(s.all().count, countBefore, "no new person was minted")
        XCTAssertEqual(s.all().first?.captures.count, 1, "the existing person is untouched")
    }

    func test_appendCorrection_lowScoreCropIsRefused_qualityGate() throws {
        // §4.7 step 2: a poor crop must be refused (a loud throw), so a bad capture cannot poison the set.
        let s = tempStore()
        let p = person("A")
        try s.add(p)
        let poorScore = RosterStore.correctionQualityGate - 0.01
        XCTAssertThrowsError(
            try s.appendCorrection(toPersonID: p.id, embedding: embedding(4.0),
                                   pose: "left", score: poorScore, yaw: 0, pitch: 0, variant: nil, occludesEyes: false),
            "a sub-gate crop must be refused, not silently skipped"
        ) { error in
            XCTAssertTrue(error is RosterStore.CorrectionQualityError, "the refusal names the quality gate")
        }
        XCTAssertEqual(s.all().first?.captures.count, 1, "the set is unchanged after a refused correction")
    }

    func test_appendCorrection_unscoredCropIsRefused() throws {
        // The -1 unknown-score sentinel must NOT pass the gate: a correction is a deliberately-chosen, live
        // crop, so we require a real measurement that clears the gate.
        let s = tempStore()
        let p = person("A")
        try s.add(p)
        XCTAssertThrowsError(
            try s.appendCorrection(toPersonID: p.id, embedding: embedding(5.0),
                                   pose: "left", score: -1, yaw: 0, pitch: 0, variant: nil, occludesEyes: false))
        XCTAssertEqual(s.all().first?.captures.count, 1, "an unscored crop is refused")
    }

    func test_appendCorrection_prunesToBestCorrectionPerCell() throws {
        // Correcting the SAME (pose, variant) cell twice keeps only the higher-score correction — within
        // the correction class the best composite score wins the cell's CORRECTION seat (PROTOCOL §4.7).
        let s = tempStore()
        let p = EnrolledPerson(name: "A", captures: [])  // start empty so the cell math is unambiguous
        try s.add(p)
        try s.appendCorrection(toPersonID: p.id, embedding: embedding(6.0),
                               pose: "down", score: 0.6, yaw: 0, pitch: -0.3, variant: nil, occludesEyes: false)
        try s.appendCorrection(toPersonID: p.id, embedding: embedding(7.0),
                               pose: "down", score: 0.9, yaw: 0, pitch: -0.3,
                               variant: nil, occludesEyes: false)  // same cell, higher score
        let stored = try XCTUnwrap(s.all().first)
        XCTAssertEqual(stored.captures.count, 1, "two corrections of one cell collapse to the best")
        let keptScore = try XCTUnwrap(stored.captures.first?.score)
        XCTAssertEqual(keptScore, 0.9, accuracy: 1e-9, "the higher-score capture is kept")
    }

    func test_appendCorrection_weakerCorrectionSurvivesAlongsideTheCellsSweep() throws {
        // THE CORE OF ITEM 8 at the store seam: the cell's sweep capture outscores the incoming
        // correction on photo quality, yet the correction lands and BOTH survive — the §4.7 two-seat
        // budget (best sweep + best correction) means the proven-unrepresentative photo-score proxy can
        // no longer silently discard direct recognisability evidence.
        let s = tempStore()
        let strongSweep = QualityCapture(pose: "downLeft", embedding: embedding(70),
                                         score: 0.95, yaw: -0.3, pitch: -0.2)
        let p = EnrolledPerson(name: "A", captures: [strongSweep])
        try s.add(p)
        let landedID = try s.appendCorrection(toPersonID: p.id, embedding: embedding(71),
                                              pose: "downLeft", score: 0.6, yaw: -0.3, pitch: -0.2,
                                              variant: nil, occludesEyes: false)
        XCTAssertNotNil(landedID, "the weaker-scored correction LANDS (it has its own seat)")
        let stored = try XCTUnwrap(s.all().first)
        XCTAssertEqual(stored.captures.count, 2, "the cell holds both seats: sweep AND correction")
        XCTAssertTrue(stored.captures.contains { $0.id == strongSweep.id },
                      "the sweep capture is untouched — a correction never evicts a sweep")
        XCTAssertTrue(stored.captures.contains { $0.id == landedID && $0.isCorrection })
    }

    func test_appendCorrection_capNeverEvictsPerCellBests() throws {
        // CELL-PROTECTED CAP (PROTOCOL §4.7): three distinct cells at cap 3 — appending a 4th-cell
        // correction evicts NOTHING. Every capture is its cell's sole best, so cell representation wins
        // over the cap; the cap binds only on surplus beyond the per-cell bests.
        let s = tempStore()
        let captures = [
            QualityCapture(pose: "a", embedding: embedding(10), score: 0.5, yaw: 0, pitch: 0),
            QualityCapture(pose: "b", embedding: embedding(11), score: 0.6, yaw: 0, pitch: 0),
            QualityCapture(pose: "c", embedding: embedding(12), score: 0.7, yaw: 0, pitch: 0),
        ]
        let p = EnrolledPerson(name: "A", captures: captures)
        try s.add(p)
        try s.appendCorrection(toPersonID: p.id, embedding: embedding(13),
                               pose: "d", score: 0.8, yaw: 0, pitch: 0,
                               variant: nil, occludesEyes: false, maxCaptures: 3)
        let stored = try XCTUnwrap(s.all().first)
        XCTAssertEqual(stored.captures.count, 4, "no per-cell best is ever evicted by the cap")
        XCTAssertEqual(Set(stored.captures.map(\.pose)), ["a", "b", "c", "d"],
                       "all four cells stay represented")
    }

    func test_appendCorrection_capBoundsLegacySurplus() throws {
        // The cap still binds — on SURPLUS. A migrated person with 4 legacy captures (collapse-exempt, all
        // sharing the sentinel cell) corrected at cap 4: the protected legacy best (the first — equal -1
        // scores tie-keep-first) and the correction survive; one surplus legacy (the latest) is evicted.
        let s = tempStore()
        let legacy = (0..<4).map { i in
            QualityCapture(pose: EnrolledPerson.legacyPoseSentinel,
                           embedding: embedding(Float(20 + i)), score: -1, yaw: 0, pitch: 0)
        }
        let p = EnrolledPerson(name: "Migrated", captures: legacy)
        try s.add(p)
        try s.appendCorrection(toPersonID: p.id, embedding: embedding(30),
                               pose: "left", score: 0.8, yaw: 0.3, pitch: 0,
                               variant: nil, occludesEyes: false, maxCaptures: 4)
        let stored = try XCTUnwrap(s.all().first)
        XCTAssertEqual(stored.captures.count, 4, "the surplus is evicted down to the cap")
        let legacySurvivors = stored.captures.filter { $0.pose == EnrolledPerson.legacyPoseSentinel }
        XCTAssertEqual(legacySurvivors.map(\.embedding), [legacy[0], legacy[1], legacy[2]].map(\.embedding),
                       "the LATEST equal-score surplus legacy capture is evicted first; the rest survive")
        XCTAssertTrue(stored.captures.contains { $0.pose == "left" }, "the correction itself survives")
    }

    func test_appendCorrection_legacyExemption_firstCorrectionDoesNotCollapseMigratedTemplates() throws {
        // LEGACY EXEMPTION (PROTOCOL §4.7 / spec §14): a migrated person's N legacy-sentinel templates all
        // share one (pose, variant) cell, but each keeps its own identity — the FIRST correction must not
        // collapse N templates to 1 (they are N distinct looks we merely failed to label).
        let s = tempStore()
        let legacy = (0..<4).map { i in
            QualityCapture(pose: EnrolledPerson.legacyPoseSentinel,
                           embedding: embedding(Float(40 + i)), score: -1, yaw: 0, pitch: 0)
        }
        let p = EnrolledPerson(name: "Migrated", captures: legacy)
        try s.add(p)
        try s.appendCorrection(toPersonID: p.id, embedding: embedding(50),
                               pose: "right", score: 0.9, yaw: -0.3, pitch: 0,
                               variant: nil, occludesEyes: false)
        let stored = try XCTUnwrap(s.all().first)
        XCTAssertEqual(stored.captures.count, 5, "all 4 legacy templates AND the correction survive")
        XCTAssertEqual(stored.captures.filter { $0.pose == EnrolledPerson.legacyPoseSentinel }.count, 4,
                       "no per-cell collapse among the migrated templates")
    }

    func test_appendCorrection_threadsVariantAndOcclusionThroughToTheStoredCapture() throws {
        // SEAM THREADING (review finding 5): the variant/occludesEyes params are LIVE end-to-end — what the
        // caller passes is what the stored capture carries (occlusion drives the Matcher's stricter
        // sunglasses-tier bar, so silently dropping it would loosen matching).
        let s = tempStore()
        let p = person("A")
        try s.add(p)
        try s.appendCorrection(toPersonID: p.id, embedding: embedding(60),
                               pose: "up", score: 0.8, yaw: 0, pitch: 0.3,
                               variant: nil, occludesEyes: true)
        let stored = try XCTUnwrap(s.all().first?.captures.first { $0.pose == "up" })
        XCTAssertTrue(stored.occludesEyes, "the conservatively-inferred occlusion bit is persisted")
        XCTAssertNil(stored.variant, "a teach-time correction carries no variant")
        XCTAssertTrue(stored.isCorrection)
    }

    func test_appendCorrection_persistsAcrossInstances() throws {
        let url = tempURL()
        let crypto = isolatedCryptoKey()
        let s1 = RosterStore(fileURL: url, cryptoKey: crypto)
        let p = person("A")
        try s1.add(p)
        try s1.appendCorrection(toPersonID: p.id, embedding: embedding(8.0),
                                pose: "left", score: 0.8, yaw: 0, pitch: 0, variant: nil, occludesEyes: false)
        // A fresh instance over the same file + key reads the correction back, still tagged.
        let s2 = RosterStore(fileURL: url, cryptoKey: crypto)
        let correction = try XCTUnwrap(s2.all().first?.captures.first { $0.pose == "left" })
        XCTAssertTrue(correction.isCorrection, "the correction survives the encrypt/decrypt round trip, tagged")
    }

    func test_appendCorrection_refusesWhenLoadFailureIsSet_failLoud() throws {
        // The fail-loud guard is preserved: an unreadable-but-present roster must never be clobbered.
        let url = tempURL()
        let writer = RosterStore(fileURL: url, cryptoKey: isolatedCryptoKey())
        let p = person("Original")
        try writer.add(p)
        let originalBytes = try Data(contentsOf: url)

        let store = RosterStore(fileURL: url, cryptoKey: isolatedCryptoKey())
        XCTAssertTrue(store.hasUnreadableRoster)
        // The id is unknown to this (empty) store, so the no-mint guard would throw anyway; use the original
        // id to prove the SAVE guard fails loud. Either way nothing is written.
        XCTAssertThrowsError(
            try store.appendCorrection(toPersonID: p.id, embedding: embedding(9.0),
                                       pose: "left", score: 0.9, yaw: 0, pitch: 0, variant: nil, occludesEyes: false))
        XCTAssertEqual(try Data(contentsOf: url), originalBytes, "the original bytes are intact after refusal")

        let asideFiles = try FileManager.default
            .contentsOfDirectory(at: url.deletingLastPathComponent(), includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.contains(".unreadable-") }
        for f in asideFiles { try? FileManager.default.removeItem(at: f) }
    }

    // MARK: - Remove one capture (steward control; device-feedback item 8)

    func test_removeCapture_removesExactlyThatCapture_andPersists() throws {
        let url = tempURL()
        let crypto = isolatedCryptoKey()
        let s1 = RosterStore(fileURL: url, cryptoKey: crypto)
        let keep = capture(0.1, pose: "straight")
        let taught = QualityCapture(pose: "left", embedding: embedding(80), score: 0.7,
                                    yaw: 0.3, pitch: 0, isCorrection: true)
        let p = EnrolledPerson(name: "A", captures: [keep, taught])
        try s1.add(p)

        try s1.removeCapture(personID: p.id, captureID: taught.id)
        XCTAssertEqual(s1.all().first?.captures.map(\.id), [keep.id],
                       "exactly the targeted capture is removed; the other survives")

        // A fresh instance over the same file + key reads the removal back (it was saved, not just cached).
        let s2 = RosterStore(fileURL: url, cryptoKey: crypto)
        XCTAssertEqual(s2.all().first?.captures.map(\.id), [keep.id], "the removal persisted")
    }

    func test_removeCapture_unknownPersonThrows_andTouchesNothing() throws {
        let s = tempStore()
        let p = person("A")
        try s.add(p)
        XCTAssertThrowsError(
            try s.removeCapture(personID: UUID(), captureID: p.captures[0].id),
            "an unknown person id must fail loud"
        ) { error in
            XCTAssertTrue(error is RosterStore.UnknownPersonError, "the error names the unknown person")
        }
        XCTAssertEqual(s.all().first?.captures.count, 1, "nothing was touched")
    }

    func test_removeCapture_unknownCaptureThrows_typed_andTouchesNothing() throws {
        // The capture MUST exist: a removal that did not happen is never reported as success (the person
        // card's Remove must never leave the user believing a biometric was deleted when nothing changed).
        let s = tempStore()
        let p = person("A")
        try s.add(p)
        XCTAssertThrowsError(
            try s.removeCapture(personID: p.id, captureID: UUID()),
            "a capture id the person does not carry must fail loud, not silently no-op"
        ) { error in
            XCTAssertTrue(error is RosterStore.UnknownCaptureError, "the error is typed: unknown capture")
        }
        XCTAssertEqual(s.all().first?.captures.count, 1, "nothing was touched")
    }

    func test_removeCapture_shredsTheRemovedCapturesSidecar_only() throws {
        let fake = FakeSidecarStore()
        let s = tempStore(sidecars: fake)
        let keep = capture(0.1, pose: "straight")
        let taught = QualityCapture(pose: "left", embedding: embedding(81), score: 0.7,
                                    yaw: 0.3, pitch: 0, isCorrection: true)
        let p = EnrolledPerson(name: "A", captures: [keep, taught])
        try s.add(p)
        try s.removeCapture(personID: p.id, captureID: taught.id)
        XCTAssertEqual(fake.allShredded, [taught.id],
                       "exactly the removed capture's sidecar is crypto-shredded; the kept one survives")
    }

    func test_removeCapture_refusesWhenLoadFailureIsSet_failLoud() throws {
        // The fail-loud guard is preserved: an unreadable-but-present roster must never be clobbered.
        let url = tempURL()
        let writer = RosterStore(fileURL: url, cryptoKey: isolatedCryptoKey())
        let p = person("Original")
        try writer.add(p)
        let originalBytes = try Data(contentsOf: url)

        let store = RosterStore(fileURL: url, cryptoKey: isolatedCryptoKey())
        XCTAssertTrue(store.hasUnreadableRoster)
        XCTAssertThrowsError(try store.removeCapture(personID: p.id, captureID: p.captures[0].id))
        XCTAssertEqual(try Data(contentsOf: url), originalBytes, "the original bytes are intact after refusal")

        let asideFiles = try FileManager.default
            .contentsOfDirectory(at: url.deletingLastPathComponent(), includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.contains(".unreadable-") }
        for f in asideFiles { try? FileManager.default.removeItem(at: f) }
    }

    // MARK: - Remove a whole variant look (item B: "Remove this look" on the person card)

    /// A bare + reading-glasses + sunglasses person, the glasses sets carrying both a sweep and a taught
    /// capture so removal must take BOTH, plus a taught correction in the BARE set that must SURVIVE.
    private func multiLookPerson() -> EnrolledPerson {
        EnrolledPerson(name: "A", captures: [
            // Bare set: a sweep and a taught correction — both must survive a variant removal.
            QualityCapture(pose: "straight", embedding: embedding(1), score: 0.8, yaw: 0, pitch: 0,
                           variant: nil, isCorrection: false),
            QualityCapture(pose: "left", embedding: embedding(2), score: 0.7, yaw: 0.3, pitch: 0,
                           variant: nil, isCorrection: true),
            // Reading glasses set: a sweep AND a taught correction — both must go on removal.
            QualityCapture(pose: "straight", embedding: embedding(3), score: 0.8, yaw: 0, pitch: 0,
                           variant: "reading glasses", isCorrection: false),
            QualityCapture(pose: "left", embedding: embedding(4), score: 0.7, yaw: 0.3, pitch: 0,
                           variant: "reading glasses", isCorrection: true),
            // Sunglasses set: a sweep — must survive removing the reading-glasses set.
            QualityCapture(pose: "straight", embedding: embedding(5), score: 0.8, yaw: 0, pitch: 0,
                           variant: "sunglasses", isCorrection: false),
        ])
    }

    func test_removeVariant_removesExactlyThatSet_keepingBareOtherVariantsAndCorrections() throws {
        let url = tempURL()
        let crypto = isolatedCryptoKey()
        let s1 = RosterStore(fileURL: url, cryptoKey: crypto)
        let p = multiLookPerson()
        // Capture the ids of the reading-glasses captures (the ones that must go) and everything else.
        let glassesIDs = Set(p.captures.filter { $0.variant == "reading glasses" }.map(\.id))
        let survivorIDs = Set(p.captures.filter { $0.variant != "reading glasses" }.map(\.id))
        try s1.add(p)

        try s1.removeVariant(personID: p.id, variant: "reading glasses")
        let stored = try XCTUnwrap(s1.all().first)

        XCTAssertEqual(Set(stored.captures.map(\.id)), survivorIDs,
                       "exactly the reading-glasses captures are removed; everything else survives")
        XCTAssertTrue(stored.captures.allSatisfy { $0.variant != "reading glasses" },
                      "no reading-glasses capture remains")
        XCTAssertEqual(stored.eyewearVariants, ["sunglasses"],
                       "the sunglasses variant rides through untouched; reading glasses is gone")
        // The bare set survives, including its taught correction.
        XCTAssertTrue(stored.captures.contains { $0.variant == nil && !$0.isCorrection },
                      "the bare sweep capture survives")
        XCTAssertTrue(stored.captures.contains { $0.variant == nil && $0.isCorrection },
                      "the bare set's taught correction survives — removal touches only the named variant")
        XCTAssertTrue(glassesIDs.isDisjoint(with: Set(stored.captures.map(\.id))),
                      "none of the removed set's ids linger")

        // The removal persisted (saved, not just cached): a fresh instance reads it back.
        let s2 = RosterStore(fileURL: url, cryptoKey: crypto)
        XCTAssertEqual(Set(s2.all().first?.captures.map(\.id) ?? []), survivorIDs,
                       "the look removal persisted across instances")
    }

    func test_removeVariant_shredsEverySidecarOfTheRemovedSet_only() throws {
        let fake = FakeSidecarStore()
        let s = tempStore(sidecars: fake)
        let p = multiLookPerson()
        let glassesIDs = Set(p.captures.filter { $0.variant == "reading glasses" }.map(\.id))
        try s.add(p)

        try s.removeVariant(personID: p.id, variant: "reading glasses")
        XCTAssertEqual(fake.allShredded, glassesIDs,
                       "exactly the removed set's sidecars are crypto-shredded — both the sweep and the taught one; no other set's crop is touched")
    }

    func test_removeVariant_baseSetIsProtected_throwsAndTouchesNothing() throws {
        // The bare base set (variant == nil) is the recognition foundation and is NOT removable here. A nil
        // variant must fail loud and touch nothing — the card never offers it, but the store guards it too.
        let s = tempStore()
        let p = multiLookPerson()
        try s.add(p)
        let countBefore = s.all().first?.captures.count
        XCTAssertThrowsError(
            try s.removeVariant(personID: p.id, variant: nil),
            "removing the bare base set must fail loud — it is the non-removable foundation"
        ) { error in
            XCTAssertTrue(error is RosterStore.BaseSetNotRemovableError, "the refusal names the base-set protection")
        }
        XCTAssertEqual(s.all().first?.captures.count, countBefore, "the protected removal touched nothing")
    }

    func test_removeVariant_unknownPerson_throwsAndTouchesNothing() throws {
        let s = tempStore()
        try s.add(multiLookPerson())
        XCTAssertThrowsError(
            try s.removeVariant(personID: UUID(), variant: "reading glasses"),
            "an unknown person id must fail loud"
        ) { error in
            XCTAssertTrue(error is RosterStore.UnknownPersonError, "the error names the unknown person")
        }
        XCTAssertEqual(s.all().first?.captures.count, 5, "nothing was touched")
    }

    func test_removeVariant_unknownVariant_throwsTyped_andTouchesNothing() throws {
        // A variant the person does not carry: a removal that did not happen is never reported as success.
        let s = tempStore()
        let p = multiLookPerson()
        try s.add(p)
        XCTAssertThrowsError(
            try s.removeVariant(personID: p.id, variant: "monocle"),
            "a variant the person does not carry must fail loud, not silently no-op"
        ) { error in
            XCTAssertTrue(error is RosterStore.UnknownVariantError, "the error is typed: unknown variant")
        }
        XCTAssertEqual(s.all().first?.captures.count, 5, "nothing was touched")
    }

    func test_removeVariant_wouldLeaveZeroLooks_throwsAndTouchesNothing() throws {
        // A malformed person carrying ONLY a variant and no bare set: removing it would empty the person.
        // The store refuses loudly and persists NOTHING rather than ever writing a zero-capture person.
        // (This cannot happen through the card — the bare set is always present — but the guard fails loud.)
        let s = tempStore()
        let p = EnrolledPerson(name: "Malformed", captures: [
            QualityCapture(pose: "straight", embedding: embedding(1), score: 0.8, yaw: 0, pitch: 0,
                           variant: "reading glasses", isCorrection: false),
        ])
        try s.add(p)
        XCTAssertThrowsError(
            try s.removeVariant(personID: p.id, variant: "reading glasses"),
            "removing the only set must fail loud — never persist a zero-capture person"
        ) { error in
            XCTAssertTrue(error is RosterStore.WouldLeaveZeroLooksError, "the refusal names the zero-look guard")
        }
        XCTAssertEqual(s.all().first?.captures.count, 1, "the would-empty removal touched nothing")
    }

    func test_removeVariant_refusesWhenLoadFailureIsSet_failLoud() throws {
        // The fail-loud guard is preserved: an unreadable-but-present roster must never be clobbered.
        let url = tempURL()
        let writer = RosterStore(fileURL: url, cryptoKey: isolatedCryptoKey())
        let p = EnrolledPerson(name: "Original", captures: [
            QualityCapture(pose: "straight", embedding: embedding(1), score: 0.8, yaw: 0, pitch: 0,
                           variant: nil, isCorrection: false),
            QualityCapture(pose: "straight", embedding: embedding(2), score: 0.8, yaw: 0, pitch: 0,
                           variant: "reading glasses", isCorrection: false),
        ])
        try writer.add(p)
        let originalBytes = try Data(contentsOf: url)

        let store = RosterStore(fileURL: url, cryptoKey: isolatedCryptoKey())
        XCTAssertTrue(store.hasUnreadableRoster)
        XCTAssertThrowsError(try store.removeVariant(personID: p.id, variant: "reading glasses"))
        XCTAssertEqual(try Data(contentsOf: url), originalBytes, "the original bytes are intact after refusal")

        let asideFiles = try FileManager.default
            .contentsOfDirectory(at: url.deletingLastPathComponent(), includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.contains(".unreadable-") }
        for f in asideFiles { try? FileManager.default.removeItem(at: f) }
    }

    // MARK: - Encryption at rest (issue #48)

    func test_onDiskBlobIsEncryptedNotPlaintextJSON() throws {
        let url = tempURL()
        let s = RosterStore(fileURL: url, cryptoKey: isolatedCryptoKey())
        try s.add(person("Annie"))

        let raw = try Data(contentsOf: url)
        // The sealed blob must not decode as the plaintext model...
        XCTAssertNil(try? JSONDecoder().decode([EnrolledPerson].self, from: raw),
                     "the on-disk roster must not be plaintext JSON")
        // ...and the cleartext name must not be findable in the bytes.
        XCTAssertFalse(String(decoding: raw, as: UTF8.self).contains("Annie"),
                       "the enrolled name must not appear in cleartext on disk")
    }

    func test_roundTripEncryptThenDecryptYieldsSameRoster() throws {
        let url = tempURL()
        let crypto = isolatedCryptoKey()
        let original = person("Bea")

        let writer = RosterStore(fileURL: url, cryptoKey: crypto)
        try writer.add(original)

        // Fresh instance forces a full read -> decrypt -> decode round trip.
        let reader = RosterStore(fileURL: url, cryptoKey: crypto)
        let restored = reader.all()
        XCTAssertEqual(restored.count, 1)
        XCTAssertEqual(restored.first?.id, original.id)
        XCTAssertEqual(restored.first?.name, original.name)
        XCTAssertEqual(restored.first?.captures, original.captures,
                       "the labelled face captures (and their embeddings) survive the encrypt/decrypt round trip intact")
    }

    func test_wrongKeyCannotDecrypt() throws {
        let url = tempURL()
        let writer = RosterStore(fileURL: url, cryptoKey: isolatedCryptoKey())
        try writer.add(person("Cara"))

        // A different keychain key (different account) must NOT be able to read the blob.
        let stranger = RosterStore(fileURL: url, cryptoKey: isolatedCryptoKey())
        XCTAssertTrue(stranger.all().isEmpty,
                      "a roster sealed under one key is unreadable under a different key")
    }

    func test_migratesLegacyPlaintextRosterToEncrypted() throws {
        let url = tempURL()
        // Simulate an existing install: write a legacy plaintext roster.json directly.
        let legacy = [person("Dee"), person("Eli")]
        try JSONEncoder().encode(legacy).write(to: url, options: .atomic)
        // Sanity: it really is plaintext on disk to begin with.
        XCTAssertNotNil(try? JSONDecoder().decode([EnrolledPerson].self, from: Data(contentsOf: url)))

        let crypto = isolatedCryptoKey()
        // First launch with the encrypting build: migration should recover + re-encrypt.
        let migrated = RosterStore(fileURL: url, cryptoKey: crypto)
        XCTAssertEqual(migrated.all().map(\.name), ["Dee", "Eli"],
                       "existing enrolments survive the plaintext -> encrypted migration")

        // The file is now sealed, not plaintext.
        let rawAfter = try Data(contentsOf: url)
        XCTAssertNil(try? JSONDecoder().decode([EnrolledPerson].self, from: rawAfter),
                     "after migration the file must be encrypted, not plaintext JSON")

        // And a fresh instance reads the now-encrypted file back.
        let reopened = RosterStore(fileURL: url, cryptoKey: crypto)
        XCTAssertEqual(reopened.all().map(\.name), ["Dee", "Eli"])
    }

    // MARK: - Fail-loud load (data-loss footgun fix)

    func test_missingFile_loadsEmpty_andSaveWorks() throws {
        // A path with no file is legitimately empty (normal first launch) — no load failure, and a
        // subsequent add() must succeed and persist.
        let url = tempURL()
        let crypto = isolatedCryptoKey()
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))

        let s = RosterStore(fileURL: url, cryptoKey: crypto)
        XCTAssertTrue(s.all().isEmpty, "a missing file loads as empty")
        XCTAssertFalse(s.hasUnreadableRoster, "a missing file is not an unreadable-roster failure")
        try s.add(person("New"))
        XCTAssertEqual(s.all().map(\.name), ["New"])

        // And a fresh instance reads it back.
        let reopened = RosterStore(fileURL: url, cryptoKey: crypto)
        XCTAssertEqual(reopened.all().map(\.name), ["New"])
    }

    func test_presentButUndecodableFile_doesNotSilentlyEmptyAndOverwrite() throws {
        // Write a sealed roster under one key, then open it under a DIFFERENT key so it cannot be decrypted
        // and is not any known legacy plaintext shape. The store must NOT start empty-and-overwritable: it
        // flags the failure, preserves the original bytes aside, and a save() must refuse to clobber.
        let url = tempURL()
        let writer = RosterStore(fileURL: url, cryptoKey: isolatedCryptoKey())
        try writer.add(person("Original"))
        let originalBytes = try Data(contentsOf: url)

        // Open with a stranger key: the bytes exist but decrypt fails, and they are not legacy plaintext.
        let store = RosterStore(fileURL: url, cryptoKey: isolatedCryptoKey())
        XCTAssertTrue(store.all().isEmpty, "an unreadable roster yields no readable people")
        XCTAssertTrue(store.hasUnreadableRoster,
                      "a present-but-undecodable roster is flagged as a load failure, not legitimately empty")

        // The original file must still be intact on disk (NOT silently emptied), AND a save() must throw
        // rather than overwrite it — so an enrolment can never clobber an unreadable-but-present roster.
        XCTAssertEqual(try Data(contentsOf: url), originalBytes,
                       "the present roster file is left intact, not silently emptied")
        XCTAssertThrowsError(try store.add(person("WouldClobber")),
                             "saving over an unreadable roster must fail loud, not silently overwrite it")
        XCTAssertEqual(try Data(contentsOf: url), originalBytes,
                       "after the refused save the original bytes are still intact")

        // The original bytes were also preserved aside under roster.unreadable-<n>.bin.
        let asideFiles = try FileManager.default
            .contentsOfDirectory(at: url.deletingLastPathComponent(), includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.contains(".unreadable-") }
        XCTAssertFalse(asideFiles.isEmpty, "the unreadable roster is preserved aside for recovery")
        // Clean up the aside copies this test created.
        for f in asideFiles { try? FileManager.default.removeItem(at: f) }
    }

    func test_migratesDoubleLegacyPlaintextTemplatesBagToEncrypted() throws {
        let url = tempURL()
        // The double-legacy case: an install old enough that the on-disk roster is BOTH plaintext
        // AND the pre-instrumentation unlabelled `templates: [Embedding]` shape (no `captures`).
        // Encode that exact legacy shape by hand so the file genuinely predates both migrations.
        struct LegacyOnDiskPerson: Encodable {
            let id = UUID()
            let name: String
            let templates: [Embedding]
        }
        let emb = try! Embedding(values: (0..<512).map { _ in Float(0.3) })
        let legacy = [LegacyOnDiskPerson(name: "Fia", templates: [emb, emb]),
                      LegacyOnDiskPerson(name: "Gus", templates: [emb])]
        try JSONEncoder().encode(legacy).write(to: url, options: .atomic)
        // Sanity: it does NOT decode as the current model (it's the old templates bag)...
        XCTAssertNil(try? JSONDecoder().decode([EnrolledPerson].self, from: Data(contentsOf: url)),
                     "the fixture must be the legacy templates shape, not the current model")

        let crypto = isolatedCryptoKey()
        // First launch with the encrypting build: the legacy-templates plaintext path should
        // recover each embedding as a "legacy" QualityCapture and re-encrypt in place.
        let migrated = RosterStore(fileURL: url, cryptoKey: crypto)
        XCTAssertEqual(migrated.all().map(\.name), ["Fia", "Gus"],
                       "double-legacy enrolments survive the templates -> captures + encrypt migration")
        let fia = migrated.all().first
        XCTAssertEqual(fia?.captures.count, 2, "each legacy embedding becomes a capture")
        XCTAssertEqual(fia?.captures.first?.pose, "legacy")
        XCTAssertEqual(fia?.captures.first?.score, -1, "legacy captures carry the unknown-score sentinel")
        // The embedding survives the migration. Compare via cosine similarity rather than exact
        // Float equality: `Embedding.init` L2-normalises, so a JSON encode/decode round trip can
        // differ in the last bit — the vector is preserved, the bits aren't bit-identical.
        let recovered = try XCTUnwrap(fia?.captures.first?.embedding)
        XCTAssertEqual(recovered.cosineSimilarity(to: emb), 1.0, accuracy: 1e-6,
                       "the embedding itself is preserved through the templates -> captures migration")

        // The file is now sealed, not plaintext.
        let rawAfter = try Data(contentsOf: url)
        XCTAssertNil(try? JSONDecoder().decode([EnrolledPerson].self, from: rawAfter),
                     "after migration the file must be encrypted, not plaintext JSON")
        XCTAssertFalse(String(decoding: rawAfter, as: UTF8.self).contains("Fia"),
                       "the enrolled name must not appear in cleartext after migration")

        // And a fresh instance reads the now-encrypted, upgraded roster back.
        let reopened = RosterStore(fileURL: url, cryptoKey: crypto)
        XCTAssertEqual(reopened.all().map(\.name), ["Fia", "Gus"])
    }

    // MARK: - Thread safety (issue #143)

    /// Many writers adding distinct people from many threads at once must not drop, duplicate, or corrupt
    /// any entry, and concurrent reads must never crash. Before serialisation, the unsynchronised
    /// `people.append` + `save()` could tear the array or lose an entry to last-writer-wins; this exercises
    /// exactly that race. The on-disk file must also reload with the full set intact.
    func test_concurrentWritersDoNotDropEntries() throws {
        let url = tempURL()
        let crypto = isolatedCryptoKey()
        let s = RosterStore(fileURL: url, cryptoKey: crypto)

        let count = 200
        // Concurrently add `count` distinct people. concurrentPerform fans these across all cores, so the
        // append + save paths genuinely overlap.
        DispatchQueue.concurrentPerform(iterations: count) { i in
            try? s.add(person("P\(i)"))
            // Interleave reads to exercise read/write overlap; the result is unused, we only require no crash.
            _ = s.all()
        }

        XCTAssertEqual(s.all().count, count, "every concurrent add is present — none lost to a write race")
        XCTAssertEqual(Set(s.all().map(\.name)).count, count, "no entry was duplicated or corrupted")

        // The persisted file must also hold the complete set: a fresh instance reads all `count` back.
        let reopened = RosterStore(fileURL: url, cryptoKey: crypto)
        XCTAssertEqual(reopened.all().count, count,
                       "the on-disk roster survived overlapping atomic saves with every entry intact")
    }

    /// A worker repeatedly mutating the roster (the enrolment / recognition-refresh pattern) while another
    /// worker hammers `all()` must not crash. This is the `ViewfinderModel.refreshRoster()`-off-the-camera-
    /// queue-vs-main-thread-enrolment scenario that motivated the fix. Pure smoke test for data-race safety.
    func test_concurrentReadsDuringMutationDoNotCrash() throws {
        let s = tempStore()
        let writer = expectation(description: "writer done")
        let reader = expectation(description: "reader done")

        DispatchQueue.global().async {
            for i in 0..<300 {
                let p = self.person("W\(i)")
                try? s.add(p)
                try? s.delete(p.id)
            }
            writer.fulfill()
        }
        DispatchQueue.global().async {
            for _ in 0..<300 { _ = s.all() }
            reader.fulfill()
        }

        wait(for: [writer, reader], timeout: 30)
        // If we got here without an EXC_BAD_ACCESS the serialisation held; the roster ends consistent.
        XCTAssertTrue(s.all().isEmpty, "every added person was also deleted, leaving an empty roster")
    }

    // MARK: - Sidecar shred lifecycle (ADR-0007 / PROTOCOL §4.8: 1:1, no orphans)

    /// Observes the shred/reconcile calls the roster store makes, in the protocol+fake test style. No
    /// crypto, no disk — the store's own behaviour is covered by `CaptureSidecarStoreTests`.
    private final class FakeSidecarStore: CaptureSidecarStoring {
        private(set) var shredded: [Set<UUID>] = []
        private(set) var reconciledWith: [Set<UUID>] = []
        /// When set, the next `shred` THROWS this instead of recording — exercises the #267 fail-loud
        /// path: a shred that did not actually destroy the bytes must surface as a failed mutation.
        var shredError: Error?
        var allShredded: Set<UUID> { shredded.reduce(into: Set<UUID>()) { $0.formUnion($1) } }
        func put(_ jpegData: Data, forCaptureID id: UUID, matcherRect: CGRect?) throws {}
        func loadSidecar(forCaptureID id: UUID) throws -> SidecarImage {
            throw StoreError.itemNotFound(id)
        }
        func hasSidecar(forCaptureID id: UUID) -> Bool { false }
        func shred(captureIDs: Set<UUID>) throws {
            if let shredError { throw shredError }
            shredded.append(captureIDs)
        }
        func reconcile(liveCaptureIDs: Set<UUID>) { reconciledWith.append(liveCaptureIDs) }
        func loadForReEmbedding(forCaptureID id: UUID) throws -> SidecarImage {
            throw StoreError.itemNotFound(id)
        }
        func stats() -> (count: Int, bytes: Int) { (0, 0) }
    }

    private func tempStore(sidecars: CaptureSidecarStoring) -> RosterStore {
        RosterStore(fileURL: tempURL(), cryptoKey: isolatedCryptoKey(), sidecars: sidecars)
    }

    func test_upsert_replacingCaptures_shredsTheReplacedIds_only() throws {
        let fake = FakeSidecarStore()
        let s = tempStore(sidecars: fake)
        let old1 = capture(0.1, pose: "straight")
        let old2 = capture(0.2, pose: "left")
        let p = EnrolledPerson(name: "A", captures: [old1, old2])
        try s.upsert(p)
        XCTAssertTrue(fake.allShredded.isEmpty, "a first upsert drops nothing")

        // Replace one capture, keep the other (the scoped-recapture shape: kept set + fresh sweep).
        let fresh = capture(0.3, pose: "straight")
        try s.upsert(EnrolledPerson(id: p.id, name: "A", captures: [old2, fresh]))
        XCTAssertEqual(fake.allShredded, [old1.id],
                       "exactly the replaced capture's sidecar is shredded; the kept one survives")
    }

    func test_replaceTemplates_shredsAllOldIds() throws {
        let fake = FakeSidecarStore()
        let s = tempStore(sidecars: fake)
        let olds = [capture(0.1, pose: "straight"), capture(0.2, pose: "left")]
        let p = EnrolledPerson(name: "A", captures: olds)
        try s.add(p)
        try s.replaceTemplates(p.id, with: [capture(0.5, pose: "straight")])
        XCTAssertEqual(fake.allShredded, Set(olds.map(\.id)),
                       "a wholesale recapture shreds every replaced capture's sidecar")
    }

    func test_delete_shredsEveryCaptureOfThePerson() throws {
        let fake = FakeSidecarStore()
        let s = tempStore(sidecars: fake)
        let captures = [capture(0.1, pose: "straight"), capture(0.2, pose: "left"),
                        capture(0.3, pose: "right")]
        let p = EnrolledPerson(name: "A", captures: captures)
        try s.add(p)
        try s.delete(p.id)
        XCTAssertEqual(fake.allShredded, Set(captures.map(\.id)),
                       "a person delete shreds all of their sidecars")
    }

    /// #267 (fail loud): when the sidecar shred fails (the bytes were not actually destroyed), the
    /// roster mutation that triggered it must SURFACE that failure as a thrown error — never report
    /// success on a silent shred failure (fail closed). The roster record is already saved (shred runs
    /// after save), so the dropped capture's sidecar is left as a recoverable orphan for the launch
    /// reconciliation to crypto-shred — exactly the safe ordering, with a loud signal at the call site.
    func test_replaceTemplates_propagatesAFailedShred_asAFailedMutation() throws {
        let fake = FakeSidecarStore()
        let s = tempStore(sidecars: fake)
        let olds = [capture(0.1, pose: "straight"), capture(0.2, pose: "left")]
        let p = EnrolledPerson(name: "A", captures: olds)
        try s.add(p)
        fake.shredError = StoreError.shredIncomplete(olds.map(\.id))
        XCTAssertThrowsError(try s.replaceTemplates(p.id, with: [capture(0.5, pose: "straight")]),
                             "a failed shred must surface as a failed replace, not a silent success") { error in
            guard case StoreError.shredIncomplete = error else {
                return XCTFail("expected the shred failure to propagate, got \(error)")
            }
        }
    }

    /// The same fail-loud propagation on the person-delete path: a delete whose sidecar shred fails
    /// throws rather than reporting the person's biometric fully gone.
    func test_delete_propagatesAFailedShred_asAFailedMutation() throws {
        let fake = FakeSidecarStore()
        let s = tempStore(sidecars: fake)
        let p = EnrolledPerson(name: "A", captures: [capture(0.1, pose: "straight")])
        try s.add(p)
        fake.shredError = StoreError.shredIncomplete([p.captures[0].id])
        XCTAssertThrowsError(try s.delete(p.id),
                             "a delete whose shred failed must fail loud, not report success") { error in
            guard case StoreError.shredIncomplete = error else {
                return XCTFail("expected the shred failure to propagate, got \(error)")
            }
        }
    }

    func test_appendCorrection_budgetEviction_shredsTheEvictedId_andReturnsSurvivorId() throws {
        let fake = FakeSidecarStore()
        let s = tempStore(sidecars: fake)
        // An existing weaker capture in the same (pose, variant) cell as the incoming correction.
        let weaker = QualityCapture(pose: "straight", embedding: try! Embedding(values: unit()),
                                    score: 0.6, yaw: 0, pitch: 0, isCorrection: true)
        let p = EnrolledPerson(name: "A", captures: [weaker])
        try s.add(p)

        // A stronger correction of the same cell evicts the weaker one (per-cell best wins).
        let survivor = try s.appendCorrection(toPersonID: p.id, embedding: try! Embedding(values: unit()),
                                              pose: "straight", score: 0.9, yaw: 0, pitch: 0,
                                              variant: nil, occludesEyes: false)
        XCTAssertNotNil(survivor, "the stronger correction landed; its id comes back for the sidecar")
        XCTAssertEqual(fake.allShredded, [weaker.id],
                       "the evicted same-cell capture's sidecar is shredded")
        XCTAssertEqual(s.all().first?.captures.map(\.id), survivor.map { [$0] },
                       "the survivor is the correction itself")
    }

    func test_appendCorrection_immediatelyEvicted_returnsNil_andShredsNothingNew() throws {
        let fake = FakeSidecarStore()
        let s = tempStore(sidecars: fake)
        // An existing STRONGER capture in the cell: the incoming (weaker but gate-clearing) correction
        // is evicted on the way in by the per-cell-best rule.
        let stronger = QualityCapture(pose: "straight", embedding: try! Embedding(values: unit()),
                                      score: 0.95, yaw: 0, pitch: 0, isCorrection: true)
        let p = EnrolledPerson(name: "A", captures: [stronger])
        try s.add(p)

        let survivor = try s.appendCorrection(toPersonID: p.id, embedding: try! Embedding(values: unit()),
                                              pose: "straight", score: 0.7, yaw: 0, pitch: 0,
                                              variant: nil, occludesEyes: false)
        XCTAssertNil(survivor, "an immediately-evicted correction reports nil: nothing to sidecar")
        XCTAssertTrue(fake.allShredded.isEmpty,
                      "the standing capture survived, so nothing is shredded")
        XCTAssertEqual(s.all().first?.captures.map(\.id), [stronger.id])
    }

    // MARK: - DP3: launch reconciliation is EXPLICIT + launch-scoped, never a construction side effect

    func test_construction_doesNotReconcile_onlyTheExplicitLaunchCallDoes() throws {
        let url = tempURL()
        let crypto = isolatedCryptoKey()
        let liveCapture = capture(0.4, pose: "straight")
        let seeded = RosterStore(fileURL: url, cryptoKey: crypto)
        try seeded.add(EnrolledPerson(name: "A", captures: [liveCapture]))

        // DP3: constructing a store — the thing that used to happen ad-hoc, mid-session, at every
        // `RosterStore.production()` call site — must NOT reconcile. Reconciling here against a private
        // snapshot is exactly what crypto-shredded an in-flight enrolment sidecar.
        let fake = FakeSidecarStore()
        let s = RosterStore(fileURL: url, cryptoKey: crypto, sidecars: fake)
        XCTAssertTrue(fake.reconciledWith.isEmpty,
                      "constructing a store must not run the destructive §4.8 reconcile (DP3)")

        // The EXPLICIT launch call is the one and only place the sweep runs, against the live ids.
        s.reconcileSidecarsAtLaunch()
        XCTAssertEqual(fake.reconciledWith, [[liveCapture.id]],
                       "the explicit launch reconciliation runs once, with the live roster's capture ids")
    }

    func test_reconcileSidecarsAtLaunch_unreadableRoster_doesNotReconcile() throws {
        // An unreadable-but-present roster: the people list is empty only because it cannot be READ.
        // Reconciling against that emptiness would shred every sidecar of a possibly-recoverable
        // roster — so even the explicit launch call must skip it.
        let url = tempURL()
        try Data((0..<128).map { _ in UInt8.random(in: 0...255) }).write(to: url)
        let fake = FakeSidecarStore()
        let s = RosterStore(fileURL: url, cryptoKey: isolatedCryptoKey(), sidecars: fake)
        XCTAssertTrue(s.hasUnreadableRoster)
        s.reconcileSidecarsAtLaunch()
        XCTAssertTrue(fake.reconciledWith.isEmpty,
                      "no reconciliation against a roster we merely failed to read")
        XCTAssertTrue(fake.allShredded.isEmpty)
    }

    /// The load-bearing DP3 regression, against the REAL sidecar store: an enrolment is mid-flight — a
    /// sidecar has been written for a capture that is NOT yet committed to `roster.json` — when some other
    /// code path builds a fresh `RosterStore` over the same file + shared sidecar store (the old ad-hoc
    /// `RosterStore.production()` pattern). Constructing that store must NOT crypto-shred the in-flight
    /// sidecar; only the explicit launch reconciliation, run deliberately once, is allowed to sweep orphans.
    func test_freshMidSessionConstruction_doesNotShredInFlightSidecar_butExplicitLaunchStillSweepsOrphans() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("dp3-sidecars-" + UUID().uuidString, isDirectory: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        let sidecars = try CaptureSidecarStore(directory: dir,
                                               keyProvider: InMemoryStoreKeyProvider(key: SymmetricKey(size: .bits256)))

        let url = tempURL()
        let crypto = isolatedCryptoKey()

        // Committed enrolment: person P with capture C1 on disk, and C1's sidecar written.
        let committed = capture(0.4, pose: "straight")
        let store1 = RosterStore(fileURL: url, cryptoKey: crypto, sidecars: sidecars)
        try store1.add(EnrolledPerson(name: "P", captures: [committed]))
        try sidecars.put(dp3CropJPEG(), forCaptureID: committed.id, matcherRect: nil)

        // IN-FLIGHT enrolment: a sidecar for C2 has landed, but C2 is NOT yet in `roster.json` (the harvest
        // has not committed the person's captures). This is precisely the window DP3 is about.
        let inFlight = UUID()
        try sidecars.put(dp3CropJPEG(), forCaptureID: inFlight, matcherRect: nil)

        // Mid-session ad-hoc construction over the SAME file + SAME shared sidecar store.
        let store2 = RosterStore(fileURL: url, cryptoKey: crypto, sidecars: sidecars)
        XCTAssertTrue(sidecars.hasSidecar(forCaptureID: inFlight),
                      "constructing a store mid-session must NOT shred the in-flight enrolment sidecar (DP3)")
        XCTAssertTrue(sidecars.hasSidecar(forCaptureID: committed.id),
                      "the committed capture's sidecar is untouched by construction")

        // The explicit launch sweep still does its job: an orphan (C2, now genuinely not in the live
        // roster this store reads) is crypto-shredded; the committed capture survives.
        store2.reconcileSidecarsAtLaunch()
        XCTAssertFalse(sidecars.hasSidecar(forCaptureID: inFlight),
                       "the explicit launch reconciliation sweeps a genuine orphan")
        XCTAssertTrue(sidecars.hasSidecar(forCaptureID: committed.id),
                      "the live capture's sidecar survives the launch reconciliation")
    }

    /// A tiny opaque crop stand-in for the DP3 sidecar test (a 16x16 solid JPEG).
    private func dp3CropJPEG() throws -> Data {
        let side = 16
        let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8,
                            bytesPerRow: side * 4, space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(red: 0.5, green: 0.4, blue: 0.3, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: side, height: side))
        return try ImageCodec.encodeJPEG(ctx.makeImage()!, quality: 0.8)
    }

    /// A 512-dim unit vector for correction embeddings (the gate only reads `score`, but the embedding
    /// must be well-formed).
    private func unit() -> [Float] {
        var v = [Float](repeating: 0, count: 512); v[0] = 1
        return v
    }

    // MARK: - usePerAccountFile (the DEBUG multi-account switcher's local-roster isolation seam)

    #if MYCLICK_DEVELOPER
    func test_usePerAccountFile_isolatesPeoplePerFile() throws {
        // One directory holds both the legacy `roster.json` and a per-account `roster-<id>.json`.
        // The SAME store instance (the one the camera + People list share) is re-pointed between
        // them, exactly as the switcher does on an account switch.
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let legacyURL = dir.appendingPathComponent("roster.json")
        let crypto = isolatedCryptoKey()
        let store = RosterStore(fileURL: legacyURL, cryptoKey: crypto)

        // Legacy account enrols A under the bare file.
        try store.add(person("A"))
        XCTAssertEqual(store.all().map(\.name), ["A"])

        // Switch to an added account: its per-account file does not exist yet, so the account starts
        // with an EMPTY local roster (a fresh account has no local people).
        let perAccount = "roster-\(UUID().uuidString).json"
        store.usePerAccountFile(named: perAccount)
        XCTAssertTrue(store.all().isEmpty, "a fresh added account sees none of the legacy account's people")

        // Added account enrols B; it lands in its own file only.
        try store.add(person("B"))
        XCTAssertEqual(store.all().map(\.name), ["B"])

        // Switch BACK to the legacy account: A is restored, B is not visible.
        store.usePerAccountFile(named: "roster.json")
        XCTAssertEqual(store.all().map(\.name), ["A"], "the legacy account sees only its own people")

        // Switch forward again: B is restored, A is not visible — the two rosters are isolated.
        store.usePerAccountFile(named: perAccount)
        XCTAssertEqual(store.all().map(\.name), ["B"], "the added account sees only its own people")

        try? FileManager.default.removeItem(at: dir)
    }
    #endif
}
