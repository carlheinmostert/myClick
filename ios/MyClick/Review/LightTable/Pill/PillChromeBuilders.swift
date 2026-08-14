// MyClick/Review/LightTable/Pill/PillChromeBuilders.swift
//
// Host-facing builders that mirror floating-toolbar-model.json trees into `PillChrome`.
// Closures capture live session / settings truth — the pill stays stateless about behaviour.
// Misc is always slot 0 (far left). Settings stays under Misc L2; the reusable My Clicks Hub chip sits
// immediately before the collapse handle on L1.

import Foundation

enum PillChromeBuilders {

    /// Misc needs only the Settings route. The direct L1 Hub reads `PillSystemControls` in `FloatingToolPill`.
    struct NavInputs {
        var onSettings: () -> Void

        init(from controls: PillSystemControls) {
            self.onSettings = controls.onSettings
        }

        init(onSettings: @escaping () -> Void) {
            self.onSettings = onSettings
        }
    }

    /// Settings remains the only system navigation chip in Misc L2. My Clicks is a direct L1 action.
    static func miscSettingsChild(prefix: String, nav: NavInputs?) -> [PillNode] {
        guard let nav else { return [] }
        return [
            PillNode(
                id: "\(prefix).settings",
                kind: .navigate,
                label: "Settings",
                glyph: .sfSymbol(on: "gearshape", off: nil),
                statusKind: .none,
                statusExample: "Open",
                activate: nav.onSettings
            ),
        ]
    }

    // MARK: - Viewfinder (#72 Format · #72b Timer · #67 Capture mode · #8 Misc · AS6 Mic under Format)

    static func viewfinder(
        captureMode: CaptureMode,
        isRecording: Bool = false,
        formatSettings: CaptureFormatSettings,
        onFormatChanged: @escaping () -> Void = {},
        selfTimerDelay: SelfTimerDelay = .off,
        onSelectSelfTimer: @escaping (SelfTimerDelay) -> Void = { _ in },
        micEnabled: @escaping () -> Bool,
        onMicToggle: @escaping () -> Void,
        onSelectMode: @escaping (CaptureMode) -> Void,
        videoAndLiveEnabled: @escaping () -> Bool = { true },
        nav: NavInputs? = nil
    ) -> PillChrome {
        let captureChildren: [PillNode] = CaptureMode.allCases.map { mode in
            PillNode(
                id: "pill.surface.viewfinder.l1.captureMode.\(mode.rawValue)",
                kind: .action,
                label: mode.shortLabel,
                glyph: .shutter(mode),
                statusKind: .action,
                requiresConfirm: false,
                isOn: { captureMode == mode },
                // AN5 / OCD61: while the launch-reconcile media gate is closed, Video + Live are paused
                // (they write the unobscured scratch movie §8.4 could not prove clear). Photo is always
                // enabled — a still never touches the scratch directory. A disabled node is inert and renders
                // dimmed, so the block reads honestly rather than the tap silently bouncing back to Photo.
                isEnabled: { mode == .photo || videoAndLiveEnabled() },
                activate: { onSelectMode(mode) }
            )
        }
        let timerChildren: [PillNode] = SelfTimerDelay.allCases.map { delay in
            PillNode(
                id: "pill.surface.viewfinder.l1.selfTimer.\(delay.rawValue)",
                kind: .action,
                label: delay.shortLabel,
                glyph: .selfTimer(delay),
                statusKind: .action,
                statusExample: delay.statusExample,
                requiresConfirm: false,
                isOn: { selfTimerDelay == delay },
                activate: { onSelectSelfTimer(delay) }
            )
        }
        let miscPrefix = "pill.surface.viewfinder.l1.misc"
        // AS6 — the microphone no longer lives under Misc (nor is it promoted to L1). Misc keeps only its
        // Settings route; the mic now sits under Format's Audio section (built below). A40 removed that
        // section's video / live visibility gate — it renders in every capture mode, Photo included.
        let misc = PillNode(
            id: miscPrefix,
            kind: .branch,
            label: "Misc",
            glyph: .unset,
            statusKind: .branch,
            statusExample: "Tap to open",
            children: miscSettingsChild(prefix: miscPrefix, nav: nav)
        )
        let formatLocked = CaptureFormatSettings.isLocked(
            captureMode: captureMode, isRecordingVideo: isRecording)
        var format = formatBranch(
            captureMode: captureMode,
            formatSettings: formatSettings,
            locked: formatLocked,
            onFormatChanged: onFormatChanged
        )
        // AS6 / A40 — the microphone as a Format entry. It sits in its own one-entry "Audio" section (so the
        // Format sheet renders it under a clean section header rather than an empty one). The Audio section
        // renders the mic with its glyph + On/Muted state (see `PillL2Row.formatCloudsBody`), not a
        // label-only chip.
        //
        // A40 — THE VISIBILITY GATE IS GONE, AND THE COMMENT THAT ASSERTED IT AS INTENDED WENT WITH IT. AS6
        // hid this section outside video / live (`PillVisibility(default: .hidden, when: [... mode: ["video",
        // "live"]])`), which left the camera surface with NO microphone control at all in Photo mode — the
        // only mic control on the surface is this one. The photographer could neither see the mic state nor
        // change it before switching modes, and the state they could not see was the one deciding whether
        // their music kept playing.
        //
        // WHAT THE TILE MEANS IN PHOTO MODE, since it is a fair question: exactly what it says. A40 Layer 2
        // briefly made it mean something narrower — the claim was gated on the capture mode, so a tile reading
        // "On" in Photo was a promise about the next video rather than about right now — and Layer 2 is
        // reverted (build 2368; the evidence is in `CaptureModeRouting`). With it gone the mic is claimed
        // whenever it reads On and the camera is open, in every mode, so the tile and the hardware agree
        // again. Layer 1 — this section being visible in Photo at all — stands: it is the only mic control on
        // the surface, and it is how the photographer gets their music back.
        let audioSection = PillNode(
            id: "pill.surface.viewfinder.l1.format.audio",
            kind: .branch,
            label: "Audio",
            glyph: .unset,
            statusKind: .none,
            l2Chrome: .formatClouds,
            children: [
                PillNode(
                    id: "pill.surface.viewfinder.l1.format.audio.mic",
                    kind: .toggle,
                    label: "Microphone",
                    glyph: .sfSymbol(on: ToggleSpec.mic.onGlyph, off: ToggleSpec.mic.offGlyph),
                    statusKind: .onOff,
                    isOn: micEnabled,
                    activate: onMicToggle
                ),
            ]
        )
        format.children.append(audioSection)
        let timer = PillNode(
            id: "pill.surface.viewfinder.l1.selfTimer",
            kind: .branch,
            label: "Timer",
            glyph: .selfTimer(selfTimerDelay),
            statusKind: .branch,
            statusExample: "Off · 3s · 5s · 10s",
            children: timerChildren,
            isOn: { selfTimerDelay.isArmed }
        )
        let capture = PillNode(
            id: "pill.surface.viewfinder.l1.captureMode",
            kind: .branch,
            label: "Capture mode",
            glyph: .shutter(captureMode),
            statusKind: .branch,
            statusExample: "Photo · Video · Live",
            children: captureChildren
        )
        // Misc · Format · Timer · Capture; Hub + collapse from FloatingToolPill.
        // Timer stays immediately left of Capture mode (integ design).
        return PillChrome(nodes: [misc, format, timer, capture])
    }

