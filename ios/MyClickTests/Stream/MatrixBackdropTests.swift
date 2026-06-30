import XCTest
import SwiftUI
@testable import MyClick

/// The pure column model behind the live "Matrix" streaming backdrop (MatrixBackdrop.swift). The LOOK is
/// judged on device, but the falling-column maths — deterministic field generation, the wrapping head
/// progress, and the comet-tail brightness falloff — is pure and unit-testable here.
final class MatrixBackdropTests: XCTestCase {

    // MARK: Field generation — deterministic, bounded, cheap

    func test_fieldHasFixedColumnCount() {
        XCTAssertEqual(MatrixField.columns().count, MatrixField.columnCount,
                       "the always-on backdrop uses a FIXED small column count (the cost cap)")
    }

    func test_fieldIsDeterministicForASeed() {
        // The look must be reproducible run-to-run — same seed ⇒ identical columns (no Hashable-randomised drift).
        let a = MatrixField.columns(seed: 12345)
        let b = MatrixField.columns(seed: 12345)
        XCTAssertEqual(a, b, "the same seed yields the same field every time")
    }

    func test_differentSeedsDiffer() {
        let a = MatrixField.columns(seed: 1)
        let b = MatrixField.columns(seed: 2)
        XCTAssertNotEqual(a, b, "different seeds vary the field")
    }

    func test_columnsSpreadAcrossWidth() {
        let cols = MatrixField.columns()
        // x is a normalised 0…1 centre; all in range and strictly increasing left→right.
        for c in cols {
            XCTAssertGreaterThanOrEqual(c.x, 0)
            XCTAssertLessThanOrEqual(c.x, 1)
        }
        let xs = cols.map { $0.x }
        XCTAssertEqual(xs, xs.sorted(), "columns are laid out left to right")
    }

    func test_columnsHaveSaneAnimationParameters() {
        for c in MatrixField.columns() {
            XCTAssertGreaterThan(c.period, 0, "a positive fall period (no divide-by-zero in headProgress)")
            XCTAssertGreaterThanOrEqual(c.phase, 0)
            XCTAssertLessThan(c.phase, 1, "phase is a fractional cycle offset")
            XCTAssertGreaterThan(c.tail, 0, "every column has at least a one-cell comet tail")
            XCTAssertFalse(c.glyphRows.isEmpty, "every column has a stable glyph sequence")
        }
    }

    // MARK: Head progress — falls top→bottom, wraps cleanly

    func test_headProgressIsNormalised() {
        let c = MatrixField.columns().first!
        for t in stride(from: 0.0, to: 50.0, by: 0.37) {
            let p = c.headProgress(at: t)
            XCTAssertGreaterThanOrEqual(p, 0)
            XCTAssertLessThan(p, 1, "head progress is the fractional part of the fall cycle")
        }
    }

    func test_headProgressWrapsEveryPeriod() {
        // At t and t + period the head is at the SAME place (a full cycle later) — the rain loops cleanly.
        let c = MatrixColumn(index: 0, x: 0.5, period: 6.0, phase: 0.0, tail: 4, glyphRows: [0])
        XCTAssertEqual(c.headProgress(at: 0), c.headProgress(at: 6.0), accuracy: 1e-9)
        XCTAssertEqual(c.headProgress(at: 1.5), c.headProgress(at: 7.5), accuracy: 1e-9)
    }

    func test_headFallsDownwardOverTime() {
        // Within a single cycle (before the wrap) the head's progress strictly increases — it falls DOWN.
        let c = MatrixColumn(index: 0, x: 0.5, period: 10.0, phase: 0.0, tail: 4, glyphRows: [0])
        XCTAssertLessThan(c.headProgress(at: 1.0), c.headProgress(at: 2.0))
        XCTAssertLessThan(c.headProgress(at: 2.0), c.headProgress(at: 3.0))
    }

    func test_phaseStaggersTheStart() {
        // Two columns with different phase are at different points in their fall at the same instant.
        let a = MatrixColumn(index: 0, x: 0.2, period: 6.0, phase: 0.0, tail: 4, glyphRows: [0])
        let b = MatrixColumn(index: 1, x: 0.8, period: 6.0, phase: 0.5, tail: 4, glyphRows: [0])
        XCTAssertNotEqual(a.headProgress(at: 0), b.headProgress(at: 0),
                          "phase staggers the columns so they don't all fall in lockstep")
    }

    // MARK: Comet-tail brightness — head brightest, fades to nothing

    func test_headIsFullBrightness() {
        let c = MatrixColumn(index: 0, x: 0.5, period: 6, phase: 0, tail: 5, glyphRows: [0])
        XCTAssertEqual(c.brightness(cellsBehind: 0), 1.0, accuracy: 1e-9, "the head cell is full brightness")
    }

    func test_tailFadesMonotonically() {
        let c = MatrixColumn(index: 0, x: 0.5, period: 6, phase: 0, tail: 5, glyphRows: [0])
        var last = c.brightness(cellsBehind: 0)
        for behind in 1...5 {
            let b = c.brightness(cellsBehind: behind)
            XCTAssertLessThan(b, last, "each trailing cell is dimmer than the one ahead of it")
            XCTAssertGreaterThanOrEqual(b, 0)
            last = b
        }
    }

    func test_beyondTailIsDark() {
        let c = MatrixColumn(index: 0, x: 0.5, period: 6, phase: 0, tail: 4, glyphRows: [0])
        XCTAssertEqual(c.brightness(cellsBehind: 5), 0, "a cell past the tail length is dark")
        XCTAssertEqual(c.brightness(cellsBehind: 99), 0)
        XCTAssertEqual(c.brightness(cellsBehind: -1), 0, "a negative offset is dark, never crashes")
    }

    // MARK: The glyph alphabet — monochrome, bounded, stable indexing

    func test_glyphSetIsNonEmptyAndIndexesSafely() {
        XCTAssertFalse(MatrixGlyphs.set.isEmpty)
        // Indexing wraps for any integer (including negatives) — never traps.
        XCTAssertEqual(MatrixGlyphs.glyph(0), MatrixGlyphs.set[0])
        XCTAssertEqual(MatrixGlyphs.glyph(MatrixGlyphs.set.count), MatrixGlyphs.set[0], "wraps at the set length")
        XCTAssertFalse(MatrixGlyphs.glyph(-1).isEmpty, "a negative index still resolves to a real glyph")
        XCTAssertFalse(MatrixGlyphs.glyph(10_000).isEmpty)
    }
}
