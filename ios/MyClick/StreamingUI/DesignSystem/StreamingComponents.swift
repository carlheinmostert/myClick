import SwiftUI

// MARK: - Shared monochrome design-system components used by BOTH streaming surfaces
//
// These are pure, stateless views driven entirely by their inputs — no business logic. The view-models
// own all state; these just render. They are the reusable band / glyph / spine / scene primitives the
// PUBLISH and STREAM surfaces both compose from, so the look stays identical across the two rooms and
// the real Light Table can adopt them later.

// MARK: A neutral photo placeholder (stands in for a real obscured frame)

/// A deterministic neutral "scene" — a toned gradient plus 1–3 grey face blobs placed by seed, so each
/// tile reads as a different photo without any colour-coding. The production surface renders the real
/// already-obscured frame here instead; this is the mock stand-in.
public struct ScenePlaceholder: View {
    let seed: Int
    let faceCount: Int
    let big: Bool

    public init(seed: Int, faceCount: Int, big: Bool) {
        self.seed = seed
        self.faceCount = faceCount
        self.big = big
    }

    public var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .topLeading) {
                StreamingTheme.sceneGradient(seed)
                ForEach(0..<max(1, faceCount), id: \.self) { f in
                    let sz: CGFloat = (big ? 38 : 18) + CGFloat(f) * 6
                    Circle()
                        .fill(RadialGradient(
                            colors: [Color(white: 0.82), Color(white: 0.55), Color(white: 0.37)],
                            center: UnitPoint(x: 0.4, y: 0.35), startRadius: 0, endRadius: 30))
                        .frame(width: sz, height: sz)
                        .shadow(color: .black.opacity(0.4), radius: 3, y: 2)
                        .offset(x: geo.size.width * (0.18 + CGFloat(f) * 0.22),
                                y: geo.size.height * (0.30 + CGFloat(f % 2) * 0.12))
                }
            }
        }
        .clipped()
    }
}

// MARK: An HONEST "encrypted, decryption pending" placeholder (live relay, crypto plane stubbed)

/// What the LIVE relay path renders for a received blob: the control plane fetched the real signed-URL
/// ciphertext handle, but the device-side decrypt is the NEXT protocol-gated piece and is NOT built. So
/// rather than fake a decrypted image, we show this clearly-labelled placeholder — a locked tile saying
/// the bytes are encrypted and decryption is pending the crypto pipeline. This is the honest stub.
public struct EncryptedScenePlaceholder: View {
    let big: Bool
    /// When true the photo is actively fetching + unlocking on-device (display-decrypt in flight): show a
    /// SPINNER over the lock and a "Decrypting…" caption, so a row that scrolls in reads as working, not frozen.
    var loading: Bool = false
    /// R2 — when true the display decrypt FAILED for this blob: show a distinct broken-lock "Couldn't decrypt
    /// — tap to retry" state instead of the pending placeholder (which was indistinguishable from "no photo",
    /// the "no silent fallbacks" violation). `failed` wins over `loading`. Tapping calls `onRetry`.
    var failed: Bool = false
    /// When true the blob was refused as RETIRED-world content (sealed before a world reset — a pre-reset dump
    /// whose group key still collides, §2.1 / §11.2.1). This is NOT a decrypt failure and is NOT retryable, so
    /// it shows a gentle, permanent "from before a reset — no longer viewable" tile with NO retry affordance —
    /// distinct from the `failed` broken-lock state, and it wins over both `failed` and `loading`.
    var retiredWorld: Bool = false
    /// The retry action for the FAILED state (clears the failure mark and re-attempts the decrypt).
    var onRetry: (() -> Void)? = nil
    public init(big: Bool, loading: Bool = false, failed: Bool = false,
                retiredWorld: Bool = false, onRetry: (() -> Void)? = nil) {
        self.big = big; self.loading = loading; self.failed = failed
        self.retiredWorld = retiredWorld; self.onRetry = onRetry
    }

