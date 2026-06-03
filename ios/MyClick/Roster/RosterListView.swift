import SwiftUI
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
                ForEach(people) { person in Text(person.name) }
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
}
