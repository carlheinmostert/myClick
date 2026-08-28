import Foundation

/// WHAT THE "Who is this?" MENU CAN HONESTLY OFFER for one frame (A35) — on BOTH surfaces that draw it.
///
/// This is the SINGLE predicate the whole dialog reads. Every part of that menu — whether the roster name list
/// appears, whether the blur toggle appears, what the toggle is labelled, and what the message says — is derived
/// from ONE value computed ONCE from the frame, so the parts can never disagree about what kind of thing the
/// user tapped. That mattered because they already did: the toggle's wording branched on "does this frame carry
/// a track timeline" while the menu still offered roster names to every frame, which produced a clip menu whose
/// message described an action the menu no longer offered, over a button that could not work.
///
/// IT USED TO SAY "THE STRIP'S MENU", AND SINCE A64 THAT IS NO LONGER TRUE. The LOUPE draws the same menu from
/// the same offer. It reached that menu by a different road and answered a different question on the way — its
/// dialog branched on `editable` ("did the still original decrypt?"), which is a question about whether a CROP
/// can be taken, not about what the menu can DO — so a Live Photo in the loupe still listed roster names and
/// taught through a code path with no media guard, stamping an identity onto a poster the next re-render
/// overwrites. Two surfaces, two predicates, two different answers to one rule. The presenters stay separate
/// (each closes over its own private state); THIS is the seam they share, so they cannot word the rule
/// differently again.
///
/// A LIVE PHOTO IS A CLIP HERE, and that is the whole point of `of` reading `isVideo`. Withdrawing the loupe's
/// roster names on a Live Photo is a deliberate, founder-approved removal of a control that appeared to work
/// and did not.
///
/// THE THREE CASES ARE NOT COSMETIC — they are three different sets of things that actually function:
///   - `.photo`             — identify by name AND blur/unblur, both fully working (`identifyDetectedFace`,
///                            `setDetectedFaceHidden`'s still path).
///   - `.clip`              — blur/unblur only, as a whole-track EDITORIAL reveal (`showAnywayTrack` /
///                            `obscureTrack`). Naming a person in a clip is not built yet, so the roster list is
///                            not offered: a visibly broken control is worse than not offering one.
///   - `.clipWithoutTracks` — a legacy clip captured before the Pass-1 timeline existed. It can support NEITHER
///                            naming nor revealing: the reveal is a whole-TRACK decision and there are no tracks.
///                            So the menu offers no action at all and says why.
///
/// A pure seam on purpose (same reasoning as `ProvenanceOverlayPresentation`): the decision and the copy are
/// testable without inspecting SwiftUI implementation text, and the view cannot re-derive them a second, drifting
/// way. The SESSION guards the same three cases independently against the frame's own fields — this decides what
/// is OFFERED, the session decides what is ALLOWED, and neither trusts the other.
enum StripFaceMenuOffer: Equatable {
    /// A still photo. Everything the menu has ever offered works.
    case photo
    /// A clip carrying a sealed Pass-1 track timeline — the editorial whole-track reveal works, naming does not.
    case clip
    /// A legacy clip with no track timeline — nothing the menu offers can work.
    case clipWithoutTracks

    /// Derive the offer from the frame. THE ONLY derivation there is; every consumer takes the result, never the
    /// frame, so nobody can re-decide this from a different field.
    ///
    /// The kind question is `LightTableFrame.isVideo` — the frame's real media kind — NOT "does it have a
    /// timeline". Those are different questions and conflating them is what produced the split-brain menu. A
    /// Live Photo makes the difference concrete: it is a video that DOES have a decryptable still original
    /// (`setLivePhotoShutterStill` seals one), so a "would the still path throw?" test would call it a photo and
    /// happily teach an identity onto its poster — while the movie, whose timeline is the real source of truth
    /// for who is blurred, ignored the whole thing and overwrote it on the next re-render.
    static func of(_ frame: LightTableFrame) -> StripFaceMenuOffer {
        guard frame.isVideo else { return .photo }
        return frame.videoTracks != nil ? .clip : .clipWithoutTracks
    }

    /// Whether the EXISTING roster members are listed as pickable names.
    ///
    /// PHOTOS ONLY. Identifying a face in a clip is separate, unbuilt work: `identifyDetectedFace` decrypts a
    /// still original a clip does not have, and even where one exists (a Live Photo) the teach would land on the
    /// poster while the movie's timeline — the thing that decides who is blurred in the clip — ignored it. Until
    /// video identity ships the names are not offered at all, because a visibly broken control is worse than not
    /// offering one.
    var offersRosterNames: Bool {
        switch self {
        case .photo: return true
        case .clip, .clipWithoutTracks: return false
        }
    }

    /// The SAME question with the tapped face's G10 sub-floor flag in hand: a face the pipeline refused to
    /// score (its box sat under `Matcher.identificationFloorPx`) cannot be identified from this menu on ANY
    /// surface, so the names are withheld — ruling R4, with the teach service refusing independently
    /// (`CorrectionService.TeachOutcome.tooSmallToLearn`, defence in depth). Delegates to the media rule
    /// above rather than re-deriving it, so the two cannot drift; the blur toggle is untouched by the flag.
    func offersRosterNames(belowSizeFloor: Bool) -> Bool {
        offersRosterNames && !belowSizeFloor
    }

