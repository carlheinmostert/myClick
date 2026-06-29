import SwiftUI

/// The event-premises window + notification-copy controls, hosted inside `PremisesEditorView` (when the
/// premises is an `event`) and inside `EventWindowAuthoringSheet` (the create-time window picker). It
/// authors the start/end window and the admin notification copy. The notification COPY is captured now so
/// it's ready; the SEND (parent notifications) and the per-child opt-out are DEFERRED (design §Deferred)
/// — there is no send button here, only the text the future send will use. Monochrome; the binding
/// values auto-commit through the editor's model (no Save). Works in both orientations (a plain Form/List
/// section).
///
/// ## Two modes, both honest about the backend (#427 / item 15)
/// The backend accepts a full window ONLY at create (`add_event_premises`); afterwards the only window
/// mutator is `extend_event`, which moves the END (to any time after the start) and never the start.
/// So:
///   * **Create** (`isExisting == false`): BOTH start and end are editable DatePickers — this is the one
///     moment the start is settable. End is constrained to be after start so the window can't invert.
///   * **Edit existing** (`isExisting == true`): the END is an editable DatePicker (routed through
///     `extend_event` via `onEndChanged`, which accepts any end after the start — earlier or later), and
///     the START is read-only because the backend forbids changing it (CLAUDE.md "no silent fallbacks":
///     we never show an editable start that would fail to persist). Honest copy says why.
struct PremisesEventControls: View {
    @Binding var startAt: Date
    @Binding var endAt: Date
    @Binding var notifyCopy: String
    /// Whether this event already exists (start is then read-only; only the end is editable, via extend)
    /// vs is being authored fresh (both start and end editable). The editor commits an existing event's
    /// end change by observing the `endAt` binding (debounced through `extend_event`); the create path
    /// just reads the bindings at mint. This view itself only edits the bindings — no callback.
    let isExisting: Bool

    /// A plain, founder-voice default the admin can edit. Templated, not auto-sent.
    static func defaultNotifyCopy(clickName: String) -> String {
        "Photos are being taken at \(clickName) during this event. Only \(clickName) members will recognise your people; everyone else is obscured."
    }

    /// Pure, unit-testable window validation: an event window is valid iff the end is strictly after the
    /// start (the same invariant `add_event_premises`/`extend_event` enforce server-side). Used to gate
    /// the create-time "Create event" action and to drive the inline "ends before it starts" warning.
    static func isWindowValid(start: Date, end: Date) -> Bool {
        end > start
    }

    var body: some View {
        Section {
            DatePicker("Starts", selection: $startAt)
                .disabled(isExisting)   // backend forbids changing the start after creation.
            // The end is constrained to be at/after the start so the window can never invert. The editor
            // observes `endAt` and commits an existing event's change via extend_event; a fresh event
            // just carries the binding into the mint.
            DatePicker("Ends", selection: $endAt, in: startAt...)
            if isExisting {
                Text("The start is fixed when an event is created — you can only change when it ends.")
                    .font(.caption).foregroundStyle(.secondary)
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

/// The create-time event window picker (#427 / item 15): a pre-filled (never-blank) start/end window +
/// the parent-note copy, shown when the admin taps "Add an event". It opens on sensible defaults (the
/// next top of the hour for an hour) the admin adjusts, then "Create event" mints the event with the
/// chosen window — the one moment the backend accepts a custom start. Reuses `PremisesEventControls` in
/// its create mode so the authoring UI is identical to the editor's. Monochrome; works in both
/// orientations (a plain Form in a NavigationStack).
struct EventWindowAuthoringSheet: View {
    /// The Click name, for the default parent-note copy.
    let clickName: String
    /// Called with the authored window + copy when the admin confirms; the caller mints the event.
    let onCreate: (_ startAt: Date, _ endAt: Date, _ notifyCopy: String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var startAt: Date
    @State private var endAt: Date
    @State private var notifyCopy: String

    init(clickName: String,
         onCreate: @escaping (_ startAt: Date, _ endAt: Date, _ notifyCopy: String) -> Void) {
        self.clickName = clickName
        self.onCreate = onCreate
        let start = Self.defaultStart()
        _startAt = State(initialValue: start)
        _endAt = State(initialValue: start.addingTimeInterval(3600))
        _notifyCopy = State(initialValue: PremisesEventControls.defaultNotifyCopy(clickName: clickName))
    }

    /// A sensible, never-blank default start: the next top of the hour (so the picker opens on a tidy
    /// time the admin nudges, not an empty field).
    static func defaultStart(now: Date = Date(), calendar: Calendar = .current) -> Date {
        let nextHour = calendar.date(byAdding: .hour, value: 1, to: now) ?? now
        return calendar.date(bySetting: .minute, value: 0, of: nextHour) ?? nextHour
    }

    var body: some View {
        NavigationStack {
            Form {
                PremisesEventControls(startAt: $startAt, endAt: $endAt, notifyCopy: $notifyCopy,
                                      isExisting: false)
            }
            .navigationTitle("New event")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Create event") {
                        onCreate(startAt, endAt, notifyCopy)
                        dismiss()
                    }
                    // Fail-closed: can't create a window that ends before it starts.
                    .disabled(!PremisesEventControls.isWindowValid(start: startAt, end: endAt))
                }
            }
        }
    }
}
