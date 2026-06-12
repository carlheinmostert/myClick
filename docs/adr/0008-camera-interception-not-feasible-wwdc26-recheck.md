# ADR 0008 — Camera interception remains infeasible: WWDC26 / iOS 27 re-check

*Status: Accepted (2026-06-12). Re-affirms the "Build our own camera" principle in CLAUDE.md against the WWDC 2026 platform announcements. No change to the architecture; this record exists so the question does not get re-litigated each time Apple ships a camera release.*

## Table of contents

1. [Context](#1-context)
2. [Decision](#2-decision)
3. [What WWDC26 actually shipped](#3-what-wwdc26-actually-shipped)
4. [Alternatives considered](#4-alternatives-considered)
5. [Consequences](#5-consequences)

## 1. Context

CLAUDE.md states, as an architecture principle: *"Build our own camera. Intercept-Apple-Camera is not feasible (iCloud sync timing kills the privacy story)."* Periodically — and specifically after each WWDC — the question resurfaces: has Apple opened a hook that would let myClick run as a *sidecar* instead of a full camera? The appeal is obvious: let Apple Camera (better hardware integration, Cinematic, etc.) take the shot, and have myClick step in to obscure unconsented faces before the photo persists. That would let us skip building and maintaining a full AVFoundation capture app.

WWDC 2026 (iOS 27) prompted this re-check. The conclusion is unchanged, but the *reasons* are now pinned to specific iOS 27 facts so future sessions can verify rather than re-derive.

A true interception/sidecar model needs exactly one thing iOS has never offered: a way for a third-party process to sit in the capture path of *another* app (the system Camera, or any other app) and mutate the frame **before a cleartext original is written to disk or handed to a caching system service**. There are only three doors that could plausibly provide this; all three were checked against the WWDC26 announcements and all three remain shut.

## 2. Decision

**Re-affirm "build our own camera." No sidecar / interception path is adopted.** iOS 27 does not provide a mechanism to intercept or post-process another app's captures before a cleartext original persists, so the Mode A guarantee (no recoverable cleartext original ever persists — ADR-0005) cannot be honoured by intercepting Apple Camera. myClick remains the contextual camera the user reaches for in public; the in-app AVFoundation pipeline stays the only Mode A capture path.

## 3. What WWDC26 actually shipped

The three candidate doors, and what iOS 27 did to each:

- **Door 1 — a hook into the system Camera (or other apps') captures.** The WWDC26 camera session ("Implement high resolution photo capture", session 304) adds 24/48MP across Main/Tele/Ultra Wide, responsive/overlapping capture, and a *deferred photo processing* proxy (a lightweight placeholder delivered immediately while final processing finishes asynchronously). Every one of these APIs operates **only inside the calling app's own `AVCaptureSession`**. None exposes another app's frames. The deferred-processing proxy is tempting but in-app only.
- **Door 2 — Camera Extensions (Core Media IO).** Still **macOS-only**; WWDC26 brought nothing to bring it to iOS. Even on macOS it produces a *virtual camera other apps can select*, not an interceptor of the real capture path. Dead end on iPhone, as before.
- **Door 3 — PhotoKit, post-capture.** The nearest new surface is the iOS 26.1 (late 2025) **Background Resource Upload extension** (`PHBackgroundResourceUploadExtension`), which lets non-iCloud apps back photos up in the background. But it fires **after** the asset already exists in the Photos library, and it is an *upload* hook, not a *mutate-before-persist* hook. By the time it runs, a cleartext original has already been written and may already be syncing — which is precisely the iCloud-sync-timing failure CLAUDE.md cites. It makes the privacy posture worse, not workable.

The rest of the iOS 27 camera/photos news was Apple-Intelligence-flavoured (Visual Intelligence / Siri mode in the Camera app; AI Photos editing — Extend, Enhance, Reframe) and touches no third-party capture-pipeline surface.

The platform's direction is consistent: Apple keeps **widening the in-your-own-app capture toolkit** while keeping the **system capture path closed** to third parties.

## 4. Alternatives considered

- **Sidecar on Apple Camera via a future hook.** Rejected: no such hook exists in iOS 27, and Apple's trajectory is to keep the cross-app capture path closed. Re-evaluate only if a future release ships a documented before-persist interception API.
- **Sidecar via PhotoKit background processing.** Rejected: the only post-capture extension point runs after the cleartext original already persists and is upload-shaped, breaking the Mode A guarantee (ADR-0005) rather than enabling it.
- **Camera Extension / virtual camera.** Rejected: macOS-only, and the wrong shape (a selectable virtual camera, not an interceptor) even there.

## 5. Consequences

- No architecture change. The "Build our own camera" principle and the Mode A on-disk posture (ADR-0005) stand unmodified.
- The new in-app capture APIs are an *upside for our own camera*, not for interception. Worth using when the Mode A AVFoundation pipeline is built: responsive/overlapping capture and 48MP-across-lenses improve capture quality and speed, and the **deferred-processing proxy** is a candidate for showing a fast review thumbnail while the obscuring pass runs without blocking the shutter. Captured here so it is not lost; it does not change this decision.
- Re-check trigger: re-open this question only if a future iOS release documents a before-persist interception or capture-mutation extension point for third parties. Absent that, treat interception as settled and do not re-litigate per-WWDC.
- This ADR is private (myClick repo). It records no new cryptographic or data-flow contract, so no PROTOCOL.md change is required.
