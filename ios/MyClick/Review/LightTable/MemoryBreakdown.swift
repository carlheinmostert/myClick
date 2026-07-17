#if DEBUG
import Foundation
import Darwin

/// THE VM-REGION CATEGORY BREAKDOWN (wave-membreakdown — the leak-locator instrument).
///
/// WHY THIS EXISTS. A rapid-photo burst leaves the app stuck near ~1.7 GB even after every photo is deleted —
/// memory that should be freed but isn't. The on-device Instruments profiler (xctrace) won't connect to the
/// rig phone (an Xcode/iOS DDI version mismatch), so we have to measure from INSIDE the app. `MemoryProbe`
/// answers HOW MUCH (the single `phys_footprint` number Jetsam scores); this answers WHERE — it splits the
/// resident footprint by the kernel's VM user-tag, the same breakdown Instruments' "VM Tracker" shows. That
/// single fact localises the leak: a stuck pile under `IOSurface` / `IOAccelerator` means GPU/CoreImage image
/// buffers (CVPixelBuffer / Metal textures) aren't released; under `CoreGraphics` / `CGImage` means a retained
/// CGImage; under the malloc heap means a retained Swift object holding the bytes. Knowing which bucket is the
/// whole diagnostic.
///
/// HOW IT WORKS. It walks THIS task's virtual-memory map region by region with `vm_region_64` under the
/// `VM_REGION_EXTENDED_INFO` flavor (the public, iOS-available equivalent of `mach_vm_region` — `mach_vm_region`
/// itself is not exposed in the iOS SDK, only `vm_region_64` / `vm_region_recurse_64` are). Each region reports
/// a `user_tag` and a resident page count; we sum `pages_resident * page_size` by tag, map the tag to a
/// human name from the SDK's `<mach/vm_statistics.h>` `VM_MEMORY_*` table, and return the categories sorted by
/// resident bytes descending. The total across all regions roughly tracks `MemoryProbe.physFootprintMB` (it is
/// resident bytes, a slightly different accounting than `phys_footprint`, so the two won't be identical — but
/// they move together, which is what a leak hunt needs).
///
/// NUMBERS ONLY (never image content — privacy law), DEBUG only. It is a passive reader: it allocates only a
/// small dictionary and never touches pixel data or app state, so sampling it on a timer or at-peak does not
/// perturb the footprint it measures.
///
/// NOT CHEAP, AND THE OLD NUMBER HERE WAS INVENTED. This line used to read "Cheap-ish — a few dozen Mach
/// round-trips per call". It is one `vm_region_64` trap PER VM REGION, walked until the address space ends —
/// in a camera + Metal + CoreImage app that is hundreds to thousands, not dozens. Nobody had counted. That
/// unverified "few dozen" is precisely what made a per-2-seconds main-thread call in `MemoryWatchdog` look
/// free, and it is why a main-thread hitch went unsuspected here for months. Call it on a coarse timer / at
/// peak, never per frame — and never on the main thread: the watchdog now walks it on a private serial
/// `.utility` queue. Being footprint-neutral never made it time-neutral.
enum MemoryBreakdown {

    /// One named category and its resident byte total. `name` is the human label for the VM user-tag (e.g.
    /// "IOSurface", "malloc heap", "CoreImage"); `bytes` is the summed resident size of every region carrying
    /// that tag. The list is the leak-locator's whole output.
    struct Category: Equatable {
        let name: String
        let bytes: UInt64
        /// The resident size in binary MB, for human-readable logs / the Settings readout.
        var mb: Double { Double(bytes) / 1024 / 1024 }
    }

    /// The result of one VM walk: the per-tag categories sorted by `bytes` descending, plus the total resident
    /// across ALL regions (which roughly tracks `MemoryProbe.physFootprintMB`). `totalBytes` is summed over
    /// every region, not only the top-N, so it stays honest even when callers display a truncated list.
    struct Snapshot: Equatable {
        let categories: [Category]
        let totalBytes: UInt64
        /// Total resident in binary MB.
        var totalMB: Double { Double(totalBytes) / 1024 / 1024 }

