import SwiftUI
import UIKit
import RecognitionKit

struct RosterListView: View {
    let store: RosterStore
    let pipeline: RecognitionPipeline
    let onChange: () -> Void
    @State private var people: [EnrolledPerson] = []

    // Settings carry the persisted `acknowledgedResponsibilityVersion`. Injected as an EnvironmentObject by
    // the app root over the whole navigation stack, so this pushed destination can read and update it.
    @EnvironmentObject private var settings: AppSettings

    // The biometric-responsibility acknowledgment sheet (forced at the first enrol attempt and again on any
    // material wording change). Presented only when the gate fires; on "I understand" we record the version
    // and proceed into enrolment.
    @State private var showResponsibilitySheet = false
    // Drives the programmatic push into enrolment so the gate can sit in front of it: tapping "Enroll a
    // Person" either presents the sheet (gate fires) or sets this true (gate already satisfied).
    @State private var startEnrolment = false
    // Footer disclosure: whether the full wording (option C) is expanded under the one-liner.
    @State private var footerExpanded = false

    var body: some View {
        List {
            Section("Enrolled people") {
                if people.isEmpty {
                    Text("No one enrolled yet").foregroundStyle(.secondary)
                }
                ForEach(people) { person in
                    NavigationLink {
                        PersonDetailView(person: person,
                                         store: store,
                                         pipeline: pipeline,
                                         onChange: reload)
                    } label: {
                        // Option A (privacy-strict default): names only, no reference image. Enrolment
                        // frames are zeroed after the embedding is extracted, so there is no photo to show.
                        // A pose count gives a little "is this person fully enrolled" reassurance. The
                        // trailing caption is the aggregate capture score (0-100, or "--" when nothing is
                        // scored) — a small neutral quality readout, no colour scale.
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(person.name)
                                // The total carries the headline reassurance; the per-set breakdown below it
                                // makes a base + glasses person read as the full count (the flat total alone
                                // hid that the variant pass landed — base 10 + reading glasses 10 = 20).
                                Text("^[\(person.captures.count) capture](inflect: true) on file")
                                    .font(.caption).foregroundStyle(.secondary)
                                if person.eyewearVariants.isEmpty == false {
                                    Text(Self.captureBreakdown(person))
                                        .font(.caption2).foregroundStyle(.secondary)
                                }
                            }
                            Spacer()
                            Text("score \(Self.aggregateScoreLabel(person))")
                                .font(.caption).monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                    }
                    .contextMenu {
                        // Debug-only: exports ALL of the person's pose templates as a JSON
                        // array-of-arrays to the clipboard, in the exact shape the test bench's
                        // embedding.json loader reads. Lets Carl populate the bench with a real embedding.
                        if person.captures.first != nil {
                            Button {
                                copyEmbeddingToClipboard(person)
                            } label: {
                                Label("Copy embedding (debug)", systemImage: "doc.on.clipboard")
                            }
                        }
                    }
                }
                .onDelete { offsets in
                    for i in offsets { try? store.delete(people[i].id) }
                    reload()
                }
            }
            Section {
                // Deliberate enrolment entry point, gated by the responsibility acknowledgment. Tapping
                // this is the enrol action: if the user hasn't acknowledged the current note wording we
                // present the sheet first and only proceed on "I understand"; otherwise we go straight into
                // enrolment. Browsing the list above is never blocked — only this action is.
                Button {
                    if ResponsibilityGate.requiresAcknowledgment(
                        acknowledgedVersion: settings.acknowledgedResponsibilityVersion) {
                        showResponsibilitySheet = true
                    } else {
                        startEnrolment = true
                    }
                } label: {
                    Label("Enroll a Person", systemImage: "person.crop.circle.badge.plus")
                }
            }

            // The note persists as a calm standing footer regardless of acknowledgment state. The one-liner
            // is always visible; "Why only family?" expands it inline to the full wording (option C). No
            // colour-coding, no warning styling — plain secondary text in the founder voice (house rule).
            Section {
                VStack(alignment: .leading, spacing: 8) {
                    Text(ResponsibilityNote.footerLine)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    if footerExpanded {
                        Text(ResponsibilityNote.fullText)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    Button {
                        withAnimation { footerExpanded.toggle() }
                    } label: {
                        Text(footerExpanded ? "Show less" : "Why only family?")
                            .font(.footnote)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                }
                .padding(.vertical, 2)
                .listRowBackground(Color.clear)
            }
        }
        .navigationTitle("People")
        .onAppear(perform: reload)
        // Programmatic push into enrolment. Driven by `startEnrolment` so the gate can sit in front of the
        // navigation — set true either directly (already acknowledged) or by the sheet's "I understand".
        .navigationDestination(isPresented: $startEnrolment) {
            EnrolmentView(pipeline: pipeline,
                          sidecars: store.sidecars,
                          isNameTaken: { name, excludingID in
                              // A clash is a DIFFERENT person with the same name. Excluding the session's own
                              // id is load-bearing: the base set auto-saves first, so a later commit of the
                              // same person (e.g. after an eyewear-variant pass) must not read its own record
                              // as a clash and refuse to persist — that left base+glasses people stuck at 10.
                              store.all().contains {
                                  $0.id != excludingID && $0.name.caseInsensitiveCompare(name) == .orderedSame
                              }
                          }) { person in
                // Idempotent upsert: enrolment auto-saves on every trigger (leave / completion /
                // Next), all carrying the same stable id, so repeated commits update one record.
                try? store.upsert(person)
                reload()
            }
        }
        // The forced acknowledgment sheet. A single primary action ("I understand") records the current
        // version and proceeds into enrolment; a Cancel / swipe-dismiss does neither (no acknowledgment,
        // no enrolment).
        .sheet(isPresented: $showResponsibilitySheet) {
            ResponsibilityAcknowledgmentSheet(
                onAcknowledge: {
                    settings.acknowledgedResponsibilityVersion = ResponsibilityNote.version
                    showResponsibilitySheet = false
                    startEnrolment = true
                },
                onCancel: { showResponsibilitySheet = false }
            )
        }
    }

    private func reload() {
        people = store.all()
        onChange()
    }

    /// The row's aggregate-score label: the person's mean scored-capture quality rendered as a 0-100
    /// integer, or "--" when no capture carries a real score (all `-1` unknown/legacy sentinels, or none).
    /// Formatting only — the pure mean (with the sentinel excluded) lives on `EnrolledPerson`.
    private static func aggregateScoreLabel(_ person: EnrolledPerson) -> String {
        guard let mean = person.averageCaptureScore else { return "--" }
        return String(Int((mean * 100).rounded()))
    }

    /// The variant-aware per-set breakdown line, e.g. "bare 10 · reading glasses 10". The base set reads
    /// "bare" (the user never named it); each eyewear variant uses its own name. Shown only when the person
    /// has at least one eyewear variant — a base-only person is already fully described by the total above.
    static func captureBreakdown(_ person: EnrolledPerson) -> String {
        person.captureSets
            .map { "\($0.isBase ? "bare" : $0.variant!) \($0.count)" }
            .joined(separator: " · ")
    }

    /// Debug affordance: serialises ALL of the person's pose templates (each a 512-Float array) to a
    /// bare JSON array-of-arrays on the clipboard, matching the format `DevEmbedding` reads in the test
    /// bench. The bench matches a face against the MAX similarity over these, like the real `Matcher`.
    /// Not part of the product surface — it exists to populate the bench fixture.
    private func copyEmbeddingToClipboard(_ person: EnrolledPerson) {
        guard !person.captures.isEmpty else { return }
        let allTemplates = person.captures.map { $0.embedding.values }   // [[Float]], one per pose
        let encoder = JSONEncoder()
        guard let data = try? encoder.encode(allTemplates),
              let json = String(data: data, encoding: .utf8) else { return }
        UIPasteboard.general.string = json
    }
}

/// Per-person management surface: rename inline, audit each set's captures by eye in the sidecar-crop
/// gallery, recapture a set, or remove the person. Since ADR-0007 each owned capture carries one
/// encrypted image — the tight aligned matcher crop its embedding was computed from — decrypted here,
/// and only here, for display to the capture's owner (decrypt-use (a) of PROTOCOL §4.8's two). The
/// gallery is the roster's transparency story: what the app actually learned, auditable by eye,
/// default-on. Decoded crops are held in view state only and released when the screen disappears.
struct PersonDetailView: View {
    @State var person: EnrolledPerson
    let store: RosterStore
    let pipeline: RecognitionPipeline
    let onChange: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var editedName: String
    @FocusState private var nameFocused: Bool

