import SwiftUI
import RecognitionKit

struct RosterListView: View {
    let store: RosterStore
    let pipeline: RecognitionPipeline
    let onChange: () -> Void
    @State private var people: [EnrolledPerson] = []
    @State private var errorMessage: String?

    var body: some View {
        List {
            Section("Enrolled people") {
                if people.isEmpty {
                    Text("No one enrolled yet").foregroundStyle(.secondary)
                }
                ForEach(people) { person in Text(person.name) }
                    .onDelete { offsets in
                        do {
                            for i in offsets { try store.delete(people[i].id) }
                            reload()
                        } catch {
                            errorMessage = "Could not remove person: \(error.localizedDescription)"
                        }
                    }
            }
            NavigationLink("Enrol a new person") {
                EnrolmentView(pipeline: pipeline,
                              isNameTaken: { name in
                                  store.all().contains { $0.name.caseInsensitiveCompare(name) == .orderedSame }
                              }) { person in
                    do {
                        try store.add(person)
                        reload()
                    } catch {
                        errorMessage = "Could not save person: \(error.localizedDescription)"
                    }
                }
            }
        }
        .navigationTitle("People")
        .onAppear(perform: reload)
        .alert("Something went wrong", isPresented: .init(
            get: { errorMessage != nil },
            set: { if !$0 { errorMessage = nil } }
        )) {
            Button("OK", role: .cancel) { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "")
        }
    }

    private func reload() {
        people = store.all()
        onChange()
    }
}
