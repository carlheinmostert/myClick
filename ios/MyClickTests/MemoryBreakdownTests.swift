// MyClickTests/MemoryBreakdownTests.swift
#if DEBUG
import XCTest
@testable import MyClick

/// Unit coverage for the VM-region category breakdown (wave-membreakdown — the leak-locator instrument).
///
/// Two kinds of test:
///   1. A LIVE walk of the host's (macOS / simulator) own VM map — the same `vm_region_64` /
///      `VM_REGION_EXTENDED_INFO` mechanism the device uses — proving the walk terminates, returns a non-empty
///      sorted list with a positive total, and surfaces the always-present malloc heap. This runs on the CI
///      runner because the Mach VM map exists on every Darwin process, device or not.
///   2. A PURE test of the tag -> name mapping (no Mach call), pinning the malloc-family folding, the named
///      image-pipeline tags a leak hunt depends on, and the unknown-tag fallback.
///
/// `#if DEBUG` because the instrument itself is DEBUG-only.
final class MemoryBreakdownTests: XCTestCase {

    // MARK: - Live VM walk on the host

    /// The walk runs on the host, terminates, and returns a non-empty, descending-sorted category list with a
    /// positive resident total — and that total matches the sum of the per-category bytes (no region double-
    /// counted or dropped between the per-tag sum and the per-name fold).
    func test_byCategory_returnsNonEmptySortedListWithPositiveTotal() {
        let snapshot = MemoryBreakdown.snapshot()

        XCTAssertFalse(snapshot.categories.isEmpty, "the host process always has mapped VM regions")
        XCTAssertGreaterThan(snapshot.totalBytes, 0, "resident total must be positive")

        // Sorted descending by bytes.
        let bytes = snapshot.categories.map(\.bytes)
        XCTAssertEqual(bytes, bytes.sorted(by: >), "categories must be sorted by bytes descending")

        // The total equals the sum of the named categories (the fold conserves bytes).
        let summed = snapshot.categories.reduce(UInt64(0)) { $0 + $1.bytes }
        XCTAssertEqual(summed, snapshot.totalBytes, "category bytes must sum to the reported total")

        // `byCategory()` is the snapshot's category list. Assert ITS OWN invariants (non-empty, descending by
        // bytes) rather than exact equality to the SEPARATE `snapshot` walk above: two live VM walks happen at
        // different instants, so the tiny tail categories legitimately reorder between them — equality there is
        // not an API contract and flakes in CI (it passed only when the two walks happened to coincide).
        let byCategory = MemoryBreakdown.byCategory()
        XCTAssertFalse(byCategory.isEmpty, "byCategory() must return the mapped VM regions")
        let byCategoryBytes = byCategory.map(\.bytes)
        XCTAssertEqual(byCategoryBytes, byCategoryBytes.sorted(by: >), "byCategory() must be sorted by bytes descending")
    }

    /// The malloc heap bucket is present in a live walk — every Darwin process has malloc-tagged regions, and
    /// they are the family the leak hunt folds into one line. Confirms the fold actually fires on real data.
    func test_byCategory_includesMallocHeap() {
        let names = MemoryBreakdown.byCategory().map(\.name)
        XCTAssertTrue(names.contains(MemoryBreakdown.mallocHeapName),
                      "a live walk must surface the malloc heap bucket; got \(names)")
    }

    /// `Snapshot.top(n)` returns at most `n`, already sorted, and the prefix of the full list.
    func test_topN_returnsSortedPrefix() {
        let snapshot = MemoryBreakdown.snapshot()
        let top3 = snapshot.top(3)
        XCTAssertLessThanOrEqual(top3.count, 3)
        XCTAssertEqual(top3, Array(snapshot.categories.prefix(3)))
        // A huge N just returns everything; a zero/negative N returns nothing.
        XCTAssertEqual(snapshot.top(10_000), snapshot.categories)
        XCTAssertTrue(snapshot.top(0).isEmpty)
    }

    // MARK: - Pure tag -> name mapping

    /// The whole malloc family folds into the single `malloc heap` bucket, so the readout isn't fragmented
    /// across the tiny/small/large/nano/medium sub-allocators (tags 1...13) plus TCMALLOC (53) and
    /// DYLD_MALLOC (61).
    func test_mappingFoldsMallocFamilyIntoOneBucket() {
        for tag in [1, 2, 3, 4, 5, 6, 7, 8, 9, 11, 12, 13, 53, 61] {
            XCTAssertEqual(MemoryBreakdown.categoryName(forTag: tag), MemoryBreakdown.mallocHeapName,
                           "tag \(tag) should fold into the malloc heap bucket")
        }
    }

    /// The image-pipeline tags a leak hunt cares about most map to their expected human names — these are the
    /// buckets the diagnostic reads to localise the stuck ~1.7 GB (GPU/CoreImage vs CGImage vs ...).
    func test_mappingNamesTheImagePipelineTags() {
        let expected: [Int: String] = [
            88: "IOSurface",        // GPU-image buffers (CVPixelBuffer / Metal textures)
            100: "IOAccelerator",   // Metal/GPU allocator
            21: "IOKit",
            68: "CoreImage",
            52: "CGImage",
            70: "ImageIO",
            42: "CoreGraphics",
            51: "CoreAnimation",    // LayerKit
            66: "GLSL",
            79: "RawCamera",
            91: "VideoBitstream",
        ]
        for (tag, name) in expected {
            XCTAssertEqual(MemoryBreakdown.categoryName(forTag: tag), name,
                           "tag \(tag) should map to \(name)")
        }
    }

    /// Tag 0 (untagged anonymous memory: stacks, plain mmap) is named, not dropped.
    func test_mappingNamesUntaggedMemory() {
        XCTAssertEqual(MemoryBreakdown.categoryName(forTag: 0), "untagged")
    }

    /// An unmapped tag falls through to a visible `tag <n>` label (loud, not silent), so an unexpected
    /// allocator is never silently dropped from the breakdown.
    func test_mappingFallsBackToVisibleTagLabel() {
        XCTAssertEqual(MemoryBreakdown.categoryName(forTag: 199), "tag 199")
        XCTAssertEqual(MemoryBreakdown.categoryName(forTag: 240), "tag 240")
    }
}
#endif