    /// Format L1 → in-pill Format sheet (variant B clouds). Live uses Photo aspect + photo quality.
    private static func formatBranch(
        captureMode: CaptureMode,
        formatSettings: CaptureFormatSettings,
        locked: Bool,
        onFormatChanged: @escaping () -> Void
    ) -> PillNode {
        let aspectChildren: [PillNode] = CaptureAspectRatio.allCases.map { aspect in
            let idSuffix = aspectNodeID(aspect)
            return PillNode(
                id: "pill.surface.viewfinder.l1.format.aspect.\(idSuffix)",
                kind: .action,
                label: aspect.displayLabel,
                glyph: .unset,
                statusKind: .contrastOnly,
                requiresConfirm: false,
                isOn: { formatSettings.aspect(for: captureMode) == aspect },
                isEnabled: { !locked },
                activate: {
                    formatSettings.setAspect(aspect, for: captureMode, locked: locked)
                    if !locked { onFormatChanged() }
                }
            )
        }
        let qualityChildren: [PillNode]
        switch captureMode {
        case .photo, .live:
            qualityChildren = PhotoCaptureQuality.allCases.map { quality in
                PillNode(
                    id: "pill.surface.viewfinder.l1.format.quality.photo.\(quality.rawValue)",
                    kind: .action,
                    label: formatSettings.photoQualityCloudLabel(for: quality),
                    glyph: .unset,
                    statusKind: .contrastOnly,
                    requiresConfirm: false,
                    isOn: { formatSettings.photoQuality == quality },
                    isEnabled: { !locked },
                    activate: {
                        formatSettings.setPhotoQuality(quality, locked: locked)
                        if !locked { onFormatChanged() }
                    }
                )
            }
        case .video:
            qualityChildren = VideoCaptureQuality.allCases.map { quality in
                let available = formatSettings.isVideoQualityAvailable(quality)
                return PillNode(
                    id: "pill.surface.viewfinder.l1.format.quality.video.\(quality.rawValue)",
                    kind: .action,
                    label: quality.cloudLabel,
                    glyph: .unset,
                    statusKind: .contrastOnly,
                    requiresConfirm: false,
                    isOn: { formatSettings.videoQuality == quality },
                    isEnabled: { !locked && available },
                    activate: {
                        guard available else { return }
                        formatSettings.setVideoQuality(quality, locked: locked)
                        if !locked { onFormatChanged() }
                    }
                )
            }
        }
        let aspectSection = PillNode(
            id: "pill.surface.viewfinder.l1.format.aspect",
            kind: .branch,
            label: "Aspect",
            glyph: .unset,
            statusKind: .none,
            l2Chrome: .formatClouds,
            children: aspectChildren
        )
        let qualitySection = PillNode(
            id: "pill.surface.viewfinder.l1.format.quality",
            kind: .branch,
            label: "Quality",
            glyph: .unset,
            statusKind: .none,
            l2Chrome: .formatClouds,
            children: qualityChildren
        )
        return PillNode(
            id: "pill.surface.viewfinder.l1.format",
            kind: .branch,
            label: "Format",
            glyph: .sfSymbol(on: "slider.horizontal.3", off: nil),
            statusKind: .branch,
            statusExample: CaptureFormatSettings.sheetHint(
                captureMode: captureMode, isLocked: locked),
            l2Chrome: .formatClouds,
            children: [aspectSection, qualitySection]
        )
    }

    private static func aspectNodeID(_ aspect: CaptureAspectRatio) -> String {
        switch aspect {
        case .fourByThree: return "4x3"
        case .sixteenByNine: return "16x9"
        case .oneByOne: return "1x1"
        }
    }

    // MARK: - Light Table shared L1

