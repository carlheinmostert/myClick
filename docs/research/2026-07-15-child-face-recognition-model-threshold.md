# Child face recognition: model, threshold, and false-accept research

Research brief, 2026-07-15. Triggered by a bench finding: a stranger's child false-accepted as an enrolled child (0.456 cosine over the shipped 0.40 threshold) — a fail-open, the one error myClick's whole product exists to prevent. This doc answers "should we switch or fine-tune the face model for children, or fix the operating point on the model we ship?" and records the cited evidence. It informs stack items AF33 (threshold provenance), AF34 (measure the false-accept rate), AF35 (threshold dev-slider + default 0.5), AF36 (show cosine on the face marker), AF37 (margin gating), AF38 (quality gating), and AF39 (multi-frame agreement).

## Table of Contents

1. [Bottom line](#bottom-line)
2. [The problem in one line](#the-problem-in-one-line)
3. [Do child-specific models exist?](#do-child-specific-models-exist)
4. [How badly standard models degrade on children](#how-badly-standard-models-degrade-on-children)
5. [On-device / iOS options](#on-device--ios-options)
6. [Datasets](#datasets)
7. [Licensing verdicts](#licensing-verdicts)
8. [Threshold and mitigation techniques](#threshold-and-mitigation-techniques)
9. [Prioritised shortlist for myClick](#prioritised-shortlist-for-myclick)
10. [Legal and ethical flags](#legal-and-ethical-flags)
11. [Open questions and thin evidence](#open-questions-and-thin-evidence)
12. [Sources](#sources)

## Bottom line

Do not go shopping for a model that "solves children" — a shippable one does not exist. The best small child-capable model (EdgeFace) is non-commercially licensed; the quality-aware winners (MagFace, AdaFace) ship as heavy non-mobile weights; no vendor sells an on-device child-tuned face SDK (and vendors are cloud, which is out of scope). Apple's Vision gives face detection and landmarks only — no identity API — so myClick ships its own embedding model regardless.

The two-step answer:

1. Stay on MobileFaceNet and fix the operating point — a more conservative threshold plus margin gating, quality gating, and multi-frame agreement. This directly kills the observed 0.456 false-accept and is fully aligned with the fail-closed design.
2. If measurement later shows that is not enough, adopt a quality-aware loss (AdaFace, MIT; or MagFace, Apache-2.0) on the same MobileFaceNet backbone, and fine-tune on synthetic children. This is a project gated on legal and data-provenance review, not a config change.

The true gap is measurement: child false-accept rates are the least-studied axis in the literature. myClick is calibrating blind and must build its own child evaluation set.

## The problem in one line

A stranger's child at 0.456 cosine clearing a 0.40 threshold is the textbook, well-documented behaviour of an adult-trained embedding applied to children: impostor (different-child) scores creep upward and cross adult-calibrated thresholds because the embedding space separates children less cleanly than adults. NIST's demographic study (NISTIR 8280, the authoritative reference) found both false-negative and false-positive rates are markedly higher for children, with elevated false positives intensifying in low-quality imaging.

## Do child-specific models exist?

No production-ready, drop-in, commercially-licensed, on-device child face model exists. That is the honest headline.

- Academic work is real but research-grade: YLFW-Dev (a child training/adaptation set released with the YLFW benchmark); HDA-SynChildFaces (a synthetic child dataset, 1,652 subjects / 188,328 images, ages 1-20+, meant to train child recognition); fine-tuned MagFace with synthetic children; DANN domain-adapted MagFace for infants/toddlers. These are papers and weights, not maintained SDKs.
- Commercial: no mainstream face SDK (Paravision, Luxand, Neurotechnology, Cognitec, Idemia, NEC) markets a child-tuned face model. Idemia's child biometrics work is fingerprint + digital ID for missing children, not a child face embedding. The vendors that could help are cloud or on-prem anyway — out of scope for myClick's on-device constraint.

## How badly standard models degrade on children

| Finding | Number | Source |
|---|---|---|
| MagFace at 0.1% false-match threshold, false-non-match rate adults vs young children | 0.04% (adult) to 2.49% (ages 1-4) | Frontiers 2024 |
| Deep models (FaceNet/ArcFace/MagFace/CosFace) on infants/toddlers, TAR at 0.1% FAR | 30.7% (0-6 mo) to 64.7% (2.5-3 yr); 51.1% at 20-24-mo gap | arXiv 2601.01680 |
| Commercial (COTS) rank-1 on longitudinal child datasets | ~44%-78% | Deb/Jain longitudinal |
| Match score decays with age-gap in children, matcher-independent | detectable even at a 6-month gap | arXiv 2204.01760 |

Counter-evidence worth weighing: with a quality-aware matcher (MagFace) and good sample quality, one longitudinal study reports 98.3% / 94.9% TAR at 0.1% FAR at 6- / 36-month gaps, and concludes child recognition may be feasible up to three-year age-gaps. Much of the historical pessimism is attributed to weak matchers and poor sample quality, not a hard ceiling. The practical read: quality and threshold discipline matter as much as the model.

## On-device / iOS options

- Apple gives nothing for identity. Vision provides face detection and landmarks only; there is no public face-embedding API. myClick must ship its own CoreML embedding model regardless.
- MobileFaceNet (current): ~1M params, 4.0 MB, ~189-440M MAdds, 99.55% LFW under ArcFace loss. Genuinely mobile / Neural-Engine friendly; the TFLite-to-CoreML path is well-trodden.
- GhostFaceNets: lightweight (down to ~61M FLOPs), compact SOTA, MIT licensed.
- AdaFace / MagFace: quality-aware losses, backbone-agnostic. The released weights use heavy iResNet-100 backbones (not mobile), but the loss and quality mechanism work on a MobileFaceNet backbone. This is the key insight (see shortlist).
- EdgeFace: best-in-class small model (winner, IJCB-2023 compact track), but licensed CC-BY-NC-SA-4.0 (non-commercial) — license-blocked for myClick.

## Datasets

| Dataset | Content | Access / License | Note |
|---|---|---|---|
| YLFW (Benchmark + Dev) | First standardised child recognition benchmark; race-balanced | CC-BY-4.0, public | Best available for measuring child false-accept rate |
| HDA-SynChildFaces | 1,652 synthetic subjects / 188k images, ages 1-20+ | Research release (synthetic) | Ethically cleanest fine-tune source; no real-child consent needed |
| ITWCC | 304 subjects / 1,705 images, 5 mo-32 yr | Request access | Real children; consent/provenance sensitive |
| CLF | 919 children / 3,682 images, 2-18 yr | Not public | — |
| CHIYA | Chilean adolescents, ID-to-selfie, 9-19 yr | Restricted | Source of the 62.92%-to-96.67% fine-tune result |

## Licensing verdicts

| Model | License | Commercial OK? |
|---|---|---|
| MobileFaceNet_TF (sirius-ai) | Apache-2.0 | Yes (current base) |
| GhostFaceNets | MIT | Yes |
| AdaFace | MIT | Yes |
| MagFace | Apache-2.0 | Yes |
| EdgeFace | CC-BY-NC-SA-4.0 | No (non-commercial) |
| InsightFace pretrained (ArcFace/buffalo_l/antelopev2) | code MIT, weights non-commercial | No (weights need a paid commercial licence) |

Under-appreciated risk: most face weights (including ArcFace-family, and possibly myClick's current MobileFaceNet weights) were trained on scraped or since-withdrawn datasets (MS-Celeb-1M / MS1MV2). A permissive code licence is not clean training-data provenance. For a privacy-brand company this is a reputational and legal exposure worth an explicit ADR decision.

## Threshold and mitigation techniques

All documented, on-device-compatible, and aligned with the fail-closed posture:

1. More conservative / age-aware threshold. Dynamic thresholding by age-gap beats a single fixed threshold on children.
2. Quality gating. Reject low-quality faces before matching; MagFace/AdaFace give a free per-face quality signal (feature norm). Especially effective on children (motion, off-angle, small faces).
3. Margin / second-best gating. Accept only if the best match beats the second-best (and a stranger reference) by a margin; open-set recognition uses double thresholds (distance + confidence) plus a "none-of-the-above" reject.
4. Multi-frame agreement. Require consistent recognition across frames — natural for the video and Live Photo pipeline.
5. Score normalization (z-norm / min-max / fair-score-norm) to equalise operating points.
6. Fine-tuning on children. Biggest gains but biggest project: synthetic-augmented MagFace fine-tuning cut EER 2.49% to 0.98% at 36 months; triplet-loss few-shot fine-tuning lifted the hardest age-span TAR 62.92% to 96.67% at 0.01% FAR.

## Prioritised shortlist for myClick

Tier 1 — do now, no model swap, highest ROI, lowest risk (config + logic on current MobileFaceNet):

1. Raise the threshold and add margin / second-best gating. myClick recognises a small closed roster, not the open world, so it can afford to be strict. The error trade is asymmetric and in our favour: a conservative threshold turns some known kids into "obscured, user reviews and un-obscures" (recoverable) to buy near-elimination of the unacceptable case (a stranger's child revealed). The 0.456 impostor dies at a 0.5+ threshold and/or a must-beat-second-best-by-margin rule.
2. Add quality gating (reject small/blurry/extreme-pose faces before matching, obscure by default).
3. Add multi-frame agreement for video and Live Photos.

Tier 2 — near-term, license-clean, still on-device:

4. Move to a quality-aware embedding while keeping a mobile backbone: train or fine-tune a MobileFaceNet-backbone model with AdaFace (MIT) or MagFace (Apache-2.0) loss. Keeps 4 MB and Neural-Engine latency, and gains a built-in quality score to gate on. On-device and commercially licensable.

Tier 3 — the real prerequisite currently missing:

5. Build a child genuine/impostor evaluation set and measure child false-accept rate. Use YLFW-Benchmark (CC-BY-4.0) plus the already-consented enrolled roster. You cannot tune thresholds you cannot measure.

Tier 4 — optional, R&D-heavy, provenance-sensitive:

6. Fine-tune the embedding on children using synthetic children (HDA-SynChildFaces) plus consented data (avoid scraped real-child sets). Gains are large in the literature, but this is a project with legal and provenance weight.

## Legal and ethical flags

myClick launches in South Africa and targets schools, which raises the stakes.

- Children's biometrics are the most sensitive special category under GDPR and POPIA (the launch market). COPPA's 2025 update explicitly names biometric and facial data; BIPA carries statutory damages ($1k negligent / $5k intentional per violation, per the TikTok-minors litigation).
- Direct hit on the school use-case: a Swedish school was fined for facial-recognition attendance because parental consent was deemed invalid — "forced" due to the power imbalance between school and families. myClick's school Click must design consent to survive exactly this test (genuine, parental, revocable, not coerced). The existing posture — on-device, E2EE, no persistent biometric for unconsented faces, DPIA planned — is the right defence, but the consent mechanics need legal review.

## Open questions and thin evidence

- Child false-accept (impostor) rates at fixed thresholds are under-studied. Most papers quantify genuine-pair degradation; myClick's core risk — a stranger child accepted — is exactly the least-quantified axis. myClick will need its own numbers.
- No standardised on-device child recognition benchmark exists (latency + roster + false-accept-rate together). YLFW is verification-pairs, not the deployment shape.
- Child recognition under ~3 years and across multi-year gaps is an open hard problem; accept a capability ceiling and lean on fail-closed.
- Two quantitative claims could not be fully verified (PDF fetch failures): the "FAR 1.3 / 1.0 / 0.7% at ages 4/5/6" figure (arXiv 2408.07225) and the "87.24% to 71.32%" TAR drop. Treat as directional until confirmed.
- The training-data provenance of the current MobileFaceNet weights is unverified; confirm the corpus before building brand claims on top of them.

## Sources

Full-text-verified unless noted. Credibility on a 5-star scale.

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