    /// Whether the blur toggle is offered.
    ///
    /// Offered wherever it can actually do something: a photo (re-obscure the still) and a clip WITH tracks (the
    /// editorial whole-track reveal / re-blur). Withheld on a legacy clip, where the reveal has no track to act
    /// on — the same principle as the names above, applied to the one action that would otherwise be left
    /// standing there doing nothing.
    var offersBlurToggle: Bool {
        switch self {
        case .photo, .clip: return true
        case .clipWithoutTracks: return false
        }
    }

    /// Is there ANY action behind this menu — i.e. is opening it worth a tap at all?
    ///
    /// DERIVED, never re-decided. It is exactly "one of the two things above is offered", so a future case can
    /// not answer this one way and the buttons another.
    ///
    /// A64 — THIS IS WHAT A TAP ON A FACE MARKER ASKS, and asking the wrong question is the defect it closes.
    /// The loupe's track-marker router was handed `editable` — "did the still original decrypt, so we could crop
    /// a face and teach the recogniser?". On a plain video that is always false (`seed()` leaves `original` nil
    /// for an embedded video), so every tap on a clip's face fell to select-only... and a DETECTED face draws
    /// identically selected or not, so the tap resolved to a selection that changed no pixels. Carl's report was
    /// literal: "nothing happens when I tap the face". The menu on a clip needs no crop — it needs a TRACK to
    /// reveal — so the predicate is this, about the media, not that one, about the still.
    var offersAnyAction: Bool { offersRosterNames || offersBlurToggle }

    /// The toggle's label. A STILL says "Unblur" / "Blur", and that is the whole truth there: the face is
    /// revealed in the photo, and if it was recognised the reveal carries an identity with it.
    ///
    /// A CLIP delivers something narrower, so it must promise something narrower. A video reveal is EDITORIAL —
    /// `VideoTrackTimeline.applyingEditorialReveal` nulls `personID` / `personName` on purpose, and
    /// `DestinationRender.verdicts` maps `editorialReveal == true` straight back to `.obscure`. The person
    /// becomes visible in this phone's copy and in a develop to Photos, and stays blurred in any Stream publish.
    /// "Unblur" would over-promise that; "Show them in this clip" says exactly what happens.
    ///
    /// A LEGACY clip never draws a label — `offersBlurToggle` is false there — but this stays total rather than
    /// crashing or inventing a third wording for a button that does not exist.
    func toggleLabel(isHidden: Bool) -> String {
        switch self {
        case .photo:
            return isHidden ? "Unblur" : "Blur"
        case .clip, .clipWithoutTracks:
            return isHidden ? "Show them in this clip" : "Blur them again"
        }
    }

    /// The menu's message line. Photos keep the identity-first wording. A clip gets the honest limit instead.
    ///
    /// The clip line describes THE REVEAL, deliberately, rather than the whole menu: a video reveal asserts no
    /// identity at all (`applyingEditorialReveal` nulls `personID` / `personName`), so there is no person for a
    /// Click's distribution consent to be keyed against and the publish path re-obscures them. Saying that
    /// plainly is what stops "Show them in this clip" from reading as a promise it cannot keep.
    ///
    /// The LEGACY clip line is the only thing that menu has to say, because it is the only state where the menu
    /// offers no action whatsoever. It names the reason (the clip predates per-person video tracking) and states
    /// the outcome (everyone in it stays blurred) rather than leaving the user to work out why the menu is empty.
    ///
    /// G10 (`belowSizeFloor`, defaulted false so every flag-less caller and pin reads exactly as before) —
    /// when the tapped face was refused by the identification floor, ruling R4 words the refusal per surface:
    ///   - a CLIP's line is REPLACED by "Too far away to recognise." — the generic clip message explains a
    ///     reveal's consent semantics, and the one thing this menu needs to say first is why there is no one
    ///     to name (the reveal itself still works, and its label still says what it does);
    ///   - a STILL PREPENDS the line, with the tail matched to the narrowed offer (no identify clause — the
    ///     roster names are withheld via `offersRosterNames(belowSizeFloor:)`, and this seam exists so the
    ///     message can never describe an action the menu does not offer).
    /// A sub-floor face was never scored, so it can carry no `currentName`; the legacy-clip line is untouched
    /// (a timeline-less clip has no sealed flag to read — the flag cannot be true there).
    func message(currentName: String?, belowSizeFloor: Bool = false) -> String {
        switch self {
        case .clip:
            if belowSizeFloor { return "Too far away to recognise." }
            return "Showing someone unblurs them in this clip, and in the copy you develop to Photos. "
                 + "They stay blurred in anything you publish — a reveal on video doesn't say who they are, "
                 + "so it can't travel with their consent."
        case .clipWithoutTracks:
            return "This clip was made before myClick could follow people through a video, so there's nothing "
                 + "to change here. Everyone in it stays blurred."
        case .photo:
            if belowSizeFloor {
                return "Too far away to recognise. Unblur to reveal them."
            }
            if let currentName {
                return "Identified as \(currentName). Pick a different name, or blur / unblur."
            }
            return "Identify this person, or unblur to reveal them."
        }
    }
}