    struct LightTableInputs {
        /// STILLS-ONLY GATE (founder decision 2026-07-27). The live media verdict for the photo the MANUAL BLUR
        /// tool would act on, from the same place the Remove tool reads (`StillOnlyEditAvailability`). Anything
        /// but `.available` DISABLES the Face blur toggle — dimmed and refusing to flip, with its refusal copy
        /// floated in the pill's transient hint — rather than hiding it, so the user learns the limit instead of
        /// hunting for a tool that vanished. Defaults to `.available` so tests and non-Light-Table callers that
        /// do not model media keep their existing shape.
        var manualBlurVerdict: () -> StillOnlyEditAvailability.Verdict = { .available }
        var manualObscureOn: () -> Bool
        var toggleManualObscure: () -> Void
        var markersOn: () -> Bool
        var toggleMarkers: () -> Void
        var provenanceOn: () -> Bool = { false }
        var toggleProvenance: () -> Void = {}
        var stylesSelected: () -> ObscureStyle
        var appDefaultStyle: () -> ObscureStyle
        var applyStyle: (ObscureStyle) -> Void
        /// VIDEO-ONLY GATE (founder decision 2026-07-28). The live media verdict for the photo FOCUS would act
        /// on. Read through `StillOnlyEditAvailability.Tool.focus`, which — unlike Remove and Face blur — still
        /// ACCEPTS a Live Photo: Focus renders its still half exactly as it always has. Only a plain video is
        /// refused, and for a reachability reason rather than a leak (a video has no still `original`, so
        /// `setDepthOfField` used to die at the decrypt behind "Couldn't re-render that photo"). Disables, never
        /// hides. Defaults to `.available` so tests and non-Light-Table callers keep their existing shape.
        var focusVerdict: () -> StillOnlyEditAvailability.Verdict = { .available }
        var dofOn: () -> Bool
        var applyFocus: () -> Void
        var dofBrushOn: () -> Bool
        var toggleDoFBrush: () -> Void
        var pendingFocusRefinements: () -> Bool = { false }
        var applyFocusRefinements: () -> Void = {}
        var discardFocusRefinements: () -> Void = {}
        /// STILLS-ONLY GATE (founder decision 2026-07-26). The live media verdict for the photo the Remove
        /// tool would act on, from the one place that decides it (`StillOnlyEditAvailability`). Anything but
        /// `.available` DISABLES the Remove branch — dimmed and refusing to open, with its refusal copy floated
        /// in the pill's transient hint — rather than hiding it, so the user learns the limit instead of
        /// hunting for a tool that vanished. Defaults to `.available` so tests and non-Light-Table callers that
        /// do not model media keep their existing shape. Same verdict as `manualBlurVerdict` above (one
        /// predicate, one answer); only the refusal SENTENCE differs, and each tool asks for its own.
        var removalVerdict: () -> StillOnlyEditAvailability.Verdict = { .available }
        var removeOn: () -> Bool
        var armRemovePerson: () -> Void
        var disarmRemovePerson: () -> Void
        var removeBrushOn: () -> Bool
        var toggleRemoveBrush: () -> Void
        /// The recognised person's name under the pending removal, or nil for a stranger / an undetected trace.
        /// Supplied by whichever surface owns the photo — the strip reads `stripPendingRemoval`, the loupe
        /// publishes through `session.loupeRemovalTargetName`. One tile, one cue, either way.
        var removalTargetName: () -> String? = { nil }
        var pendingRemoveBrush: () -> Bool = { false }
        var applyRemoveBrush: () -> Void = {}
        var discardRemoveBrush: () -> Void = {}
        var hasAppliedRemovals: () -> Bool = { false }
        /// "RENDER AGAIN" (A-T91) — does the current frame have the sealed-original re-render path at all?
        /// False HIDES the action (`LightTableSession.canRenderAgain`): a still has no such path (it is
        /// corrected in place, never re-developed through the worker), and a developed LEGACY clip with no
        /// sealed timeline has none either (the worker refuses re-rendering without one) — so unlike the
        /// stills-only tools above, which exist for the medium and are refused with a reason, a permanently
        /// disabled "Render again" there would be a mystery that never resolves. Founder brief 2026-08-13:
        /// hidden, not disabled. Defaults to false so tests and non-Light-Table callers keep their shape.
        var renderAgainAvailable: () -> Bool = { false }
        /// A render of the current clip is already in flight or waiting its turn (or the photographer
        /// paused one). DISABLES the vended action — dimmed, refusing to fire, reason floated on a refused
        /// tap — so a second ask during a render stays a no-op instead of queueing a second identical pass.
        var renderAgainBusy: () -> Bool = { false }
        var onRenderAgain: () -> Void = {}
        var undoAvailable: () -> Bool
        var undoDepth: () -> Int
        var onUndo: () -> Void
        var micEnabled: () -> Bool
        var onMicToggle: () -> Void
        var shredEnabled: () -> Bool
        var shredCount: () -> Int
        var onShred: () -> Void
        var onImport: () -> Void
        var nav: NavInputs? = nil
    }

