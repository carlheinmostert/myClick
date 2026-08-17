// MyClick/Settings/SignInGateContent.swift
import SwiftUI

/// The signed-out face of the root login gate — the screen a new user meets FIRST, before anything
/// else in the app exists to them.
///
/// ## Why this is not just `SignInView` again
///
/// The gate used to mount `SignInView` inside its own `NavigationStack`: the Settings account form,
/// borrowed wholesale, complete with a navigation bar titled "Account" and two grouped card sections.
/// That reuse is what produced Carl's original complaint — sign out, and "what's left of the account
/// page is our login page. It's not very user-friendly at all."
///
/// The login-gate design settles the reframe: **sign-in is a gate, not a destination.** It is not a
/// screen you navigate to; it is what the app IS until you are through it. So this surface has no
/// navigation chrome, no card list, and nothing to pop back to — a threshold, not a page. Three of
/// Carl's decisions are load-bearing on the shape:
///
///   - **The gate dominates the UI**, and is what you see on opening the app at all.
///   - **There is no way past it.** No anonymous browsing, deliberately: an app that photographs
///     children should not have an anonymous mode. Enforced structurally rather than by copy — the
///     app root mounts this as a full-bleed `.overlay` over everything while `session.isGateUp`, so
///     there is no gesture, no back button and no dismiss affordance that could route around it.
///   - **No unverified-but-inside state.** Nothing here admits a half-authenticated user; the gate
///     falls only when a real session provisions.
///
/// ## Layout note — the composited-width trap
///
/// This view is mounted in an `.overlay` that inherits RingNavShell's composited, ~1.6x-inflated
/// width (about 655pt where the glass is 402pt), so it MUST be clamped to the camera-measured true
/// width threaded down as `screenWidth`. The old `SignInView` route needed that clamp re-applied
/// *below* its `NavigationStack`, because a UIKit-backed `Form` inflates to its host container and
/// ignores a `.frame` proposed from above it. This surface is plain SwiftUI with no UIKit-backed
/// container in the chain, so the clamp lands directly here and works — but the requirement to clamp
/// at all has not gone away, and dropping it is how this collapses or over-runs the glass.
///
/// ## A note on the email copy
///
/// The email rail still sends a **magic link**, so every string here says link. The login-gate design
/// specifies a six-digit code instead ("We'll email you a code") — that is a separate, deliberately
/// deferred slice which needs an email-template change, a code-entry screen and a `verifyOTP` swap.
/// Promising a code before that ships would be a lie told at the exact moment a new user is deciding
/// whether to trust this app. When the code rail lands, these strings move with it.
struct SignInGateContent: View {
    @ObservedObject var session: AuthSessionModel

    /// The camera-measured true glass width. 0 until the first root layout — treated as unconstrained
    /// until measured. See the composited-width note above.
    var screenWidth: CGFloat = 0

    /// The invite this newcomer arrived on, when they arrived on one. Drives the invite variant: the
    /// gate names who invited them and explains what a Click is, because most people arriving this way
    /// have never heard the word. `nil` is the ordinary gate.
    var invite: PendingInviteStore.PendingInvite?

    /// An ORGANISATION invitation the user is part-way through, when they are. Drives the second invite
    /// variant (A39): somebody who was signed in on the wrong account, was refused because the address
    /// did not match, and took the offer to sign out and come back on the invited address. Without it
    /// they land on a gate that says nothing about the journey they are in the middle of, and the
    /// sign-out looks like it lost their invitation.
    ///
    /// The Click invite takes precedence when both are held, which keeps the existing variant
    /// byte-unchanged; in practice the two do not co-occur, because this one is only ever written by
    /// the A39 offer.
    var organisationInvite: PendingOrganisationInviteStore.Pending?

    @State private var email = ""
    @State private var isWorking = false
    @State private var status: StatusLine?

    /// Whether the email field currently holds focus, so the layout can be judged with the keyboard up.
    @FocusState private var emailFocused: Bool

    private struct StatusLine: Equatable {
        var text: String
        var isError: Bool
    }

