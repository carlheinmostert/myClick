#!/usr/bin/env python3
"""Compare two bench runs (OFF baseline vs YuNet ON) per case, both pipelines.
Usage: bench_compare.py <off_run_ts> <on_run_ts>
YuNet only affects the post-shutter (still) path, so viewfinder OFF==ON by construction;
we still print viewfinder (from OFF) for the recall/false-accept walk-through.
"""
import json, sys, math, os

ROOT = os.path.dirname(os.path.abspath(__file__))
RUNS = os.path.join(ROOT, "runs")

def load_run(ts):
    man = json.load(open(os.path.join(RUNS, ts, "manifest.json")))
    entries = {}
    for e in man["entries"]:
        photo = e["photo"]
        side = os.path.join(RUNS, ts, os.path.basename(e["sidecarPath"])) if e.get("sidecarPath") else os.path.join(RUNS, ts, photo + ".json")
        if not os.path.exists(side):
            # sidecar named <photo>.json
            cand = os.path.join(RUNS, ts, photo + ".json")
            side = cand
        data = json.load(open(side))
        entries[photo] = {"testCase": e.get("testCase"), "data": data}
    return man, entries

def center(b):  # box [x,y,w,h] normalised, bottom-left origin
    return (b[0] + b[2] / 2, b[1] + b[3] / 2)

def area(b):
    return b[2] * b[3]

def match_idx(face, others, tol=0.06):
    """Return index of closest other face by center distance, or None if none within tol."""
    cx, cy = center(face["box"])
    best, bd = None, 1e9
    for i, o in enumerate(others):
        ox, oy = center(o["box"])
        d = math.hypot(cx - ox, cy - oy)
        if d < bd:
            bd, best = d, i
    if best is not None and bd <= tol:
        return best
    return None

def fmt_face(f):
    dec = f["decision"]
    nm = f.get("name") or "-"
    sc = f.get("score")
    bp = f.get("bestPerson") or "-"
    bs = f.get("bestScore")
    ar = area(f["box"])
    scs = f"{sc:.3f}" if isinstance(sc, (int, float)) else str(sc)
    bss = f"{bs:.3f}" if isinstance(bs, (int, float)) else str(bs)
    tag = "RECOG" if dec == "recognised" else "stranger"
    return f"{tag:<8} name={nm:<8} score={scs:<7} best={bp}@{bss}  area={ar*100:.2f}%"

def faces_of(entry, path):
    return entry["data"].get(path, []) or []

def main():
    off_ts, on_ts = sys.argv[1], sys.argv[2]
    _, off = load_run(off_ts)
    _, on = load_run(on_ts)
    photos = sorted(off.keys(), key=lambda p: off[p]["testCase"])
    tot_vf_det = tot_ps_off = tot_ps_on = tot_yunet_added = 0
    for p in photos:
        tc = off[p]["testCase"]
        print(f"\n========== CASE {tc}: {p} ==========")
        vf = faces_of(off[p], "viewfinder")
        tot_vf_det += len(vf)
        print(f"  VIEWFINDER (live)  — {len(vf)} face(s):")
        for i, f in enumerate(vf):
            print(f"    [{i}] {fmt_face(f)}")
        ps_off = faces_of(off[p], "postshutter")
        ps_on = faces_of(on[p], "postshutter")
        tot_ps_off += len(ps_off)
        tot_ps_on += len(ps_on)
        print(f"  POST-SHUTTER OFF   — {len(ps_off)} face(s):")
        for i, f in enumerate(ps_off):
            print(f"    [{i}] {fmt_face(f)}")
        # which ON faces are NOT in OFF (YuNet-added)
        added = []
        for f in ps_on:
            if match_idx(f, ps_off) is None:
                added.append(f)
        tot_yunet_added += len(added)
        flag = "  <-- YuNet ADDED" if added else ""
        print(f"  POST-SHUTTER ON    — {len(ps_on)} face(s):{flag}")
        for i, f in enumerate(ps_on):
            new = match_idx(f, ps_off) is None
            mark = "  *NEW(YuNet)*" if new else ""
            print(f"    [{i}] {fmt_face(f)}{mark}")
    print(f"\n==================== TOTALS ====================")
    print(f"  Viewfinder detections (OFF): {tot_vf_det}")
    print(f"  Post-shutter detections OFF: {tot_ps_off}")
    print(f"  Post-shutter detections ON : {tot_ps_on}")
    print(f"  YuNet-ADDED boxes (ON only): {tot_yunet_added}")

if __name__ == "__main__":
    main()
