import SwiftUI
import UIKit
import RecognitionKit

struct RosterListView: View {
    let store: RosterStore
    let pipeline: RecognitionPipeline
    let onChange: () -> Void
    @State private var people: [EnrolledPerson] = []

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
                                Text("^[\(person.captures.count) pose](inflect: true) on file")
                                    .font(.caption).foregroundStyle(.secondary)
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
                // Deliberate enrolment entry point. Opening this no longer fires the camera — the user
                // chooses to begin capture on the next screen (see EnrolmentView.beginPrompt).
                NavigationLink {
                    EnrolmentView(pipeline: pipeline,
                                  isNameTaken: { name in
                                      store.all().contains { $0.name.caseInsensitiveCompare(name) == .orderedSame }
                                  }) { person in
                        // Idempotent upsert: enrolment auto-saves on every trigger (leave / completion /
                        // Next), all carrying the same stable id, so repeated commits update one record.
                        try? store.upsert(person)
                        reload()
                    }
                } label: {
                    Label("Enroll a Person", systemImage: "person.crop.circle.badge.plus")
                }
            }
        }
        .navigationTitle("People")
        .onAppear(perform: reload)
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

/// Per-person management surface: rename inline, recapture (re-run enrolment and overwrite the
/// embeddings), or remove. There is no stored face image to review (Option A / privacy-strict default) —
/// only the math vectors are kept — so this screen represents a person by name and pose count.
struct PersonDetailView: View {
    @State var person: EnrolledPerson
    let store: RosterStore
    let pipeline: RecognitionPipeline
    let onChange: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var editedName: String
    @FocusState private var nameFocused: Bool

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
                Text("\(person.captures.count) faces stored. No photo is kept — myClick keeps only the math signature of a face, never the picture.")
                    .font(.footnote).foregroundStyle(.secondary)

                // Recapture = re-run guided enrolment for this same person and overwrite their captures.
                // The auto-save commit upserts by the person's existing id, so leaving (back / swipe)
                // replaces their captures in place — same outcome as the old replaceTemplates path.
                NavigationLink {
                    EnrolmentView(pipeline: pipeline, recapturing: person) { updated in
                        try? store.upsert(updated)
                        person.captures = updated.captures   // reflect the new count immediately
                        onChange()
                    }
                } label: {
                    Label("Recapture face", systemImage: "arrow.triangle.2.circlepath.camera")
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
