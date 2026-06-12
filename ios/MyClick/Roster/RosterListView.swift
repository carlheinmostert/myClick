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
                                if PersonCardModel.showsBreakdown(person) {
                                    Text(PersonCardModel.captureBreakdown(person))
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

    /// Decrypted sidecars by capture id (image + matcher rect), loaded when the screen appears and
    /// RELEASED when it disappears (the in-memory exposure lasts only while the owner is actually
    /// looking).
    @State private var crops: [UUID: SidecarImage] = [:]
    /// Which set's constellation the card is showing (the card chips, item 8's unification):
    /// `nil` = the bare base set — the default selection.
    @State private var selectedSetVariant: String?
    /// The constellation cell expanded to a larger look (tap a cell), or nil when none is. Contested
    /// cells (both seats held) expand to the two-up; solo cells expand to the single look.
    @State private var expandedCell: ExpandedCell?
    /// Drives the programmatic push into the scoped recapture for the SELECTED set — set by the
    /// Recapture row and by Re-take on an expanded contested cell.
    @State private var startScopedRecapture = false
    /// Deferred Re-take handoff: the expanded sheet's Re-take sets this so the recapture push fires
    /// AFTER the sheet has dismissed (pushing mid-dismiss races the presentation).
    @State private var pendingRecapture = false
    /// The remove-taught confirmation (destructive, honest wording) on the expanded two-up.
    @State private var confirmRemoveTaught = false
    /// A FAILED taught-look removal, surfaced loudly (never silently): nil = no failure pending.
    @State private var removeFailure: String?

    /// Everything the expanded-look sheet shows for one tapped constellation cell: the look's label, the
    /// set it belongs to, and up to two SEATS (PROTOCOL §4.7) — the enrolled sweep capture and the taught
    /// correction — each with its decrypted crop (nil when no sidecar is stored) and its capture date
    /// (nil = the pre-feature "date not recorded" sentinel, told honestly).
    private struct ExpandedCell: Identifiable {
        struct Seat {
            let captureID: UUID
            let sidecar: SidecarImage?
            let capturedAt: Date?
        }
        let id: UUID            // the front capture's id
        let poseLabel: String
        let setName: String
        let sweep: Seat?        // the enrolled sweep seat (nil for a taught-only cell)
        let taught: Seat?       // the taught correction seat (nil for a sweep-only cell)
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
                // one small encrypted picture per look, device-local, lifecycle-locked to its capture.
                // Since the b2 wave the picture is the masked context crop, so the wording covers both
                // forms honestly: the learned crop, with anything around it blurred.
                Text("\(person.captures.count) looks on file. Each look is a math signature plus one small encrypted picture — the crop it was learned from, with anything around it blurred. Pictures never leave this phone: encrypted at rest, excluded from backups, and deleted the moment their look is replaced or removed.")
                    .font(.footnote).foregroundStyle(.secondary)

                // Variant-aware breakdown: name each set and its sweep count, plus the taught count when
                // any deliberate corrections are on file ("bare 10 · reading glasses 10 · taught 3"), so a
                // base + glasses + taught person reads as the full picture, never a flat total.
                if PersonCardModel.showsBreakdown(person) {
                    Text(PersonCardModel.captureBreakdown(person))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }

            // ONE constellation, chip-switched (item 8's card-chips unification — the same gesture as the
            // in-session review's set selector): one chip per set, Bare first; the selected chip's
            // sidecar-crop constellation below (each captured look's ACTUAL stored crop pinned at its true
            // angle; a look with no stored crop — a pre-sidecar roster — shows the dashed placeholder);
            // the targeted-recapture affordance beneath, contextual to the selected chip. A cell whose
            // (pose, variant) cell holds BOTH §4.7 seats renders as a stacked peek — the enrolled sweep
            // crop in front, the taught crop peeking behind (shape only, no colour; house rule). Tap a
            // cell to see it up close — contested cells expand to a two-up with per-picture actions.
            Section(Self.setTitle(for: selectedSet)) {
                if person.captureSets.count > 1 {
                    SetChipRow(variants: person.captureSets.map(\.variant),
                               selected: selectedSetVariant) { variant in
                        selectedSetVariant = variant
                    }
                    .padding(.vertical, 4)
                }
                PoseConstellationLayout { pose in
                    galleryCell(pose: pose, set: selectedSet)
                }
                .aspectRatio(1, contentMode: .fit)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)

                // Targeted recapture: redo JUST the selected set and keep the others — never the old
                // full-overwrite. Pushes an enrolment scoped to this one set; leaving upserts the
                // merged person in place (and the roster store shreds the replaced crops' sidecars).
                Button {
                    startScopedRecapture = true
                } label: {
                    Label(Self.recaptureLabel(for: selectedSet),
                          systemImage: "arrow.triangle.2.circlepath.camera")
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
            expandedCell = nil
        }
        // The scoped recapture for the SELECTED set, pushed programmatically so both entry points (the
        // Recapture row and Re-take on an expanded contested cell) share one destination.
        //
        // Re-take re-records the targeted pose by re-running the selected set's scoped pass. Pre-targeting
        // the single pose (scopeRecapture + recapture(pose)) fights the existing state machine: right
        // after scopeRecapture the model is mid-harvest with an empty grid, where recapture(pose) is
        // deliberately a NO-OP (the finding-10 stray-tap guard) — so per the approved item-8 scope we fall
        // back to the per-set scoped recapture rather than invent a new state machine.
        .navigationDestination(isPresented: $startScopedRecapture) {
            EnrolmentView(pipeline: pipeline,
                          recapturing: person,
                          scopedTo: selectedSetVariant,
                          sidecars: store.sidecars) { updated in
                try? store.upsert(updated)
                person.captures = updated.captures   // reflect the new count immediately
                reloadCrops()                        // refresh the gallery's decrypted crops
                onChange()
            }
        }
        // The expanded look: solo cells show the single stored crop large with its provenance stated
        // plainly; contested cells show the two-up (both seats, per-picture actions). A Re-take chosen on
        // the sheet pushes the scoped recapture AFTER the dismissal settles (pendingRecapture handoff).
        .sheet(item: $expandedCell, onDismiss: {
            if pendingRecapture {
                pendingRecapture = false
                startScopedRecapture = true
            }
        }) { cell in
            expandedCellSheet(cell)
        }
    }

    // MARK: - Sidecar-crop gallery (ADR-0007; contested cells per item 8)

    /// One constellation cell. Three shapes, state carried by shape alone — no colour (house rule):
    ///   - CONTESTED (both §4.7 seats held): the enrolled sweep crop as the front card with the taught
    ///     crop peeking behind it (a few points toward bottom-trailing, neutral stroke). Tap -> two-up.
    ///   - SOLO (one seat, either provenance): the capture's ACTUAL stored sidecar crop at its true
    ///     angle, tappable to expand — exactly as before item 8.
    ///   - EMPTY / NO CROP: the dashed placeholder (a pre-sidecar enrolment, or a never-filled cell).
    @ViewBuilder
    private func galleryCell(pose: EnrolmentPose, set: EnrolledPerson.CaptureSet) -> some View {
        let side: CGFloat = 52
        let sweep = PersonCardModel.seatCapture(in: person.captures, pose: pose.name,
                                                variant: set.variant, isCorrection: false)
        let taught = PersonCardModel.seatCapture(in: person.captures, pose: pose.name,
                                                 variant: set.variant, isCorrection: true)
        if let sweep, let taught {
            // CONTESTED CELL: the sweep stays the face of the cell; the taught look's card edge behind
            // it is the depth cue. Shape only — no accent, no colour-coding.
            Button {
                expandedCell = ExpandedCell(id: sweep.id,
                                            poseLabel: pose.label,
                                            setName: set.isBase ? "bare" : set.variant!,
                                            sweep: seat(for: sweep),
                                            taught: seat(for: taught))
            } label: {
                ZStack {
                    seatCard(for: taught, pose: pose, side: side)
                        .offset(x: 5, y: 5)
                    seatCard(for: sweep, pose: pose, side: side)
                }
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(pose.label): enrolled look with a taught look behind it. Tap to see both.")
        } else if let solo = sweep ?? taught, let sidecar = crops[solo.id] {
            Button {
                expandedCell = ExpandedCell(id: solo.id,
                                            poseLabel: pose.label,
                                            setName: set.isBase ? "bare" : set.variant!,
                                            sweep: seat(for: sweep),
                                            taught: seat(for: taught))
            } label: {
                cropCard(sidecar, side: side)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(pose.label) crop. Tap to see it up close.")
        } else {
            // The dashed to-be-filled affordance: this look has no stored crop to show.
            dashedCell(pose: pose, side: side)
                .accessibilityLabel("\(pose.label): no stored crop")
        }
    }

    /// The capture holding one SEAT of the cell, as the expanded sheet carries it: its id, its decrypted
    /// sidecar when one is stored, and its capture date (nil = the honest "date not recorded" sentinel).
    private func seat(for capture: QualityCapture?) -> ExpandedCell.Seat? {
        guard let capture else { return nil }
        return ExpandedCell.Seat(captureID: capture.id,
                                 sidecar: crops[capture.id],
                                 capturedAt: capture.hasKnownCaptureDate ? capture.capturedAt : nil)
    }

    /// One card of a stacked (contested) cell: the seat's stored crop, or — when no crop is stored — an
    /// OPAQUE dashed card (opaque so the front card still occludes the one peeking behind it).
    @ViewBuilder
    private func seatCard(for capture: QualityCapture, pose: EnrolmentPose, side: CGFloat) -> some View {
        if let sidecar = crops[capture.id] {
            cropCard(sidecar, side: side)
        } else {
            dashedCell(pose: pose, side: side)
                .background(Color(.systemBackground),
                            in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
    }

    /// The standard crop card: the stored sidecar image clipped to the cell shape, neutral stroke. A
    /// wide masked sidecar (b2) carries a matcher rect, drawn as the shared dashed marker so even the
    /// small cell shows what recognition actually learned from; a legacy tight crop (nil rect) renders
    /// full-bleed with no marker, exactly as before.
    private func cropCard(_ sidecar: SidecarImage, side: CGFloat) -> some View {
        ZStack(alignment: .topLeading) {
            Image(decorative: sidecar.image, scale: 1, orientation: .up)
                .resizable()
                .scaledToFill()
                .frame(width: side, height: side)
                .clipped()
            if let rect = sidecar.matcherRect {
                MatcherCropMarker(rect: rect,
                                  imageSize: CGSize(width: sidecar.image.width,
                                                    height: sidecar.image.height),
                                  displaySize: CGSize(width: side, height: side),
                                  fill: true)
            }
        }
        .frame(width: side, height: side)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(Color.primary.opacity(0.25), lineWidth: 1)
        )
    }

    /// An expanded sidecar picture, scaled to fit a `maxSide` square: the stored image with the shared
    /// dashed matcher-crop marker over it when a matcher rect is on file (a wide masked b2 sidecar). A
    /// legacy tight crop (nil rect) renders full-bleed with no marker, exactly as before. The frame is
    /// computed explicitly (not `scaledToFit` in a flexible frame) so the marker's display mapping is
    /// exact.
    private func sidecarPicture(_ sidecar: SidecarImage, maxSide: CGFloat,
                                cornerRadius: CGFloat) -> some View {
        let imageSize = CGSize(width: sidecar.image.width, height: sidecar.image.height)
        let scale = maxSide / max(imageSize.width, imageSize.height, 1)
        let display = CGSize(width: imageSize.width * scale, height: imageSize.height * scale)
        return ZStack(alignment: .topLeading) {
            Image(decorative: sidecar.image, scale: 1, orientation: .up)
                .resizable()
                .interpolation(.medium)
                .frame(width: display.width, height: display.height)
            if let rect = sidecar.matcherRect {
                MatcherCropMarker(rect: rect, imageSize: imageSize, displaySize: display, fill: false)
            }
        }
        .frame(width: display.width, height: display.height)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    }

    /// The expanded look's honest stored-picture line. A wide masked sidecar names the dashed box as
    /// the learned crop and says plainly that everything around it is blurred; a legacy tight crop (or
    /// no stored picture) keeps the established exact-crop wording. Founder voice — plain, warm, honest.
    private func storedPictureCopy(for sidecar: SidecarImage?) -> String {
        if sidecar?.matcherRect != nil {
            return "The dashed box is what \(person.name)'s recognition learned from. The rest of the picture is blurred and kept only for context. It is stored encrypted on this phone only."
        }
        return "This is the exact crop \(person.name)'s recognition was learned from. It is stored encrypted on this phone only."
    }

    /// The dashed no-stored-crop affordance (pre-sidecar enrolment, or a never-filled cell).
    private func dashedCell(pose: EnrolmentPose, side: CGFloat) -> some View {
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
    }

    /// The set the constellation is showing: the chip-selected one, falling back to the base entry
    /// (always present in `captureSets`) if the selection no longer names a set the person carries.
    private var selectedSet: EnrolledPerson.CaptureSet {
        person.captureSets.first { $0.variant == selectedSetVariant }
            ?? person.captureSets.first
            ?? EnrolledPerson.CaptureSet(variant: nil, count: 0, sweepCount: 0)
    }

    /// Decrypt every capture's sidecar (when one exists) into view state for the gallery. Missing
    /// sidecars are simply absent — the cell shows the dashed placeholder; a decrypt FAILURE for a
    /// sidecar that should exist is loud in the store's own logs, never silently styled as "no crop".
    private func reloadCrops() {
        guard let sidecars = store.sidecars else { return }
        var loaded: [UUID: SidecarImage] = [:]
        for capture in person.captures where sidecars.hasSidecar(forCaptureID: capture.id) {
            loaded[capture.id] = try? sidecars.loadSidecar(forCaptureID: capture.id)
        }
        crops = loaded
    }

    /// The section title for one set's gallery: "Bare looks" / "Reading glasses looks".
    private static func setTitle(for set: EnrolledPerson.CaptureSet) -> String {
        set.isBase ? "Bare looks" : "\(set.variant!) looks"
    }

    // MARK: - Expanded looks (solo + contested two-up; item 8)

    /// The expanded look for a tapped cell: the two-up when the cell is contested (both seats), the
    /// single large crop otherwise.
    @ViewBuilder
    private func expandedCellSheet(_ cell: ExpandedCell) -> some View {
        if let sweep = cell.sweep, let taught = cell.taught {
            contestedTwoUpSheet(cell, sweep: sweep, taught: taught)
        } else if let solo = cell.sweep ?? cell.taught {
            soloLookSheet(cell, seat: solo, isTaught: cell.sweep == nil)
        }
    }

    /// A date stated plainly in the established style ("11 June 2026"), or honestly absent.
    private static func plainDate(_ date: Date?) -> String? {
        date?.formatted(.dateTime.day().month(.wide).year())
    }

    /// The expanded SOLO look: the stored crop large, the look + set named, and the provenance stated
    /// plainly — "Captured 11 June 2026" for an enrolled sweep capture, "Taught from a photo · 11 June
    /// 2026" for a correction that filled an empty cell (its taught provenance shows here, on expand) —
    /// or honestly "date not recorded" for a pre-feature capture. The set's recapture affordance lives
    /// directly under the constellation on the list.
    private func soloLookSheet(_ cell: ExpandedCell, seat: ExpandedCell.Seat, isTaught: Bool) -> some View {
        VStack(spacing: 16) {
            Text("\(cell.setName.capitalized) — \(cell.poseLabel.lowercased())")
                .font(.headline)
                .padding(.top, 20)

            if let sidecar = seat.sidecar {
                sidecarPicture(sidecar, maxSide: 280, cornerRadius: 16)
            }

            Text(provenanceLine(isTaught: isTaught, capturedAt: seat.capturedAt))
                .font(.footnote)
                .foregroundStyle(.secondary)

            Text(storedPictureCopy(for: seat.sidecar))
                .font(.caption2)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)

            Button("Close") { expandedCell = nil }
                .font(.footnote)
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .padding(.bottom, 16)
        }
        .presentationDetents([.medium])
    }

    /// The solo look's provenance line: enrolled sweep captures keep the established "Captured ..." copy;
    /// a taught capture names its provenance ("Taught from a photo · ..."), the unknown date told honestly.
    private func provenanceLine(isTaught: Bool, capturedAt: Date?) -> String {
        if isTaught {
            return "Taught from a photo · \(Self.plainDate(capturedAt) ?? "date not recorded")"
        }
        return Self.plainDate(capturedAt).map { "Captured \($0)" } ?? "Capture date not recorded"
    }

    /// The expanded CONTESTED cell (item 8): both seats side by side — the enrolled sweep capture and the
    /// taught correction, each with its provenance and date — with per-picture actions: Re-take under the
    /// sweep (re-records that pose via the selected set's scoped recapture) and Remove under the taught
    /// picture (destructive, confirmed, crypto-shreds the crop with the capture). Honest copy throughout;
    /// a failed removal is surfaced loudly, never swallowed.
    private func contestedTwoUpSheet(_ cell: ExpandedCell,
                                     sweep: ExpandedCell.Seat,
                                     taught: ExpandedCell.Seat) -> some View {
        VStack(spacing: 16) {
            Text("\(cell.setName.capitalized) — \(cell.poseLabel.lowercased())")
                .font(.headline)
                .padding(.top, 20)

            Text("This look has two pictures on file: the one recorded at enrolment and the one you taught from a photo. Recognition uses both.")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)

            HStack(alignment: .top, spacing: 20) {
                seatColumn(seat: sweep,
                           caption: "Enrolled · \(Self.plainDate(sweep.capturedAt) ?? "date not recorded")") {
                    // Re-take re-records this pose by re-running the selected set's scoped pass (see the
                    // navigationDestination comment: single-pose pre-targeting fights the state machine).
                    Button {
                        pendingRecapture = true
                        expandedCell = nil
                    } label: {
                        Label("Re-take", systemImage: "arrow.triangle.2.circlepath.camera")
                            .font(.footnote)
                    }
                    .buttonStyle(.bordered)
                }
                seatColumn(seat: taught,
                           caption: "Taught · \(Self.plainDate(taught.capturedAt) ?? "date not recorded")") {
                    Button(role: .destructive) {
                        confirmRemoveTaught = true
                    } label: {
                        Label("Remove", systemImage: "trash")
                            .font(.footnote)
                    }
                    .buttonStyle(.bordered)
                }
            }
            .padding(.horizontal, 24)

            Button("Close") { expandedCell = nil }
                .font(.footnote)
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .padding(.bottom, 16)
        }
        .presentationDetents([.medium])
        .confirmationDialog("Remove this taught look? Its picture is deleted.",
                            isPresented: $confirmRemoveTaught, titleVisibility: .visible) {
            Button("Remove taught look", role: .destructive) {
                removeTaughtCapture(taught)
            }
            Button("Cancel", role: .cancel) {}
        }
        // A FAILED removal fails loud (no silent fallback): the look is still on file and we say so.
        .alert("Couldn't remove this look",
               isPresented: Binding(get: { removeFailure != nil },
                                    set: { if !$0 { removeFailure = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(removeFailure ?? "")
        }
    }

    /// One column of the two-up: the seat's picture (or an honest "no stored picture" placeholder), its
    /// provenance caption, and its per-picture action beneath.
    private func seatColumn(seat: ExpandedCell.Seat, caption: String,
                            @ViewBuilder action: () -> some View) -> some View {
        VStack(spacing: 8) {
            if let sidecar = seat.sidecar {
                sidecarPicture(sidecar, maxSide: 130, cornerRadius: 12)
            } else {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(style: StrokeStyle(lineWidth: 1.2, dash: [4, 3]))
                    .foregroundStyle(.secondary)
                    .frame(width: 130, height: 130)
                    .overlay(
                        Text("No stored picture")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    )
            }
            Text(caption)
                .font(.caption)
                .foregroundStyle(.secondary)
            action()
        }
        .frame(maxWidth: .infinity)
    }

    /// Remove a taught (correction) capture — the steward-control path: `RosterStore.removeCapture`
    /// drops the embedding and crypto-shreds its sidecar; the card refreshes from the store. A store
    /// error is surfaced loudly (the alert above), never swallowed.
    private func removeTaughtCapture(_ seat: ExpandedCell.Seat) {
        do {
            try store.removeCapture(personID: person.id, captureID: seat.captureID)
            if let updated = store.all().first(where: { $0.id == person.id }) {
                person = updated
            }
            reloadCrops()
            onChange()
            expandedCell = nil
        } catch {
            removeFailure = "Nothing was removed — the roster could not be updated. (\(String(describing: error)))"
        }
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
