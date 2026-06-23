import SwiftUI

/// The event-premises controls hosted inside `PremisesEditorView` when the premises is an `event`:
/// a start/end window and the admin notification-copy field. The notification COPY is captured now so
/// it's ready; the SEND (parent notifications) and the per-child opt-out are DEFERRED (design §Deferred)
/// — there is no send button here, only the text the future send will use. Monochrome; the binding
/// values auto-commit through the editor's model (no Save). Works in both orientations (a plain Form/List
/// section).
struct PremisesEventControls: View {
    @Binding var startAt: Date
    @Binding var endAt: Date
    @Binding var notifyCopy: String
    /// Whether this event already exists (so "Extend" is offered) vs is being authored fresh.
    let isExisting: Bool
    /// Called when the admin extends an existing event's end time.
    var onExtend: (Date) -> Void = { _ in }

    /// A plain, founder-voice default the admin can edit. Templated, not auto-sent.
    static func defaultNotifyCopy(clickName: String) -> String {
        "Photos are being taken at \(clickName) during this event. Only \(clickName) members will recognise your people; everyone else is obscured."
    }

    var body: some View {
        Section {
            DatePicker("Starts", selection: $startAt)
            // The end is constrained to be at/after the start so the window can never invert.
            DatePicker("Ends", selection: $endAt, in: startAt...)
            if isExisting {
                Button("Extend the end time by an hour") { onExtend(endAt.addingTimeInterval(3600)) }
            }
        } header: {
            Text("When")
        } footer: {
            Text("Recognition only fires inside this place, and only during this window. After it ends, the place stops recognising automatically.")
                .font(.caption)
        }

        Section {
            TextField("What parents see", text: $notifyCopy, axis: .vertical)
                .lineLimit(2...5)
        } header: {
            Text("Note for parents")
        } footer: {
            Text("We'll show parents this note when the event's notifications go out. Sending isn't switched on yet — for now this is saved with the event, ready for when it is.")
                .font(.caption)
        }
    }
}
