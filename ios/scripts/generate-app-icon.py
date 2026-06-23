#!/usr/bin/env python3
"""Generate the myClick app icon master (1024x1024, opaque, no alpha).

The mark: an all-black camera aperture (the iris read carried by pronounced
seam lines) with a round white opening that frames a face built ENTIRELY from a
topographic fingerprint. The eyes, a straight vertical nose, and a smile are
formed only by the same ridge lines turning dark -- the face emerges from the
print; nothing is drawn on top.

Designed with Carl, 2026-06-22. Deliberately GRAYSCALE: it commits no signature
colour ahead of the brand sprint with Cat. To recolour after the sprint, change
the COLOURS block below (e.g. make the aperture/seams/features the signature
colour) and re-run -- everything else is parametric.

Requires: numpy, Pillow  (pip install numpy pillow)
Run:      python3 ios/scripts/generate-app-icon.py
Writes:   ios/MyClick/Assets.xcassets/AppIcon.appiconset/icon-1024.png
"""
import math
import os
import numpy as np
from PIL import Image, ImageDraw

# ---- COLOURS (grayscale; change here to recolour for the brand sprint) -------
BG          = (0, 0, 0)        # aperture base (pitch black)
SEAM        = (150, 150, 154)  # iris blade seam lines
FACE        = (255, 255, 255)  # the round opening / skin
RIDGE_GRAY  = (200, 201, 210)  # subtle fingerprint ridges
RIDGE_DARK  = (34, 34, 42)     # ridges darkened to form the facial features

# ---- GEOMETRY (fractions of the canvas / opening radius R) -------------------
SS       = 3      # supersample factor (render at SIZE*SS, downscale for AA)
RF       = 0.37   # opening radius as a fraction of canvas
NBLADES  = 10     # aperture blades (seam lines)
SEAM_W   = 0.013  # seam stroke width (fraction of canvas)
DUTY     = 0.24   # ridge line thickness (fraction of one period)
PERIOD   = 0.060  # ridge spacing (fraction of R)
FACE_S   = 1.5    # overall face scale within the opening
# inverted loop field (a valley) so the lower contours sag into a smile
CORE_DY, B_AMP, SX, SY = -0.02, 1.10, 0.82, 0.84


def _qbez(p0, p1, p2, n=100):
    out = []
    for i in range(n + 1):
        t = i / n
        mt = 1 - t
        out.append((mt * mt * p0[0] + 2 * mt * t * p1[0] + t * t * p2[0],
                    mt * mt * p0[1] + 2 * mt * t * p1[1] + t * t * p2[1]))
    return out


def _segdist(px, py, ax, ay, bx, by):
    vx, vy = bx - ax, by - ay
    L2 = vx * vx + vy * vy
    t = np.clip(((px - ax) * vx + (py - ay) * vy) / L2, 0, 1)
    return np.sqrt((px - (ax + t * vx)) ** 2 + (py - (ay + t * vy)) ** 2)


def render(size):
    N = size * SS
    cx = cy = N / 2
    R = RF * N
    img = Image.new("RGB", (N, N), BG)
    d = ImageDraw.Draw(img)

    # aperture blade seam lines, spiralling from the opening rim outward
    step = 360.0 / NBLADES
    for k in range(NBLADES):
        a0 = math.radians(k * step - 90)
        a1 = math.radians(k * step - 90 + step * 0.96)
        am = math.radians(k * step - 90 + step * 0.48)
        p0 = (cx + R * math.cos(a0), cy + R * math.sin(a0))
        pm = (cx + N * 0.49 * math.cos(am), cy + N * 0.49 * math.sin(am))
        p2 = (cx + N * 0.80 * math.cos(a1), cy + N * 0.80 * math.sin(a1))
        d.line(_qbez(p0, pm, p2), fill=SEAM, width=max(1, int(N * SEAM_W)), joint="curve")

    # round opening (the face)
    d.ellipse([cx - R, cy - R, cx + R, cy + R], fill=FACE)

    arr = np.array(img)
    ys, xs = np.mgrid[0:N, 0:N].astype(np.float64)
    disc = (xs - cx) ** 2 + (ys - cy) ** 2 <= (R * 0.985) ** 2

    cy0 = cy + CORE_DY * R
    f = ys - B_AMP * R * np.exp(-(((xs - cx) ** 2) / (2 * (SX * R) ** 2)
                                  + ((ys - cy0) ** 2) / (2 * (SY * R) ** 2)))
    ph = f / (PERIOD * R)
    ridge = np.abs(ph - np.round(ph)) < DUTY

    S = FACE_S
    eX, eY, eR = 0.30 * S * R, 0.20 * S * R, 0.10 * S * R
    feat = ((xs - (cx - eX)) ** 2 + (ys - (cy - eY)) ** 2 < eR * eR) \
        | ((xs - (cx + eX)) ** 2 + (ys - (cy - eY)) ** 2 < eR * eR)
    # straight vertical nose (no foot)
    feat |= _segdist(xs, ys, cx, cy - 0.06 * S * R, cx, cy + 0.17 * S * R) < 0.052 * S * R
    # gentle smile (rides a sagging contour)
    span, base, dep, band = 0.19 * S * R, cy + 0.31 * S * R, 0.065 * S * R, 0.052 * S * R
    u = (xs - cx) / span
    ym = base + dep * (1 - u * u)
    feat |= (np.abs(ys - ym) < band) & (np.abs(xs - cx) < span)

    arr[disc & ridge & ~feat] = RIDGE_GRAY
    arr[disc & ridge & feat] = RIDGE_DARK
    return Image.fromarray(arr, "RGB").resize((size, size), Image.LANCZOS)


def main():
    here = os.path.dirname(os.path.abspath(__file__))
    dest = os.path.normpath(os.path.join(here, "..", "MyClick", "Assets.xcassets",
                                         "AppIcon.appiconset"))
    os.makedirs(dest, exist_ok=True)
    icon = render(1024)
    assert icon.mode == "RGB", f"icon must be opaque RGB, got {icon.mode}"
    out = os.path.join(dest, "icon-1024.png")
    icon.save(out)
    print(f"wrote {out} ({icon.size[0]}x{icon.size[1]}, {icon.mode})")


if __name__ == "__main__":
    main()