    static func lightTable(_ i: LightTableInputs) -> PillChrome {
        // AF27 MOVE 1 — Styles folds UNDER Faces (Faces -> Blur · Markers · Styles). The Mosaic / Painterly /
        // Sticker family grouping stays intact: drilling Styles still lands on the three families, and each
        // variant sits one level deeper (Faces -> Styles -> family -> variant, drillPath depth 2). `styleBranch`
        // is built ahead of `faces` so it can be appended as the third Faces child.
        let styles = styleBranch(i)
        // STILLS-ONLY MANUAL BLUR (founder decision 2026-07-27). Read ONCE here, from the same predicate the
        // Remove sub-tree reads, and applied to the Face blur toggle only — Face markers and Styles are NOT
        // gated (markers are a pure visibility toggle; style only ever changes HOW an already-obscured face is
        // covered), so the parent Faces branch stays open. The tool is DISABLED, never hidden: the tile still
        // renders (dimmed), still names itself, and a tap floats its plain-English reason. See
        // `StillOnlyEditAvailability` for why motion media is refused — a hand-placed mask rewrites the still
        // half while develop ships the untreated movie, and manual blur is precisely the fallback for a person
        // the detector missed, so that person is fully visible in the delivered motion.
        let blurVerdict = i.manualBlurVerdict()
        let blurAllowed = { i.manualBlurVerdict().isAvailable }
        let blurRefusal = { i.manualBlurVerdict().refusalHint(for: .manualBlur) ?? "" }
        let faces = PillNode(
            id: "pill.surface.lightTable.shared.l1.faces",
            kind: .branch,
            label: "Faces",
            glyph: .custom(.faces),
            statusKind: .branch,
            statusExample: "Blur · Markers · Styles",
            children: [
                PillNode(
                    id: "pill.surface.lightTable.shared.l1.faces.faceBlur",
                    kind: .toggle,
                    label: "Face blur",
                    glyph: .custom(.manualObscure),
                    statusKind: .onOff,
                    // The tile's status line is `lineLimit(1)` in a grid cell, so a refused Face blur shows the
                    // COMPACT reason here ("Photos only") and the full founder-voice sentence rides the
                    // transient hint capsule on the refused tap. Both come from the same verdict, so they cannot
                    // say different things. nil on an available frame, which leaves the plain On/Off line.
                    statusExample: blurVerdict.statusWord(for: .manualBlur),
                    disabledHintText: blurRefusal,
                    isOn: i.manualObscureOn,
                    isEnabled: blurAllowed,
                    activate: i.toggleManualObscure
                ),
                PillNode(
                    id: "pill.surface.lightTable.shared.l1.faces.faceMarkers",
                    kind: .toggle,
                    label: "Face markers",
                    glyph: .custom(.faceMarkers),
                    statusKind: .onOff,
                    isOn: i.markersOn,
                    activate: i.toggleMarkers
                ),
                // AF27 MOVE 1 — Styles now lives here as the third Faces child (families kept, variants one deeper).
                styles,
            ]
        )

        // VIDEO-ONLY FOCUS GATE (founder decision 2026-07-28). Read HERE, once, for the whole Focus sub-tree —
        // the branch, Apply Focus and Refine all gate on the same answer, so no child stays live behind a
        // refused parent, the same shape the Remove tree uses below. Asked BY TOOL (`.focus`), which is what
        // keeps a Live Photo AVAILABLE here while Remove and Face blur refuse it: Focus renders the still half
        // fine and only ever adds obscuring. A plain video is refused BEFORE `setDepthOfField` runs, replacing
        // the old late decrypt failure that blamed the photo ("Couldn't re-render that photo") instead of
        // naming the rule. See `StillOnlyEditAvailability`.
        let focusVerdict = i.focusVerdict()
        let focusAllowed = { i.focusVerdict().isAvailable(for: .focus) }
        let focusRefusal = { i.focusVerdict().refusalHint(for: .focus) ?? "" }
        // X25 — L1 Focus = branch opener only. L2: Apply Focus · Refine · Apply refinements.
        var focusChildren: [PillNode] = [
            PillNode(
                id: "pill.surface.lightTable.shared.l1.depthOfField.applyFocus",
                kind: .action,
                label: "Apply Focus",
                glyph: .sfSymbol(on: ToggleSpec.depthOfField.onGlyph, off: ToggleSpec.depthOfField.offGlyph),
                statusKind: .action,
                statusExample: focusVerdict.statusWord(for: .focus) ?? (i.dofOn() ? "Applied" : "Tap"),
                disabledHintText: focusRefusal,
                isOn: i.dofOn,
                isEnabled: { focusAllowed() && !i.dofOn() },
                activate: i.applyFocus
            ),
            PillNode(
                id: "pill.surface.lightTable.shared.l1.depthOfField.refineFocus",
                kind: .toggle,
                label: "Refine",
                glyph: .sfSymbol(on: "hand.draw.fill", off: "hand.draw"),
                statusKind: .onOff,
                statusExample: "Preview",
                disabledHintText: focusRefusal,
                isOn: i.dofBrushOn,
                isEnabled: { focusAllowed() && i.dofOn() },
                activate: {
                    if i.dofBrushOn() {
                        i.discardFocusRefinements()
                    }
                    i.toggleDoFBrush()
                }
            ),
        ]
        if i.pendingFocusRefinements() {
            focusChildren.append(
                PillNode(
                    id: "pill.surface.lightTable.shared.l1.depthOfField.applyRefinements",
                    kind: .action,
                    label: "Apply refinements",
                    glyph: .sfSymbol(on: "checkmark.circle.fill", off: nil),
                    statusKind: .action,
                    statusExample: "Commit",
                    activate: i.applyFocusRefinements
                )
            )
        }
        let dof = PillNode(
            id: "pill.surface.lightTable.shared.l1.depthOfField",
            kind: .branch,
            label: "Focus",
            glyph: .sfSymbol(on: ToggleSpec.depthOfField.onGlyph, off: ToggleSpec.depthOfField.offGlyph),
            statusKind: .branch,
            // The tile's status line is `lineLimit(1)` in a grid cell, so a refused Focus shows the COMPACT
            // reason here ("Photos only") and the full founder-voice sentence rides the transient hint capsule
            // on the refused tap. Both come from the same verdict, so they cannot say different things. A Live
            // Photo yields nil and keeps the ordinary "Apply · Refine" line — it is not refused.
            statusExample: focusVerdict.statusWord(for: .focus) ?? "Apply · Refine",
            disabledHintText: focusRefusal,
            children: focusChildren,
            isOn: i.dofOn,
            isEnabled: focusAllowed,
            onBranchClose: {
                if i.dofBrushOn() {
                    i.discardFocusRefinements()
                    i.toggleDoFBrush()
                } else {
                    i.discardFocusRefinements()
                }
            }
        )

        // X27 — L1 Remove = branch opener only. L2: Erase brush · Apply brush (Carl 1616 — drop Remove person;
        // erase brush is the only remove path).
        //
        // STILLS-ONLY (founder decision 2026-07-26). `removalVerdict` is read HERE, once, for the whole Remove
        // sub-tree: the branch, the Erase brush toggle and the Apply brush action all gate on the same answer,
        // so no child stays live behind a refused parent. The tools are DISABLED, never hidden — the branch
        // still renders (dimmed), still names itself, and a tap floats its plain-English reason. See
        // `StillOnlyEditAvailability` for why motion media is refused (an erase would rewrite the still half of
        // a Live Photo while develop ships the untreated movie alongside it). The copy is asked for BY TOOL —
        // removal's sentence is about erasing someone, blur's is about a mask not reaching the motion.
        let removalVerdict = i.removalVerdict()
        let removalAllowed = { i.removalVerdict().isAvailable }
        let removalRefusal = { i.removalVerdict().refusalHint(for: .personRemoval) ?? "" }
        var removeChildren: [PillNode] = [
            PillNode(
                id: "pill.surface.lightTable.shared.l1.remove.eraseBrush",
                kind: .toggle,
                label: "Erase brush",
                glyph: .sfSymbol(on: "hand.draw.fill", off: "hand.draw"),
                statusKind: .onOff,
                disabledHintText: removalRefusal,
                isOn: i.removeBrushOn,
                isEnabled: removalAllowed,
                activate: i.toggleRemoveBrush
            ),
        ]
        if i.pendingRemoveBrush() {
            removeChildren.append(
                PillNode(
                    id: "pill.surface.lightTable.shared.l1.remove.applyBrush",
                    kind: .action,
                    label: "Apply brush",
                    glyph: .sfSymbol(on: "checkmark.circle.fill", off: nil),
                    statusKind: .action,
                    // Erasing a person is destructive, so Apply brush is gated behind the SAME two-tap
                    // arm-confirm as the Stream Download/Retract actions: first tap arms (the L2 tile's ring
                    // races a ~3s window, status reads "Tap again"), a second tap within the window fires the
                    // erase. There is NO modal confirm card (Carl: never a modal confirm) — the ring IS the gate.
                    requiresConfirm: true,
                    // AK9 — the armed capsule names the consequence AND its honest limit. The erase IS
                    // reversible here: it lands on the photo's edit stack as an `EditOp.removal`, so the Undo
                    // control takes it back (ADR-0035). What Undo cannot reach is a copy already developed to
                    // Photos — that copy left the pocket and is gone from our hands. Say both, plainly.
                    // C42 — NAMED, on both surfaces. The target is resolved on finger-lift now (the loupe always
                    // did; the strip was changed to match), so by the time this cue is read we know WHO. The
                    // loupe's named confirm was the one thing the strip's toolbar hosting could not carry, and
                    // it was the reason for keeping a second confirm affordance alive on the glass.
                    confirmCueText: {
                        let who = i.removalTargetName()
                        let lead = who.map { "This paints \($0) out of the photo." }
                            ?? "This paints them out of the photo."
                        return lead + " Undo puts them back here, but not in a copy you already developed."
                    },
                    disabledHintText: removalRefusal,
                    isEnabled: removalAllowed,
                    activate: i.applyRemoveBrush
                )
            )
        }
        let remove = PillNode(
            id: "pill.surface.lightTable.shared.l1.remove",
            kind: .branch,
            label: "Remove",
            glyph: .sfSymbol(on: ToggleSpec.remove.onGlyph, off: ToggleSpec.remove.offGlyph),
            statusKind: .branch,
            // The tile's status line is `lineLimit(1)` in a grid cell, so a refused Remove shows the COMPACT
            // reason here ("Photos only") and the full founder-voice sentence rides the transient hint capsule
            // on the refused tap. Both come from the same verdict, so they cannot say different things.
            statusExample: removalVerdict.statusWord(for: .personRemoval) ?? "Erase",
            disabledHintText: removalRefusal,
            children: removeChildren,
            isOn: { i.removeOn() || i.hasAppliedRemovals() },
            isEnabled: removalAllowed,
            onBranchClose: {
                i.discardRemoveBrush()
                if i.removeOn() || i.removeBrushOn() {
                    i.disarmRemovePerson()
                }
            }
        )

        // AF27 MOVE 2 — a new "Edit" branch groups the two per-photo edit tools (Remove + Focus) under one L1
        // chip, mirroring `styleBranch`'s shape (a branch whose children are themselves branches). Its L1 fill is
        // a COMPOSITE active-edit cue: on when a Focus is applied, a Remove is armed, or a removal has already
        // been applied to the inspected photo. `remove` and `dof` are reused verbatim, keeping their ids
        // (`…l1.remove`, incl. the `.remove.eraseBrush` child the keep-menu-open policy keys off, and
        // `…l1.depthOfField`) — the nesting does not re-prefix them. Teardown of the Remove / Focus plate brushes
        // is handled by the shared pill (option b): `FloatingToolPill` fires a drilled branch's `onBranchClose`
        // when the user drills back out of it or when this Edit ancestor closes, so no armed brush survives
        // leaving the Edit group. That is why `edit` itself carries no `onBranchClose`.
        // A-T91 — "RENDER AGAIN": put the CURRENT clip through the developer once more, from its sealed
        // original, with the verdicts it already has (no timeline mutation — `LightTableSession.renderAgain`
        // only re-enqueues, and the worker re-applies the CURRENT verdict rules to the sealed record). Lives
        // in the Edit cascade because it is a per-clip act, exactly where the other per-photo tools drill.
        // Vended ONLY when the path exists (a developed clip / Live Photo whose sealed original is still in
        // the pocket) — hidden for a still rather than disabled, see `renderAgainAvailable`. While a render
        // of the clip is outstanding the tile is DISABLED with its reason, matching the house
        // disable-with-reason idiom for a limit that resolves on its own.
        var editChildren: [PillNode] = [remove, dof]
        if i.renderAgainAvailable() {
            editChildren.append(PillNode(
                id: "pill.surface.lightTable.shared.l1.edit.renderAgain",
                kind: .action,
                label: "Render again",
                glyph: .sfSymbol(on: "arrow.triangle.2.circlepath", off: nil),
                statusKind: .action,
                statusExample: i.renderAgainBusy() ? "Rendering" : nil,
                disabledHintText: { "This clip is already developing. Render again opens when it finishes." },
                isEnabled: { !i.renderAgainBusy() },
                activate: i.onRenderAgain
            ))
        }
        let edit = PillNode(
            id: "pill.surface.lightTable.shared.l1.edit",
            kind: .branch,
            label: "Edit",
            glyph: .sfSymbol(on: "pencil", off: nil),
            statusKind: .branch,
            statusExample: "Remove · Focus",
            children: editChildren,
            isOn: { i.dofOn() || i.removeOn() || i.hasAppliedRemovals() }
        )

        let undo = PillNode(
            id: "pill.surface.lightTable.shared.l1.undo",
            kind: .action,
            label: "Undo",
            glyph: .sfSymbol(on: "arrow.uturn.backward", off: nil),
            statusKind: .action,
            badge: { i.undoDepth() },
            requiresConfirm: false,
            visibility: PillVisibility(
                default: .hidden,
                when: [PillEnvPredicate(undoStackNonEmpty: true)]
            ),
            isEnabled: i.undoAvailable,
            activate: i.onUndo
        )

        let miscPrefix = "pill.surface.lightTable.shared.l1.misc"
        let misc = PillNode(
            id: miscPrefix,
            kind: .branch,
            label: "Misc",
            glyph: .unset,
            statusKind: .branch,
            statusExample: "Tap to open",
            children: miscSettingsChild(prefix: miscPrefix, nav: i.nav) + [
                PillNode(
                    id: "\(miscPrefix).mic",
                    kind: .toggle,
                    label: "Microphone",
                    glyph: .sfSymbol(on: ToggleSpec.mic.onGlyph, off: ToggleSpec.mic.offGlyph),
                    statusKind: .onOff,
                    isOn: i.micEnabled,
                    activate: i.onMicToggle
                ),
                PillNode(
                    id: "\(miscPrefix).provenance",
                    kind: .toggle,
                    label: ToggleSpec.provenance.name,
                    glyph: .sfSymbol(on: ToggleSpec.provenance.onGlyph, off: ToggleSpec.provenance.offGlyph),
                    statusKind: .onOff,
                    isOn: i.provenanceOn,
                    activate: i.toggleProvenance
                ),
                PillNode(
                    id: "\(miscPrefix).shred",
                    kind: .action,
                    label: "Shred all",
                    glyph: .custom(.shredAll),
                    statusKind: .action,
                    requiresConfirm: true,
                    // AK9 — Shred all cuts the UNDECIDED negatives only (prints already published / deliberately
                    // kept out of bulk shred stay out), and an
                    // undecided negative lives nowhere but this device's encrypted pocket. So the stakes are
                    // on-device data loss, not a leak: say that the shots have no other copy, and name the
                    // real limit — the bulk shred holds a short undo window before it commits for good.
                    // Deliberately count-free: the copy stays grammatical whether one shot is on the table or
                    // forty (the tile's own "all" already scopes it).
                    confirmCueText: {
                        "Nothing here is saved anywhere else. Undo has a few seconds to catch it, then it's gone for good."
                    },
                    isEnabled: i.shredEnabled,
                    activate: i.onShred
                ),
                PillNode(
                    id: "\(miscPrefix).import",
                    kind: .action,
                    label: "Import",
                    glyph: .sfSymbol(on: "tray.and.arrow.down", off: nil),
                    statusKind: .action,
                    requiresConfirm: false,
                    activate: i.onImport
                ),
            ]
        )

        // Misc remains the first surface tool; direct L1 Hub + collapse are composed by FloatingToolPill.
        // AF27 — the L1 scopes are now: Misc · Faces (Blur · Markers · Styles) · Edit (Remove · Focus) · Undo.
        return PillChrome(nodes: [misc, faces, edit, undo])
    }