    /// Decrypted sidecar crops by capture id, loaded when the screen appears and RELEASED when it
    /// disappears (the in-memory exposure lasts only while the owner is actually looking).
    @State private var crops: [UUID: CGImage] = [:]
    /// The capture expanded to a larger look (tap a crop), or nil when none is.
    @State private var expandedCrop: ExpandedCrop?

    /// Everything the expanded-look sheet shows for one capture: the decrypted crop, the look's label,
    /// the set it belongs to, and its capture date (plainly, with the unknown sentinel told honestly).
    private struct ExpandedCrop: Identifiable {
        let id: UUID            // the capture id
        let image: CGImage
        let poseLabel: String
        let setName: String
        let capturedAt: Date?   // nil = the pre-feature "date not recorded" sentinel
    }

    init(person: EnrolledPerson, store: RosterStore, pipeline: RecognitionPipeline,
         onChange: @escaping () -> Void) {
        _person = State(initialValue: person)
        self.store = store
        self.pipeline = pipeline
        self.onChange = onChange
        _editedName = State(initialValue: person.name)
    }

    /// A trimmed name that collides with a *different* person (case-insensitive). The person's own
    /// current name never counts as a clash.
    private var nameClashes: Bool {
        let trimmed = editedName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        return store.all().contains {
            $0.id != person.id && $0.name.caseInsensitiveCompare(trimmed) == .orderedSame
        }
    }

