import SwiftUI

#if MYCLICK_DEVELOPER
/// The pure batch fold for the provenance report — unit-tested without UI. Honest about absence: photos
/// that read back nil count toward `total` but not `stamped`, so the report can say "N of M carried a
/// stamp" rather than pretending every photo had one.
enum ProvenanceReport {
    struct Aggregate {
        var total = 0
        var stamped = 0
        var totalKept = 0
        var totalObscured = 0
        var distinctClicks = Set<UUID>()
        var captureCount = 0
        var importCount = 0
        var earliest: Date?
        var latest: Date?
    }

    static func aggregate(_ read: [ProvenanceStamp?]) -> Aggregate {
        var agg = Aggregate()
        agg.total = read.count
        for case let stamp? in read {
            agg.stamped += 1
            agg.totalKept += stamp.kept
            agg.totalObscured += stamp.obscured
            agg.distinctClicks.formUnion(stamp.clickIDs)
            switch stamp.mode {
            case .capture: agg.captureCount += 1
            case .import: agg.importCount += 1
            }
            agg.earliest = [agg.earliest, stamp.timestamp].compactMap { $0 }.min()
            agg.latest = [agg.latest, stamp.timestamp].compactMap { $0 }.max()
        }
        return agg
    }
}

/// Dev-only on-demand provenance report (gated on `#if MYCLICK_DEVELOPER`, which ships in Release per
/// ADR-0047 — present in the public build but hidden at runtime behind the triple-tap reveal, not compiled out).
/// Pick photos, read
/// their stamps back with `ProvenanceReader`, and show a per-photo + batch-aggregate readout. Click ids are
/// resolved to NAMES locally (via the live roster names), so the file stamp itself stays name-free.
struct ProvenanceReportView: View {
    /// id -> name resolver, injected from Settings (the same `contributingClicks`/Click-name source the app
    /// already holds on-device). A missing id falls back to its short uuid — never blank.
    let clickName: (UUID) -> String

    @State private var showPhotosPicker = false
    @State private var showFilesPicker = false
    @State private var stamps: [ProvenanceStamp?] = []

    private var aggregate: ProvenanceReport.Aggregate { ProvenanceReport.aggregate(stamps) }

    var body: some View {
        List {
            Section {
                Button("Read photos (camera roll)") { showPhotosPicker = true }
                Button("Read files") { showFilesPicker = true }
            } footer: {
                Text("Reads the in-file provenance stamp back from photos myClick developed. A photo with no stamp reads as \u{201C}no stamp found\u{201D} — not an error. The stamp survives a web-CMS upload and modern photo pipelines; server-side resizers and social platforms strip all metadata, so there the stamp is simply absent, never tampered.")
            }
            .cardSurface()

            if !stamps.isEmpty {
                Section("Batch") {
                    LabeledContent("Stamped", value: "\(aggregate.stamped) of \(aggregate.total)")
                    LabeledContent("Kept", value: "\(aggregate.totalKept)")
                    LabeledContent("Obscured", value: "\(aggregate.totalObscured)")
                    LabeledContent("By mode", value: "\(aggregate.captureCount) photographed · \(aggregate.importCount) import")
                    LabeledContent("Distinct Clicks", value: "\(aggregate.distinctClicks.count)")
                    if let e = aggregate.earliest, let l = aggregate.latest {
                        LabeledContent("Span", value: "\(e.formatted()) – \(l.formatted())")
                    }
                }
                .cardSurface()
                Section("Per photo") {
                    ForEach(Array(stamps.enumerated()), id: \.offset) { _, stamp in
                        if let stamp {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(stamp.mode == .capture ? "Photographed" : "Import").font(.headline)
                                Text("Kept \(stamp.kept) · Obscured \(stamp.obscured) · \(ObscureStyle.displayName(forToken: stamp.style))\(stamp.dof ? (stamp.dofTier == CaptureDepthMap.Tier.depthGuided.rawValue ? " · Depth-guided depth of field" : " · Depth of field") : "")")
                                Text(stamp.clickIDs.map(clickName).joined(separator: ", "))
                                    .font(.footnote).foregroundStyle(.secondary)
                                Text("\(stamp.timestamp.formatted()) · \(stamp.appVersion)")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        } else {
                            Text("No stamp found — unknown provenance").foregroundStyle(.secondary)
                        }
                    }
                }
                .cardSurface()
            }
        }
        .translucentCardList()
        .navigationTitle("Provenance report")
        .sheet(isPresented: $showPhotosPicker) {
            PhotosDataPicker { datas in stamps = datas.map(ProvenanceReader.read(from:)) }
        }
        .sheet(isPresented: $showFilesPicker) {
            FilesDataPicker { datas in stamps = datas.map(ProvenanceReader.read(from:)) }
        }
    }
}
#endif