    private static func styleBranch(_ i: LightTableInputs) -> PillNode {
        func mosaicLeaf(_ variant: ObscureStyle.MosaicVariant, id: String, label: String) -> PillNode {
            let style = ObscureStyle.mosaic(variant)
            return PillNode(
                id: id,
                kind: .action,
                label: label,
                glyph: .effectSwatch(style),
                statusKind: .action,
                statusExample: i.stylesSelected() == style ? "Selected" : "Tap",
                isOn: { i.stylesSelected() == style },
                activate: { i.applyStyle(style) }
            )
        }
        func painterlyLeaf(_ variant: ObscureStyle.PainterlyVariant, id: String, label: String) -> PillNode {
            let style = ObscureStyle.painterly(variant)
            return PillNode(
                id: id,
                kind: .action,
                label: label,
                glyph: .effectSwatch(style),
                statusKind: .action,
                statusExample: i.stylesSelected() == style ? "Selected" : "Tap",
                isOn: { i.stylesSelected() == style },
                activate: { i.applyStyle(style) }
            )
        }
        func stickerLeaf(_ glyph: ObscureStyle.StickerGlyph, id: String, label: String) -> PillNode {
            let style = ObscureStyle.sticker(glyph)
            return PillNode(
                id: id,
                kind: .action,
                label: label,
                glyph: .stickerGlyph(glyph),
                statusKind: .action,
                statusExample: i.stylesSelected() == style ? "Selected" : "Tap",
                isOn: { i.stylesSelected() == style },
                activate: { i.applyStyle(style) }
            )
        }
        let mosaic = PillNode(
            id: "pill.surface.lightTable.shared.l1.styles.mosaic",
            kind: .branch,
            label: "Mosaic",
            glyph: .effectSwatch(.mosaic(.square)),
            statusKind: .branch,
            statusExample: "3 variants",
            children: [
                mosaicLeaf(.square, id: "pill.surface.lightTable.shared.l1.styles.mosaic.square", label: "Square"),
                mosaicLeaf(.hex, id: "pill.surface.lightTable.shared.l1.styles.mosaic.hex", label: "Hex"),
                mosaicLeaf(.crystal, id: "pill.surface.lightTable.shared.l1.styles.mosaic.crystal", label: "Crystal"),
            ]
        )
        let painterly = PillNode(
            id: "pill.surface.lightTable.shared.l1.styles.painterly",
            kind: .branch,
            label: "Painterly",
            glyph: .effectSwatch(.painterly(.watercolor)),
            statusKind: .branch,
            statusExample: "2 variants",
            children: [
                painterlyLeaf(.watercolor, id: "pill.surface.lightTable.shared.l1.styles.painterly.watercolor", label: "Watercolor"),
                painterlyLeaf(.dots, id: "pill.surface.lightTable.shared.l1.styles.painterly.dots", label: "Dots"),
            ]
        )
        let sticker = PillNode(
            id: "pill.surface.lightTable.shared.l1.styles.sticker",
            kind: .branch,
            label: "Sticker",
            glyph: .stickerGlyph(.smiley),
            statusKind: .branch,
            statusExample: "3 glyphs",
            children: [
                stickerLeaf(.smiley, id: "pill.surface.lightTable.shared.l1.styles.sticker.smiley", label: "Smiley"),
                stickerLeaf(.star, id: "pill.surface.lightTable.shared.l1.styles.sticker.star", label: "Star"),
                stickerLeaf(.heart, id: "pill.surface.lightTable.shared.l1.styles.sticker.heart", label: "Heart"),
            ]
        )
        let appDefault = PillNode(
            id: "pill.surface.lightTable.shared.l1.styles.appDefault",
            kind: .action,
            label: "App default",
            glyph: .effectSwatch(ObscureStyle.factoryDefault),
            statusKind: .action,
            isOn: { i.stylesSelected() == i.appDefaultStyle() },
            activate: { i.applyStyle(i.appDefaultStyle()) }
        )
        return PillNode(
            id: "pill.surface.lightTable.shared.l1.styles",
            kind: .branch,
            label: "Styles",
            glyph: .sfSymbol(on: ToggleSpec.styles.onGlyph, off: ToggleSpec.styles.offGlyph),
            statusKind: .branch,
            statusExample: "Mosaic · Painterly · Sticker",
            children: [mosaic, painterly, sticker, appDefault]
        )
    }

