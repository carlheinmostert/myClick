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
                    Text(person.name)
                        .contextMenu {
                            // Debug-only: exports the person's first template
                            // (512 floats) as a bare JSON array to the clipboard,
                            // in the exact shape the test bench's embedding.json
                            // loader reads (ios/testbench/fixtures/embedding.json).
                            // Lets Carl populate the bench with a real embedding.
                            if person.templates.first != nil {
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
            NavigationLink("Enrol a new person") {
                EnrolmentView(pipeline: pipeline,
                              isNameTaken: { name in
                                  store.all().contains { $0.name.caseInsensitiveCompare(name) == .orderedSame }
                              }) { person in
                    try? store.add(person)
                    reload()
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

    /// Debug affordance: serialises the person's first template (512 Float values)
    /// to a bare JSON array string and puts it on the clipboard, matching the
    /// format `DevEmbedding` reads in the test bench. Not part of the product
    /// surface — it exists so a dev embedding can populate the bench fixture.
    private func copyEmbeddingToClipboard(_ person: EnrolledPerson) {
        guard let template = person.templates.first else { return }
        let encoder = JSONEncoder()
        guard let data = try? encoder.encode(template.values),
              let json = String(data: data, encoding: .utf8) else { return }
        UIPasteboard.general.string = json
    }
}
