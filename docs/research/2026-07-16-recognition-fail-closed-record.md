# Recognition fail-closed — the design record

Design record, 2026-07-16. **This is the single home for the recognition fail-closed work.** The bench finding, the measurement, the mechanism, the candidate gates, the model research, the evaluation-data plan, the legal position, the decisions, and the blocker — all of it lives here, in one document, with one table of contents. It absorbs and replaces the two earlier research notes on this topic (the 2026-07-15 model and threshold brief, and the 2026-07-16 evaluation-data plan); nothing was dropped in the merge, including every citation.

The story in one line: on 2026-07-15 the bench recognised a stranger's child as one of ours, and everything here is the work of understanding why and deciding what to do about it.

Read this as an ACTIVE, UNDECIDED design thread. Almost nothing here is shipped behaviour — [Decisions made](#decisions-made) is the short list of what is actually settled, and every candidate elsewhere carries a status. Every number is provisional: [The confound](#the-confound-an-under-enrolled-roster) explains why, and [The blocker](#the-blocker-roster-sync) explains the bug sitting upstream of all of it. If you want to know what myClick does today, this is the wrong document. If you want to know why we are about to change it, this is the only one.

## Table of Contents

1. [The problem](#the-problem)
2. [What we measured](#what-we-measured)
   - 2.1 [The 2026-07-16 bench probe](#the-2026-07-16-bench-probe)
   - 2.2 [The confound: an under-enrolled roster](#the-confound-an-under-enrolled-roster)
   - 2.3 [The nine-case finding](#the-nine-case-finding)
3. [The mechanism: a pose collision](#the-mechanism-a-pose-collision)
   - 3.1 [The structural sting](#the-structural-sting)
4. [The candidate gates](#the-candidate-gates)
   - 4.1 [Threshold (issue #296)](#threshold-issue-296)
   - 4.2 [Margin / second-best (AI5) — disputed](#margin--second-best-ai5--disputed)
   - 4.3 [Cohesion (issue #282) — the leading candidate](#cohesion-issue-282--the-leading-candidate)
   - 4.4 [Pose-aware cohesion — the leading variant](#pose-aware-cohesion--the-leading-variant)
   - 4.5 [Quality gate (AI6)](#quality-gate-ai6)
   - 4.6 [Multi-frame agreement (AI7)](#multi-frame-agreement-ai7)
   - 4.7 [Mode B coverage — why this matters](#mode-b-coverage--why-this-matters)
5. [Decisions made](#decisions-made)
6. [The blocker: roster sync](#the-blocker-roster-sync)
7. [The model question: swap, fine-tune, or fix the operating point?](#the-model-question-swap-fine-tune-or-fix-the-operating-point)
   - 7.1 [Bottom line](#bottom-line)
   - 7.2 [Do child-specific models exist?](#do-child-specific-models-exist)
   - 7.3 [How badly standard models degrade on children](#how-badly-standard-models-degrade-on-children)
   - 7.4 [On-device / iOS options](#on-device--ios-options)
   - 7.5 [Licensing verdicts](#licensing-verdicts)
   - 7.6 [Threshold and mitigation techniques](#threshold-and-mitigation-techniques)
   - 7.7 [Prioritised shortlist](#prioritised-shortlist)
   - 7.8 [Thin evidence and unverified claims](#thin-evidence-and-unverified-claims)
8. [Measuring it: the evaluation-data plan (AI2)](#measuring-it-the-evaluation-data-plan-ai2)
   - 8.1 [The two halves of the measurement](#the-two-halves-of-the-measurement)
   - 8.2 [Hard constraint — we do not scrape](#hard-constraint--we-do-not-scrape)
   - 8.3 [Sourcing options](#sourcing-options)
   - 8.4 [Datasets](#datasets)
   - 8.5 [Recommendation](#recommendation)
9. [The legal position](#the-legal-position)
   - 9.1 [Children's biometrics are special-category](#childrens-biometrics-are-special-category)
   - 9.2 [The Swedish school precedent](#the-swedish-school-precedent)
   - 9.3 [Training-data provenance is unverified](#training-data-provenance-is-unverified)
   - 9.4 [Open questions for the privacy lawyer and DPIA](#open-questions-for-the-privacy-lawyer-and-dpia)
10. [Open questions and what blocks what](#open-questions-and-what-blocks-what)
    - 10.1 [Where this work lives](#where-this-work-lives)
11. [Sources](#sources)
12. [Decision log](#decision-log)

## The problem

On 2026-07-15, bench testing found IMG_3260 — a photo of a stranger's child — recognised as the enrolled person "mary anne", at a cosine score of 0.4559. The bar at the time was 0.40. She cleared it by a comfortable margin.

That is a false accept, and a false accept is a fail-OPEN. In the product, it means a stranger's child who would not be obscured: her face kept, sharp, in someone else's photo, because the matcher decided she was one of ours. It is the exact error myClick exists to prevent — the whole architecture, the on-device pipeline, the fail-closed rule, the promise we make to schools and parents, all of it points at not doing this.

The two errors this system can make are not equal, and the response has to reflect that. Blurring a child who should have been recognised is a nuisance: it is visible, it is recoverable, and the user can undo it in review. Showing a child who should have been obscured is the failure the product does not survive. It is invisible at the moment it happens, and by the time anyone notices, the photo has left. So we do not tune for a balanced score like F1, which treats a false accept and a false reject as equally bad. We hold a hard false-accept ceiling — on the order of no worse than 0.1% on children — and pay whatever false-reject cost that carries. That is the fail-closed asymmetry expressed as a number.

IMG_3260 is a breach of that ceiling, observed on our own bench. This document is the response to it.

## What we measured

### The 2026-07-16 bench probe

On 2026-07-16 we went back to the bench and probed the finding properly, to understand what had actually happened rather than just that it had. The ranked per-person best cosine for IMG_3260:

| Person | Best cosine |
|---|---|
| mary anne | 0.4559 |
| Lauren | 0.3178 |
| Carl | 0.1515 |
| Mekenzie | 0.0884 |

From those two top scores, the three margin quantities that [the gates](#the-candidate-gates) turn on: an absolute gap of 0.1381, a raw ratio of 0.6971, and a floor-corrected ratio of 0.0000 — that last one clamped, because its numerator came out negative at -0.0022 (the runner-up scores fractionally *below* the stranger floor).

Then her scores against each of mary anne's ten enrolled captures, sorted by score:

| Enrolled capture (pose) | Cosine |
|---|---|
| upRight | 0.4559 |
| right | 0.4261 |
| downRight | 0.2550 |
| downLeft | 0.0914 |
| down | 0.0204 |
| left | -0.0092 |
| straight | -0.0266 |
| smile | -0.0382 |
| upLeft | -0.0462 |
| up | -0.0637 |

Two of the ten clear 0.40. The mean across all ten is 0.1065. The mean of the top three is 0.3790.

Method, and the caveats that go with it. All captures in this run were untiered — the 0.55 and 0.50 tier bars exist in the code but were inert here, so every comparison ran against the same plain bar. The probe crop was clean: Vision reported `eyesAligned: true`, meaning this is a good crop of a well-posed face. That matters more than it sounds. It rules out the comfortable explanation. This is not a cropping artifact, not a mangled alignment, not a bug in the pipeline feeding garbage to the model. It is a genuine collision in the embedding space — the model itself, handed a good picture of a child who is not mary anne, said mary anne. And the run reproduced the shipped decision exactly (0.4559 against the logged 0.456), so we are looking at the real event, not a lookalike of it.

### The confound: an under-enrolled roster

Only mary anne has a complete ten-pose enrolment sweep. Mekenzie, Lauren and Carl are pre-cloud "legacy" captures — enrolled before cloud storage shipped, and thin (see [The blocker](#the-blocker-roster-sync) for why).

This is not a footnote. The matcher takes the **max** over a person's captures, so a person with few captures has few chances to score. An under-enrolled person **cannot spike**. Their scores are structurally, artificially suppressed — not because the probe looks less like them, but because there are fewer lottery tickets in their name. Lauren's 0.3178 is not "Lauren's true best score against this face"; it is the best of however few captures Lauren happens to have.

Which way does that bias? Directly against the margin thesis. A margin gate needs the runner-up to be *low* to declare a clean win — and under-enrolment is exactly what pushes runner-ups down. So this measurement makes the margin look worse than it might really be, and the disconfirmation in [the margin section](#margin--second-best-ai5--disputed) is measured on a roster rigged, accidentally, to produce it.

**Every conclusion in this document is PROVISIONAL until it is re-measured on a conforming roster.** Not hedging: the roster we measured is not the roster we intend to ship, and we know the direction of the error.

### The nine-case finding

The labelled bench set is **nine cases**. Nine.

That is the entire evidentiary basis for the claim sitting in `Matcher.defaultThreshold`'s own documentation that the shipped threshold achieves "precision 1.00". Perfect precision, on nine photos.

Here is the arithmetic that should have been done first. To hold a false-accept ceiling on the order of 0.1%, you need roughly 3,000 impostor comparisons just to *observe a single one* of the events you are trying to bound — and one observation is the beginning of a measurement, not the end. Nine photos cannot resolve a rate finer than roughly 30%. They are three orders of magnitude short of the question being asked.

So "precision 1.00" was never a measurement. It was a coincidence with a number written next to it, and it earned a confidence nobody checked. IMG_3260 is what that costs. This is worth staring at, because the same mistake is available to us again, in a nicer outfit — see the warning about "several" in [the cohesion section](#cohesion-issue-282--the-leading-candidate).

## The mechanism: a pose collision

Look again at the ten-capture table, but read it as a shape rather than a list.

The captures that respond are `upRight` and `right`, with `downRight` trailing. The right-facing family, and only the right-facing family. Meanwhile `straight` — a clean, front-on capture of mary anne's actual face — scores **negative**, at -0.0266. Below zero. Below what an unrelated face scores.

That tells us what the embedding keyed on: **head angle, not identity**. If this were a real identity match, `straight` would be the first thing to light up, not the last. A front-on view is the most informative picture of who someone is. Instead, the model found a stranger whose head is turned the same way as two of mary anne's captures, and scored the angle.

### The structural sting

Now the part that should change how we think about enrolment.

The matcher takes the max over a person's captures. So **every pose added for recall is another lottery ticket for a stranger to spike on.** Each new capture is one more chance for some passing child's head angle to collide with it, and because the rule is max, one collision is all it takes — the other nine captures do not get a vote.

mary anne is the only person on the roster with a full ten-pose sweep. mary anne is the person who false-accepted. That is not a coincidence: better enrolment made her *more* vulnerable, not less. The thing we did right is what exposed her.

This is the hinge the rest of the document turns on. It means enrolment quality and false-accept safety are in tension **under the current max rule** — and that any decision to enrol people more thoroughly (which we have made, see [Decisions made](#decisions-made)) is a decision that makes this worse unless the max rule changes with it.

## The candidate gates

Six candidates, at different levels of confidence. The summary, then the argument for each.

| Gate | The question it actually asks | Mode A | Mode B | Verdict on IMG_3260 | Status |
|---|---|---|---|---|---|
| Threshold (#296) | Is the score high enough at all? | Yes | Yes | Missed her at 0.40; catches her at 0.50 | Dev default 0.50; canonical stays 0.40 until measured |
| Margin / second-best (AI5) | Which of my people is this? | Yes | Yes | RECOGNISES her — all three forms | DISPUTED, provisionally disconfirmed |
| Cohesion (#282) | Do this person's own captures agree? | Yes | Yes | Rejects her — 2/10 clear, top-3 mean 0.3790 | LEADING CANDIDATE; "several" unmeasured |
| Pose-aware cohesion | Does agreement decay the way identity decays? | Yes | Yes | Rejects her — a cliff, not a slope | Leading variant; never measured on a genuine match |
| Quality gate (AI6) | Is this face even worth matching? | Yes | Yes, and needed more | Does not apply — her crop was good | Candidate |
| Multi-frame agreement (AI7) | Do several frames of the probe agree? | Yes | **No — a still has one frame** | Cannot help | Demoted; Mode A and video only |

### Threshold (issue #296)

The blunt backstop: is the score high enough at all? It is the gate we already have, and it is the one that failed.

The detail worth recording is that 0.4559 sits inside the 0.40-0.47 band that the code itself calls a "clean gap" — the region the comments treat as comfortably decided. She is the disproof that it is clean. The band was named by the same guessing process that produced "precision 1.00".

The dev default is now 0.50. The canonical `Matcher.defaultThreshold` stays at 0.40 until [AI2](#measuring-it-the-evaluation-data-plan-ai2) measures it; the divergence is deliberate and dev-only. Works in both modes.

### Margin / second-best (AI5) — disputed

"Which of my people is this?" The idea: recognise only when the best score clearly beats the runner-up, so a face that vaguely resembles several people gets obscured rather than assigned to whichever one scored highest. The open-set recognition literature supports the shape of this — it uses double thresholds (distance plus confidence) with an explicit "none-of-the-above" reject (19, 20).

It fails here. Her runner-up, Lauren at 0.3178, is sitting on the stranger floor — so the margin looks enormous, and **all three forms recognise her.** She has a huge apparent win precisely because nobody else on the roster wanted her.

But hold that verdict loosely: it rests on [the under-enrolment confound](#the-confound-an-under-enrolled-roster). Completing the roster raises runner-up scores across the board, and a higher runner-up is exactly what would **revive** this thesis. The gate is roster-side, so it works in both modes.

The three forms, kept here because the argument is worth preserving even if the gate is not:

- **Absolute gap** — recognise when `best - second >= delta`.
- **Raw ratio** — recognise when `second / best <= r`.
- **Floor-corrected ratio** — recognise when `(second - floor) / (best - floor) <= r_c`.

All three are live and adjustable in the interactive explainer, which is the one companion piece that could not be folded into this document because it is a working simulator rather than prose: **[The recognition margin — what "clearly winning" means](../diagrams/recognition-margin.html)** (Library deep link: `docs/library/index.html#docs-diagrams-recognition-margin-html`). Move the sliders there and the argument below stops being abstract.

**The floor insight.** Cosine similarity has a non-zero floor: around 0.32 in our measurements. An unrelated face scores roughly that much just for being a face — two eyes, a nose, the general arrangement. A raw ratio implicitly treats 0 as "no match at all", which is simply the wrong origin, and it mis-weights everything near the floor as a result.

The proof is one line, and it is worth having written down. For any `0 < f < second < best`, the inequality `(second - f)/(best - f) < second/best` holds **always** — floor-correction always reads as more decisive than the raw ratio, and the two diverge most as scores approach the floor. So the raw ratio is systematically over-strict exactly where children score, which is exactly where we cannot afford to be wrong by accident.

And then the honest other half, because this cuts both ways: floor-correction is correspondingly **most permissive on near-floor strangers**. It hands IMG_3260 a score of 0.0000 — the most decisive possible win, awarded to the exact case we are trying to catch. It is a re-parametrisation, not a free win. It moves the strictness around; it does not create any.

**The framing that survives.** A margin answers *"which of my people is this?"* It cannot answer *"is this any of my people at all?"* IMG_3260 is the second question. Margins measure rivalry, and a stranger has no rival — that is what being a stranger means. This is the durable lesson from AI5 even if the gate itself comes back.

### Cohesion (issue #282) — the leading candidate

"Do this person's own captures agree?" Instead of asking whether one capture scored high, ask whether the person's enrolment as a whole recognises this face.

On IMG_3260: only 2 of 10 captures clear the bar; the mean is 0.1065; the **top-3 mean is 0.3790 — below the 0.40 bar.** Rejected. And note *why* it works: [the pose-collision signature](#the-mechanism-a-pose-collision) — a couple of captures spiking, the rest flat or negative — is precisely the shape cohesion is built to detect. The gate and the failure mode are matched to each other, which is the best sign we have that this is the right idea.

The forms on the table:

- **Count** — at least N captures must agree.
- **Fraction** — at least X% of captures must agree.
- **Aggregate** — the top-3 mean must clear the bar, instead of the max. (This is the one that directly retires the max rule and its lottery-ticket problem.)
- **Pose diversity** — the agreeing captures must span more than one pose family.

**"Several" is an unmeasured placeholder, and it is the trap.** All four forms kill IMG_3260. That is the easy half, and it is seductive. Nobody has measured **how many captures agree for a GENUINE match.** If a real child photographed from one angle also lights up only two or three captures, then a rule of "at least 3 must agree" blurs your own child — and we would have swapped a false-accept problem for a false-reject problem, sight unseen.

Picking N today, on the evidence we have, would repeat exactly how 0.40 earned its false confidence. We would be choosing a number because it killed the one bad case we happen to own. That is [the nine-case finding](#the-nine-case-finding) wearing a different hat.

**A degeneracy in the count form**, worth recording: a person enrolled with only one or two captures could never reach "at least 3 agree", and would therefore never be recognised at all. The full-enrolment mandate ([Decisions made](#decisions-made)) removes this, and makes counts comparable across people — which is a large part of why that mandate and this gate belong together.

### Pose-aware cohesion — the leading variant

Originated by the founder, 2026-07-16. This is the best idea on the table, and it arrived by taking an obvious idea and turning it inside out.

**The setup: we already have the pose data.** Guided enrolment labels every capture with its pose — `upRight`, `straight`, `left`, and the rest — and Vision gives us the probe's yaw and pitch straight from the image. We are not inferring this or building anything new to get it. It is sitting there, unused by the matcher.

**The naive version backfires.** The obvious move is to compare like with like: read the probe's angle, pick the most applicable capture, weight it heavily. That would **not** have caught IMG_3260 — because her spike *was* the like-pose comparison. A right-facing probe against a right-facing capture is where the 0.4559 came from. Naive pose-matching selects precisely the capture that lies, and throws away the other nine. It would have made this worse, and confidently.

**The inversion.** The poses that **do not** match are the informative ones. What exposes her is not any single comparison but the **disagreement across poses** — `straight` at -0.0266, sitting there contradicting the two captures that fired. Naive pose-matching would have deleted the only evidence that she is not mary anne.

**The synthesis.** Use pose not to PICK the capture but to set an EXPECTATION. Given the probe's angle, we know which captures *should* score high and which *should* taper off — and then we check whether reality matches that shape.

A genuine identity **decays gracefully** with pose distance: all positive, a smooth slope, because you still look like yourself from the other side. A pose collision **falls off a cliff and goes negative**, because there was never any identity underneath it — only an angle. Hers is a cliff, and you can see it in a single line: 0.456, 0.426, 0.255, and on down to -0.027.

Slope versus cliff. That is the discriminator, and it is a different question from "how high did it score", which is why it can catch things a threshold cannot.

**What is unmeasured:** we have never seen a genuine match's pose-profile. Not once. We are reasoning about the slope from first principles, and first principles are what got us 0.40. The good news is that this is a cheap probe the moment the roster is real — photograph mary anne, print the identical ten-pose table, and compare. Slope or cliff. One afternoon's work, and it either supports the whole idea or kills it.

### Quality gate (AI6)

Reject faces that are too small, too blurry, too extreme in pose, or motion-smeared, before they ever reach the matcher — and obscure them by default. A face the model cannot see properly is a face the model will guess about, and we do not want its guess. The literature backs this strongly for children specifically, where motion, off-angle and small faces dominate (2, 4), and a quality-aware loss would hand us a per-face quality signal for free ([see the model question](#on-device--ios-options)).

This is needed **more** in Mode B than Mode A, not less: school photos are full of small, distant faces in the background, which is exactly the population this gate governs. It does not apply to IMG_3260 — her crop was good, which is what makes her interesting.

### Multi-frame agreement (AI7)

Require several frames **of the probe** to agree before recognising. It is a real gate and it works — but it needs multiple frames of the same face, and **it does not travel to Mode B stills.** An imported still has exactly one frame. There is no second look to take.

So it is Mode A and video only, and that quietly demotes it. It protects the parent-with-a-phone case and does nothing whatsoever for the school-import case. Worth being clear-eyed about: it is not a general answer, it is a Mode A answer.

### Mode B coverage — why this matters

Mode B is the import path, and Mode B **is** the school workflow, which is the commercial thesis. A safety gate that only worked on photos we took ourselves would be useless exactly where schools need it — and "we're safe, as long as you only ever use the app we built" is not a claim we would want to defend.

The good news is structural. **Cohesion's evidence is roster-side.** It needs only ONE probe face, and Vision reads that face's angle out of the pixels regardless of who took the photo or what camera they used. Nothing about it depends on us having been there. **So cohesion — including the pose-aware variant — travels to Mode B unchanged.** That is a strong point in its favour, and combined with AI7's Mode B blindness, it is most of the reason cohesion leads.

Two Mode B risks to hold onto. These are care-points, not fallbacks — neither is a reason to weaken the gate:

- **EXIF orientation.** A wrong orientation flag garbles the pose estimate: a right-facing face reads as up-facing, and pose-aware cohesion then misfires **silently** — the worst failure mode we have, because a silent misfire in a fail-closed gate is a fail-open nobody sees. Needs an explicit rotated-import test before this ships anywhere near a school.
- **Face size.** Small, distant faces give shaky pose estimates. That is the quality gate's job (AI6), and it is one more reason AI6 and cohesion want to land together.

## Decisions made

All 2026-07-16.

**The dev default match threshold is raised from 0.40 to 0.50** — a fail-closed stopgap, not an answer. The canonical `Matcher.defaultThreshold` **stays at 0.40** until AI2 measures it, because replacing one guess with a better-feeling guess in the shipped constant would just re-run the original mistake at a higher number. The divergence is dev-only and deliberate.

**The Light Table now shows a recognised face's match score and a strength word**, tappable for a plain explanation — and this is a **production** feature, not a dev toggle. The founder's call: users see the score, and we take on the job of teaching them what it means. It is a good expression of the house posture — the honest version of a number is better than a hidden one, even when the number is uncomfortable.

**No scraping.** myClick will not scrape children's images, and will not store non-consented child biometrics — not even for testing. Evaluation data is synthetic-first. We have requested permission for HDA-SynChildFaces from its authors, because it carries a research-only licence and myClick is a commercial project: we asked rather than assumed. That request is outstanding. The full rationale is [the no-scrape section](#hard-constraint--we-do-not-scrape); it is a line, not a trade-off.

**Partial enrolments will not be allowed.** Every person gets the full pose sweep. This makes counts and pose-diversity well-defined for everyone, and removes the count-form degeneracy above.

But it comes with a warning that has to travel with it: **this pairs with cohesion, and it is dangerous alone.** On today's max-over-captures rule, mandating full enrolment would make EVERY person as vulnerable as mary anne — ten lottery tickets each, instead of two or three. The mandate on its own makes false-accepts *more* likely, not less. It is only safe once the max rule is replaced by something that reads the whole set. Ship them together or not at all.

**The roster-sync bug is upstream of everything.** No recognition number is trustworthy until the roster is real. This is a decision about sequencing, and it is the reason the next section exists.

## The blocker: roster sync

Cloud storage of Clicks and My Family is a recent feature. Anyone enrolled BEFORE it shipped exists only in the LOCAL roster store on the device — never migrated up.

There is a sign-in backfill whose entire job is to migrate them. It does not work, and the way it fails is worth recording in full, because it is a small mistake with a long shadow.

The backfill reads a **different roster store from the one the app enrols into.** It was never handed the shared store, so it fell through to a default that builds a fresh store over the bare `roster.json` — not the shared, injected store that enrolment actually writes to, and that recognition and every roster surface actually read. (The two diverge in practice because the debug account switcher re-points the shared store at a per-account file.) The backfill opens its own store, finds it empty, hits its `isEmpty` guard, and **silently migrates nobody.**

Then it compounds: the caller discarded the importer's own summary of what it had done. So a roster that failed to migrate looked exactly like a roster with nothing to migrate. The failure had no surface anywhere — no error, no log, no line in the UI. It reported success by saying nothing, which is precisely what "no silent fallbacks" exists to forbid, and it is why this went unnoticed for so long.

And here is where it loops back to the measurement. **mary anne was enrolled AFTER the cloud shipped.** That is exactly why she is the only person in the cloud, and the only person with a full ten-pose sweep. The bug did not just hide some data; it shaped the roster into the specific lopsided form that produced [the confound](#the-confound-an-under-enrolled-roster). The false-accept we are studying and the sync bug we have to fix are the same story.

Fix in progress on branch `fix/roster-cloud-backfill` (AI8) — the shared store gets injected, and the backfill state is published so a failure has somewhere to show up.

Consequence, stated plainly: the bench roster is not the roster we intend to ship. Until it is, every number in this document is measured on the wrong population.

## The model question: swap, fine-tune, or fix the operating point?

Research brief, originally 2026-07-15, absorbed here. It answers the question the false-accept raises immediately: is our face model simply wrong for children, and should we replace it? Numbered references point at [Sources](#sources).

### Bottom line

Do not go shopping for a model that "solves children" — a shippable one does not exist. The best small child-capable model (EdgeFace) is non-commercially licensed; the quality-aware winners (MagFace, AdaFace) ship as heavy non-mobile weights; no vendor sells an on-device child-tuned face SDK (and vendors are cloud, which is out of scope). Apple's Vision gives face detection and landmarks only — no identity API (22) — so myClick ships its own embedding model regardless.

The two-step answer:

1. Stay on MobileFaceNet and fix the operating point — a more conservative threshold plus margin gating, quality gating, and multi-frame agreement. This is fully aligned with the fail-closed design.
2. If measurement later shows that is not enough, adopt a quality-aware loss (AdaFace, MIT; or MagFace, Apache-2.0) on the same MobileFaceNet backbone, and fine-tune on synthetic children. This is a project gated on legal and data-provenance review, not a config change.

The true gap is measurement: child false-accept rates are the least-studied axis in the literature. myClick is calibrating blind and must build its own child evaluation set — which is what [AI2](#measuring-it-the-evaluation-data-plan-ai2) exists to do.

**The problem in one line.** A stranger's child at 0.456 cosine clearing a 0.40 threshold is the textbook, well-documented behaviour of an adult-trained embedding applied to children: impostor (different-child) scores creep upward and cross adult-calibrated thresholds because the embedding space separates children less cleanly than adults. NIST's demographic study (NISTIR 8280, the authoritative reference) found both false-negative and false-positive rates are markedly higher for children, with elevated false positives intensifying in low-quality imaging (1). What we are seeing is not exotic. It is the documented failure mode, arriving on schedule.

### Do child-specific models exist?

No production-ready, drop-in, commercially-licensed, on-device child face model exists. That is the honest headline.

- Academic work is real but research-grade: YLFW-Dev (a child training/adaptation set released with the YLFW benchmark) (7); HDA-SynChildFaces (a synthetic child dataset, 1,652 subjects / 188,328 images, ages 1-20+, meant to train child recognition) (6); fine-tuned MagFace with synthetic children (3); DANN domain-adapted MagFace for infants/toddlers (2). These are papers and weights, not maintained SDKs.
- Commercial: no mainstream face SDK (Paravision, Luxand, Neurotechnology, Cognitec, Idemia, NEC) markets a child-tuned face model. Idemia's child biometrics work is fingerprint plus digital ID for missing children, not a child face embedding (26). The vendors that could help are cloud or on-prem anyway — out of scope for myClick's on-device constraint.

### How badly standard models degrade on children

| Finding | Number | Source |
|---|---|---|
| MagFace at 0.1% false-match threshold, false-non-match rate adults vs young children | 0.04% (adult) to 2.49% (ages 1-4) | Frontiers 2024 (6) |
| Deep models (FaceNet/ArcFace/MagFace/CosFace) on infants/toddlers, TAR at 0.1% FAR | 30.7% (0-6 mo) to 64.7% (2.5-3 yr); 51.1% at 20-24-mo gap | arXiv 2601.01680 (2) |
| Commercial (COTS) rank-1 on longitudinal child datasets | ~44%-78% | Deb/Jain longitudinal (8) |
| Match score decays with age-gap in children, matcher-independent | detectable even at a 6-month gap | arXiv 2204.01760 (4) |

Counter-evidence worth weighing: with a quality-aware matcher (MagFace) and good sample quality, one longitudinal study reports 98.3% / 94.9% TAR at 0.1% FAR at 6- and 36-month gaps, and concludes child recognition may be feasible up to three-year age-gaps (4). Much of the historical pessimism is attributed to weak matchers and poor sample quality, not a hard ceiling. The practical read: quality and threshold discipline matter as much as the model — which is a direct argument for [the quality gate](#quality-gate-ai6) and against a panicked model swap.

### On-device / iOS options

- **Apple gives nothing for identity.** Vision provides face detection and landmarks only; there is no public face-embedding API (22). myClick must ship its own CoreML embedding model regardless.
- **MobileFaceNet (current):** ~1M params, 4.0 MB, ~189-440M MAdds, 99.55% LFW under ArcFace loss (9). Genuinely mobile and Neural-Engine friendly; the TFLite-to-CoreML path is well-trodden.
- **GhostFaceNets:** lightweight (down to ~61M FLOPs), compact SOTA, MIT licensed (11).
- **AdaFace / MagFace:** quality-aware losses, backbone-agnostic (12, 13). The released weights use heavy iResNet-100 backbones (not mobile), but the loss and quality mechanism work on a MobileFaceNet backbone. This is the key insight — it is what makes Tier 2 in [the shortlist](#prioritised-shortlist) possible at all.
- **EdgeFace:** best-in-class small model (winner, IJCB-2023 compact track), but licensed CC-BY-NC-SA-4.0 (non-commercial) (14) — licence-blocked for myClick.

### Licensing verdicts

| Model | License | Commercial OK? |
|---|---|---|
| MobileFaceNet_TF (sirius-ai) | Apache-2.0 | Yes (current base) (10) |
| GhostFaceNets | MIT | Yes (11) |
| AdaFace | MIT | Yes (12) |
| MagFace | Apache-2.0 | Yes (13) |
| EdgeFace | CC-BY-NC-SA-4.0 | No (non-commercial) (14) |
| InsightFace pretrained (ArcFace/buffalo_l/antelopev2) | code MIT, weights non-commercial | No (weights need a paid commercial licence) (15) |

Under-appreciated risk, carried forward as a live flag: most face weights (including the ArcFace family, and possibly myClick's current MobileFaceNet weights) were trained on scraped or since-withdrawn datasets (MS-Celeb-1M / MS1MV2). A permissive code licence is not clean training-data provenance (16). For a privacy-brand company this is a reputational and legal exposure worth an explicit ADR decision. See [Training-data provenance is unverified](#training-data-provenance-is-unverified).

### Threshold and mitigation techniques

All documented, on-device-compatible, and aligned with the fail-closed posture. This list is the ancestor of [the candidate gates](#the-candidate-gates) — the gates are these techniques after they met IMG_3260.

1. **More conservative / age-aware threshold.** Dynamic thresholding by age-gap beats a single fixed threshold on children (17).
2. **Quality gating.** Reject low-quality faces before matching; MagFace/AdaFace give a free per-face quality signal (feature norm). Especially effective on children (motion, off-angle, small faces) (12, 13).
3. **Margin / second-best gating.** Accept only if the best match beats the second-best (and a stranger reference) by a margin; open-set recognition uses double thresholds (distance plus confidence) plus a "none-of-the-above" reject (19, 20).
4. **Multi-frame agreement.** Require consistent recognition across frames — natural for the video and Live Photo pipeline.
5. **Score normalization** (z-norm / min-max / fair-score-norm) to equalise operating points (18).
6. **Fine-tuning on children.** Biggest gains but biggest project: synthetic-augmented MagFace fine-tuning cut EER 2.49% to 0.98% at 36 months (3); triplet-loss few-shot fine-tuning lifted the hardest age-span TAR 62.92% to 96.67% at 0.01% FAR (21).

### Prioritised shortlist

**Tier 1 — do now, no model swap, highest ROI, lowest risk** (config plus logic on current MobileFaceNet):

1. Raise the threshold and add margin / second-best gating. myClick recognises a small closed roster, not the open world, so it can afford to be strict. The error trade is asymmetric and in our favour: a conservative threshold turns some known kids into "obscured, user reviews and un-obscures" (recoverable) to buy near-elimination of the unacceptable case (a stranger's child revealed).
2. Add quality gating (reject small/blurry/extreme-pose faces before matching, obscure by default).
3. Add multi-frame agreement for video and Live Photos.

> **Superseded in part, 2026-07-16.** As originally written, Tier 1 claimed "the 0.456 impostor dies at a 0.5+ threshold and/or a must-beat-second-best-by-margin rule." The threshold half holds — 0.50 catches her. **The margin half was measured and is provisionally disconfirmed:** all three margin forms RECOGNISE her, because her runner-up sits on the stranger floor. See [Margin / second-best](#margin--second-best-ai5--disputed). This is exactly the kind of plausible-sounding claim that only measurement can settle, and it is preserved here rather than quietly edited out.

**Tier 2 — near-term, licence-clean, still on-device:**

4. Move to a quality-aware embedding while keeping a mobile backbone: train or fine-tune a MobileFaceNet-backbone model with AdaFace (MIT) or MagFace (Apache-2.0) loss. Keeps 4 MB and Neural-Engine latency, and gains a built-in quality score to gate on. On-device and commercially licensable.

**Tier 3 — the real prerequisite currently missing:**

5. Build a child genuine/impostor evaluation set and measure the child false-accept rate. Use YLFW-Benchmark (CC-BY-4.0) plus the already-consented enrolled roster. You cannot tune thresholds you cannot measure. This is [AI2](#measuring-it-the-evaluation-data-plan-ai2).

**Tier 4 — optional, R&D-heavy, provenance-sensitive:**

6. Fine-tune the embedding on children using synthetic children (HDA-SynChildFaces) plus consented data (avoid scraped real-child sets). Gains are large in the literature, but this is a project with legal and provenance weight.

### Thin evidence and unverified claims

Recorded so nobody rediscovers these the hard way, or cites them harder than they deserve:

- **Child false-accept (impostor) rates at fixed thresholds are under-studied.** Most papers quantify genuine-pair degradation; myClick's core risk — a stranger child accepted — is exactly the least-quantified axis in the entire literature. We will need our own numbers. This is the single most important sentence in the research.
- **No standardised on-device child recognition benchmark exists** (latency plus roster plus false-accept-rate together). YLFW is verification-pairs, not the deployment shape.
- **Child recognition under ~3 years and across multi-year gaps is an open hard problem.** Accept a capability ceiling and lean on fail-closed.
- **Two quantitative claims could not be fully verified** (PDF fetch failures): the "FAR 1.3 / 1.0 / 0.7% at ages 4/5/6" figure (5) and the "87.24% to 71.32%" TAR drop. Treat as directional until confirmed.
- **The training-data provenance of the current MobileFaceNet weights is unverified.** Confirm the corpus before building brand claims on top of them.

## Measuring it: the evaluation-data plan (AI2)

Planning note, originally 2026-07-16, absorbed here. The model research above closed on the real gap: we are calibrating blind and must build our own child evaluation set. This section answers the question that raises — where does that evaluation data come from, and, the part that matters most for a privacy company, where must it never come from.

AI2 replaces myClick's hand-guessed recognition threshold with a measured one. Today the app ships a cosine threshold of 0.40, with dev builds carrying 0.50 — both are educated guesses, not measurements, and a guess is exactly what [the bench caught failing](#the-problem).

Children are not a corner case here. They are myClick's whole population, and they are a known weak spot for face models — impostor scores between different children creep upward and cross adult-calibrated thresholds more often than they do for adults. So the evaluation has to be built on children's faces, or it measures the wrong thing.

### The two halves of the measurement

A threshold has two ways to be wrong, and each needs its own evaluation set to see it.

**The impostor set measures the false-accept rate (FAR).** It is many stranger faces, none of them on the roster, run against the roster to see how often the matcher wrongly says "this is one of ours." A false accept is the fail-open — a stranger's child shown when they should have been obscured — and it is the error the whole product exists to prevent. This is the half we must drive down hard. IMG_3260 is a single, accidental sample from this set.

**The genuine set measures the false-reject rate (FRR).** It is the same child photographed on different days, at different angles, in different light, run against their own enrolment to see how often the matcher fails to recognise someone it should. A false reject is the recoverable error — an enrolled child obscured, caught and un-obscured in review.

The two halves are independent, and the consequence deserves bluntness: running strangers against a roster only measures the false-accept half. It tells us nothing about whether we are over-blurring our own kids. A sourcing plan that produces only impostors gives us a FAR curve and a blind spot where the FRR should be. We need both to choose a threshold with our eyes open — and note that [cohesion's unmeasured "several"](#cohesion-issue-282--the-leading-candidate) is precisely a genuine-set question.

### Hard constraint — we do not scrape

myClick will not scrape the internet for children's photos, and will not build any store of non-consented children's images or face embeddings, even "just for testing." This is not a preference we trade off against convenience. It is a line, and the reasons stack up four deep.

**It is unlawful.** A child's face used to identify them is special-category personal data under both POPIA and the GDPR. Processing it without a lawful basis is not a technicality — it is the serious end of the statute. The precedent is not hypothetical: Clearview AI, which built its business by scraping faces from the public web, was penalised by regulators across Europe — Italy, France, and Greece each issued penalties around 20 million euro, and the UK's ICO ordered deletion (its monetary penalty was later overturned on jurisdictional grounds and is a narrower story than the headline). And every one of those cases was about scraping adults. Children would be graver on every axis a regulator weighs.

**It contradicts our own architecture.** myClick's stated posture is that there is no persistent biometric for unconsented faces — when the pipeline meets a face it does not recognise, the embedding is computed in memory, used for the obscure-or-keep decision, and immediately zeroed. That single promise is the POPIA s.11 / GDPR legitimate-interest hook that makes Mode B import defensible at all. A scraped test corpus of children's faces would be the exact thing we tell the world we never build. We cannot hold that promise in public and break it in a test harness.

**It is brand-existential.** "Privacy camera scraped children's photos" is a headline the product does not survive. There is no version of that story where the nuance saves us, and no measurement worth having at that price.

**And the consent bar is higher than it looks.** The Swedish DPA's Skellefteå ruling fined a municipality for a school facial-recognition trial and threw out consent as the legal basis, because the power imbalance between a school and its families made the consent invalid — not freely given. If consent can fail that test inside a school that asked for it, an internet scrape that never asked at all is not a close call. See [The Swedish school precedent](#the-swedish-school-precedent).

### Sourcing options

**Synthetic children — recommended to start.** AI-generated faces of children who do not exist. These are valid impostors, and the reason is precise: to measure the false-accept rate you only need a face that is not on the roster, and a face that is not on the roster need not belong to a real child. A generated stranger is a real test of whether the matcher wrongly fires. There is no consent question and no legal exposure, because no real child is involved, and the supply is effectively unlimited — we can generate impostors at whatever scale the measurement needs.

The honest caveat: a synthetic distribution may not reproduce the model's real-world failure modes on children exactly. The absolute FAR number from synthetic impostors is a strong indicator, not gospel, and should be validated against a small consented set of real children before we stake a public claim on the precise figure. And synthetic impostors do not supply the genuine half at all — you cannot measure FRR against children who do not exist and were never enrolled.

On **HDA-SynChildFaces** specifically (1,652 synthetic subjects / 188k images, ages 1-20+), the obvious candidate: its licence is **research-only and prohibits commercial use**, and it is a **plain download with no request form** — nothing technical stands between us and the data. That is exactly why we stopped. myClick is a commercial project, so we emailed the authors (Mathias Ibsen, `mathias.ibsen@h-da.de`) asking permission rather than assuming, and **the reply is pending.** Downloading it because it was easy to download would have been the same category of error as trusting a threshold because it was easy to type.

**Licensed academic child-face datasets.** Research-grade child-face datasets exist, assembled for facial-recognition bias work under consent and ethics frameworks. They can supply both halves and come with some provenance already established. The catch is that the licence and provenance need careful vetting per dataset: several are access-restricted, several are non-commercial only, and a permissive-looking release is not the same as clean, commercially-usable, consented provenance. This is a lawyer-and-licence exercise before it is an engineering one — [Datasets](#datasets) and [Licensing verdicts](#licensing-verdicts) are the starting map.

**Consented data — the gold standard.** Real children, photographed with explicit consent: the closed-beta school and the founder's own circle, gathered under the DPIA. This is the definitive source for both FAR and FRR, and it is the on-brand one — it is myClick measuring itself the same way myClick asks its schools to work. The cost is time. It rides the legal-kickoff track, because it needs the consent machinery and the DPIA to exist first, so it is not the thing that unblocks measurement this week. It is the thing that makes the final numbers trustworthy.

### Datasets

| Dataset | Content | Access / License | Note |
|---|---|---|---|
| YLFW (Benchmark + Dev) | First standardised child recognition benchmark; race-balanced | CC-BY-4.0, public (7) | Best available for measuring child false-accept rate |
| HDA-SynChildFaces | 1,652 synthetic subjects / 188k images, ages 1-20+ | Research release (synthetic); research-only, no commercial use (6) | Ethically cleanest fine-tune source; no real-child consent needed. Permission requested from the authors; reply pending |
| ITWCC | 304 subjects / 1,705 images, 5 mo-32 yr | Request access (8) | Real children; consent/provenance sensitive |
| CLF | 919 children / 3,682 images, 2-18 yr | Not public (8) | — |
| CHIYA | Chilean adolescents, ID-to-selfie, 9-19 yr | Restricted (21) | Source of the 62.92%-to-96.67% fine-tune result |

### Recommendation

**Stand up a synthetic-impostor evaluation harness now.** It unblocks the false-accept measurement without touching a single real child's face, and it earns its keep twice over. Beyond helping set the threshold, it becomes the yardstick that proves the mitigation gates actually work — that the margin gate (AI5), the quality gate (AI6), the multi-frame gate (AI7), and cohesion (#282) genuinely cut false-accepts rather than merely being plausible ideas we shipped on faith. A harness that can show the 0.456 impostor dying under each gate is worth more than the threshold number alone. And as [the margin result](#margin--second-best-ai5--disputed) already demonstrates, a gate that everyone finds plausible can simply fail to fire.

**In parallel, pursue consented beta-and-circle data through the DPIA** for the definitive FAR and FRR figures. Synthetic gets us moving; consented gets us certain. They are sequential tracks, not competing ones.

**And handle any real child data under strict DPIA controls whenever it does arrive:** minimal in volume, access-controlled, kept on-device wherever the measurement allows, and not retained beyond the measurement it was gathered for. An evaluation corpus of children's faces is the most sensitive thing this project would ever touch. It gets treated that way.

## The legal position

myClick launches in South Africa and targets schools, which raises the stakes on everything above.

### Children's biometrics are special-category

Children's biometrics are the most sensitive special category under the GDPR and POPIA (the launch market) (23). COPPA's 2025 update explicitly names biometric and facial data and requires verifiable parental consent (24). BIPA carries statutory damages — $1,000 negligent and $5,000 intentional per violation, per the TikTok-minors litigation (25). These are not distant concerns for a product whose entire population is children.

### The Swedish school precedent

This one is a direct hit on the school use-case, and it is the most important legal fact in this document. A Swedish school was fined for facial-recognition attendance because parental consent was deemed **invalid** — "forced", due to the power imbalance between school and families. The consent existed. It was collected. It was thrown out anyway (25).

myClick's school Click must design consent to survive exactly this test: genuine, parental, revocable, not coerced. The existing posture — on-device, E2EE, no persistent biometric for unconsented faces, DPIA planned — is the right defence, but the consent mechanics need legal review. And the same ruling is why [the no-scrape line](#hard-constraint--we-do-not-scrape) is not a close call: if asked-for consent can fail this test, never asking cannot pass it.

### Training-data provenance is unverified

Carried forward from [Licensing verdicts](#licensing-verdicts) as a standing flag, because it is the one that can quietly invalidate a brand claim: most face weights — including the ArcFace family, and **possibly myClick's current MobileFaceNet weights** — were trained on scraped or since-withdrawn datasets (MS-Celeb-1M / MS1MV2). A permissive code licence is not clean training-data provenance (16).

We must confirm the corpus behind our current weights **before** building any public claim on top of them, and before any retrain. For a company whose product is privacy, shipping a model trained on scraped faces while telling schools we never scrape is a contradiction we would not want to explain. Worth an explicit ADR decision.

### Open questions for the privacy lawyer and DPIA

- What is the lawful basis for holding any real child evaluation data at all — consent, and if so gathered how, or a narrower research/legitimate-interest footing — and what does that basis demand of us?
- What is the retention and deletion policy for an evaluation corpus? How long may it live, who may touch it, and what proves it was destroyed on schedule?
- Is synthetic-only measurement enough to stand behind a defensible launch claim about false-accept performance, or does a credible claim require consented real-child data behind it?
- What licence and provenance checks must clear before we use any academic child-face dataset, given several are restricted or non-commercial and a permissive code licence is not clean training-data provenance?
- Does the school Click's consent design survive the Skellefteå power-imbalance test?

## Open questions and what blocks what

The dependency chain first, because it explains why this thread is parked rather than progressing:

**Roster sync (AI8) blocks a conforming roster, which blocks EVERY re-measurement in this document.** Nothing downstream is worth doing until it lands. This is the critical path.

**AI2 — the measured false-accept and false-reject rates — is blocked on the HDA permission reply.** AI2 sets the real threshold, and it does something less obvious but more important: it decides **which gate form is principled.** The impostor distribution's floor and spread are precisely what make one form principled and another arbitrary. The ~0.32 floor that the whole floor-correction argument rests on is currently a measurement of four people, one of them properly enrolled. Every margin and cohesion parameter in this document is uncalibrated until AI2 exists, and choosing between the forms before then is taste, not engineering.

The open questions:

- **What does a genuine match's pose-profile look like?** Never measured. The slope-versus-cliff discriminator is the leading idea in this document and it rests entirely on an unobserved assumption. Cheap to answer once the roster is real.
- **Cohesion's "several" — what is N?** Must be measured on strangers AND on genuine matches. We have only ever looked at the stranger half, and the genuine half is where the false-reject cost lives.
- **EXIF orientation in Mode B.** Needs an explicit rotated-import test, because the failure is silent.
- **What is behind our current MobileFaceNet weights?** See [Training-data provenance](#training-data-provenance-is-unverified).

### Where this work lives

The **AI1-AI8 stack** on the integration wave board (`docs/engineering/integration-wave-board.json`, row AI) is the live state of this work; the branch is `feat/recognition-fail-closed`, based on and merging to `integ/light-table-wave-july`. AI3 (the dev threshold) and AI4 (the match score on the Light Table) are merged to the integration wave via PR #811, device test owed. AI1, AI2, AI5, AI6 and AI7 are stacked. AI8 is the roster-sync fix on `fix/roster-cloud-backfill`.

Note for anyone reading older material: this stack was previously labelled **AF33-AF39**, and the mapping is positional — AF33 threshold provenance is AI1, AF34 measure-the-false-accept-rate is AI2, AF35 the dev threshold is AI3, AF36 show-the-cosine is AI4, AF37 margin is AI5, AF38 quality is AI6, AF39 multi-frame is AI7. AI8 (roster sync) was added later and has no AF number.

The one companion artifact that is **not** absorbed into this document, because it is a live simulator rather than prose: [The recognition margin — what "clearly winning" means](../diagrams/recognition-margin.html) — the three margin rules, with sliders, presets and an updating chart. Library deep link: `docs/library/index.html#docs-diagrams-recognition-margin-html`.

## Sources

Full-text-verified unless noted. Credibility on a 5-star scale. Referenced by number throughout [the model question](#the-model-question-swap-fine-tune-or-fix-the-operating-point) and [the legal position](#the-legal-position).

1. NISTIR 8280 FRVT Part 3: Demographic Effects — https://pages.nist.gov/frvt/reports/demographics/nistir_8280.pdf (5) — authoritative; elevated child false-positive and false-negative.
2. Evaluation of Deep FR for Infants and Toddlers (2026) — https://arxiv.org/abs/2601.01680 (4) — TAR 30.7% to 64.7%; DANN +12%.
3. Mitigating Longitudinal Degradation with Synthetic Data — https://arxiv.org/abs/2601.01689 (4) — MagFace fine-tune EER 2.49% to 0.98%.
4. Face Recognition In Children: A Longitudinal Study — https://arxiv.org/abs/2204.01760 (4) — MagFace 98.3/94.9% TAR; feasible up to 3 yr.
5. Longitudinal Eval of Child FR and Underlying Age — https://arxiv.org/abs/2408.07225 (4) — FAR 1.3/1/0.7% claim (PDF unfetchable; flag).
6. Child FR at Scale: Synthetic Data + Benchmark — https://www.frontiersin.org/journals/signal-processing/articles/10.3389/frsip.2024.1308505/full (4) — FNMR 0.04% to 2.49%; HDA-SynChildFaces.
7. YLFW: Dataset for Children Faces Recognition — https://arxiv.org/abs/2301.05776 (4) — CC-BY-4.0 benchmark + dev.
8. Deb/Best-Rowden/Jain Longitudinal Child FR (ICB'18) — https://arxiv.org/pdf/1711.03990 (4) — COTS rank-1 44-78%; CLF and ITWCC sizes.
9. MobileFaceNets (original paper) — https://arxiv.org/pdf/1804.07573 (4) — 1M params, 4 MB, 99.55% LFW.
10. MobileFaceNet_TF license — https://github.com/sirius-ai/MobileFaceNet_TF/blob/master/LICENSE (5) — Apache-2.0.
11. GhostFaceNets — https://github.com/HamadYA/GhostFaceNets (4) — MIT; ~61M FLOPs floor.
12. AdaFace — https://github.com/mk-minchul/AdaFace (4) — MIT; quality-adaptive via feature norm.
13. MagFace license — https://github.com/IrvingMeng/MagFace/blob/main/LICENSE (5) — Apache-2.0; quality-aware.
14. EdgeFace model cards — https://huggingface.co/Idiap/EdgeFace-XXS (4) — CC-BY-NC-SA-4.0 (non-commercial).
15. InsightFace licensing — https://www.insightface.ai/solutions/face-recognition-licensing (4) — pretrained weights non-commercial.
16. Identity Overlap in FR Train/Test Data — https://arxiv.org/pdf/2405.09403 (3) — training-data provenance caution.
17. Impact of Age and Threshold Variation (children) — https://www.researchgate.net/publication/326433905 (3) — dynamic thresholding beats fixed.
18. Score Normalization for Demographic Fairness — https://arxiv.org/html/2407.14087v2 (4) — z-norm / min-max / fair-score-norm.
19. Toward Open-Set Face Recognition — https://openaccess.thecvf.com/content_cvpr_2017_workshops/w6/papers/Gunther_Toward_Open-Set_Face_CVPR_2017_paper.pdf (4) — double-threshold reject.
20. Open-Set FR with Maximal Entropy and Objectosphere — https://arxiv.org/pdf/2311.00400 (4) — margin/entropy rejection.
21. ID-to-Selfie Face Matching Across Adolescence (CHIYA) — https://www.osti.gov/servlets/purl/1797691 (4) — fine-tune 62.92% to 96.67% at 0.01% FAR.
22. Apple Vision framework — https://developer.apple.com/documentation/vision (5) — detection/landmarks only; no embedding.
23. Biometric laws worldwide (incl. POPIA) — https://www.michalsons.com/blog/biometrics-laws-around-the-world/42094 (3) — GDPR/POPIA special-category.
24. COPPA 2025 biometrics update — https://www.biometricupdate.com/202501/coppa-changes-specify-childrens-biometrics-and-government-ids-for-protection (4) — verifiable parental consent.
25. Child Privacy Class Actions (BIPA/TikTok) — https://www.mintz.com/sites/default/files/media/documents/2020-06-15/ChildPrivacyClassActionsECO-54017.pdf (3) — BIPA damages; Swedish school consent-void case.
26. Idemia child biometrics (fingerprint/ID) — https://www.idemia.com (3) — shows the commercial gap: no child face SDK.

## Decision log

Seeded 2026-07-16. Append to this table as the thread moves; do not rewrite history in it. A superseded row stays, with its status changed.

| Date | Decision | Why | Status |
|---|---|---|---|
| 2026-07-15 | Treat the IMG_3260 false-accept as privacy-critical, not a tuning nit | A stranger's child cleared the shipped bar at 0.4559. Fail-open is the one error the product exists to prevent | Standing |
| 2026-07-15 | Do not swap the face model; fix the operating point instead | No shippable child-tuned model exists — EdgeFace is non-commercial, MagFace/AdaFace weights are non-mobile, no vendor sells one, Apple gives no identity API | Standing |
| 2026-07-16 | Raise the DEV default threshold 0.40 -> 0.50 | Fail-closed stopgap while the real number is measured | Standing (dev only) |
| 2026-07-16 | Keep canonical `Matcher.defaultThreshold` at 0.40 until AI2 measures it | Replacing a guess with a better-feeling guess repeats the original mistake | Standing |
| 2026-07-16 | Show the match score + strength word on the Light Table, tappable to explain — in PRODUCTION | Founder decision: users see the score, and we teach them what it means | Shipped to the integration wave (AI4) |
| 2026-07-16 | No scraping; synthetic-first evaluation data | Unlawful, contradicts our own architecture, brand-existential, and the consent bar is higher than it looks | Standing |
| 2026-07-16 | Ask HDA's authors for permission rather than downloading | Research-only licence prohibits commercial use; it is a plain download with no request form, so nothing but us stopped us | Standing; reply pending |
| 2026-07-16 | Disallow partial enrolments — every person gets the full pose sweep | Makes counts and pose-diversity well-defined and comparable across people | Standing, but gated: must ship WITH cohesion, or it makes false-accepts more likely |
| 2026-07-16 | Margin / second-best (AI5) provisionally disconfirmed | Her runner-up sits on the stranger floor, so all three forms recognise her. A margin asks "which of my people", not "any of my people" | PROVISIONAL — the under-enrolment confound could revive it |
| 2026-07-16 | Cohesion (#282) is the leading candidate | The pose-collision signature is exactly what it detects; top-3 mean 0.3790 rejects her; it travels to Mode B unchanged | Leading; "several" unmeasured |
| 2026-07-16 | Pose-aware cohesion (founder) is the leading variant | Use pose to set an expectation, not to pick a capture. Genuine identity slopes; a collision cliffs | Leading variant; genuine pose-profile never measured |
| 2026-07-16 | Multi-frame agreement (AI7) demoted | Needs several frames of the probe; a Mode B still has one. Useless for the school-import case | Standing — Mode A and video only |
| 2026-07-16 | Roster sync (AI8) is upstream of everything | No recognition number is trustworthy until the roster is real | In progress on `fix/roster-cloud-backfill` |
| 2026-07-16 | Absorb the 2026-07-15 model/threshold brief and the 2026-07-16 eval-data plan into this one document; retire both | The founder needs one navigable place per topic, not a spine linking to siblings. The margin explainer stays separate because it is a live simulator | Standing |
