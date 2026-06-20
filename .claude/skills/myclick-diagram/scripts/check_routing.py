#!/usr/bin/env python3
"""
Diagram routing checker for the myclick-diagram standard.

Rule: an orthogonal connector must NEVER pass behind a non-connector entity
(activity block, decision block, queue, destination). It must route AROUND any
node by adding orthogonal breakpoints. An edge legitimately TOUCHES only its own
source and target nodes (at their boundary); any segment whose interior crosses
some OTHER node's bounding box is a violation.

Usage: python3 check_routing.py <file.html> [...]
Exit non-zero if any violation is found.

Heuristic geometry parser (the diagrams are hand-authored, regular SVG):
- node bbox  = union of every <rect>/<polygon>/<circle>/<path M/L> inside a
               <g ... class="...node-g..." data-tip="ID">.
- edges      = <path class="...flowedge|accedge..." data-edge="E" d="M..L..">.
- A segment is flagged against a node when the segment's interior enters the
  node's bbox shrunk by INSET, UNLESS that node is the edge's endpoint node
  (the node whose bbox contains the edge's first or last point).
"""
import re, sys

INSET = 5.0          # ignore mere boundary grazing
ENDPOINT_TOL = 0.0   # endpoint-node exemption uses bbox containment

def floats(s):
    return [float(x) for x in re.findall(r'-?\d+(?:\.\d+)?', s)]

def pts_bbox(pts):
    xs = [p[0] for p in pts]; ys = [p[1] for p in pts]
    return [min(xs), min(ys), max(xs), max(ys)]

def shape_bbox(tag, attrs, body):
    if tag == 'rect':
        x = float(attrs.get('x', 0)); y = float(attrs.get('y', 0))
        w = float(attrs.get('width', 0)); h = float(attrs.get('height', 0))
        return [x, y, x + w, y + h]
    if tag == 'circle':
        cx = float(attrs.get('cx', 0)); cy = float(attrs.get('cy', 0)); r = float(attrs.get('r', 0))
        return [cx - r, cy - r, cx + r, cy + r]
    if tag == 'polygon':
        nums = floats(attrs.get('points', ''))
        pts = list(zip(nums[0::2], nums[1::2]))
        return pts_bbox(pts) if pts else None
    if tag == 'path':
        nums = floats(re.sub(r'[A-Za-z]', ' ', attrs.get('d', '')))
        pts = list(zip(nums[0::2], nums[1::2]))
        return pts_bbox(pts) if pts else None
    return None

def attr_dict(s):
    return dict(re.findall(r'([a-zA-Z_:-]+)\s*=\s*"([^"]*)"', s))

def node_bboxes(html):
    """Return list of (id, [x0,y0,x1,y1]) for every node-g group."""
    out = []
    # find each node-g group and its inner content (non-greedy up to </g>; nodes don't nest groups)
    for m in re.finditer(r'<g\b([^>]*\bclass="[^"]*node-g[^"]*"[^>]*)>(.*?)</g>', html, re.S):
        head, body = m.group(1), m.group(2)
        gid = attr_dict(head).get('data-tip', '?')
        boxes = []
        for sm in re.finditer(r'<(rect|circle|polygon|path)\b([^>]*?)/?>', body, re.S):
            tag = sm.group(1); a = attr_dict(sm.group(2))
            bb = shape_bbox(tag, a, None)
            if bb: boxes.append(bb)
        if boxes:
            out.append((gid, pts_bbox([(b[0], b[1]) for b in boxes] + [(b[2], b[3]) for b in boxes])))
    return out

def edges(html):
    out = []
    for m in re.finditer(r'<path\b([^>]*\bclass="[^"]*(?:flowedge|accedge)[^"]*"[^>]*)/?>', html, re.S):
        a = attr_dict(m.group(1))
        eid = a.get('data-edge', '?')
        nums = floats(re.sub(r'[A-Za-z]', ' ', a.get('d', '')))
        pts = list(zip(nums[0::2], nums[1::2]))
        if len(pts) >= 2:
            out.append((eid, pts))
    return out

def contains(bb, p, tol=0.5):
    return bb[0]-tol <= p[0] <= bb[2]+tol and bb[1]-tol <= p[1] <= bb[3]+tol

def seg_hits_box(a, b, bb):
    """Does the orthogonal segment a-b enter the inset box interior?"""
    x0, y0, x1, y1 = bb[0]+INSET, bb[1]+INSET, bb[2]-INSET, bb[3]-INSET
    if x0 >= x1 or y0 >= y1:
        return False
    if abs(a[1]-b[1]) < 0.01:            # horizontal
        y = a[1]
        if not (y0 < y < y1): return False
        sx, ex = sorted((a[0], b[0]))
        return sx < x1 and ex > x0
    if abs(a[0]-b[0]) < 0.01:            # vertical
        x = a[0]
        if not (x0 < x < x1): return False
        sy, ey = sorted((a[1], b[1]))
        return sy < y1 and ey > y0
    # non-orthogonal: fall back to bbox overlap of the segment
    sb = pts_bbox([a, b])
    return sb[0] < x1 and sb[2] > x0 and sb[1] < y1 and sb[3] > y0

def check(path):
    html = open(path).read()
    nodes = node_bboxes(html)
    es = edges(html)
    violations = []
    for eid, pts in es:
        first, last = pts[0], pts[-1]
        endpoint_ids = {nid for nid, bb in nodes if contains(bb, first) or contains(bb, last)}
        for i in range(len(pts)-1):
            a, b = pts[i], pts[i+1]
            for nid, bb in nodes:
                if nid in endpoint_ids:
                    continue
                if seg_hits_box(a, b, bb):
                    violations.append((eid, f"{a}->{b}", nid, [round(v,1) for v in bb]))
    return nodes, es, violations

if __name__ == '__main__':
    total = 0
    for path in sys.argv[1:]:
        nodes, es, v = check(path)
        name = path.split('/')[-1]
        print(f"\n=== {name}: {len(nodes)} nodes, {len(es)} edges, {len(v)} violation(s) ===")
        for eid, seg, nid, bb in v:
            print(f"  edge {eid:>4} segment {seg} passes behind node '{nid}' bbox {bb}")
        total += len(v)
    print(f"\nTOTAL violations: {total}")
    sys.exit(1 if total else 0)
