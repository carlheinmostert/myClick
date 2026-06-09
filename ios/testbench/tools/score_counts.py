#!/usr/bin/env python3
"""Score a run's detections against counts-based ground truth.

For every test case that has an "expected_counts" in ground-truth/<n>.json, this
compares the expected recognised-set + stranger count against what a run actually
detected (for BOTH the viewfinder and post-shutter pipelines), and reports the
errors:

  exp_recog        = set(expected_counts.recognised)
  exp_total        = len(exp_recog) + stranger_count
  det_recog        = set of recognised names detected (this pipeline)
  det_total        = det recognised count + det stranger count
  missed_recognised = exp_recog - det_recog   (expected people not recognised)
  false_accept      = det_recog - exp_recog   (recognised someone not expected)
  false_positive    = max(0, det_total - exp_total)   (extra detected boxes)
  missed_faces      = max(0, exp_total - det_total)    (boxes we never saw)

  PASS iff missed_recognised empty AND false_accept empty AND det_total == exp_total

Usage:
    score_counts.py <run_ts>               # score one run
    score_counts.py <run_ts_A> <run_ts_B>  # compare two runs (A vs B), e.g. OFF vs ON

Paths resolve relative to the testbench root (parent of tools/). Stdlib only.
"""

import json
import os
import sys


def testbench_root():
    return os.path.dirname(os.path.dirname(os.path.abspath(__file__)))


def load_json(path):
    try:
        with open(path, "r", encoding="utf-8") as fh:
            return json.load(fh)
    except OSError:
        return None


def detected(faces):
    """(recognised name set, stranger count, total detected boxes) from a face list.

    `recog` is a SET of distinct recognised people (for the identity comparison),
    but `total` counts recognised BOXES, not unique names — so a photo that
    recognises the same person in two boxes is not silently undercounted (which
    would mask a duplicate false-positive)."""
    recog = {
        f["name"]
        for f in faces
        if f.get("decision") == "recognised" and f.get("name")
    }
    recognised_boxes = sum(1 for f in faces if f.get("decision") == "recognised")
    strangers = sum(1 for f in faces if f.get("decision") == "stranger")
    return recog, strangers, recognised_boxes + strangers


def score_case(expected, faces):
    """Compare one expected_counts against one pipeline's faces."""
    exp_recog = set(expected.get("recognised", []))
    exp_total = len(exp_recog) + int(expected.get("stranger_count", 0))

    det_recog, det_strangers, det_total = detected(faces)

    missed_recognised = sorted(exp_recog - det_recog)
    false_accept = sorted(det_recog - exp_recog)
    false_positive = max(0, det_total - exp_total)
    missed_faces = max(0, exp_total - det_total)

    passed = (
        not missed_recognised
        and not false_accept
        and det_total == exp_total
    )
    return {
        "exp_recog": sorted(exp_recog),
        "exp_total": exp_total,
        "det_recog": sorted(det_recog),
        "det_strangers": det_strangers,
        "det_total": det_total,
        "missed_recognised": missed_recognised,
        "false_accept": false_accept,
        "false_positive": false_positive,
        "missed_faces": missed_faces,
        "pass": passed,
    }


def load_run(root, run_ts):
    """Return {test_case: {photo, viewfinder:[face], postshutter:[face]}}."""
    run_dir = os.path.join(root, "runs", run_ts)
    manifest = load_json(os.path.join(run_dir, "manifest.json"))
    if manifest is None:
        print(f"error: no manifest for run {run_ts}", file=sys.stderr)
        return None
    out = {}
    for entry in manifest.get("entries", []):
        tc = entry.get("testCase")
        sc = entry.get("sidecarPath")
        if tc is None or not sc:
            continue
        sidecar = load_json(os.path.join(run_dir, sc))
        if sidecar is None:
            continue
        out[tc] = {
            "photo": sidecar.get("photo", entry.get("photo", "")),
            "viewfinder": sidecar.get("viewfinder", []),
            "postshutter": sidecar.get("postshutter", []),
        }
    return out


def load_expected(root):
    """Return {test_case: expected_counts} for cases that have one."""
    gt_dir = os.path.join(root, "ground-truth")
    out = {}
    if not os.path.isdir(gt_dir):
        return out
    for name in os.listdir(gt_dir):
        if not name.endswith(".json"):
            continue
        record = load_json(os.path.join(gt_dir, name))
        if record is None:
            continue
        ec = record.get("expected_counts")
        if ec is None:
            continue
        tc = record.get("test_case")
        if tc is None:
            try:
                tc = int(os.path.splitext(name)[0])
            except ValueError:
                continue
        out[tc] = ec
    return out


def fmt_set(s):
    return ",".join(s) if s else "—"


