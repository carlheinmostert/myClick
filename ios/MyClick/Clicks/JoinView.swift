import SwiftUI
import UIKit

/// The invite-join sheet (Plan 3). Driven by an invite token, it peeks the invite, shows what
/// you'd be joining, and sends a join REQUEST. Since migration 0017 a join is PENDING: it mints a
/// pending membership and an admin admits you later (PROTOCOL.md §6.2). It is deliberately honest:
/// asking to join does NOT make you a member yet, does NOT opt any child in, and does NOT change
/// what the camera recognises (that's Plan 4) — and the copy never implies otherwise.
///
/// Auth-gated: both the peek and the join are authenticated calls, so a signed-out invitee lands
/// on `.needsSignIn` with a Sign in control (presented as a sheet over this one). Completing
/// sign-in flips `session.accountID`, and the `onChange` below re-loads — the gate clears with no
/// re-tap of the link. Fail-loud (a failed peek/join shows a message + Try again, never a silent
/// fallback).
///
/// ## Why this card is ALWAYS WHITE, and why that takes TWO pins
///
/// This sheet shipped near-unreadable: light-grey body copy and a light-grey Close on a white ground.
/// The cause was a single `.environment(\.colorScheme, .dark)` pin. That value is consumed by
/// FOREGROUND resolution only — `.primary` became white, `.secondary` light grey — while a sheet's
/// GROUND is painted by UIKit's presentation controller, which the SwiftUI environment does not reach.
/// The comment that used to sit here reasoned carefully about which ground to pin to and then never
/// painted one. So in light appearance the card stayed system-white while every label resolved as if
/// it were sitting on black.
///
/// The fix is not to flip that pin — a `.light` pin alone would reproduce the same bug in mirror image
/// the first time the OS chose a dark ground. Both halves are pinned, independently:
///
///   * the GROUND, by `.presentationBackground(.white)` (the presentation container: rounded corners,
///     the grabber strip, the safe-area inset, the band exposed mid-drag) PLUS a `.background(.white)`
///     on the content itself (everywhere the content actually lays out — the container modifier cannot
///     reach inside it);
///   * the FOREGROUND, by `.environment(\.colorScheme, .light)`, so `.primary` resolves near-black.
///
/// `Color.white` is unconditional rather than `Color(.systemBackground)`, deliberately: the ground must
/// not depend on the scheme pin at all, so the two halves cannot drift apart again. The card is white in
/// both appearances by design — it is meant to stand off the app's dark ground, the way the system's own
/// sign-in sheet does.
struct JoinView: View {
    @StateObject var model: JoinViewModel
    @EnvironmentObject private var session: AuthSessionModel
    @Environment(\.dismiss) private var dismiss

    /// Presents the sign-in sheet for the `.needsSignIn` gate. On its dismissal the
    /// `onChange(session.accountID)` below re-loads if sign-in landed.
    @State private var showSignIn = false

    /// The measured height of the card's content, which drives the single presentation detent so the
    /// sheet is exactly as tall as what it holds and rests at the bottom of the screen. SwiftUI has no
    /// "content height" detent, so it is measured. Seeded non-zero so the sheet never presents at zero
    /// height on the first frame.
    ///
    /// THE SEED IS ALSO A CEILING UNLESS THE CONTENT IS PINNED TO ITS TRUE HEIGHT — see the
    /// `.fixedSize` on `content` below. This measure-and-feed-back loop converges DOWNWARD ONLY, and
    /// `OrganisationInviteView` (cloned from this file) shipped stuck in it.
    @State private var contentHeight: CGFloat = 240

