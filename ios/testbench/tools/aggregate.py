#!/usr/bin/env python3
"""Aggregate several bench runs to defeat CoreML run-to-run nondeterminism.
Clusters detected faces across runs by (photo, box-centre proximity) and reports,
per cluster, the POST-SHUTTER mean/min/max match score, the modal best-person, and
decision stability (how many runs called it recognised).

Usage: aggregate.py <label> <ts1> <ts2> ...   (timestamps are run dirs under runs/)
"""
import json, os, sys, math
ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
RUNS = os.path.join(ROOT, "runs")

def load(ts):
    man = json.load(open(os.path.join(RUNS, ts, "manifest.json")))
    out = {}
    for e in man["entries"]:
        d = json.load(open(os.path.join(RUNS, ts, e["sidecarPath"])))
        out[e["photo"]] = (e["testCase"], d.get("postshutter", []))
    return out

def center(b): return (b[0] + b[2] / 2, b[1] + b[3] / 2)

def main():
    label = sys.argv[1]; tss = sys.argv[2:]
    runs = [load(ts) for ts in tss]
    photos = sorted(runs[0].keys(), key=lambda p: runs[0][p][0])
    print(f"\n===== AGGREGATE [{label}] over {len(tss)} runs =====")
    grand = {"recog_face_runs": 0, "detections": 0}
    for p in photos:
        tc = runs[0][p][0]
        # collect all faces across runs with their run index
        clusters = []  # each: {cx,cy, scores:[], decisions:[], names:[], best:[]}
        for r in runs:
            faces = r.get(p, (tc, []))[1]
            for f in faces:
                cx, cy = center(f["box"])
                hit = None
                for c in clusters:
                    if math.hypot(cx - c["cx"], cy - c["cy"]) <= 0.05:
                        hit = c; break
                if hit is None:
                    hit = {"cx": cx, "cy": cy, "scores": [], "decisions": [], "names": [], "best": [], "area": f["box"][2]*f["box"][3]}
                    clusters.append(hit)
                hit["scores"].append(f.get("score", 0.0))
                hit["decisions"].append(f["decision"])
                hit["names"].append(f.get("name"))
                hit["best"].append((f.get("bestPerson"), f.get("bestScore", 0.0)))
        # sort clusters by area desc
        clusters.sort(key=lambda c: -c["area"])
        print(f"\nCASE {tc} {p}: {len(clusters)} face-cluster(s) (present in N/{len(tss)} runs)")
        for c in clusters:
            n = len(c["scores"]); sc = c["scores"]
            recog = sum(1 for d in c["decisions"] if d == "recognised")
            bestp = c["best"][0][0]
            mean = sum(sc)/len(sc) if sc else 0
            nm = next((x for x in c["names"] if x), None)
            grand["detections"] += 1
            if recog: grand["recog_face_runs"] += 1
            print(f"   area={c['area']*100:5.2f}%  present {n}/{len(tss)}  "
                  f"score mean={mean:.3f} [{min(sc):.3f}-{max(sc):.3f}]  "
                  f"recognised {recog}/{n} as {nm or '-'}  (best~{bestp})")
    print(f"\n[{label}] totals: {grand['detections']} face-clusters")

if __name__ == "__main__":
    main()
