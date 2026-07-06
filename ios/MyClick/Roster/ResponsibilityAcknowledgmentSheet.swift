import SwiftUI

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
