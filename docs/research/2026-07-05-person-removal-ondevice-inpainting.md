# Person removal with on-device background fill — research report

Deep-research run of 2026-07-05 (109 agents, 26 sources fetched, 129 claims extracted, every surviving claim confirmed 3-0 by adversarial verification). Question shaped with Carl before he left the office; constraints locked are recorded below.

## Table of contents

1. [What we asked](#what-we-asked)
2. [TL;DR and recommendation](#tldr-and-recommendation)
3. [Constraints locked with Carl](#constraints-locked-with-carl)
4. [Approach A — Apple-native (dead end today)](#approach-a--apple-native-dead-end-today)
5. [Approach B — bundled neural inpainting via Core ML (recommended)](#approach-b--bundled-neural-inpainting-via-core-ml-recommended)
6. [Approach C — classical inpainting (rejected as primary)](#approach-c--classical-inpainting-rejected-as-primary)
7. [Approach D — capture-time burst reconstruction (follow-up hypothesis)](#approach-d--capture-time-burst-reconstruction-follow-up-hypothesis)
8. [The fail-closed quality gate](#the-fail-closed-quality-gate)
9. [The cross-cutting quality law](#the-cross-cutting-quality-law)
10. [Scorecard](#scorecard)
11. [Staged recommendation](#staged-recommendation)
12. [Protocol and brand implications](#protocol-and-brand-implications)
13. [Open questions and prerequisite engineering](#open-questions-and-prerequisite-engineering)
14. [Licence verification addendum (2026-07-05)](#licence-verification-addendum-2026-07-05)
15. [What was refuted](#what-was-refuted)
16. [Sources](#sources)

## What we asked

When myClick blurs an unconsented person, the photo is protected but visually compromised. The requirement: a secondary, user-actuated step on the Light Table that removes a blurred person entirely and fills the space with plausible background — strictly on-device. We already have the person's body shape from Vision person segmentation (`VNGeneratePersonSegmentationRequest`), which drives today's blur masks; the new piece is the fill.

## TL;DR and recommendation

**Build Approach B**: bundle (or on-demand-download) an open neural inpainting model converted to Core ML — LaMa-class or MI-GAN — behind the per-person preview-then-accept flow on the Light Table, gated by an on-device artifact scorer that defaults to keeping the blur. Apple offers no API for this (Approach A is not buildable today), classical fills cannot handle person-sized holes (Approach C is rejected as a primary tier and skipped entirely), and capture-time burst reconstruction (Approach D) is a promising but unresearched follow-up. A benchmarking spike on real devices, plus two license checks, are the prerequisites before committing to a model.

## Constraints locked with Carl

Agreed 2026-07-05 before the research ran:

- **Any on-device path** — Apple's built-in on-device intelligence acceptable alongside models we bundle; pixels never leave the phone; Private Cloud Compute out of scope.
- **Gate to capable devices** — feature-detect at runtime; on older phones the person simply stays blurred and the remove action is absent. Base app stays iOS 17+ / iPhone 12+.
- **v1 scope: Mode A Light Table only** — single photos, per-person action. No video, no Mode B batches yet.
- **Preview-then-accept per person** — several seconds of latency acceptable; fail-closed to keeping the blur if the fill is poor.

## Approach A — Apple-native (dead end today)

**Verdict: not buildable as of iOS 26/27. Confirmed 3-0 across six verified claims.**

- No public inpainting, object-removal, or Clean Up-style editing API exists for third-party apps. Photos' Clean Up remains an Apple-app-internal feature through the iOS 27 betas.
- The ImagePlayground framework's entire third-party surface generates *new stylized images* from descriptions. Source images act only as "visual inspiration, a starting point, not a constraint" (WWDC26 session 375) — never a pixel-preserving masked edit. There is no base-image-plus-mask parameter anywhere in the framework, and no on-device photorealistic style.
- The only headless generation path, `ImageCreator`, is already dead-ended: introduced iOS 18.4, deprecated at the 27.0 releases ("Use ImagePlaygroundViewController or imagePlaygroundSheet"), and discontinued outright because generation moved to Private Cloud Compute — which our constraints exclude anyway (Apple Developer News, 2026-06-11).
- iOS 27's Image Playground *app* gains object editing as a user-facing feature — still no third-party API.

**Standing watch item:** Apple could expose a Clean Up API at any future WWDC, which would reopen this approach. Re-check each June.

## Approach B — bundled neural inpainting via Core ML (recommended)

**Verdict: directly proven feasible on iPhone. Confirmed 3-0 across six verified claims.**

Two candidate models, both requiring a device-bench spike before commitment:

**LaMa** (Large Mask Inpainting, advimman/lama):
- Proven on-device: the open-source Swift app Inpaint-iOS runs LaMa fully on-device via Core ML on iPhone/iPad (verifier cloned and code-audited it: bundled `LaMaFP16_512/1024` .mlpackage files of ~99 MB each, zero networking code), and a production App Store app is built from it (Magic Photo, ID 6474593002, iOS 17+).
- CoreMLaMa (Apache-2.0) provides the Big-LaMa-to-Core ML conversion script (~200 MB model). Whether *that specific conversion* runs well on iPhone is genuinely uncertain (claims in both directions were refuted); Inpaint-iOS proves LaMa-on-iPhone via its own conversion.
- Latency evidence is anecdotal: ~2 s on iPhone 13 Pro from a blog, not a benchmark. LaMa's Fourier convolutions likely run on GPU rather than the Neural Engine — real A16–A18 measurements are prerequisite work.
- Licensing: LaMa code is Apache-2.0; the big-lama *checkpoint* terms need a direct check. Inpaint-iOS itself is GPL-3.0 — feasibility evidence only, not reusable code for us.

**MI-GAN** (ICCV 2023, Picsart AI Research):
- Purpose-built mobile inpainting: peer-reviewed as achieving low FID while roughly an order of magnitude smaller and faster than 2023-era SOTA (LaMa/CoModGAN class). 256/512 pretrained models, ONNX pipeline, existing Hugging Face/IOPaint integrations.
- Documented weak spot exactly in our regime: the authors recommend filling large areas with "small, incremental brush strokes" — single-shot person-sized fills are a known limitation that would exercise our fail-closed path. The models run natively at 256/512, so a person-sized mask in a 12–48 MP photo forces heavy downscale/upscale (mitigation: inpaint a crop region around the person, composite back — standard practice).
- **License unknown.** The claim that MI-GAN is MIT-licensed was *refuted* in verification (1-2). Both the repo LICENSE and the pretrained-weight terms must be checked directly before committing.

**Stable Diffusion / SDXL inpainting** via apple/ml-stable-diffusion: no claims survived verification either way — likely heavy for a several-second budget, but unmeasured. Not shortlisted.

**Delivery:** at ~100–200 MB, whether we bundle the model or fetch it via Apple-hosted on-demand asset packs is an open design question the research did not settle (relevant: no third-party SDKs, so any download path must be Apple infrastructure).

## Approach C — classical inpainting (rejected as primary)

**Verdict: hard structural quality ceiling for person-sized holes. Confirmed 3-0 across five verified claims.**

- Exemplar/patch methods (PatchMatch family) can only copy pixels already present elsewhere in the image and have "no concept of visual semantics" (Liu et al., ECCV 2018). OpenCV's Telea/Navier-Stokes/FSR only propagate from nearest known pixels — empirically all four fill a patterned hole with blur or a single colour.
- Classical methods score deceptively well on pixel metrics (PatchMatch PSNR 32.97 vs partial-convolution 33.75 on small holes) while humans with unlimited inspection time substantially prefer neural fills. Metric parity must not be read as visual parity.
- Recommendation: skip a classical tier entirely rather than ship a visibly worse fill on older devices — consistent with our no-silent-degradation posture. Older devices keep the blur.

## Approach D — capture-time burst reconstruction (follow-up hypothesis)

**Verdict: promising, unvalidated — no claims survived verification in either direction.**

The idea: myClick owns its AVFoundation pipeline, so at capture time we could stash aligned pre/post-shutter frames; a person who moves between frames reveals the *actual* background behind them, which we recover instead of hallucinating. Historical precedent exists (Scalado Remove 2012, Adobe Monument Mode 2016), and the privacy story is exceptional — "we reveal what was really there; we don't invent pixels."

Unresolved and material: memory/thermal budgets of stashing burst frames, and squaring stashed frames containing unconsented people with the Mode A no-recoverable-cleartext posture (ADR-0005 — they would have to live as encrypted scratch under the review-set journal, crypto-shredded on develop). This is a design study for after v1, not a v1 path.

## The fail-closed quality gate

**Verdict: validated science, unbuilt engineering. Confirmed 3-0.**

- ECCV 2022 "Perceptual Artifacts Localization" (PAL): a trained segmentation network (ResNet-50/PSPNet) localizes inpainting artifacts at human-annotator level (IoU 46.04; matches or surpasses the best human subject on all metrics except precision).
- Its derived no-reference score **PAR** (fraction of the inpainted area flagged objectionable) predicts real human preference at **72.89%** accuracy — versus 38.55% for LPIPS and 41.50% for PSNR. Training data includes LaMa, and it generalizes to unseen methods.
- Precision errors are false-positive-heavy — which errs on the safe side of our keep-the-blur default.
- Caveats: 72.89% is *pairwise ranking* accuracy, not a validated per-image accept/reject threshold (we must calibrate one); training data is 2022 GAN-era; the paper acknowledges failure on very large holes; **no Core ML port exists** — converting PAL and calibrating a threshold is our engineering work. Follow-up PAL4VST corroborates (74.47%).

Design consequence: the gate is a *pre-filter* that auto-keeps the blur on clearly bad fills; Carl's preview-then-accept remains the final arbiter on everything the gate passes.

## The cross-cutting quality law

Confirmed 3-0, and it bounds every neural approach: artifact probability **rises monotonically with hole size** (measured on LaMa via PAR over 2,000 controlled images), and models **struggle more with man-made structures than natural scenes**. A person-sized cutout against fences, buildings, or playground equipment — myClick's typical school and public settings — is the *hardest* case; natural backgrounds fill best. This directly validates the per-person preview-then-accept and fail-closed design rather than an auto-apply.

## Scorecard

| Criterion | A: Apple-native | B1: LaMa | B2: MI-GAN | C: Classical | D: Burst reconstruction |
|---|---|---|---|---|---|
| Buildable today | **No** (no API) | Yes (proven on iPhone) | Yes (mobile-purpose-built) | Yes | Unknown (unresearched) |
| Fill quality, person-sized holes | n/a | Best of the shortlist; degrades with hole size | Weaker single-shot on large holes (authors' own caveat) | Structurally incapable | Potentially perfect (real pixels) when person moved |
| Latency | n/a | ~2 s anecdotal (iPhone 13 Pro); unmeasured on A16–A18 | Designed ~10x faster than LaMa-class; unmeasured here | Fast | Capture-time cost, not review-time |
| Device coverage | n/a | Gated, newer chips; GPU-heavy (Fourier convs) | Broadest of the neural options | Any | Any (pipeline change) |
| App-size impact | none | ~99 MB (fp16 512) to ~200 MB (Big-LaMa) | Smallest (256/512 models) | none | none |
| Licensing / auditability | closed, moot | Code Apache-2.0; checkpoint terms TBC | **Unknown — MIT claim refuted; check first** | Fine | Ours |
| Engineering effort | n/a | Moderate (conversion proven possible) | Moderate + licence risk | Low | High (pipeline + ADR-0005 work) |
| Maintenance risk | Apple's whim | Low; model frozen, no vendor | Low if licence clears | Low | Medium |

## Staged recommendation

**Stage 0 — bench spike (prerequisite, ~days):** convert LaMa (512/1024) and MI-GAN (256/512) to Core ML; measure latency, peak memory, and ANE-vs-GPU placement on A16–A18 devices with person-sized masks on school-representative scenes (fences, buildings, playgrounds — the hard case). In parallel: verify the MI-GAN LICENSE and weights terms, and the big-lama checkpoint terms. The winner must clear both quality-at-hole-size and licence compatibility with the public mirror.

**Stage 1 — the v1 feature:** winning model behind the Light Table per-person remove action. Pipeline: person mask from segmentation, dilated (shadow/reflection handling is an open question below); crop region around the person; Core ML fill; PAR-style artifact gate (convert PAL, calibrate an accept threshold) defaulting to keep-the-blur; before/after preview; Carl-style explicit accept; composite and develop with an updated provenance stamp. Runtime feature-detection gates the affordance to capable devices; on-demand asset pack vs bundling decided by the size answer.

**Stage 2 — follow-up study:** capture-time burst true-background reconstruction (Approach D) as the differentiator — "reveal, don't invent" — with the ADR-0005 encrypted-scratch question answered in the protocol spec *before* any implementation, per house rule.

**Explicitly skipped:** a classical fallback tier (visibly worse fills violate the no-silent-degradation posture; older devices keep the blur), and anything Private Cloud Compute.

## Protocol and brand implications

Per the house rule, these ship with the feature that triggers them, not later:

- **Provenance stamp (ADR-0014):** the stamp records kept/obscured face counts. A removed person is neither kept nor obscured — the stamp schema needs a `removed` count (EXIF UserComment + XMP namespace), and the on-device report must resolve it. Truthfulness matters: "removed and filled" is a stronger edit than "obscured" and the marker must say so.
- **PROTOCOL.md:** no new server data flows (everything on-device), but the capture/develop data-flow section gains the removal step and, if Stage 2 proceeds, the burst-frame scratch posture amends ADR-0005 first.
- **Brand copy / "what we store":** the pitch is brand-positive — removal is *more* privacy-protecting than blur, and the fill is generated on the phone. Copy must stay honest about limits: fills can look wrong; we show you before we keep anything; on older phones people stay blurred.

## Open questions and prerequisite engineering

1. Measured latency/memory/ANE-placement for LaMa and MI-GAN Core ML on A16–A18 at person-sized mask ratios; the hole-to-image ratio where quality collapses on our representative scenes.
2. ~~MI-GAN's actual licence (code and weights) and big-lama checkpoint terms.~~ **Resolved 2026-07-05** — see the licence verification addendum below.
3. Burst reconstruction viability in our AVFoundation pipeline, and its reconciliation with ADR-0005's no-recoverable-cleartext posture.
4. Shadow, reflection, and mask-dilation handling — the classic artifact tells; production practice went unanswered in this run. Also: can PAL convert to a small Core ML model with a validated per-image threshold?
5. Model delivery: Apple-hosted on-demand resources vs bundled (~100–200 MB) — App Store size tolerance and offline-first behaviour.

## Licence verification addendum (2026-07-05)

Primary-source verification run the same day, after the main report (LICENSE files, licence headers, checkpoint hosting, and repo histories all fetched and quoted):

- **Big-LaMa: SHIPPABLE WITH CONDITIONS.** Code is Apache-2.0 (Copyright 2021 Samsung Research); the FFC module's upstream is also Apache-2.0. The checkpoint has no separate licence, but it is distributed via the authors' own Apache-2.0 project — the official README (maintained by a paper author) points at the `smartywu/big-lama` mirror, itself tagged apache-2.0. Conditions: ship the Apache-2.0 attribution in the app's acknowledgements; record conversion provenance (artefact, URL, hash, date); for the cleanest chain convert from the README-endorsed `big-lama.zip` rather than the third-party re-traced `big-lama.pt` that CoreMLaMa pulls; optionally ask the authors for a one-line checkpoint confirmation before v1.0. Residual note: trained on Places2 — dataset terms bind the trainers, not weight recipients.
- **MI-GAN: evaluate yes, ship no (today).** The repo's root LICENSE is genuine MIT (added 2024-01-23 by the first author) — but it only covers Picsart's own files. The vendored `torch_utils/` and `dnnlib/` directories carry verbatim NVIDIA proprietary headers, and their upstream (StyleGAN2-ADA) is under NVIDIA's explicitly *non-commercial* source licence — which Picsart cannot relicense away. The inference file `migan_inference.py` is clean (no tainted imports), so **internal Stage-0 evaluation is fine**. The *weights*, however, carry no licence terms anywhere (Google Drive folder with no terms; ONNX on the first author's personal Hugging Face with no model card), and MI-GAN is distilled from a Co-Mod-GAN teacher trained on the NVIDIA-NC stack. **Stage-1 shipping is blocked** until Picsart grants explicit weight terms and confirms the NVIDIA taint does not encumber the checkpoints — the first author is reachable and responsive (he added the LICENSE within hours of being asked in issue #8). A StoreKit-subscription app is commercial use even if this feature is free.
- **CoreMLaMa** (the conversion script): Apache-2.0; its licence attaches no terms to the produced `.mlpackage` — the converted model simply carries the weights' terms.

Consequence for the recommendation: **LaMa is the default Stage-1 model.** MI-GAN stays in the Stage-0 bench as a performance yardstick and becomes a live candidate only if it clearly wins the bench *and* Picsart answers in writing.

## What was refuted

Research hygiene — claims killed by adversarial verification and *excluded* from the findings above: MI-GAN being MIT-licensed (1-2); two opposing claims about CoreMLaMa's iOS viability (both 1-2 — genuinely uncertain); the steep PConv PSNR-vs-hole-size decay numbers (1-2); a Criminisi-specific large-hole weakness attribution (0-3). Coverage gaps (no surviving claims either way): Approach D evidence, SD-inpainting mobile measurements, production mask-dilation/shadow practice, asset-pack delivery patterns.

## Sources

Primary: Apple ImagePlayground / ImageCreator documentation and Apple Developer News (2026-06-11); WWDC26 session 375; github.com/wudijimao/Inpaint-iOS (code-audited); github.com/mallman/CoreMLaMa; github.com/Picsart-AI-Research/MI-GAN + ICCV 2023 paper; arXiv 2208.03357 (PAL/PAR, ECCV 2022) + PAL4VST (2310.05590); arXiv 1804.07723 (PConv, ECCV 2018); arXiv 1607.07539; OpenCV comparative study (computerresearch.org, 2021); MDPI Remote Sensing 17/7/1305 (2025); USPTO 12536625; arXiv 1912.05591, 2403.15849, 2304.06790; ipol.im 2021/336. Secondary: MacRumors Clean Up how-to; 9to5google (Samsung object eraser); Engadget (Scalado Remove, 2012); Adobe blog (Monument Mode, 2016); zenml.io (Google Magic Editor case study). Full per-claim citations live in the research run transcript.