    public var body: some View {
        // Retired-world content is a PERMANENT, non-retryable state that wins over both the FAILED and LOADING
        // states — a re-attempt would only re-refuse, so it must never read as "decrypting" or "tap to retry".
        let spinning = loading && !failed && !retiredWorld
        return ZStack {
            StreamingTheme.sceneGradient(7)
                .overlay(Color.black.opacity((failed || retiredWorld) ? 0.55 : 0.45))
            VStack(spacing: big ? 8 : 3) {
                ZStack {
                    Image(systemName: retiredWorld ? "clock.badge.xmark"
                                                   : (failed ? "lock.trianglebadge.exclamationmark" : "lock.fill"))
                        .font(.system(size: big ? 26 : 14, weight: .semibold))
                        .foregroundStyle(StreamingTheme.Palette.inkDim)
                        .opacity(spinning ? 0.35 : 1)
                    if spinning {
                        // The "it's working" cue Carl asked for — an on-glyph spinner while the row decrypts.
                        ProgressView()
                            .progressViewStyle(.circular)
                            .tint(StreamingTheme.Palette.ink)
                            .scaleEffect(big ? 1.0 : 0.6)
                    }
                }
                if big {
                    Text(retiredWorld ? "No longer viewable"
                                      : (failed ? "Couldn't decrypt" : (loading ? "Decrypting…" : "Encrypted")))
                        .font(StreamingTheme.Fonts.body(13).weight(.semibold))
                        .foregroundStyle(StreamingTheme.Palette.ink)
                    Text(retiredWorld ? "from before a reset"
                                      : (failed ? "Tap to retry"
                                                : (loading ? "fetching + unlocking on your device"
                                                           : "decryption pending the crypto pipeline")))
                        .font(StreamingTheme.Fonts.caption(10))
                        .foregroundStyle(StreamingTheme.Palette.inkFaint)
                        .multilineTextAlignment(.center)
                } else if retiredWorld {
                    // Compact cells: a single short, honest cue — no retry (it can't be recovered).
                    Text("Reset")
                        .font(StreamingTheme.Fonts.caption(9).weight(.semibold))
                        .foregroundStyle(StreamingTheme.Palette.inkFaint)
                } else if failed {
                    // Compact cells have no room for two lines — a single short "Retry" cue keeps the affordance
                    // legible without crowding the small thumb.
                    Text("Retry")
                        .font(StreamingTheme.Fonts.caption(9).weight(.semibold))
                        .foregroundStyle(StreamingTheme.Palette.ink)
                }
            }
            .padding(6)
        }
        .clipped()
        .contentShape(Rectangle())
        // Only the FAILED state is tappable-to-retry; pending / stub / retired-world placeholders keep their
        // normal tap routing (peek / select) untouched. Retired-world is explicitly NOT retryable, so it never
        // gets the retry gesture even though it renders a distinct tile.
        .modifier(RetryTapModifier(active: failed && !retiredWorld, action: onRetry))
        .accessibilityIdentifier(retiredWorld ? "stream-retired-world-placeholder"
                                              : (failed ? "stream-decrypt-failed-placeholder"
                                                        : (loading ? "stream-decrypting-placeholder"
                                                                   : "stream-encrypted-placeholder")))
    }
}

/// Attaches a tap-to-retry gesture ONLY when the placeholder is in the FAILED state — so the pending and stub
/// placeholders never intercept the grid's own tap routing (peek / select).
private struct RetryTapModifier: ViewModifier {
    let active: Bool
    let action: (() -> Void)?
    func body(content: Content) -> some View {
        if active, let action {
            content.onTapGesture { action() }
        } else {
            content
        }
    }
}

// MARK: A transient status banner (fail-loud captions / confirmations)

/// The one-line caption surfaced at the bottom of a surface — fail-loud rejections, confirmations.
/// Monochrome; accepts markdown so `**emphasis**` reads without colour.
public struct StatusBanner: View {
    let text: String
    var bottomInset: CGFloat = 12
    var accessibilityID: String = "streaming-status"

    public init(text: String, bottomInset: CGFloat = 12, accessibilityID: String = "streaming-status") {
        self.text = text
        self.bottomInset = bottomInset
        self.accessibilityID = accessibilityID
    }

    public var body: some View {
        VStack {
            Spacer()
            Text(.init(text))
                .font(StreamingTheme.Fonts.body(12).weight(.medium))
                .foregroundStyle(StreamingTheme.Palette.ink)
                .padding(.horizontal, 14).padding(.vertical, 8)
                .background(Capsule().fill(Color.black.opacity(0.80)))
                .padding(.bottom, bottomInset)
                .accessibilityIdentifier(accessibilityID)
        }
        .allowsHitTesting(false)
    }
}

// MARK: An arming indicator dot (white when armed)

public struct ArmDot: View {
    let armed: Bool
    public init(armed: Bool) { self.armed = armed }
    public var body: some View {
        Circle()
            .strokeBorder(armed ? StreamingTheme.Palette.lit : StreamingTheme.Palette.inkFaint, lineWidth: 1.5)
            .background(Circle().fill(armed ? StreamingTheme.Palette.lit : .clear))
            .frame(width: 9, height: 9)
    }
}

// MARK: A small "section label" caps header

public struct SectionLabel: View {
    let text: String
    let trailing: String?
    public init(_ text: String, trailing: String? = nil) {
        self.text = text
        self.trailing = trailing
    }
    public var body: some View {
        HStack {
            Text(text).font(StreamingTheme.Fonts.label()).tracking(1)
                .foregroundStyle(StreamingTheme.Palette.inkFaint)
            Spacer()
            if let trailing {
                Text(trailing).font(StreamingTheme.Fonts.caption(10)).foregroundStyle(StreamingTheme.Palette.inkFaint)
            }
        }
    }
}

// MARK: A filter pill (Click on/off in the stream; tap to toggle visibility)

public struct FilterPill: View {
    let title: String
    let on: Bool
    let action: () -> Void
    public init(title: String, on: Bool, action: @escaping () -> Void) {
        self.title = title
        self.on = on
        self.action = action
    }
    public var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Circle().fill(on ? Color.white : StreamingTheme.Palette.inkFaint).frame(width: 6, height: 6)
                Text(title).font(StreamingTheme.Fonts.caption())
            }
            .foregroundStyle(on ? StreamingTheme.Palette.ink : StreamingTheme.Palette.inkFaint)
            .padding(.horizontal, 9).padding(.vertical, 4)
            .background(Capsule().strokeBorder(on ? StreamingTheme.Palette.lit : StreamingTheme.Palette.hairline, lineWidth: 1))
            .opacity(on ? 1 : 0.55)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("streaming-pill-\(title)")
    }
}