        /// The top `n` categories (already sorted descending), for a compact readout. Returns all of them when
        /// `n` exceeds the count. Numbers only.
        func top(_ n: Int) -> [Category] { Array(categories.prefix(max(0, n))) }
    }

    // VM_REGION_EXTENDED_INFO is flavor 13 on current SDKs (it was historically documented as 9; the symbol is
    // imported into Swift so we use it directly rather than a magic literal). It yields a
    // `vm_region_extended_info_data_t` whose fields include `user_tag`, `pages_resident`, `pages_dirtied`,
    // `pages_swapped_out`, and `share_mode` — exactly the per-region accounting VM Tracker reads.

    /// Walk this task's VM regions and sum resident bytes by user-tag, mapped to human category names. Returns
    /// the categories sorted by bytes descending plus the all-regions resident total. The walk is bounded by
    /// the kernel returning a non-`KERN_SUCCESS` once it runs off the end of the address space, so it always
    /// terminates.
    static func snapshot() -> Snapshot {
        var byTag: [Int: UInt64] = [:]
        var total: UInt64 = 0

        var address: vm_address_t = 0
        let pageSize = UInt64(vm_kernel_page_size)
        // The extended-info struct is a run of `integer_t` (Int32) words; `count` is its length in those words,
        // which is what the Mach call wants and writes back.
        let infoCount = mach_msg_type_number_t(
            MemoryLayout<vm_region_extended_info_data_t>.size / MemoryLayout<integer_t>.size)

        while true {
            var size: vm_size_t = 0
            var info = vm_region_extended_info_data_t()
            var count = infoCount
            var objectName: mach_port_t = 0

            // Bind the struct as an Int32 buffer (the flavor-agnostic `vm_region_info_t` the call expects) for
            // the duration of the call only, then read the typed fields back from `info`.
            let kr = withUnsafeMutablePointer(to: &info) { infoPtr -> kern_return_t in
                infoPtr.withMemoryRebound(to: Int32.self, capacity: Int(count)) { intPtr in
                    vm_region_64(mach_task_self_,
                                 &address,
                                 &size,
                                 VM_REGION_EXTENDED_INFO,
                                 intPtr,
                                 &count,
                                 &objectName)
                }
            }
            // The walk ends when the kernel reports no further region (KERN_INVALID_ADDRESS past the last one),
            // or any other failure. Either way we stop — a partial sum is still a useful reading.
            guard kr == KERN_SUCCESS else { break }

            let resident = UInt64(info.pages_resident) * pageSize
            byTag[Int(info.user_tag), default: 0] += resident
            total &+= resident

            // Advance past this region to the next. A zero-size region would loop forever; guard against it.
            guard size > 0 else { break }
            address &+= vm_address_t(size)
        }

        // Bucket the per-tag sums into named categories, folding the whole malloc family into one "malloc heap"
        // line so the readout isn't fragmented across tiny/small/large/nano sub-allocators.
        var byName: [String: UInt64] = [:]
        for (tag, bytes) in byTag {
            byName[categoryName(forTag: tag), default: 0] += bytes
        }

        let categories = byName
            .map { Category(name: $0.key, bytes: $0.value) }
            .sorted { $0.bytes > $1.bytes }

        return Snapshot(categories: categories, totalBytes: total)
    }

    /// Convenience: the categories alone, sorted by bytes descending. Pairs with `snapshot()` for callers that
    /// only need the list.
    static func byCategory() -> [Category] { snapshot().categories }

    // MARK: - Tag -> name mapping

    /// The bucket label every malloc-family tag folds into, so a future reader can group/strip it if needed.
    static let mallocHeapName = "malloc heap"

