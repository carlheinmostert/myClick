import Foundation

/// TEMPORARY AN8 diagnostic (issue #942 follow-up). Pins the exact directory iOS stages a Files-picker
/// `asCopy: true` import into, so the AN8 launch sweep can be NARROWED from its current safe SUPERSET of
/// app-tmp subdirs down to the one landing dir. The OS creates that copy BEFORE the delegate sees the URL,
/// and the landing path is undocumented + iOS-version-dependent, so it cannot be pinned from code — only
/// observed. A single device import writes one record here; read it off the device, pin the dir, then
/// DELETE this file and its one call site in `FilesImportPicker`.
///
/// ## Privacy (LOAD-BEARING)
///
/// These imports are potentially children's photos. This probe records the DIRECTORY PATH ONLY — never a
/// `lastPathComponent` (filename) and never any file CONTENTS. The file extension (e.g. `jpg`) and a count
/// are recorded because they are not identifying; a filename or byte is never touched.
///
/// ## Gating + how to read it
///
/// Compiled ONLY under DEBUG — a release build for end users contains no call into this type at all (the
/// call site is `#if DEBUG` guarded) and the body is `#if DEBUG` guarded so it is dead weight nowhere.
/// Mirrors `ShareDiagnostic`'s file doctrine: append-only under Application Support, complete file
/// protection + backup exclusion so it never rides out to iCloud, and a `relativePath` a device read can
/// `devicectl device copy from <device> --domain-type appDataContainer --domain-identifier <bundleID>
/// --source Library/Application\ Support/an8-files-import-landing.txt --destination .` pull off. (os_log is
/// not readable via idevicesyslog on modern iOS, so a file is used per the repo's device-diagnostic pattern.)
enum FilesImportLandingProbe {

    /// The relative on-device path of the diagnostic file, under Application Support. Returned to callers
    /// (and the task harness) so a device read can `devicectl copy` it off.
    static let relativePath = "an8-files-import-landing.txt"

    #if DEBUG

    /// Record the DISTINCT parent directories the delivered `asCopy: true` URLs landed in (one line per
    /// distinct dir, with a count and the extensions seen), relative to `NSTemporaryDirectory()` when under
    /// it. Called ONCE per pick, on the DELIVERED urls BEFORE they are claimed/moved out of the landing dir.
    /// Best-effort: any IO error is swallowed (a diagnostic must never alter the flow it observes).
    ///
    /// - Parameter urls: the URLs the document-picker delegate received (the OS-created copies). Only their
    ///   `deletingLastPathComponent()` (directory) and `pathExtension` are read — never `lastPathComponent`.
    static func record(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        let tmpRoot = NSTemporaryDirectory()
        let ts = ISO8601DateFormatter().string(from: Date())

        // Group by parent DIRECTORY only. Never touch the filename or bytes.
        var byDir: [String: (count: Int, exts: Set<String>)] = [:]
        for url in urls {
            let dir = url.deletingLastPathComponent().path
            var entry = byDir[dir] ?? (0, [])
            entry.count += 1
            let ext = url.pathExtension.lowercased()
            if !ext.isEmpty { entry.exts.insert(ext) }
            byDir[dir] = entry
        }

        var lines = ""
        for (dir, entry) in byDir {
            let underTmp = dir == tmpRoot || dir.hasPrefix(tmpRoot)
            // Show the path RELATIVE to tmp when under it (the interesting delta), else the absolute dir.
            let shown: String
            if underTmp {
                let rel = String(dir.dropFirst(tmpRoot.count))
                shown = "<tmp>/" + (rel.isEmpty ? "" : rel)
            } else {
                shown = dir
            }
            let exts = entry.exts.sorted().joined(separator: ",")
            lines += "\(ts)\tunderTmp=\(underTmp)\tdir=\(shown)\tcount=\(entry.count)\texts=\(exts)\n"
        }
        append(lines)
    }

    private static var fileURL: URL? {
        guard let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        else { return nil }
        return dir.appendingPathComponent(relativePath, isDirectory: false)
    }

    private static func append(_ text: String) {
        guard let url = fileURL, let data = text.data(using: .utf8) else { return }
        let fm = FileManager.default
        // Application Support is not guaranteed present on a clean install.
        try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let handle = try? FileHandle(forWritingTo: url) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: data)
        } else {
            // File absent — create it WITH the at-rest posture in one atomic write (closes the
            // create-then-protect window), matching ShareDiagnostic.
            try? FileProtection.writeProtected(data, to: url)
        }
        // ADR-0005 scratch posture: complete file protection + backup exclusion, so this on-device
        // diagnostic never rides out to iCloud. Best-effort.
        try? FileProtection.protectExisting(url)
    }

    #endif
}
