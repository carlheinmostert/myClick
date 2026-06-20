#!/usr/bin/env python3
"""Summarise the latest test-bench run (post-shutter pipeline) as a per-photo table.

Usage: summarize-run.py [<testbench-dir>]   (default: current dir)
Picks the newest run from runs/index.json (last entry), else newest mtime.
"""
import json
import os
import sys
import glob

THRESHOLD = 0.40  # Matcher.defaultThreshold

tb = sys.argv[1] if len(sys.argv) > 1 else "."
runs_dir = os.path.join(tb, "runs")

run = None
idx = os.path.join(runs_dir, "index.json")
if os.path.exists(idx):
    listed = json.load(open(idx)).get("runs", [])
    if listed:
        run = os.path.join(runs_dir, listed[-1])
if not run or not os.path.isdir(run):
    dirs = [d for d in glob.glob(os.path.join(runs_dir, "*")) if os.path.isdir(d)]
    run = max(dirs, key=os.path.getmtime) if dirs else None
if not run or not os.path.isdir(run):
    print("No runs found in", runs_dir)
    sys.exit(0)

print("Run:", os.path.basename(run))
manifest = os.path.join(run, "manifest.json")
if os.path.exists(manifest):
    roster = json.load(open(manifest)).get("rosterNames", [])
    if roster:
        print("Roster:", ", ".join(roster))

rows = []
total_faces = total_rec = 0
total_aligned = total_fallback = total_unknown = 0
for f in sorted(glob.glob(os.path.join(run, "*.json"))):
    if os.path.basename(f) == "manifest.json":
        continue
    d = json.load(open(f))
    if not isinstance(d, dict):
        continue
    ps = d.get("postshutter")
    if not isinstance(ps, list) or (ps and not isinstance(ps[0], dict)):
        continue  # skip sweep.json / non-face sidecars
    rec = 0
    parts = []
    photo_fb = 0
    for x in ps:
        name = x.get("name") or x.get("bestPerson")
        score = x.get("score") or x.get("bestScore") or 0.0
        align = x.get("eyesAligned")
        if align is True:
            total_aligned += 1
        elif align is False:
            total_fallback += 1
            photo_fb += 1
        else:
            total_unknown += 1
        tag = " [FALLBACK]" if align is False else ""
        if x.get("decision") == "recognised":
            rec += 1
            parts.append(f"{name} {score:.2f}{tag}")
        else:
            parts.append(f"stranger(best {x.get('bestPerson')} {score:.2f}){tag}")
    rows.append((d.get("photo", os.path.basename(f)), len(ps), rec, parts, photo_fb))
    total_faces += len(ps)
    total_rec += rec

if not rows:
    print("(no face sidecars in this run)")
    sys.exit(0)

w = max([len(r[0]) for r in rows] + [16])
print(f"{'photo':<{w}} faces rec  detail")
print("-" * (w + 30))
for photo, n, rec, parts, fb in rows:
    print(f"{photo:<{w}} {n:>5} {rec:>3}  " + "; ".join(parts)[:80])
print("-" * (w + 30))
print(f"{'TOTAL':<{w}} {total_faces:>5} {total_rec:>3}  "
      f"(threshold {THRESHOLD:.2f}; {total_faces - total_rec} strangers)")

scored = total_aligned + total_fallback
print()
print("Alignment quality (Refs #44/#98):")
if scored:
    pct = round(total_aligned / scored * 100)
    extra = f", {total_unknown} embed-failed/unknown" if total_unknown else ""
    print(f"  {total_aligned}/{scored} faces eye-aligned ({pct}%); "
          f"{total_fallback} fell back to the square-margin crop{extra}")
    if total_fallback:
        fbrows = [(p, fb) for (p, n, rec, parts, fb) in rows if fb]
        print("  fell back: " + ", ".join(f"{p} x{fb}" for p, fb in fbrows))
        print("  (the unaligned fallback crop is the score-cratering path — a should-match face")
        print("   here is a recall risk even when it still clears threshold.)")
else:
    print("  (no alignment data in this run — older sidecars, or no faces scored)")