    private var nameEmpty: Bool {
        editedName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        List {
            Section("Name") {
                // Inline rename per the house rule: tap the dashed-underlined name to edit in place,
                // no Save button, auto-persists. The name is committed when editing ends (or on each
                // change once it is valid), via the existing RosterStore.rename(_:to:).
                VStack(alignment: .leading, spacing: 4) {
                    TextField("Name", text: $editedName)
                        .font(.title3)
                        .focused($nameFocused)
                        .submitLabel(.done)
                        .onSubmit { commitName() }
                    DashedUnderline().frame(width: 180)
                    if nameClashes {
                        Text("Another person already uses that name")
                            .font(.caption).foregroundStyle(.red)
                    }
                }
                .contentShape(Rectangle())
                .onTapGesture { nameFocused = true }
            }
            // Commit when focus leaves the field (no explicit Save step).
            .onChange(of: nameFocused) { _, focused in
                if !focused { commitName() }
            }

            Section("Face") {
                // The honest post-ADR-0007 claim, in the founder voice: the math signature plus exactly
                // one small encrypted crop per look, device-local, lifecycle-locked to its capture.
                Text("\(person.captures.count) looks on file. Each look is a math signature plus one small encrypted face crop — the exact crop it was learned from. Crops never leave this phone: encrypted at rest, excluded from backups, and deleted the moment their look is replaced or removed.")
                    .font(.footnote).foregroundStyle(.secondary)

                // Variant-aware breakdown: when the person has eyewear variants, name each set and its count
                // so a base + glasses person reads as the full set (bare 10 · reading glasses 10), not a flat
                // total that hid the variant pass.
                if person.eyewearVariants.isEmpty == false {
                    Text(RosterListView.captureBreakdown(person))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }

            // One section per set: the sidecar-crop constellation (each captured look's ACTUAL stored
            // crop pinned at its true angle; a look with no stored crop — a pre-sidecar roster — shows
            // the dashed placeholder), with the set's targeted-recapture affordance right beneath it.
            // Tap a crop to see it up close with its capture date.
            ForEach(person.captureSets) { set in
                Section(Self.setTitle(for: set)) {
                    PoseConstellationLayout { pose in
                        galleryCell(pose: pose, set: set)
                    }
                    .aspectRatio(1, contentMode: .fit)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)

                    // Targeted recapture: redo JUST this set and keep the others — never the old
                    // full-overwrite. Pushes an enrolment scoped to this one set; leaving upserts the
                    // merged person in place (and the roster store shreds the replaced crops' sidecars).
                    NavigationLink {
                        EnrolmentView(pipeline: pipeline,
                                      recapturing: person,
                                      scopedTo: set.variant,
                                      sidecars: store.sidecars) { updated in
                            try? store.upsert(updated)
                            person.captures = updated.captures   // reflect the new count immediately
                            reloadCrops()                        // refresh the gallery's decrypted crops
                            onChange()
                        }
                    } label: {
                        Label(Self.recaptureLabel(for: set),
                              systemImage: "arrow.triangle.2.circlepath.camera")
                    }
                }
            }

            Section {
                Button(role: .destructive) {
                    try? store.delete(person.id)
                    onChange()
                    dismiss()
                } label: {
                    Label("Remove from roster", systemImage: "trash")
                }
            }
        }
        .navigationTitle(person.name)
        .navigationBarTitleDisplayMode(.inline)
        // Decrypt the sidecar crops for display ONLY while the owner is on this screen: load on appear,
        // RELEASE on disappear (the decoded buffers go with the dictionary; nothing is cached beyond the
        // visit). Decrypt-use (a) of PROTOCOL §4.8's two named uses.
        .onAppear(perform: reloadCrops)
        .onDisappear {
            crops = [:]
            expandedCrop = nil
        }
        // The expanded look: the stored crop drawn large, with its capture date stated plainly.
        .sheet(item: $expandedCrop) { item in
            expandedCropSheet(item)
        }
    }