    // MARK: - Stream

    struct StreamInputs {
        var directionGlyph: () -> String
        var directionWord: () -> String
        var setDirection: (String) -> Void  // "both" | "in" | "out"
        var currentDirection: () -> String
        // AF6 — how many photos each Direction L3 option represents, keyed by the SAME id its `dirChild` uses
        // ("both" | "inbound" | "outbound"). Drives each option tile's count badge (0 hides it, matching the
        // sibling Heart / Hidden / Unseen filter chips). Read live from the model's loaded feed; no fetch.
        var directionCount: (String) -> Int
        var selectOn: () -> Bool
        var setSelect: (Bool) -> Void
        var heartOn: () -> Bool
        var heartCount: () -> Int          // X50 — how many the Heart filter would surface (badge; 0 hides)
        var setHeart: (Bool) -> Void
        var showHiddenOn: () -> Bool
        var showHiddenCount: () -> Int      // X50 — how many hidden photos Show Hidden would reveal (badge; 0 hides)
        var setShowHidden: (Bool) -> Void
        var unseenOn: () -> Bool
        var unseenCount: () -> Int          // X50 — how many the Unseen filter would surface (badge; 0 hides)
        var setUnseen: (Bool) -> Void
        var clickChips: () -> [(id: String, name: String, on: Bool)]
        // AF49 — how many Stream photos are attributed to each Click, keyed by the SAME id `clickChips` vends
        // (the Click's `uuidString`). Drives each per-Click tile's count badge in the Clicks grid (0 hides it,
        // matching the sibling Heart / Hidden / Unseen filter chips). Read live from the model's loaded feed; no
        // fetch. Counted independent of the Click's own on/off state, so a Click switched OFF still shows what
        // switching it back on would surface.
        var clickCount: (String) -> Int
        var toggleClick: (String) -> Void
        var selectionCount: () -> Int
        var canDownload: () -> Bool
        var onDownload: () -> Void
        var canRetract: () -> Bool
        var onRetract: () -> Void
        /// AF23 — reset every active filter (display toggles + per-Click + Direction) from the Filters L2
        /// top-left "Clear all filters" control. Wired to `StreamViewModel.clearAllFilters`.
        var clearFilters: () -> Void = {}
        var nav: NavInputs? = nil
    }

