import SwiftUI

/// Per-item Light Table attention badge (#668 / design note §5 / D10–D11).
/// White-on-red via the shared `CountBadge` — the one sanctioned non-monochrome exception.
/// Tap opens the read→OK sheet. Acknowledgement also happens automatically after ≥1s
/// front-and-centre on the film strip (`AttentionDwellAck`) — like streaming “seen”.
struct LightTableAttentionBadge: View {
    let reasons: [AttentionReason]
    var onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            ItemAttentionBadge(count: 1)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("lighttable.attention.badge")
        .accessibilityLabel(accessibilityLabel)
    }

    private var accessibilityLabel: String {
        let copy = AttentionGate.copy(for: reasons)
        return copy.title
    }
}

/// Tap→read→OK sheet for an attention item. Consent evaluation runs BEFORE presentation
/// so the body describes the current (re-consented) state. OK acknowledges; Cancel leaves
/// the badge up and develop blocked.
struct AttentionAcknowledgeSheet: View {
    let reasons: [AttentionReason]
    var onOK: () -> Void
    var onCancel: () -> Void

    var body: some View {
        let copy = AttentionGate.copy(for: reasons)
        NavigationStack {
            VStack(alignment: .leading, spacing: 16) {
                Text(copy.title)
                    .font(.title2.weight(.semibold))
                Text(copy.body)
                    .font(.body)
                    .foregroundStyle(.secondary)
                Spacer()
                Button(action: onOK) {
                    Text("OK")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                }
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("lighttable.attention.ok")
                Button("Not now", action: onCancel)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                    .accessibilityIdentifier("lighttable.attention.cancel")
            }
            .padding(24)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close", action: onCancel)
                }
            }
        }
        .presentationDetents([.medium])
    }
}