    // MARK: - Sidecar-crop gallery (ADR-0007)

    /// One constellation cell: the capture's ACTUAL stored sidecar crop at its true angle, tappable to
    /// expand; a dashed placeholder when the cell's look has no stored crop (a pre-sidecar enrolment) or
    /// the set never filled that cell. Filled vs dashed carries the state — no colour (house rule).
    @ViewBuilder
    private func galleryCell(pose: EnrolmentPose, set: EnrolledPerson.CaptureSet) -> some View {
        let side: CGFloat = 52
        if let capture = displayCapture(pose: pose, set: set), let image = crops[capture.id] {
            Button {
                expandedCrop = ExpandedCrop(
                    id: capture.id,
                    image: image,
                    poseLabel: pose.label,
                    setName: set.isBase ? "bare" : set.variant!,
                    capturedAt: capture.hasKnownCaptureDate ? capture.capturedAt : nil)
            } label: {
                Image(decorative: image, scale: 1, orientation: .up)
                    .resizable()
                    .scaledToFill()
                    .frame(width: side, height: side)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .stroke(Color.primary.opacity(0.25), lineWidth: 1)
                    )
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(pose.label) crop. Tap to see it up close.")
        } else {
            // The dashed to-be-filled affordance: this look has no stored crop to show.
            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(style: StrokeStyle(lineWidth: 1.2, dash: [4, 3]))
                    .foregroundStyle(.secondary)
                VStack(spacing: 2) {
                    Image(systemName: pose.iconName).font(.footnote)
                    Text(pose.label).font(.system(size: 8))
                }
                .foregroundStyle(.secondary)
            }
            .frame(width: side, height: side)
            .accessibilityLabel("\(pose.label): no stored crop")
        }
    }

    /// The capture a set's constellation cell shows: the set's best capture of that look (highest score
    /// wins, matching the §4.4 budget's keep-the-best rule; the unknown `-1` sentinel sorts lowest).
    private func displayCapture(pose: EnrolmentPose, set: EnrolledPerson.CaptureSet) -> QualityCapture? {
        person.captures
            .filter { $0.variant == set.variant && $0.pose == pose.name }
            .max { $0.score < $1.score }
    }

