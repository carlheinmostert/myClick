# Recognition-bench session — autonomous run for Carl's review

Date: 2026-06-09 (autonomous; Carl asleep, machine rebooted mid-session — recovered). Branch: `feat/yunet-detector-integration`.

## Table of contents
1. [TL;DR](#tldr)
2. [STEP 0 — YuNet integration](#step-0)
3. [What changed in the bench tool](#bench-tool)
4. [Method + the nondeterminism caveat](#method)
5. [The 6 questions, answered](#questions)
6. [YuNet recommendation](#yunet-recommendation)
7. [Issues to advance off requires-bench-test](#issues)
8. [What still needs you](#needs-you)

---

## TL;DR <a name="tldr"></a>

- **YuNet is integrated, builds (app + bench), loads, and is behind `Settings > Developer > "YuNet profile-face detector"` (default OFF).** STEP 0 done.
- **On the current fixtures, YuNet ON is strictly worse**: 0 real faces recovered, +1 false positive (it obscures the cat in IMG_2103), and it *degrades* recognition (flips Case 1 lauren recognised→stranger; kills the borderline Case 11 collage recognitions). GT score drops **12/13 → 9/13**. **Recommendation: keep the switch, leave default OFF, do NOT promote.**
- **The fixture set never actually exercises YuNet's purpose** — there is no profile/turned face here that Vision+grid (OFF) misses (the one profile face, Case 9, is already caught by the post-shutter path). To validate or kill YuNet honestly we need profile-heavy test photos.
- **#146 small-face floor fix: validated.** IMG_2008 went 2→5 detected faces (post-shutter), no off-screen false positives.
- **#127 foot/non-face FP: not reproducing.** Across the whole set nothing obscures a foot/animal/painting in the OFF baseline. The only non-face FP anywhere is the cat, and only with YuNet ON.
- **#50 false-accept: not reproducing.** 0 false-accepts across all stranger faces; the Case 5 stranger is rejected at ~0.17.
- **#98 still-path crop: closed for the tested case.** Case 7 live == still == 0.745.
- **#88 smile pose: earns its slot, modestly.** It was the top template for one smiling face (Case 6 lauren, +0.094) and harmless elsewhere; no decision flipped. Keep it.
- **The recall misses track ENROLLMENT QUALITY, not detection.** Adams (0.22, frontal, missed) and gem (borderline 0.40) are both enrolled with 6 *legacy* captures (no pose set); Carl/lauren/Cat have the full structured pose set and recognise at 0.54–0.75. This is the data for #87.

---

## STEP 0 — YuNet integration <a name="step-0"></a>

- Cherry-picked ONLY the two YuNet commits (`60e4268` detector + `c8ed523` fixes/dev-switch) onto current `staging`. The floor-fix commit `0726438` (#146) was deliberately NOT taken — already on staging via #157.
- Conflicts (both in `ViewfinderModel.swift`: a comment + the gated `rebuildPipelines` call) resolved in favour of the gated YuNet form.
- Verified: `RecognitionKit` + bench runner compile; the **iOS app target builds for the simulator** (xcodegen + xcodebuild, all 4 dev-switch files compile); the **YuNet CoreML model loads** at runtime (no bundle/load errors).
- The switch survives: `RecognitionConfig.secondaryDetectorEnabled = false` (prod), `AppSettings.yuNetSecondaryEnabled` + `Settings > Developer` toggle (dev), bench `MYCLICK_YUNET=1`. **YuNet only affects the post-shutter path** — the live viewfinder is byte-identical ON vs OFF.

## What changed in the bench tool <a name="bench-tool"></a>

Per your call (counts-only, auto-seed + confirm in the bench):
- **Counts ground truth** per case: `expected_counts {recognised:[names], stranger_count, confirmed}` in `ground-truth/<n>.json`, seeded from a clean OFF run, editable + savable in the bench (new `POST /counts`).
- **Table-first harness**: overview table (one row per case, OFF vs ON columns, status badges, comment count) with expandable detail rows (the OFF + ON image panes, counts panel, per-face verdicts, and the comments thread). Rebuilt after the reboot ate the first attempt; verified (JS valid, all data fetches resolve over HTTP, status logic runs clean over all 13 cases). Old single-run card view kept as a sidebar fallback. (Pixel-level eyeball still yours to do — open http://localhost:8080/web/.)
- **Case-level comments** stored in `comments/<n>.json` (`POST /comment`, `POST /comment/resolve`); my per-case findings are already written there as "Claude" comments for you to reply/resolve. Intended to keep discussion in the bench, not chat.
- **Tools** (`ios/testbench/tools/`): `score_counts.py` (recall/false-accept/false-positive/missed per case, OFF vs ON), `seed_counts.py`, `aggregate.py` (defeats run-to-run noise), `make_nosmile_roster.py` (#88), `post_comment.py`, `write_agent_comments.py`.

## Method + the nondeterminism caveat <a name="method"></a>

- Match threshold = `Matcher.defaultThreshold` = **0.40** (unchanged).
- The bench is **nondeterministic run-to-run** for *small* faces (CoreML/ANE float + detection-order wobble): a 0.05%-area crowd face can swing ±0.05. **Large faces are deterministic** (Case 7 = 0.745 every run). So every OFF-vs-ON difference reported on a large face is a real effect, not noise. Headline numbers are aggregated over **5 OFF + 5 ON** runs; #88 over 5 with-smile + 3 no-smile.
- Ground truth was established by me inspecting the actual photos (face vs non-face, counts). Where identity is genuinely unknowable from the photo I flagged it as a bench comment — see [needs-you](#needs-you).
- Designated runs: OFF `2026-06-09T02-23-19Z`, ON `2026-06-09T02-24-48Z` (in `runs/pair.json`).

## The 6 questions, answered <a name="questions"></a>

**1. #146 small-face floor (grid 3→5, minFaceRatioInTile 0.06).** PASS. IMG_2008 (Case 8, a photo of a TV showing kids): post-shutter **2 → 5** faces, recovering 3 tiny on-screen faces down to **0.05% area**. No off-screen / non-face FP introduced; the clean portrait cases (1,3,4,6,7) stay correct. (Live/viewfinder still shows 2 — the floor fix is post-shutter only, by design.)

**2. #127 false positives on non-faces.** PASS (not reproducing). Across all 13 cases the OFF baseline produces **0 non-face false positives** — the foreground boot (Case 13), the animal painting (Case 4), the dog ornament (Case 11) are all correctly NOT detected. The only non-face FP anywhere is the **cat in IMG_2103, and only with YuNet ON**.

**3. #50 false-accept (privacy).** PASS (not reproducing). **0 false-accepts** across every stranger-ground-truth face, live and post-shutter. Case 5 (IMG_1844) stranger 5.1 is correctly rejected at ~0.17 (well under 0.40); lauren in the same photo recognised at ~0.61.

**4. #98 still-path crop mismatch.** Closed for the tested case. Case 7 (IMG_2007): **live = 0.745, still = 0.745** — identical, no still-path penalty after re-enrollment. (Caveat: only Carl appears as a large clean face here; a turned-face case would stress it harder.)

**5. #88 smile pose.** Earns its slot, modestly. Removing the smile capture left 4/5 test faces unchanged (a non-smile template already matched best — the matcher uses max-cosine over templates), but for one genuinely smiling face (Case 6 lauren) the smile template was the top match, worth **+0.094** (0.655 → 0.561 without it). No recognition decision flipped on this set. Net positive, small; keep it.

**6. YuNet (#136 / #130).** Measured with a WORKING YuNet (model loads; detects the cat at conf 0.669). Post-shutter GT score: **OFF 12/13 → ON 9/13.**
   - **(a) Recall:** ON recovered **0** real human faces that OFF missed. No profile/turned face here is missed by Vision+grid (Case 9's profile is already caught by OFF post-shutter), so YuNet's intended benefit is **untested on this set**.
   - **(b) Precision:** ON adds **1 false positive** — it detects and obscures the **cat** (IMG_2103, ~6% area). YuNet detection-confidence curve (measured): solid real faces **0.88–0.94**, the cat **0.669**, marginal tiny faces **0.36–0.62**. **No single confidence threshold separates the cat from the tiniest real faces.** A cutoff of **0.75** drops the cat (and the marginal small peaks) while keeping every solid face; the current default 0.60 lets the cat through.
   - **(c) Side effect (important):** ON *degrades* recognition on faces Vision already had — Case 1 lauren **0.541→0.380 (flips to stranger)**, Carl/Cat each drop ~0.07, and the borderline Case 11 collage recognitions are lost. Cause: YuNet's boxes + eye-landmarks win NMS and produce a worse crop/alignment than Vision's. This is a fixable merge bug (prefer Vision's box when both detect the same face; only use YuNet's box for faces Vision MISSED).

## YuNet recommendation <a name="yunet-recommendation"></a>

**Keep the switch; leave it default OFF; do NOT promote.** On the current bench YuNet is strictly negative. But "YuNet doesn't help" is only proven *for these fixtures*, which don't contain the profile/yaw faces it targets. Before deciding to drop or promote:
1. Add **profile-heavy fixtures** (faces turned >45° that Vision+grid genuinely miss). That is the only way to measure the recall it exists for (#130/#136).
2. If ever enabled: set confidence cutoff **≥0.75** (drops the cat), AND fix the **NMS box-replacement** so YuNet can only ADD missed faces, never degrade a face Vision already nails.

## Issues to advance off requires-bench-test <a name="issues"></a>

Bench data posted as a comment on each (status I propose):
- **#146** — validated → ready to close after your device confirm.
- **#127** — not reproducing in this build → likely close (or keep open pending a known foot photo).
- **#50** — not reproducing → likely close (re-enrollment fixed the false-accept).
- **#98** — closed for the tested case → keep open for a turned-face stress case.
- **#87** — strong supporting data (legacy enrollment = the misses) → keep, prioritise.
- **#136** — measured: keep OFF, needs profile fixtures, cutoff 0.75, fix NMS box-replacement → keep open with a clear plan.
- **#88** — smile earns its slot (modest) → keep the pose; can close the experiment.

## What still needs you <a name="needs-you"></a>

Open comments in the bench (reply/resolve there):
- **Case 2 (IMG_1764):** confirm Adams is one of the two (frontal) men — if so, his 0.22 miss is an enrollment problem (he's enrolled legacy); recommend re-enrolling Adams with the pose set.
- **Case 8 / 11 (TV photos):** eyeball whether the tiniest on-screen boxes are real faces vs screen artefacts (doesn't change #146's validation either way).
- **Cases 9 / 12 / 13:** the woman in profile/at the cafe — is she a roster member (then these are recall misses) or a true stranger?
- **gem / Adams** are enrolled *legacy* (no pose set) — re-enroll them to lift recall (this is the lever, not YuNet).