    private var trimmedEmail: String {
        email.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var canSubmit: Bool {
        !trimmedEmail.isEmpty && !isWorking
    }

    var body: some View {
        // SCROLLABLE and VERTICALLY CENTRED. Three things can push this past the glass: landscape
        // (every affordance has to work in both orientations), the keyboard, and large Dynamic Type
        // sizes — and the invite variant adds three more lines of copy on top. A gate that clips its
        // own sign-in button is a gate nobody can get through, so it scrolls.
        //
        // The `minHeight` is what makes it read as a threshold rather than a form pinned to the top of
        // an empty screen: the content is at least as tall as the viewport and centres within it, and
        // only starts scrolling once it genuinely outgrows the glass.
        //
        // The `.frame(width:)` below is applied TO this `GeometryReader`, so the proxy reports the true
        // glass width rather than the composited ~1.6x one this overlay inherits. Order matters: a
        // `GeometryReader` left to measure a full-bleed root unclamped is what collapses these surfaces
        // to a ~265pt column.
        GeometryReader { proxy in
            ScrollView {
                VStack(spacing: 0) {
                    brandMark
                        .padding(.bottom, 20)
                    wordmark
                        .padding(.bottom, 28)
                    if let invite {
                        inviteBlock(invite)
                            .padding(.bottom, 28)
                    } else if let organisationInvite {
                        organisationInviteBlock(organisationInvite)
                            .padding(.bottom, 28)
                    } else {
                        pitch
                            .padding(.bottom, 28)
                    }
                    controls
                }
                .frame(maxWidth: 420)
                .padding(.horizontal, 28)
                .padding(.vertical, 24)
                .frame(maxWidth: .infinity, minHeight: proxy.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .frame(width: screenWidth > 0 ? screenWidth : nil)
        // The gate's own ground is the flat near-black behind it (`SignInGateView`); everything here is
        // white-on-dark. Pinned so the copy resolves against one known ground in either device
        // appearance, rather than inheriting a light scheme and putting white text on white.
        .environment(\.colorScheme, .dark)
    }

    // MARK: - Content

    /// The app mark above the wordmark (AN30, Option 1). Uses the `BrandIcon` imageset in the main
    /// target's asset catalog — a copy of the app-icon master, so the sign-in gate shows the same face
    /// mark the Home Screen icon does. Square, aspect-fit, ~96pt; decorative, so it is hidden from
    /// VoiceOver (the wordmark below carries the header trait).
    private var brandMark: some View {
        Image("BrandIcon")
            .resizable()
            .aspectRatio(contentMode: .fit)
            .frame(width: 96, height: 96)
            .accessibilityHidden(true)
    }

    private var wordmark: some View {
        // A61 — the shared mark: "my" white, "Click" in the brand accent.
        MyClickWordmark()
            .accessibilityAddTraits(.isHeader)
    }

    /// The ordinary gate's pitch. States the DEFAULT before asking for anything: the blur is not a
    /// feature you switch on, it is what happens until you have said otherwise.
    private var pitch: some View {
        Text("Your camera blurs everyone it doesn't know. Sign in to tell it who your people are.")
            .font(.title3)
            .foregroundStyle(.white.opacity(0.78))
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
    }

    /// The invited-newcomer variant. The invite link is the most persuasive thing that will ever happen
    /// to this person, so the gate leads with it rather than making them work out why they are here.
    ///
    /// Three beats, in order: who invited them, what a Click even is (most people arriving this way have
    /// never heard the word), and the promise that the invite survives the sign-in round-trip. That last
    /// line is only honest because the token is now held durably in `PendingInviteStore` — before that
    /// store existed the invite was lost the moment the user left for their email, which is precisely
    /// the trip this screen is about to send them on.
    @ViewBuilder
    private func inviteBlock(_ invite: PendingInviteStore.PendingInvite) -> some View {
        VStack(spacing: 14) {
            Text(Self.inviteHeadline(inviterName: invite.inviterName, clickName: invite.clickName))
                .font(.title3.weight(.semibold))
                .foregroundStyle(.white)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)

            Text("A Click is a private circle of people who agree to recognise each other's children. Everyone else your camera sees stays blurred.")
                .font(.body)
                .foregroundStyle(.white.opacity(0.78))
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)

            Text("Your invite is held until you're done.")
                .font(.footnote)
                .foregroundStyle(.white.opacity(0.6))
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// The ORGANISATION-invitation variant (A39). Reached by exactly one route: the user tapped an
    /// Organisation invitation on the wrong account, was refused because the address did not match, and
    /// chose to sign out and come back on the invited address. They arrive here mid-journey, having just
    /// given up a session on purpose, so the gate has to confirm that the thing they did it for is still
    /// waiting — otherwise the sign-out reads as having lost it.
    ///
    /// IT MAY NAME THE ORGANISATION AND MUST NEVER NAME THE ADDRESS. The Organisation name comes from
    /// the peek, which any link-holder can already run. The invited ADDRESS is the one fact an addressed
    /// invitation keeps back: naming it here would print it on an unauthenticated screen, on a device
    /// that has just been signed out — the exact place a forwarded link ends up. The real recipient
    /// already knows which address it went to, so the line below tells them nothing they need and would
    /// tell the wrong person something they should not have.
    @ViewBuilder
    private func organisationInviteBlock(_ invite: PendingOrganisationInviteStore.Pending) -> some View {
        VStack(spacing: 14) {
            Text(Self.organisationInviteHeadline(organisationName: invite.organisationName))
                .font(.title3.weight(.semibold))
                .foregroundStyle(.white)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)

            Text("Sign in with the address the invitation was sent to, and we'll take you straight back to it.")
                .font(.body)
                .foregroundStyle(.white.opacity(0.78))
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)

            Text("Your invitation is held until you're done.")
                .font(.footnote)
                .foregroundStyle(.white.opacity(0.6))
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// The Organisation headline. Trimmed and emptiness-guarded like its Click sibling, so a blank
    /// stored name can never render "Finish joining ." — it fails back to the name-free form.
    static func organisationInviteHeadline(organisationName: String?) -> String {
        let name = organisationName?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let name, !name.isEmpty else { return "Finish joining the Organisation that invited you." }
        return "Finish joining \(name)."
    }

    /// The invite headline, naming as much as the LINK carried — never more.
    ///
    /// The names are server-blind: they ride in the link's `&i=` / `&c=` params because the inviter
    /// chose to tell the invitee out-of-band, and our server never sees them. That is also why every
    /// combination has to degrade gracefully — an older token-only link carries neither, and a blank
    /// value must never render "invited you." with nothing in front of it. Trimmed and
    /// emptiness-guarded at each step, failing back to the name-free form.
    static func inviteHeadline(inviterName: String?, clickName: String?) -> String {
        let inviter = inviterName?.trimmingCharacters(in: .whitespacesAndNewlines)
        let click = clickName?.trimmingCharacters(in: .whitespacesAndNewlines)
        switch (inviter?.isEmpty == false ? inviter : nil, click?.isEmpty == false ? click : nil) {
        case let (inviter?, click?):
            return "\(inviter) invited you to \(click)."
        case let (inviter?, nil):
            return "\(inviter) invited you."
        case let (nil, click?):
            return "You've been invited to \(click)."
        case (nil, nil):
            return "You've been invited to a Click."
        }
    }

    // MARK: - Controls

    @ViewBuilder
    private var controls: some View {
        VStack(spacing: 14) {
            // The placeholder is drawn OURSELVES rather than passed to `TextField`, because a
            // `TextField`'s built-in placeholder takes the inherited accent — which on this screen is
            // the action blue — and a blue "you@example.com" reads as a filled-in value or a link
            // rather than as an empty field. Blue is reserved for actions here; data and hints are not
            // blue. An explicit dim grey says "nothing typed yet", which is what it means.
            ZStack {
                if email.isEmpty {
                    Text(verbatim: "you@example.com")
                        .font(.body)
                        .foregroundStyle(.white.opacity(0.4))
                        // A hint should not wrap and hyphenate itself into "you@example.-com", which is
                        // what it does unaided at accessibility text sizes. Shrink it instead: the real
                        // input text is unconstrained and still scales fully, so nothing the user types
                        // is affected — only the sample.
                        .lineLimit(1)
                        .minimumScaleFactor(0.6)
                        .allowsHitTesting(false)
                        // The real field already announces itself; this is decoration on top of it.
                        .accessibilityHidden(true)
                }
                TextField("", text: $email)
                    .textContentType(.emailAddress)
                    .keyboardType(.emailAddress)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.go)
                    .focused($emailFocused)
                    .disabled(isWorking)
                    .onSubmit { if canSubmit { Task { await signInWithPasskey() } } }
                    .font(.body)
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.center)
                    // Named explicitly: with the placeholder moved out of the `TextField`, the field
                    // has no text of its own for VoiceOver to fall back on.
                    .accessibilityLabel("Email address")
                    .accessibilityHint("The address you sign in with")
            }
            .padding(.vertical, 14)
            .padding(.horizontal, 16)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(CardSurfacePalette.panel)
            )

            Button {
                Task { await signInWithPasskey() }
            } label: {
                HStack(spacing: 8) {
                    Text("Sign in")
                    if isWorking { ProgressView().controlSize(.small) }
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(StableProminentButtonStyle())
            .disabled(!canSubmit)

            Button {
                Task { await sendMagicLink() }
            } label: {
                Text("Use email instead")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.white.opacity(0.82))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
            }
            .buttonStyle(.plain)
            .disabled(!canSubmit)

            statusFooter
        }
    }

    /// The one status line. Errors render in red — the app's sanctioned status colour for a failure —
    /// and everything else is the quiet explainer. Fail-loud: a rejected sign-in always says so.
    @ViewBuilder
    private var statusFooter: some View {
        Group {
            if let status {
                Text(status.text)
                    .foregroundStyle(status.isError ? Color.red : .white.opacity(0.6))
            } else {
                Text("Face ID or your device passcode unlocks your passkey. No password to remember.")
                    .foregroundStyle(.white.opacity(0.6))
            }
        }
        .font(.footnote)
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.top, 2)
        // Announce a status change to VoiceOver rather than leaving it to be discovered — the whole
        // point of this line is that it reports the outcome of an action the user just took.
        .accessibilityAddTraits(.updatesFrequently)
    }

    // MARK: - Actions

    /// Passkey sign-in — the primary path (ADR-0017). The OS presents Face ID, the Secure Enclave signs
    /// the server's challenge, the edge function verifies it and mints a session, and provisioning
    /// dismisses the gate.
    ///
    /// These two actions are deliberately NOT shared with `SignInView`'s signed-out form. They are four
    /// lines of orchestration each over the same `Backend` calls, and the two surfaces differ in every
    /// other respect — copy, layout, status placement, and which of them is even reachable. Extracting a
    /// shared model to serve a call site that the gate has just made unreachable for real users
    /// (Settings sits BEHIND the gate now) would add a layer to keep a dead path alive.
    private func signInWithPasskey() async {
        let address = trimmedEmail
        guard !address.isEmpty else { return }
        emailFocused = false
        isWorking = true
        status = nil
        defer { isWorking = false }
        do {
            try await Backend.passkey.signInWithPasskey(email: address)
            try await session.refreshAndProvision()
        } catch {
            // Fail loud, public-facing: a curated message here; the full technical error is logged
            // privately, never the raw text (which can name RPCs and backend internals).
            status = StatusLine(text: AuthDiagnostics.userFacingMessage(for: error, context: .signIn),
                                isError: true)
        }
    }

    /// The email rail — bootstrap for a first account or a device with no passkey, and the recovery
    /// path ADR-0017 keeps permanently. Still a magic LINK today; see the copy note in the type doc.
    private func sendMagicLink() async {
        let address = trimmedEmail
        guard !address.isEmpty else { return }
        emailFocused = false
        isWorking = true
        status = nil
        defer { isWorking = false }
        do {
            try await Backend.auth.signIn(email: address)
            status = StatusLine(text: "Check your email for a sign-in link. Tap it on this device to finish.",
                                isError: false)
        } catch {
            status = StatusLine(text: AuthDiagnostics.userFacingMessage(for: error, context: .signIn),
                                isError: true)
        }
    }
}
