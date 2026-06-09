#!/usr/bin/env python3
"""One-off: write the autonomous-session per-case findings as bench comments (author=claude).
Idempotent-ish: replaces any existing claude 'autorun' comment, keeps carl replies."""
import json, os, datetime
ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
TC = json.load(open(os.path.join(ROOT, "testcases.json")))["cases"]
by_num = {c["number"]: c for c in TC}
ts = datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")

COMMENTS = {
 1: "GT: lauren recognised (~0.54), 0 strangers. Matches engine + prior label. Please confirm and flip to confirmed.",
 2: "GT set to Adams recognised + 1 stranger. BUT the engine MISSES Adams: both men are FRONTAL and both detected/obscured, yet Adams scores only ~0.22. Root cause = enrollment: Adams has 6 LEGACY captures (no structured pose set), unlike Carl/lauren/Cat. So this is an ENROLLMENT-QUALITY miss, not a detection gap -> YuNet cannot help here. Recommend re-enrolling Adams with the pose set. Confirm Adams is one of these two men.",
 3: "GT: 1 stranger (frontal man). Engine correct.",
 4: "GT: 1 stranger (frontal man). Engine correct. Note: the framed ANIMAL painting on the wall is correctly NOT detected (no false positive).",
 5: "GT: lauren recognised (~0.61) + 1 stranger (right-hand woman at the HYROX wall). This is the #50 false-accept case: the stranger is currently CORRECTLY rejected (~0.17), so NO false-accept is reproducing. Confirm the right-hand woman is genuinely not in the roster.",
 6: "GT: Carl + lauren both recognised (~0.57 / ~0.66). Engine correct.",
 7: "GT: Carl recognised (~0.74). Live and still scores match now -> the #98 still-path crop gap is closed for this case. Engine correct.",
 8: "GT: 5 strangers. These are on-screen faces in a photo OF A TV. The #146 floor fix now catches faces down to ~0.05% area (2 clear + 3 tiny). No off-TV false positives. Please eyeball whether the 3 tiny boxes are real faces or screen artefacts -- either way #146 is validated (more small faces recovered, no FP regression).",
 9: "GT: 1 stranger -- a woman in PROFILE at a laptop. The live path missed her (0 faces) but the post-shutter path caught the profile (1 face): a recall win for the thorough path. Is she a roster member (then it's a recall miss) or a true stranger? Possibly the same person as Cases 12/13.",
 10:"GT: 1 face = Cat (person, recognised ~0.69), 0 strangers. The CAT (animal) on her lap is NOT a face. With YuNet ON, YuNet detects the cat (bottom-centre, ~6% area) and obscures it = a non-face FALSE POSITIVE. This is the central YuNet precision cost on this set.",
 11:"GT: 8 on-screen faces in a TV collage (photo of a TV). gem + lauren recognised but only BARELY (~0.40 / ~0.45); rest strangers. Please verify the count and the gem/lauren IDs. gem is enrolled LEGACY (weak) which is why it sits right on the 0.40 threshold -- fragile run-to-run.",
 12:"GT: 1 stranger -- woman in a red hoodie at a cafe, looking down at a laptop. Real face, correctly obscured. Possibly the same person as Cases 9/13 -- confirm identity (if a roster member, this is a recall miss).",
 13:"GT: 2 -- her face (top) + a small background detection at top-right (~0.39% area, possibly a reflection / background person). The foreground BOOT is correctly NOT detected (no foot FP, re: #127). Confirm whether the 2nd box is a real face or a false positive.",
}

for num, text in COMMENTS.items():
    c = by_num[num]
    path = os.path.join(ROOT, "comments", f"{num}.json")
    if os.path.exists(path):
        rec = json.load(open(path))
    else:
        rec = {"test_case": num, "hash": c["hash"], "photo": c["photo"], "items": []}
    # drop any prior autorun comment from claude, keep everything else
    rec["items"] = [it for it in rec.get("items", []) if not it.get("id", "").startswith("autorun-")]
    rec["items"].insert(0, {"id": f"autorun-{num}", "author": "claude", "text": text,
                            "ts": ts, "resolved": False})
    os.makedirs(os.path.dirname(path), exist_ok=True)
    json.dump(rec, open(path, "w"), indent=2, sort_keys=True)
    print(f"case {num}: comment written ({len(text)} chars)")
print("done")
