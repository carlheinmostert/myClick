import XCTest
import CoreGraphics
@testable import MyClick

/// `DestinationRender.verdicts` — the ONE pure per-face decision function (build-1513 verdict-nondeterminism
/// instrumentation). The pixels (`reblurRects`), the decision ledger, and the dev overlay all read these
/// verdicts, so this file pins BOTH the reason semantics and the byte-for-byte agreement with `reblurRects`,
/// plus a seeded pure-property fuzz of the fail-closed keep rule.
final class DestinationRenderVerdictTests: XCTestCase {

    private func face(rect: CGRect = CGRect(x: 1, y: 2, width: 30, height: 40),
                      isMatch: Bool = true, isHidden: Bool = false,
                      source: String = "detected", name: String? = nil,
                      personID: UUID? = nil) -> FaceRecord {
        FaceRecord(rect: rect, isMatch: isMatch, isHidden: isHidden,
                   source: source, shape: "rect", name: name, personID: personID)
    }

    // MARK: Reason semantics — every branch of the fail-closed rule, named

    func test_member_explicitTrue_keeps() {
        let lauren = UUID()
        let v = DestinationRender.verdicts(faces: [face(name: "Lauren", personID: lauren)],
                                           distributeByPerson: [lauren: true])
        XCTAssertEqual(v.count, 1)
        XCTAssertEqual(v[0].decision, .keep)
        XCTAssertEqual(v[0].reason, .member)
        XCTAssertEqual(v[0].membershipLookup, true)
        XCTAssertFalse(v[0].addsReblurRect)
    }

    func test_absentFromMap_obscures_andLookupIsNil() {
        let lauren = UUID()
        let v = DestinationRender.verdicts(faces: [face(personID: lauren)], distributeByPerson: [:])
        XCTAssertEqual(v[0].decision, .obscure)
        XCTAssertEqual(v[0].reason, .absentFromMap)
        XCTAssertNil(v[0].membershipLookup, "absence from the map must be distinguishable from explicit false")
        XCTAssertTrue(v[0].addsReblurRect)
    }

    func test_sharingOff_explicitFalse_obscures_andLookupIsFalse() {
        let lauren = UUID()
        let v = DestinationRender.verdicts(faces: [face(personID: lauren)], distributeByPerson: [lauren: false])
        XCTAssertEqual(v[0].decision, .obscure)
        XCTAssertEqual(v[0].reason, .sharingOff)
        XCTAssertEqual(v[0].membershipLookup, false)
        XCTAssertTrue(v[0].addsReblurRect)
    }

    func test_unresolvedPersonID_obscures_evenWhenMapWouldConfirmSomeoneElse() {
        let other = UUID()
        let v = DestinationRender.verdicts(faces: [face(personID: nil)], distributeByPerson: [other: true])
        XCTAssertEqual(v[0].decision, .obscure)
        XCTAssertEqual(v[0].reason, .unresolvedPersonID)
        XCTAssertNil(v[0].membershipLookup)
        XCTAssertTrue(v[0].addsReblurRect, "a recognised-but-unresolved face re-blurs (a035b521)")
    }

    func test_hiddenAtReview_obscure_butAddsNoRect() {
        let lauren = UUID()
        let v = DestinationRender.verdicts(faces: [face(isHidden: true, personID: lauren)],
                                           distributeByPerson: [lauren: true])
        XCTAssertEqual(v[0].decision, .obscure)
        XCTAssertEqual(v[0].reason, .hiddenAtReview)
        XCTAssertFalse(v[0].addsReblurRect, "already blurred in the reviewed render — the lens adds nothing")
    }

    func test_strangerAtReview_obscure_butAddsNoRect() {
        let v = DestinationRender.verdicts(faces: [face(isMatch: false)], distributeByPerson: [:])
        XCTAssertEqual(v[0].decision, .obscure)
        XCTAssertEqual(v[0].reason, .strangerAtReview)
        XCTAssertFalse(v[0].addsReblurRect)
    }

    func test_faceIndexes_areInFaceOrder() {
        let a = UUID(), b = UUID()
        let faces = [face(personID: a), face(isMatch: false), face(personID: b)]
        let v = DestinationRender.verdicts(faces: faces, distributeByPerson: [a: true, b: false])
        XCTAssertEqual(v.map(\.faceIndex), [0, 1, 2])
        XCTAssertEqual(v.map(\.reason), [.member, .strangerAtReview, .sharingOff])
    }