    /// Map a VM user-tag to a human category name. The malloc family (`VM_MEMORY_MALLOC*`) all collapses to
    /// `mallocHeapName`; every other known tag gets its own name; anything unmapped becomes `"tag <n>"` so an
    /// unexpected allocator is still visible (loud-not-silent) rather than dropped. Tag 0 is untagged anonymous
    /// memory (stacks, plain `mmap`, etc.) and is surfaced as "untagged".
    ///
    /// The names mirror the SDK's `VM_MEMORY_*` table in `<mach/vm_statistics.h>`
    /// (`xcrun --sdk iphoneos --show-sdk-path`/usr/include/mach/vm_statistics.h), so the labels match what
    /// Instruments' VM Tracker shows. Kept as a literal map (not `#define`-reflected) because the constants are
    /// not all importable into Swift and the values are stable kernel ABI.
    static func categoryName(forTag tag: Int) -> String {
        // Whole malloc family -> one bucket. Covers the contiguous 1...13 malloc/realloc/sbrk range plus the
        // historical TCMALLOC/DYLD_MALLOC tags.
        switch tag {
        case 1, 2, 3, 4, 6, 7, 8, 9, 11, 12, 13: return mallocHeapName   // MALLOC, _SMALL/_LARGE/_HUGE,
                                                                          // REALLOC, _TINY, _LARGE_REUSABLE/
                                                                          // _REUSED, _NANO, _MEDIUM, _PROB_GUARD
        case 5: return mallocHeapName                                     // SBRK (uninteresting, fold in)
        case 53: return mallocHeapName                                    // TCMALLOC
        case 61: return mallocHeapName                                    // DYLD_MALLOC
        default: break
        }
        return Self.tagNames[tag] ?? "tag \(tag)"
    }

