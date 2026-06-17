# Detection & recognition — techniques to consider

> A working note, not a spec. Captured 2026-06-17 from a question Carl asked: *"Are there other techniques to consider for our detection and recognition pipeline?"* It is an assessment of where the pipeline is strong, where it might be quietly optimistic, and what is worth adding next — ranked, with the reasoning. Nothing here is committed work; the [implementation plan](implementation-plan.md) and the issue tracker are where anything gets scheduled. The one change that came directly out of this note — the 5x5 / 0.06 tiling tune — has since shipped (see ["How myClick sees faces"](recognition-detection-pipeline.md)).

## Table of contents

1. [The two ways this pipeline can fail](#the-two-ways-this-pipeline-can-fail)
2. [What we already have](#what-we-already-have)
3. [Techniques worth considering](#techniques-worth-considering)
4. [What we should not add](#what-we-should-not-add)
5. [If we only do one thing](#if-we-only-do-one-thing)

---

## The two ways this pipeline can fail

Because myClick obscures whenever it is unsure (fail-closed), the failure modes are not symmetric, and that asymmetry should drive every decision below.

- **A face that never gets detected** is left unblurred. That is an unconsented child appearing in the photo. This is the dangerous failure, and it is a *detection-recall* problem.
- **A stranger mistaken for a member** is also left unblurred — the same kind of leak, but it is a *recognition false-accept* problem.
- **A member's child mistaken for a stranger** just gets over-blurred. Annoying, not dangerous.

So "a better pipeline" almost always means: catch more faces, and never mistake a stranger for someone we know. Over-blurring is the safe direction to err. Keep that in mind for everything that follows.

## What we already have

So the suggestions below read as deltas, not repeats.

Detection is genuinely strong: Apple Vision face rectangles, an overlapping tiled pass for small background faces, rotation passes at plus/minus 30 and plus/minus 90 degrees, a head/body-segmentation fallback that obscures any body whose face we cannot confirm, and box-merging by non-max suppression. Recognition is MobileFaceNet producing a 512-dimension embedding, matched by maximum cosine similarity over roughly six templates per person, against a threshold. We have also *wired but not filled* a second-detector seam and a temporal/burst union, and we keep encrypted enrolment crops specifically so we can re-embed if we swap models later. That last detail matters — it means most of what is below is a model-swap or an add-on, not a rewrite.

## Techniques worth considering

**1. Finish face alignment (already tracked) — highest leverage, lowest risk.**
Today crops are resized to 112x112 with no rotation or eye correction. MobileFaceNet was trained on eye-aligned faces, so feeding it unaligned crops quietly costs accuracy. Landmark alignment is the single change that improves *both* failure modes at once: same-person scores go up (fewer false rejects, less over-blur) and the stranger/member gap widens (fewer false accepts, fewer leaks), which then lets us tighten the threshold safely. This is planned, not new — it just ranks first.

**2. Fill the dual-engine seam with YuNet or SCRFD.**
The seam is built and empty. A second detector run in union with Vision is the cleanest way to catch the faces Vision misses — hard profile or high-yaw, very small, motion-blurred. YuNet (tiny, Apache-2.0, CoreML-convertible) is the sensible lead; SCRFD is the higher-recall, slightly heavier option. Since detection misses are the dangerous failure, union-of-two-detectors directly buys down our worst risk. The only open decision is picking and converting the model.

**3. Quality gating — the cheapest way to protect fail-closed.**
Today a blurry, tiny, or extreme-pose crop still gets embedded and matched, and a bad crop is exactly where a false accept (a stranger scored as a member, leaking) sneaks in. Add a quality check (Vision gives us a face capture-quality signal plus blur and pose) so that low-quality probes route to *obscure* rather than to a risky match. This makes the fail-closed promise honest at the embedding stage, not just the detection stage. Small change, high safety value.

**4. The children question — the one genuinely not covered yet.**
MobileFaceNet, ArcFace, and essentially every off-the-shelf face model are trained overwhelmingly on *adult* faces. Children's faces are less geometrically distinctive, change fast with age, and — critically for us — child-vs-child similarity tends to run higher than the adult stranger-similarity numbers our threshold was calibrated against. Three implications:
  - **Validate false-accept rate on real child-vs-child data**, not adult fixtures. Our stranger-similarity baseline may be optimistic for kids. This is a workbench task more than a code task.
  - **Consider AdaFace as the model-upgrade target.** It is an ArcFace successor designed to stay accurate on *low-quality* faces — which is exactly what candid photos of moving kids are. Our encrypted-sidecar re-embedding path means we can evaluate it offline and swap if it wins.
  - **Cross-age drift:** a child enrolled at four drifts by six. Worth a re-enrolment prompt cadence tied to enrolment date, eventually.

**5. Reconcile any threshold discrepancy.**
The production matcher and the workbench summariser should agree on the match threshold; if they drift, we evaluate against a different bar than we ship. Worth keeping them pinned to one source of truth, and re-checking the operating point after alignment lands, since alignment moves it.

**6. Score aggregation — a subtle one.**
Matching takes the *maximum* cosine over a person's templates. Maximum is the most permissive aggregator, which slightly favours false accepts (the leak direction). A top-2 mean, or requiring a margin between the best and second-best *person*, would be more conservative. Probably a bench tuning experiment rather than a now-change, but worth flagging because it trades directly against the dangerous failure mode.

## What we should not add

- **Liveness / anti-spoofing.** This is an authentication technique. myClick is not authenticating anyone — a printed photo held up to the camera is not a threat to "do not film other people's kids." Skip it; it is pure cost.
- **Body/clothing re-identification to *un*-blur** a back-of-head as a known child. Tempting for Mode B batch consistency, but using a persistent body signature to remove a blur cuts against both fail-closed and the no-persistent-stranger-biometric invariant. If it ever appears, it belongs in a Mode-B-only discussion with privacy review, not the core pipeline.
- **Anything cloud-based.** Already excluded by architecture; just confirming it stays excluded.

## If we only do one thing

Alignment (#1): it is already planned, it improves both failure modes simultaneously, and it makes every downstream threshold and model decision cleaner. Then quality gating (#3) and the children false-accept validation (#4), because those are where our *current* numbers might be quietly optimistic.
