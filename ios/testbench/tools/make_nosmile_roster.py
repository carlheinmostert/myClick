#!/usr/bin/env python3
"""Write a roster variant with the 'smile' pose captures removed, for the #88 experiment.
Usage: make_nosmile_roster.py <in_roster.json> <out_roster.json>"""
import json, sys
src, dst = sys.argv[1], sys.argv[2]
r = json.load(open(src))
removed = 0
for p in r:
    before = len(p.get("captures", []))
    p["captures"] = [c for c in p.get("captures", []) if c.get("pose") != "smile"]
    removed += before - len(p["captures"])
    print(f"{p['name']}: {before} -> {len(p['captures'])} captures")
json.dump(r, open(dst, "w"))
print(f"removed {removed} smile capture(s) -> {dst}")