    /// The authoritative tag -> name table, transcribed from `<mach/vm_statistics.h>`'s `VM_MEMORY_*` defines.
    /// The image-pipeline tags a leak hunt cares about most — IOSurface, IOAccelerator, IOKit, CoreImage,
    /// CGImage, ImageIO, CoreGraphics (+ its data/shared/framebuffer/backingstore variants), CoreAnimation
    /// (LayerKit), Metal/GLSL/OpenCL, RawCamera, VideoBitstream — are all present and named. Malloc-family tags
    /// are intentionally absent here (they are folded in `categoryName` above).
    private static let tagNames: [Int: String] = [
        0: "untagged",                       // anonymous / stacks / plain mmap (no user_tag)
        10: "AnalysisTool",                  // VM_MEMORY_ANALYSIS_TOOL
        20: "MachMsg",                       // VM_MEMORY_MACH_MSG
        21: "IOKit",                         // VM_MEMORY_IOKIT
        22: "VMReclaim",                     // VM_MEMORY_VM_RECLAIM
        30: "Stack",                         // VM_MEMORY_STACK
        31: "Guard",                         // VM_MEMORY_GUARD
        32: "SharedPmap",                    // VM_MEMORY_SHARED_PMAP
        33: "Dylib",                         // VM_MEMORY_DYLIB
        34: "ObjCDispatchers",               // VM_MEMORY_OBJC_DISPATCHERS
        35: "UnsharedPmap",                  // VM_MEMORY_UNSHARED_PMAP
        36: "LibChannel",                    // VM_MEMORY_LIBCHANNEL
        40: "AppKit",                        // VM_MEMORY_APPKIT
        41: "Foundation",                    // VM_MEMORY_FOUNDATION
        42: "CoreGraphics",                  // VM_MEMORY_COREGRAPHICS
        43: "CoreServices",                  // VM_MEMORY_CORESERVICES (== Carbon)
        44: "Java",                          // VM_MEMORY_JAVA
        45: "CoreData",                      // VM_MEMORY_COREDATA
        46: "CoreDataObjectIDs",             // VM_MEMORY_COREDATA_OBJECTIDS
        50: "ATS",                           // VM_MEMORY_ATS (font)
        51: "CoreAnimation",                 // VM_MEMORY_LAYERKIT (CoreAnimation / QuartzCore layers)
        52: "CGImage",                       // VM_MEMORY_CGIMAGE
        54: "CoreGraphicsData",              // VM_MEMORY_COREGRAPHICS_DATA
        55: "CoreGraphicsShared",            // VM_MEMORY_COREGRAPHICS_SHARED
        56: "CoreGraphicsFramebuffers",      // VM_MEMORY_COREGRAPHICS_FRAMEBUFFERS
        57: "CoreGraphicsBackingStores",     // VM_MEMORY_COREGRAPHICS_BACKINGSTORES
        58: "CoreGraphicsXalloc",            // VM_MEMORY_COREGRAPHICS_XALLOC
        60: "Dyld",                          // VM_MEMORY_DYLD
        62: "SQLite",                        // VM_MEMORY_SQLITE
        63: "JavaScriptCore",                // VM_MEMORY_JAVASCRIPT_CORE (== WebAssembly)
        64: "JSJITExecutableAllocator",      // VM_MEMORY_JAVASCRIPT_JIT_EXECUTABLE_ALLOCATOR
        65: "JSJITRegisterFile",             // VM_MEMORY_JAVASCRIPT_JIT_REGISTER_FILE
        66: "GLSL",                          // VM_MEMORY_GLSL (OpenGL shaders)
        67: "OpenCL",                        // VM_MEMORY_OPENCL
        68: "CoreImage",                     // VM_MEMORY_COREIMAGE
        69: "WebCorePurgeableBuffers",       // VM_MEMORY_WEBCORE_PURGEABLE_BUFFERS
        70: "ImageIO",                       // VM_MEMORY_IMAGEIO
        71: "CoreProfile",                   // VM_MEMORY_COREPROFILE
        72: "AssetsD",                       // VM_MEMORY_ASSETSD
        73: "OSAllocOnce",                   // VM_MEMORY_OS_ALLOC_ONCE
        74: "LibDispatch",                   // VM_MEMORY_LIBDISPATCH
        75: "Accelerate",                    // VM_MEMORY_ACCELERATE
        76: "CoreUI",                        // VM_MEMORY_COREUI
        77: "CoreUIFile",                    // VM_MEMORY_COREUIFILE
        78: "Genealogy",                     // VM_MEMORY_GENEALOGY
        79: "RawCamera",                     // VM_MEMORY_RAWCAMERA
        80: "CorpseInfo",                    // VM_MEMORY_CORPSEINFO
        81: "ASL",                           // VM_MEMORY_ASL (logging)
        82: "SwiftRuntime",                  // VM_MEMORY_SWIFT_RUNTIME
        83: "SwiftMetadata",                 // VM_MEMORY_SWIFT_METADATA
        84: "DHMM",                          // VM_MEMORY_DHMM
        85: "DFR",                           // VM_MEMORY_DFR
        86: "SceneKit",                      // VM_MEMORY_SCENEKIT
        87: "Skywalk",                       // VM_MEMORY_SKYWALK
        88: "IOSurface",                     // VM_MEMORY_IOSURFACE (the big GPU-image bucket)
        89: "LibNetwork",                    // VM_MEMORY_LIBNETWORK
        90: "Audio",                         // VM_MEMORY_AUDIO
        91: "VideoBitstream",                // VM_MEMORY_VIDEOBITSTREAM
        92: "CMXPC",                         // VM_MEMORY_CM_XPC
        93: "CMRPC",                         // VM_MEMORY_CM_RPC
        94: "CMMemoryPool",                  // VM_MEMORY_CM_MEMORYPOOL
        95: "CMReadCache",                   // VM_MEMORY_CM_READCACHE
        96: "CMCrabs",                       // VM_MEMORY_CM_CRABS
        97: "QuickLookThumbnails",           // VM_MEMORY_QUICKLOOK_THUMBNAILS
        98: "Accounts",                      // VM_MEMORY_ACCOUNTS
        99: "Sanitizer",                     // VM_MEMORY_SANITIZER
        100: "IOAccelerator",                // VM_MEMORY_IOACCELERATOR (Metal/GPU allocator)
        101: "CMRegWarp",                    // VM_MEMORY_CM_REGWARP
        102: "EARDecoder",                   // VM_MEMORY_EAR_DECODER
        103: "CoreUICachedImageData",        // VM_MEMORY_COREUI_CACHED_IMAGE_DATA
        104: "ColorSync",                    // VM_MEMORY_COLORSYNC
        105: "BTInfo",                       // VM_MEMORY_BTINFO
        106: "CMHLS",                        // VM_MEMORY_CM_HLS
        107: "CompositorServices",           // VM_MEMORY_COMPOSITOR_SERVICES
        // Application-specific tags (240...255) and Rosetta (230...239) are rare on-device; they fall through
        // to "tag <n>" so they remain visible if they ever appear.
    ]
}
#endif