    static func stream(_ i: StreamInputs) -> PillChrome {
        // AF6 — Direction is no longer a standalone L1 control. It lives INSIDE the Filters branch as an L2
        // entry: a single up-down (↕) button that DRILLS to an L3 In / Out / Both picker (the same nested
        // branch → leaves drill the Light Table Styles branch uses for Mosaic → Square/Hex/Crystal). The
        // fixed up-down glyph names the axis; the current pick shows as the tile's status line + fill. The
        // child ids keep the `.direction.` fragment so FloatingToolPill's radio-collapse rule (a picked
        // option closes the open branch, like Capture mode) still fires unchanged. Each L3 option additionally
        // carries a count BADGE (In = inbound, Out = outbound, Both = whole feed) so the split is visible before
        // picking — see `dirChild` + `StreamInputs.directionCount`.
        let direction = PillNode(
            id: "pill.surface.stream.l1.filters.direction",
            kind: .branch,
            label: "Direction",
            glyph: .sfSymbol(on: "arrow.up.arrow.down", off: nil),
            statusKind: .branch,
            statusExample: i.directionWord(),
            children: [
                dirChild("both", "Both", "arrow.up.arrow.down", i),
                dirChild("inbound", "In", "arrow.down", i),
                dirChild("outbound", "Out", "arrow.up", i),
            ],
            // Filled on its L2 tile when a non-default direction (In / Out) is active — the same
            // constrained-fill signal the sibling filter entries use.
            isOn: { i.currentDirection() != "both" }
        )
        // AF2 — Select is no longer a direct L1 toggle; it is an L2 MENU opener (a branch, like the Light
        // Table Focus / Remove branches). It gathers the ACTUAL Select on/off toggle plus EVERY
        // selection-sensitive action (Download + Retract) under one scope. Turning select on becomes
        // "open Select → tap the toggle" — the extra tap is intended (it is a menu now, not a switch) — and
        // the actions that operate on the selection sit right beside the switch that produced it.
        let select = PillNode(
            id: "pill.surface.stream.l1.select",
            kind: .branch,
            label: "Select",
            glyph: .sfSymbol(on: "checkmark.circle.fill", off: "checkmark.circle"),
            statusKind: .branch,
            statusExample: "Select · Download · Retract",
            children: [
                // The ACTUAL select on/off switch — the same toggle behaviour, now one level in.
                PillNode(
                    id: "pill.surface.stream.l1.select.toggle",
                    kind: .toggle,
                    label: "Select",
                    glyph: .sfSymbol(on: "checkmark.circle.fill", off: "checkmark.circle"),
                    statusKind: .onOff,
                    isOn: i.selectOn,
                    activate: { i.setSelect(!i.selectOn()) }
                ),
                // Selection-sensitive actions, moved here from Misc verbatim. AF25 — Download is now ALWAYS
                // rendered (no selection-visibility gate); it is DISABLED via `isEnabled: i.canDownload` when
                // nothing is selected and enables once a pick exists (Retract is likewise always shown). Both
                // arm-confirm.
                PillNode(
                    id: "pill.surface.stream.l1.select.download",
                    kind: .action,
                    label: "Download",
                    glyph: .sfSymbol(on: "square.and.arrow.down", off: nil),
                    statusKind: .action,
                    requiresConfirm: true,
                    // AN11 — Download is the RECEIVE-side leak-boundary act: it writes the developed shared copy
                    // out to Apple Photos (`StreamViewModel.download`), where it becomes a permanent personal copy
                    // that can sync to iCloud. Until now it armed with the ring but stood alone as the one
                    // requiresConfirm action with no consequence cue — arming without saying what confirming does.
                    // The cue names the act (saving out of the Stream) and the honest forward-only limit that
                    // mirrors the sibling Retract copy verbatim ("a copy someone already saved") and the shipped
                    // Help line "A publisher cannot retract a copy after a receiver exports it": once you've saved
                    // it, the sender can no longer pull it back.
                    confirmCueText: {
                        "This saves the photo to your Photos, outside the Stream. The sender can't retract a copy you've already saved."
                    },
                    isEnabled: i.canDownload,
                    activate: i.onDownload
                ),
                PillNode(
                    id: "pill.surface.stream.l1.select.retract",
                    kind: .action,
                    label: "Retract",
                    glyph: .sfSymbol(on: "arrow.uturn.up", off: nil),
                    statusKind: .action,
                    requiresConfirm: true,
                    // AK9 — Retract CRYPTO-SHREDS the publication: the relay drops the blob and its wrapped
                    // key, and every cached copy on this device is shredded too (`StreamViewModel.retract`).
                    // Nobody can decrypt that photo again — not the receivers, not the publisher. A three-
                    // second "Tap again" was never proportional to that, so the armed capsule says it outright,
                    // including the limit we already state in Help ("A publisher cannot retract a copy after a
                    // receiver exports it") — revocation is forward-only, and the copy must not pretend
                    // otherwise. Founder-set wording; change it only with the same care.
                    confirmCueText: {
                        "It's destroyed for everyone, including you. It can't reach a copy someone already saved."
                    },
                    isEnabled: i.canRetract,
                    activate: i.onRetract
                ),
            ],
            // Filled on L1 while select mode is active (the closed-branch constrained signal), preserving
            // the retired toggle's on-state cue on the bar.
            isOn: i.selectOn
        )
        // AF18 — the per-Click display filter is nested UNDER Filters (mirroring AF6/Direction), so it is
        // defined before `filters` and referenced in its children. AF40 — it now renders as the SAME
        // caption-tile GRID (2-col Stream / 3-col Light Table, back cell 0) the Filter and Styles menus use,
        // not the old wrapping chip cloud: All (#71) is slot 0, then a `person.2` tile per Click. The tile's
        // white-disc fill carries the on/off state (contrast-only, no status text), matching the cloud it
        // replaces.
        let allChip = PillNode(
            id: "pill.surface.stream.l1.clicks.all",
            kind: .toggle,
            label: "All",
            // AF40 — a select-all check reads as the master toggle; filled when every Click is shown.
            glyph: .sfSymbol(on: "checkmark.circle.fill", off: "checkmark.circle"),
            statusKind: .contrastOnly,
            isOn: {
                let chips = i.clickChips()
                return !chips.isEmpty && chips.allSatisfy(\.on)
            },
            activate: {
                let chips = i.clickChips()
                let allOn = !chips.isEmpty && chips.allSatisfy(\.on)
                if allOn {
                    for chip in chips where chip.on { i.toggleClick(chip.id) }
                } else {
                    for chip in chips where !chip.on { i.toggleClick(chip.id) }
                }
            }
        )
        let clickChildren: [PillNode] = [allChip] + i.clickChips().map { chip in
            PillNode(
                id: "pill.surface.stream.l1.clicks.\(chip.id)",
                kind: .toggle,
                label: chip.name,
                // AF40 — a person-pair tile per Click; filled (white disc) when this Click is shown.
                glyph: .sfSymbol(on: "person.2.fill", off: "person.2"),
                statusKind: .contrastOnly,
                // AF49 badge — how many Stream photos this Click holds, so the split across Clicks is visible
                // before toggling one off. Reuses the sibling filter tiles' badge mechanism; 0 hides the badge.
                // The tile's white-disc fill still tracks `isOn` alone (a badge only constrains a BRANCH chip).
                badge: { i.clickCount(chip.id) },
                isOn: {
                    i.clickChips().first(where: { $0.id == chip.id })?.on ?? chip.on
                },
                activate: { i.toggleClick(chip.id) }
            )
        }
        let clicks = PillNode(
            id: "pill.surface.stream.l1.clicks",
            kind: .branch,
            label: "Clicks",
            glyph: .sfSymbol(on: "person.2", off: nil),
            statusKind: .branch,
            // AF41 — the Clicks tile's status summarises the per-Click filter state (parallels its excluded
            // badge), replacing the placeholder "Wrapping cloud …" render-hint that was leaking to the UI.
            // Evaluated at build like Direction's `directionWord()`; `streamPillChrome` rebuilds each render.
            statusExample: {
                let chips = i.clickChips()
                guard !chips.isEmpty else { return "No Clicks" }
                let hidden = chips.filter { !$0.on }.count
                return hidden == 0 ? "All shown" : "\(hidden) hidden"
            }(),
            // AF40 — the drilled Clicks menu renders as the shared caption-tile GRID (like Filter / Styles),
            // NOT the old wrapping chip cloud. `FloatingToolPill.openBranchL2Chrome` reads this from the
            // deepest drilled node, so drilling Filters → Clicks lays the All + per-Click tiles out in the grid.
            l2Chrome: .captionStatus,
            // X20 Option A — badge = excluded Click count when not all selected.
            badge: {
                let chips = i.clickChips()
                guard !chips.isEmpty else { return 0 }
                return chips.filter { !$0.on }.count
            },
            children: clickChildren,
            isOn: {
                let chips = i.clickChips()
                guard !chips.isEmpty else { return false }
                return chips.contains { !$0.on }
            }
        )
        let filters = PillNode(
            id: "pill.surface.stream.l1.filters",
            kind: .branch,
            label: "Filters",
            glyph: .sfSymbol(on: "line.3.horizontal.decrease.circle", off: nil),
            statusKind: .branch,
            statusExample: "Direction · Heart · Hidden · Unseen · Clicks",
            // X20 Option A — constrained when any of Heart / Unseen / Show Hidden is ON. Direction (a scope
            // choice: In/Out/Both) and Clicks (a per-Click display filter with its own excluded-count badge on
            // its L2 tile) both stay OUT of this count — like Direction, Clicks carries its own on-state cue,
            // so the Filters badge/isOn tracks only the three applied display toggles, unchanged by AF18.
            badge: {
                var n = 0
                if i.heartOn() { n += 1 }
                if i.unseenOn() { n += 1 }
                if i.showHiddenOn() { n += 1 }
                return min(n, 3)
            },
            children: [
                // AF6 — Direction drills to L3 (In / Out / Both); it leads the Filters scope.
                direction,
                PillNode(
                    id: "pill.surface.stream.l1.filters.heart",
                    kind: .toggle,
                    label: "Heart",
                    glyph: .sfSymbol(on: "heart.fill", off: "heart"),
                    statusKind: .onOff,
                    badge: { i.heartCount() },
                    isOn: i.heartOn,
                    activate: { i.setHeart(!i.heartOn()) }
                ),
                PillNode(
                    id: "pill.surface.stream.l1.filters.showHidden",
                    kind: .toggle,
                    label: "Show hidden",
                    glyph: .sfSymbol(on: "eye", off: "eye.slash"),
                    statusKind: .onOff,
                    badge: { i.showHiddenCount() },
                    isOn: i.showHiddenOn,
                    activate: { i.setShowHidden(!i.showHiddenOn()) }
                ),
                PillNode(
                    id: "pill.surface.stream.l1.filters.unseen",
                    kind: .toggle,
                    label: "Unseen",
                    glyph: .sfSymbol(on: "circle.dotted", off: "circle.dotted"),
                    statusKind: .onOff,
                    badge: { i.unseenCount() },
                    isOn: i.unseenOn,
                    activate: { i.setUnseen(!i.unseenOn()) }
                ),
                // AF18/AF40 — the per-Click display filter drills to the caption-tile GRID (All + per-Click
                // tiles, back cell 0), trailing the display-filter toggles. FloatingToolPill.openBranchL2Chrome
                // resolves the L2 chrome from the DEEPEST drilled node so this nested branch renders as the grid.
                clicks,
            ],
            isOn: { i.heartOn() || i.unseenOn() || i.showHiddenOn() },
            // AF23 — the Filters L2 shows a "Clear all filters" control in its top-left slot; this closure
            // resets every active filter (display toggles + per-Click + Direction) via clearAllFilters.
            l2ClearAction: i.clearFilters
        )
        // AF2 — Download + Retract moved OUT of Misc and under the Select scope (above), so every
        // selection-sensitive action lives under Select. Misc keeps only its Settings route.
        let miscPrefix = "pill.surface.stream.l1.misc"
        let misc = PillNode(
            id: miscPrefix,
            kind: .branch,
            label: "Misc",
            glyph: .unset,
            statusKind: .branch,
            statusExample: "Settings",
            children: miscSettingsChild(prefix: miscPrefix, nav: i.nav)
        )
        // Misc remains the first surface tool; direct L1 Hub + collapse are composed by FloatingToolPill.
        // AF2 — Select is now a menu (actions live under it). AF6 — Direction lives under Filters. AF18 —
        // Clicks now lives under Filters too. The L1 scopes are: Misc · Select (toggle + actions) ·
        // Filters (Direction + Heart/Hidden/Unseen + Clicks).
        return PillChrome(nodes: [misc, select, filters])
    }

    private static func dirChild(_ id: String, _ label: String, _ glyph: String, _ i: StreamInputs) -> PillNode {
        PillNode(
            id: "pill.surface.stream.l1.filters.direction.\(id)",
            kind: .action,
            label: label,
            glyph: .sfSymbol(on: glyph, off: nil),
            statusKind: .action,
            // AF6 badge — the count of photos this direction represents (In = inbound, Out = outbound,
            // Both = whole feed). Reuses the sibling filter chips' badge mechanism; 0 hides the badge.
            badge: { i.directionCount(id) },
            isOn: { i.currentDirection() == id },
            activate: { i.setDirection(id) }
        )
    }
}
