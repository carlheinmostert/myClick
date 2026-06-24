import SwiftUI

/// The shared white-on-red notification count badge (#362b).
///
/// myClick's UI is otherwise monochrome (single-accent, never coral). Count / notification badges are the
/// ONE sanctioned exception: Apple's platform convention for "things waiting on you" is white text on a red
/// capsule, and matching it makes the count instantly legible as a notification rather than decorative
/// chrome. This is the single component every count-badge site renders, so the styling stays consistent.
/// Scope is strict — ONLY actionable counts get the red treatment; nothing else in the app is recoloured.
///
/// ## Stale (last-known / offline) state — §9
///
/// When a count is last-known rather than freshly fetched (offline, a failed reload), the badge dims to a
/// hollow outline so the user reads it as remembered, not confirmed-now — never a confident fresh red. The
/// fresh badge is a filled red capsule with white digits; the stale badge is a hollow red-outlined capsule
/// with red digits at reduced opacity. The number itself is identical, so the count never changes meaning
/// — only its confidence.
///
/// Upright in both orientations on its own (a horizontal capsule has no rotation cue); a host that needs
/// the digits counter-rotated as the device turns applies its own `.rotationEffect` outside the badge.
struct CountBadge: View {
    /// The count to show. The badge renders nothing when this is `<= 0` (no badge for an empty count), so
    /// call sites can drop the `if total > 0` guard and just hand the value through.
    let count: Int
    /// True when the count is last-known (offline / failed reload) rather than freshly fetched — drives the
    /// hollow, dimmed treatment instead of the confident filled red.
    var isStale: Bool = false

    /// Apple's system badge red, so the badge matches platform notification badges exactly.
    private static let badgeRed = Color(.sRGB, red: 1.0, green: 0.23, blue: 0.19, opacity: 1.0)

    var body: some View {
        if count > 0 {
            Text("\(count)")
                .font(.caption.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(isStale ? AnyShapeStyle(Self.badgeRed.opacity(0.7)) : AnyShapeStyle(.white))
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
                .frame(minWidth: 18)
                .background(
                    // Fresh: a filled system-red capsule. Stale: clear, so only the hollow outline shows.
                    Capsule().fill(isStale ? AnyShapeStyle(.clear) : AnyShapeStyle(Self.badgeRed))
                )
                .overlay(
                    // Stale gets a red outline (last-known); fresh needs none (the fill carries it).
                    Capsule().stroke(Self.badgeRed.opacity(isStale ? 0.7 : 0), lineWidth: 1)
                )
                .accessibilityLabel(isStale
                    ? "\(count) waiting on you (last known)"
                    : "^[\(count) action](inflect: true) waiting on you")
        }
    }
}