    /// Decrypt every capture's sidecar crop (when one exists) into view state for the gallery. Missing
    /// sidecars are simply absent — the cell shows the dashed placeholder; a decrypt FAILURE for a
    /// sidecar that should exist is loud in the store's own logs, never silently styled as "no crop".
    private func reloadCrops() {
        guard let sidecars = store.sidecars else { return }
        var loaded: [UUID: CGImage] = [:]
        for capture in person.captures where sidecars.hasSidecar(forCaptureID: capture.id) {
            loaded[capture.id] = try? sidecars.loadImage(forCaptureID: capture.id)
        }
        crops = loaded
    }

    /// The section title for one set's gallery: "Bare looks" / "Reading glasses looks".
    private static func setTitle(for set: EnrolledPerson.CaptureSet) -> String {
        set.isBase ? "Bare looks" : "\(set.variant!) looks"
    }

    /// The expanded look: the stored crop large, the look + set named, and the capture date stated
    /// plainly ("Captured 11 June 2026" — or honestly "Capture date not recorded" for a pre-feature
    /// capture). The set's recapture affordance lives directly under the constellation on the list.
    private func expandedCropSheet(_ item: ExpandedCrop) -> some View {
        VStack(spacing: 16) {
            Text("\(item.setName.capitalized) — \(item.poseLabel.lowercased())")
                .font(.headline)
                .padding(.top, 20)

            Image(decorative: item.image, scale: 1, orientation: .up)
                .resizable()
                .interpolation(.medium)
                .scaledToFit()
                .frame(maxWidth: 280, maxHeight: 280)
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))

            Text(item.capturedAt.map { "Captured \($0.formatted(.dateTime.day().month(.wide).year()))" }
                 ?? "Capture date not recorded")
                .font(.footnote)
                .foregroundStyle(.secondary)

            Text("This is the exact crop \(person.name)'s recognition was learned from. It is stored encrypted on this phone only.")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)

            Button("Close") { expandedCrop = nil }
                .font(.footnote)
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .padding(.bottom, 16)
        }
        .presentationDetents([.medium])
    }

    /// The recapture-row label for one of the person's sets: "Recapture face" for the base set (no eyewear
    /// qualifier needed when there's only one set), "Recapture bare looks" / "Recapture reading glasses looks"
    /// when the person has variants, so each row says exactly which set it redoes.
    private static func recaptureLabel(for set: EnrolledPerson.CaptureSet) -> String {
        if set.isBase { return "Recapture bare looks" }
        return "Recapture \(set.variant!) looks"
    }

    /// Persist the edited name if it is non-empty and doesn't clash; otherwise revert the field to the
    /// last good name. No exceptions drive control flow — rename is a no-op for an unknown id.
    private func commitName() {
        let trimmed = editedName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !nameClashes, trimmed != person.name else {
            editedName = person.name   // revert invalid / unchanged edits
            return
        }
        try? store.rename(person.id, to: trimmed)
        person.name = trimmed
        onChange()
    }
}

/// The forced biometric-responsibility acknowledgment, shown before the first enrolment and again whenever
/// the note wording materially changes (versioned via `ResponsibilityNote.version`). It shows the full
/// wording (option C) and a single primary action. Plain, firm-but-warm copy in the founder voice — no
/// colour-coding, no warning iconography, no emojis (house rules). Acknowledging is the only path that
/// proceeds; Cancel or a swipe-dismiss records nothing.
struct ResponsibilityAcknowledgmentSheet: View {
    let onAcknowledge: () -> Void
    let onCancel: () -> Void

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    Text("Before you enrol")
                        .font(.title2).fontWeight(.semibold)
                    Text(ResponsibilityNote.fullText)
                        .font(.body)
                    Spacer(minLength: 8)
                    Button(action: onAcknowledge) {
                        Text("I understand")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                }
                .padding(24)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", action: onCancel)
                }
            }
        }
    }
}
