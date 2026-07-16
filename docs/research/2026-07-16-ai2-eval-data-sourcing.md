# AI2 — sourcing the data to measure the recognition threshold

Planning note, 2026-07-16. Pairs with the [2026-07-15 child face recognition research](2026-07-15-child-face-recognition-model-threshold.md). That doc argued for fixing the operating point on the model we already ship rather than shopping for one that "solves children" — and closed on the real gap: we are calibrating blind and must build our own child evaluation set. This note answers the question that raises. Where does that evaluation data come from, and — the part that matters most for a privacy company — where must it never come from.

## Table of Contents

1. [Purpose](#purpose)
2. [Hard constraint — we do not scrape](#hard-constraint--we-do-not-scrape)
3. [The two halves of the measurement](#the-two-halves-of-the-measurement)
4. [Sourcing options](#sourcing-options)
5. [Recommendation](#recommendation)
6. [Open questions for the privacy lawyer / DPIA](#open-questions-for-the-privacy-lawyer--dpia)
7. [Related](#related)

## Purpose

AI2 replaces myClick's hand-guessed recognition threshold with a measured one. Today the app ships a cosine threshold of 0.40, with dev builds carrying 0.50 — both are educated guesses, not measurements, and a guess is exactly what the 2026-07-15 doc caught failing: a stranger's child clearing 0.40 at 0.456. To set the number honestly we have to measure what it actually does, and that takes two evaluation sets, both weighted heavily toward children.

Children are not a corner case here. They are myClick's whole population, and they are a known weak spot for face models — impostor scores between different children creep upward and cross adult-calibrated thresholds more often than they do for adults. So the evaluation has to be built on children's faces, or it measures the wrong thing.

The trade we are tuning is deliberately lopsided. Showing a stranger's child is the one failure the product exists to prevent; blurring one of your own children is a nuisance you can undo in review. Because the two errors are not equal, we do not optimise for a balanced score like F1, which treats a false accept and a false reject as equally bad. Instead we hold a strict false-accept ceiling — on the order of no worse than 0.1% on children — and accept whatever false-reject rate that costs us. That is the fail-closed asymmetry expressed as a number.

## Hard constraint — we do not scrape

myClick will not scrape the internet for children's photos, and will not build any store of non-consented children's images or face embeddings, even "just for testing." This is not a preference we trade off against convenience. It is a line, and the reasons stack up four deep.

It is unlawful. A child's face used to identify them is special-category personal data under both POPIA and the GDPR. Processing it without a lawful basis is not a technicality — it is the serious end of the statute. The precedent is not hypothetical: Clearview AI, which built its business by scraping faces from the public web, was penalised by regulators across Europe — Italy, France, and Greece each issued penalties around 20 million euro, and the UK's ICO ordered deletion (its monetary penalty was later overturned on jurisdictional grounds and is a narrower story than the headline). And every one of those cases was about scraping adults. Children would be graver on every axis a regulator weighs.

It contradicts our own architecture. myClick's stated posture is that there is no persistent biometric for unconsented faces — when the pipeline meets a face it does not recognise, the embedding is computed in memory, used for the obscure-or-keep decision, and immediately zeroed. That single promise is the POPIA s.11 / GDPR legitimate-interest hook that makes Mode B import defensible at all. A scraped test corpus of children's faces would be the exact thing we tell the world we never build. We cannot hold that promise in public and break it in a test harness.

It is brand-existential. "Privacy camera scraped children's photos" is a headline the product does not survive. There is no version of that story where the nuance saves us, and no measurement worth having at that price.

And the consent bar is higher than it looks. The Swedish DPA's Skellefteå ruling fined a municipality for a school facial-recognition trial and threw out consent as the legal basis, because the power imbalance between a school and its families made the consent invalid — not freely given. If consent can fail that test inside a school that asked for it, an internet scrape that never asked at all is not a close call. See the 2026-07-15 doc's legal section for the same case in its threshold context.

## The two halves of the measurement

A threshold has two ways to be wrong, and each needs its own evaluation set to see it.

The impostor set measures the false-accept rate (FAR). It is many stranger faces, none of them on the roster, run against the roster to see how often the matcher wrongly says "this is one of ours." A false accept is the fail-open — a stranger's child shown when they should have been obscured — and it is the error the whole product exists to prevent. This is the half we must drive down hard.

The genuine set measures the false-reject rate (FRR). It is the same child photographed on different days, at different angles, in different light, run against their own enrolment to see how often the matcher fails to recognise someone it should. A false reject is the recoverable error — an enrolled child obscured, caught and un-obscured in review.

The two halves are independent, and it is worth being blunt about the consequence: running strangers against a roster only measures the false-accept half. It tells us nothing about whether we are over-blurring our own kids. A sourcing plan that produces only impostors gives us a FAR curve and a blind spot where the FRR should be. We need both to choose a threshold with our eyes open.

## Sourcing options

### Synthetic children — recommended to start

AI-generated faces of children who do not exist. These are valid impostors, and the reason is precise: to measure the false-accept rate you only need a face that is not on the roster, and a face that is not on the roster need not belong to a real child. A generated stranger is a real test of whether the matcher wrongly fires. There is no consent question and no legal exposure, because no real child is involved, and the supply is effectively unlimited — we can generate impostors at whatever scale the measurement needs.

The honest caveat: a synthetic distribution may not reproduce the model's real-world failure modes on children exactly. The absolute FAR number from synthetic impostors is a strong indicator, not gospel, and should be validated against a small consented set of real children before we stake a public claim on the precise figure. And synthetic impostors do not supply the genuine half at all — you cannot measure FRR against children who do not exist and were never enrolled.

### Licensed academic child-face datasets

Research-grade child-face datasets exist, assembled for facial-recognition bias work under consent and ethics frameworks. They can supply both halves and come with some provenance already established. The catch is that the licence and provenance need careful vetting per dataset: several are access-restricted, several are non-commercial only, and a permissive-looking release is not the same as clean, commercially-usable, consented provenance. This is a lawyer-and-licence exercise before it is an engineering one — the 2026-07-15 doc's dataset and licensing tables are the starting map.

### Consented data — the gold standard

Real children, photographed with explicit consent: the closed-beta school and the founder's own circle, gathered under the DPIA. This is the definitive source for both FAR and FRR, and it is the on-brand one — it is myClick measuring itself the same way myClick asks its schools to work. The cost is time. It rides the legal-kickoff track, because it needs the consent machinery and the DPIA to exist first, so it is not the thing that unblocks measurement this week. It is the thing that makes the final numbers trustworthy.

## Recommendation

Stand up a synthetic-impostor evaluation harness now. It unblocks the false-accept measurement without touching a single real child's face, and it earns its keep twice over. Beyond helping set the threshold, it becomes the yardstick that proves the mitigation gates actually work — that the AI5 margin gate, the AI6 quality gate, and the AI7 multi-frame-agreement gate genuinely cut false-accepts rather than merely being plausible ideas we shipped on faith. A harness that can show the 0.456 impostor dying under each gate is worth more than the threshold number alone.

In parallel, pursue consented beta-and-circle data through the DPIA for the definitive FAR and FRR figures. Synthetic gets us moving; consented gets us certain. They are sequential tracks, not competing ones.

And handle any real child data under strict DPIA controls whenever it does arrive: minimal in volume, access-controlled, kept on-device wherever the measurement allows, and not retained beyond the measurement it was gathered for. An evaluation corpus of children's faces is the most sensitive thing this project would ever touch. It gets treated that way.

## Open questions for the privacy lawyer / DPIA

- What is the lawful basis for holding any real child evaluation data at all — consent, and if so gathered how, or a narrower research/legitimate-interest footing — and what does that basis demand of us?
- What is the retention and deletion policy for an evaluation corpus? How long may it live, who may touch it, and what proves it was destroyed on schedule?
- Is synthetic-only measurement enough to stand behind a defensible launch claim about false-accept performance, or does a credible claim require consented real-child data behind it?
- What licence and provenance checks must clear before we use any academic child-face dataset, given several are restricted or non-commercial and a permissive code licence is not clean training-data provenance?

## Related

- [Child face recognition: model, threshold, and false-accept research](2026-07-15-child-face-recognition-model-threshold.md) — the companion doc: why we fix the operating point rather than swap the model, the child-degradation evidence, and the dataset and licensing tables referenced above.
- Architecture principle "No persistent biometric for unconsented faces" (see the project's CLAUDE.md and the founding brief) — the promise that this sourcing plan exists to keep, and the reason the no-scrape line is non-negotiable.