def fmt_issues(r):
    parts = []
    if r["missed_recognised"]:
        parts.append(f"missed_recog={fmt_set(r['missed_recognised'])}")
    if r["false_accept"]:
        parts.append(f"false_accept={fmt_set(r['false_accept'])}")
    if r["false_positive"]:
        parts.append(f"false_pos={r['false_positive']}")
    if r["missed_faces"]:
        parts.append(f"missed_faces={r['missed_faces']}")
    return "; ".join(parts) if parts else "-"


def totals(results):
    """Aggregate over a list of per-(case,path) score dicts."""
    return {
        "false_accept": sum(len(r["false_accept"]) for r in results),
        "false_positive": sum(r["false_positive"] for r in results),
        "missed_recognised": sum(len(r["missed_recognised"]) for r in results),
        "missed_faces": sum(r["missed_faces"] for r in results),
        "pass": sum(1 for r in results if r["pass"]),
        "count": len(results),
    }


def score_run(root, run_ts, expected):
    """Print a per-case table for one run; return {(tc,path): result}."""
    run = load_run(root, run_ts)
    if run is None:
        return None

    print(f"\n=== Run {run_ts} ===")
    header = f"{'case':>4}  {'path':<12}  {'expected':<22}  {'detected':<22}  issues"
    print(header)
    print("-" * len(header))

    results = {}
    post_results = []
    for tc in sorted(expected):
        ec = expected[tc]
        data = run.get(tc)
        photo = data["photo"] if data else "(not in run)"
        for path in ("viewfinder", "postshutter"):
            faces = data[path] if data else []
            r = score_case(ec, faces)
            results[(tc, path)] = r
            if path == "postshutter":
                post_results.append(r)
            exp_str = f"{fmt_set(r['exp_recog'])} +{ec.get('stranger_count', 0)}s ={r['exp_total']}"
            det_str = f"{fmt_set(r['det_recog'])} +{r['det_strangers']}s ={r['det_total']}"
            mark = "PASS" if r["pass"] else "FAIL"
            print(f"{tc:>4}  {path:<12}  {exp_str:<22}  {det_str:<22}  "
                  f"[{mark}] {fmt_issues(r)}")
        if data:
            print(f"      ({photo})")

    # Totals are reported on the post-shutter path (the precise pipeline).
    t = totals(post_results)
    print(f"\nTOTALS (post-shutter, {t['count']} case(s)):")
    print(f"  pass             : {t['pass']}/{t['count']}")
    print(f"  false_accepts    : {t['false_accept']}")
    print(f"  false_positives  : {t['false_positive']}")
    print(f"  missed_recognised: {t['missed_recognised']}")
    print(f"  missed_faces     : {t['missed_faces']}")
    return results


def compare(root, ts_a, ts_b, expected):
    res_a = score_run(root, ts_a, expected)
    res_b = score_run(root, ts_b, expected)
    if res_a is None or res_b is None:
        return 1

    # Delta on the post-shutter path.
    post_a = [r for (tc, p), r in res_a.items() if p == "postshutter"]
    post_b = [r for (tc, p), r in res_b.items() if p == "postshutter"]
    ta = totals(post_a)
    tb = totals(post_b)

    print("\n=== Delta (B vs A, post-shutter) ===")
    print(f"  A = {ts_a}")
    print(f"  B = {ts_b}")

    # Recognised gained/lost: union over cases of names B recognised that A
    # didn't (gained) and names A recognised that B didn't (lost).
    gained, lost = [], []
    for (tc, p) in res_a:
        if p != "postshutter":
            continue
        a_recog = set(res_a[(tc, p)]["det_recog"])
        b_recog = set(res_b.get((tc, p), {"det_recog": []})["det_recog"])
        for n in sorted(b_recog - a_recog):
            gained.append(f"case{tc}:{n}")
        for n in sorted(a_recog - b_recog):
            lost.append(f"case{tc}:{n}")

    def delta(label, a, b):
        d = b - a
        sign = f"+{d}" if d > 0 else str(d)
        print(f"  {label:<18}: A={a}  B={b}  ({sign})")

    delta("pass", ta["pass"], tb["pass"])
    delta("false_accepts", ta["false_accept"], tb["false_accept"])
    delta("false_positives", ta["false_positive"], tb["false_positive"])
    delta("missed_recognised", ta["missed_recognised"], tb["missed_recognised"])
    delta("missed_faces", ta["missed_faces"], tb["missed_faces"])
    print(f"  recognised gained : {fmt_set(gained)}")
    print(f"  recognised lost   : {fmt_set(lost)}")
    return 0


def main(argv):
    if len(argv) not in (2, 3):
        print("usage: score_counts.py <run_ts> [<run_ts_2>]", file=sys.stderr)
        return 2

    root = testbench_root()
    expected = load_expected(root)
    if not expected:
        print("no cases with expected_counts found in ground-truth/", file=sys.stderr)
        return 1

    if len(argv) == 2:
        return 0 if score_run(root, argv[1], expected) is not None else 1
    return compare(root, argv[1], argv[2], expected)


if __name__ == "__main__":
    sys.exit(main(sys.argv))