    // MARK: Agreement — reblurRects is DERIVED from verdicts; they can never disagree

    func test_reblurRects_matchesVerdicts_mixedRoster() {
        let member = UUID(), nonMember = UUID(), sharingOff = UUID()
        let faces = [
            face(rect: CGRect(x: 0, y: 0, width: 10, height: 10), name: "Member", personID: member),
            face(rect: CGRect(x: 20, y: 0, width: 10, height: 10), name: "NonMember", personID: nonMember),
            face(rect: CGRect(x: 40, y: 0, width: 10, height: 10), name: "Off", personID: sharingOff),
            face(rect: CGRect(x: 60, y: 0, width: 10, height: 10), personID: nil),          // unresolved
            face(rect: CGRect(x: 80, y: 0, width: 10, height: 10), isMatch: false),         // stranger
            face(rect: CGRect(x: 100, y: 0, width: 10, height: 10), isHidden: true, personID: member),
        ]
        let map: [PersonID: Bool] = [member: true, sharingOff: false]
        let (rects, ids) = DestinationRender.reblurRects(faces: faces, distributeByPerson: map)
        let verdicts = DestinationRender.verdicts(faces: faces, distributeByPerson: map)

        let expectedRects = verdicts.filter(\.addsReblurRect).map { faces[$0.faceIndex].rect }
        XCTAssertEqual(rects, expectedRects, "rects must be exactly the addsReblurRect verdicts, in face order")
        XCTAssertEqual(ids, Set(verdicts.filter(\.addsReblurRect).compactMap(\.personID)))
        // Concretely: non-member, sharing-off, unresolved re-blur; member keeps; stranger/hidden add nothing.
        XCTAssertEqual(rects.map(\.origin.x), [20, 40, 60])
        XCTAssertEqual(ids, [nonMember, sharingOff])
    }

    // MARK: Seeded pure-property fuzz — the fail-closed keep rule, over randomized rosters and maps

    /// PROPERTY (the hard invariant): a KEEP verdict exists ONLY for a not-hidden recognised match whose
    /// REAL person id has an explicit `true` in the map — no random roster/map combination may keep a
    /// non-confirmed member. Deterministic seeds, so a failure names its exact reproduction.
    func test_fuzz_noKeepWithoutPositiveConfirmation() {
        var rng = SplitMix64(seed: 0xC0FFEE)
        let idPool = (0..<6).map { _ in UUID() }
        for iteration in 0..<2000 {
            let faceCount = Int(rng.next() % 5)
            let faces = (0..<faceCount).map { i in
                face(rect: CGRect(x: CGFloat(i) * 15, y: 0, width: 10, height: 10),
                     isMatch: rng.next() % 4 != 0,
                     isHidden: rng.next() % 5 == 0,
                     personID: rng.next() % 3 == 0 ? nil : idPool[Int(rng.next() % 6)])
            }
            var map: [PersonID: Bool] = [:]
            for id in idPool where rng.next() % 3 != 2 {   // some ids absent (not-loaded / non-member)
                map[id] = rng.next() % 2 == 0
            }
            let verdicts = DestinationRender.verdicts(faces: faces, distributeByPerson: map)
            for v in verdicts {
                if v.decision == .keep {
                    guard let pid = v.personID else {
                        return XCTFail("seed 0xC0FFEE iter \(iteration): keep with nil personID")
                    }
                    XCTAssertEqual(map[pid], true,
                                   "seed 0xC0FFEE iter \(iteration): keep without an explicit true")
                    XCTAssertTrue(v.isMatch && !v.isHidden,
                                  "seed 0xC0FFEE iter \(iteration): keep for a hidden/stranger face")
                }
                // And the rect derivation stays consistent with the decision.
                XCTAssertEqual(v.addsReblurRect, v.decision == .obscure && v.isMatch && !v.isHidden,
                               "seed 0xC0FFEE iter \(iteration): addsReblurRect out of step")
            }
            // reblurRects agreement holds for every random combination too.
            let (rects, _) = DestinationRender.reblurRects(faces: faces, distributeByPerson: map)
            XCTAssertEqual(rects.count, verdicts.filter(\.addsReblurRect).count,
                           "seed 0xC0FFEE iter \(iteration): rects/verdicts disagreement")
        }
    }
}

/// Deterministic seeded RNG for the fuzz harnesses (SplitMix64) — identical sequences per seed on every
/// run and platform, so a failing iteration is exactly reproducible.
struct SplitMix64: RandomNumberGenerator {
    private var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
}