    var body: some View {
        content
            // THE MEASUREMENT'S ONE LOAD-BEARING MODIFIER, and it belongs HERE, on the container.
            //
            // The detent is driven by a height measured from a sheet that has already been given a
            // height, so the loop can only ever shrink: at the 240 seed SwiftUI compresses the body copy
            // to fit, the GeometryReader measures the COMPRESSED height, and 240 confirms itself. That
            // is exactly what `OrganisationInviteView` — a clone of this file — shipped doing, proved on
            // the Simulator on 2026-08-15 by re-seeding at 600 and watching the same copy render in
            // full.
            //
            // This card escaped it only because every `Text` inside `messageStack` carries its own
            // `.fixedSize`, so today's copy happens to be measured honestly. That is protection by
            // coincidence: the next state added here, or the next line added to `working(...)` (which
            // has no such modifier), reintroduces the bug silently. Proposing nil height to the
            // CONTAINER covers the whole subtree instead, present and future. The per-`Text` modifiers
            // below are left in place — they are harmless and self-documenting where the copy is.
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 24)
            .padding(.top, 20)
            .padding(.bottom, 24)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                GeometryReader { proxy in
                    Color.white.onAppear { contentHeight = proxy.size.height }
                        .onChange(of: proxy.size.height) { _, new in contentHeight = new }
                }
            )
            // FOREGROUND pin — see the note on the type. Paired with the two ground pins below; neither
            // half is correct on its own.
            .environment(\.colorScheme, .light)
            .presentationBackground(Color.white)
            // A short card that sits at the bottom, not a full-height page. One detent, so it cannot be
            // dragged up into something taller than its content.
            .presentationDetents([.height(contentHeight)])
            .presentationDragIndicator(.hidden)
            .task { await model.load() }
            // Completing sign-in (in the presented SignInView) flips the published account id; re-load
            // so the gate clears and the peek runs. Holds the token across the round-trip.
            .onChange(of: session.accountID) { _, id in
                if id != nil { Task { await model.load() } }
            }
            .sheet(isPresented: $showSignIn) {
                NavigationStack {
                    SignInView(session: session)
                }
            }
    }

    // MARK: - The card

    @ViewBuilder private var content: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            switch model.state {
            case .loading:
                working("Opening invite…")

            case .needsSignIn:
                messageStack(
                    title: "You've been invited to join a Click on myClick.",
                    body: "Sign in to see what it is and join."
                ) {
                    primaryButton("Sign in") { showSignIn = true }
                }

            case .preview(let row):
                // The Click name is E2EE at rest (migration 0023) and you're not a member yet, so the
                // SERVER can't tell you what it is. But the invite LINK can carry the Click name + who
                // invited you (server-blind — the inviter chose to tell you out-of-band; see InviteLinks).
                // When the link carried them, name both in plain English; otherwise fall back to the
                // honest, name-free, kind-framed copy ("a school Click", "a peer Click").
                messageStack(
                    title: Self.previewTitle(clickName: model.linkClickName,
                                             inviterName: model.linkInviterName,
                                             category: row.clickCategory),
                    body: "\(ClickDetailView.categoryLabel(row.clickCategory)) · \(Self.memberCountPhrase(row.memberCount)).",
                    // The one subordinate line on the card. Split from the body it used to share a
                    // string with — same words, no rewrite — because it is the caveat, not the fact.
                    caveat: "Asking to join sends a request — an admin lets you in. It doesn't bring your people in or change what your camera recognises."
                ) {
                    primaryButton("Ask to join") { Task { await model.join() } }
                }

            case .joining:
                working("Sending your request…")

            case .joined:
                messageStack(
                    title: "You've asked to join.",
                    body: "An admin will let you in — you're not in yet. Once they admit you, you'll be a member and you'll see the Click's name. Opting someone in comes after that, as a separate step."
                ) {
                    primaryButton("Done") { dismiss() }
                }

            case .invalid:
                messageStack(
                    title: "This invite is no longer valid.",
                    body: "It may have expired or been revoked. Ask whoever invited you for a fresh link."
                ) {
                    secondaryButton("Close") { dismiss() }
                }

            case .error(let msg):
                messageStack(title: "Something went wrong.", body: msg) {
                    primaryButton("Try again") { Task { await model.load() } }
                    secondaryButton("Close") { dismiss() }
                }
            }
        }
    }

    /// App icon leading, circular close trailing. CONSTANT across every state, including the two
    /// spinner states — that is what stops them reading as a blank or broken card rather than as this
    /// same card mid-work.
    private var header: some View {
        HStack(alignment: .top) {
            appIcon
            Spacer(minLength: 12)
            Button { dismiss() } label: {
                // One system-drawn glyph rather than a hand-rolled circle + xmark ZStack: correct optical
                // centring and Dynamic Type scaling come free. Near-black X on a light grey circle
                // measures 16.7:1 — the tempting `.secondaryLabel` on `tertiarySystemFill` pairing looks
                // the same and measures about 3.2:1, which is the sort of choice this file's history is
                // made of.
                Image(systemName: "xmark.circle.fill")
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(Color.primary, Color(.systemGray5))
                    .font(.system(size: 30))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Close")
        }
        .padding(.bottom, 22)
    }

    /// The app's OWN icon, read from the built bundle rather than by asset name.
    ///
    /// `UIImage(named: "AppIcon")` does not resolve the primary app icon out of the asset catalog. What
    /// DOES work is the loose PNG actool writes into the bundle root, whose name it records in
    /// `CFBundleIcons → CFBundlePrimaryIcon → CFBundleIconFiles`. Reading it there makes the icon
    /// self-selecting across all three configurations: Debug and ReleaseDev carry `AppIcon-Dev` (the
    /// badged dev icon) and Release carries `AppIcon`, and whichever was compiled is what the plist
    /// names. A `#if DEBUG` would get ReleaseDev wrong — the dev TestFlight archive is not a Debug
    /// build but does carry the dev icon — and `#if MYCLICK_DEVELOPER` is deliberately set for Release
    /// too (ADR-0047), so it would get production wrong.
    ///
    /// Falls back to the tracked `BrandIcon` master if the plist key is ever absent. That fallback shows
    /// the PLAIN icon, so a dev build would silently lose its badge — cosmetic, not broken.
    @ViewBuilder private var appIcon: some View {
        Group {
            if let icon = Self.bundleAppIcon {
                Image(uiImage: icon).resizable()
            } else {
                Image("BrandIcon").resizable()
            }
        }
        .frame(width: 40, height: 40)
        // The bundle PNGs are square with square corners — the squircle is ours to apply.
        .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        .accessibilityHidden(true)
    }

    static var bundleAppIcon: UIImage? {
        guard let icons = Bundle.main.infoDictionary?["CFBundleIcons"] as? [String: Any],
              let primary = icons["CFBundlePrimaryIcon"] as? [String: Any],
              let files = primary["CFBundleIconFiles"] as? [String],
              let name = files.last else { return nil }
        return UIImage(named: name)
    }

    /// The two in-progress states. They carry no title, body or action, so they keep the header and add
    /// a left-aligned spinner — the card is working, not empty.
    private func working(_ label: String) -> some View {
        HStack(spacing: 10) {
            ProgressView()
            Text(label)
                .font(.body)
                .foregroundStyle(.primary)
        }
        .padding(.bottom, 8)
    }

    /// The one prominent action per state: a blue capsule with a white label, in the app's accent
    /// (`#2F6BFF`). `StableProminentButtonStyle` is the house style for an action on a card — it paints
    /// an opaque accent fill with a HARD-CODED white label, so it never consults an inherited `.tint`.
    /// Full width, fully rounded.
    @ViewBuilder
    private func primaryButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(title, action: action)
            .buttonStyle(StableProminentButtonStyle(cornerRadius: 26))
    }

    /// The quieter action (Close). Plain accent-coloured text, centred under the primary — the system
    /// sheet's own hierarchy. No fill and no outline: the capsule is what marks the ONE loud thing.
    @ViewBuilder
    private func secondaryButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.body.weight(.semibold))
                .foregroundStyle(Color.accentColor)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 13)
        }
        .buttonStyle(.plain)
    }

    /// Plain pluralisation for the member count. (A `^[…](inflect:)` markdown token only inflects
    /// inside a `LocalizedStringKey` literal, not an interpolated String — so we render it directly.)
    static func memberCountPhrase(_ count: Int) -> String {
        count == 1 ? "1 member" : "\(count) members"
    }

    /// An honest, name-free description of the Click by KIND — used only when the invite LINK carried
    /// no Click name (an old token-only link). The Click name is E2EE at rest (migration 0023) and the
    /// previewer isn't a member, so the SERVER can't supply it; without a link-carried name we frame
    /// the invite by category until an admin admits them.
    static func kindPhrase(_ category: ClickCategory) -> String {
        switch category {
        case .family: return "a family Click"
        case .school: return "an organization Click"
        case .peer:   return "a peer Click"
        }
    }

    /// The preview title. When the invite link carried the Click name (server-blind — the inviter told
    /// the invitee out-of-band) we name it in plain English, and name who invited them when that came
    /// too. With no link-carried name we fall back to the honest, name-free, kind-framed copy. Trimmed +
    /// emptiness-guarded so a blank link value can never render "join ." or "invited by ." — it fails
    /// closed to the name-free form (never a crash, never a stray placeholder).
    static func previewTitle(clickName: String?, inviterName: String?, category: ClickCategory) -> String {
        let click = clickName?.trimmingCharacters(in: .whitespacesAndNewlines)
        let inviter = inviterName?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let click, !click.isEmpty else {
            // No name in the link — frame by kind, and say the name appears once they're in.
            return "You've been invited to \(kindPhrase(category)). You'll see its name once you're in."
        }
        if let inviter, !inviter.isEmpty {
            return "You've been invited to join \(click), invited by \(inviter)."
        }
        return "You've been invited to join \(click)."
    }

    /// A LEFT-ALIGNED title + body + actions stack — the one layout every state reuses.
    ///
    /// The body is FULL-STRENGTH label colour, not `.secondary`. That is the readability half of the
    /// fix: on the system sheet this is modelled on, the explanation is as black as the heading, and
    /// grey-on-white body copy is what made this screen unreadable in the first place. Only `caveat` —
    /// the qualifying sentence on the preview state — stays subordinate, because it genuinely is.
    @ViewBuilder
    private func messageStack(
        title: String,
        body: String,
        caveat: String? = nil,
        @ViewBuilder actions: () -> some View
    ) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title)
                .font(.title2.weight(.semibold))
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
            Text(body)
                .font(.body)
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
            if let caveat {
                Text(caveat)
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            VStack(spacing: 4) { actions() }
                .padding(.top, 10)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
