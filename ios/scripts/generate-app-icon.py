#!/usr/bin/env python3
"""Generate the myClick app icon master (1024x1024, opaque, no alpha).

The mark: accurate six-blade camera iris mechanics (from docs/design/iris-shutter)
around the ORIGINAL round opening whose face is built ENTIRELY from a topographic
fingerprint field. The eyes, straight vertical nose, and smile are formed only by
the same ridge lines turning dark -- the face emerges from the print; nothing is
drawn on top. The centre art is the committed 2026-06-22 procedural fingerprint;
only the outer shutter was upgraded to the physical six-blade iris.

Designed with Carl, 2026-06-22. Recoloured 2026-07-24: the face features (eyes,
nose, smile ridges) now carry the locked signature blue #2F6BFF via RIDGE_DARK.
Everything else stays neutral (mechanical ground, iris blades, seams, white face,
red DEV band). The mark is parametric: to adjust, change the COLOURS block below
and re-run.

Requires: numpy, Pillow  (pip install numpy pillow)
Run:      python3 ios/scripts/generate-app-icon.py
Writes:   ios/MyClick/Assets.xcassets/AppIcon.appiconset/icon-1024.png
"""
import math
import os
import numpy as np
from PIL import Image, ImageChops, ImageDraw, ImageFont

# ---- COLOURS (grayscale; change here to recolour for the brand sprint) -------
BG          = (17, 17, 22)     # dark mechanical ground (iris shutter)
BLADE       = (42, 42, 50)     # iris blade body
BLADE_ALT   = (61, 61, 70)     # subtle blade overlay
BEVEL       = (154, 154, 164)  # iris blade seam / cutting edge lines
FACE        = (255, 255, 255)  # the round opening / skin (original icon)
RIDGE_GRAY  = (200, 201, 210)  # subtle fingerprint ridges (original icon)
RIDGE_DARK  = (47, 107, 255)   # signature blue #2F6BFF — the face-feature ridges (eyes/nose/smile)
BORDER      = (120, 120, 130)  # app-icon card hairline
DEV_BAND    = (214, 40, 40)    # red DEV banner (the .dev build only) — deliberately
                               # off-brand so a dev build is unmistakable on the phone

# ---- GEOMETRY (fractions of the canvas / opening radius R) -------------------
SS       = 3      # supersample factor (render at SIZE*SS, downscale for AA)
RF       = 0.37   # opening radius as a fraction of canvas (original icon)
DUTY     = 0.24   # ridge line thickness (fraction of one period)
PERIOD   = 0.060  # ridge spacing (fraction of R)
FACE_S   = 1.5    # overall face scale within the opening (original icon)
# inverted loop field (a valley) so the lower contours sag into a smile
CORE_DY, B_AMP, SX, SY = -0.02, 1.10, 0.82, 0.84
BLADE_SCALE = 76  # approved iris-shutter mechanism scale in a 1024x1024 viewBox
SWING_DEG   = -25.5
CLIP_INSET  = 56
CLIP_RADIUS = 214
BORDER_W    = 5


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


def _arc(cx, cy, r, start_deg, end_deg, n=80):
    return [
        (cx + r * math.cos(math.radians(start_deg + (end_deg - start_deg) * i / n)),
         cy + r * math.sin(math.radians(start_deg + (end_deg - start_deg) * i / n)))
        for i in range(n + 1)
    ]


def _transform_point(p, scale=1.0, rotate_deg=0.0, translate=(0, 0), pivot=None):
    x, y = p
    if pivot is not None:
        x -= pivot[0]
        y -= pivot[1]
    a = math.radians(rotate_deg)
    xr = x * math.cos(a) - y * math.sin(a)
    yr = x * math.sin(a) + y * math.cos(a)
    if pivot is not None:
        xr += pivot[0]
        yr += pivot[1]
    return (xr * scale + translate[0], yr * scale + translate[1])


def _transform_points(points, scale=1.0, rotate_deg=0.0, translate=(0, 0), pivot=None):
    return [_transform_point(p, scale, rotate_deg, translate, pivot) for p in points]


def _rounded_mask(size):
    mask = Image.new("L", (size, size), 0)
    d = ImageDraw.Draw(mask)
    inset = CLIP_INSET * size / 1024
    radius = CLIP_RADIUS * size / 1024
    d.rounded_rectangle([inset, inset, size - inset, size - inset], radius=radius, fill=255)
    return mask


def _draw_polyline(draw, points, fill, width):
    if len(points) > 1:
        draw.line(points, fill=fill, width=max(1, int(width)), joint="curve")


def _draw_fingerprint_face(img, N):
    """Original procedural fingerprint face (2026-06-22 icon centre art)."""
    cx = cy = N / 2
    R = RF * N
    d = ImageDraw.Draw(img)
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
    feat |= _segdist(xs, ys, cx, cy - 0.06 * S * R, cx, cy + 0.17 * S * R) < 0.052 * S * R
    span, base, dep, band = 0.19 * S * R, cy + 0.31 * S * R, 0.065 * S * R, 0.052 * S * R
    u = (xs - cx) / span
    ym = base + dep * (1 - u * u)
    feat |= (np.abs(ys - ym) < band) & (np.abs(xs - cx) < span)

    arr[disc & ridge & ~feat] = RIDGE_GRAY
    arr[disc & ridge & feat] = RIDGE_DARK
    img.paste(Image.fromarray(arr, "RGB"))


def _blade_path():
    points = []
    points.extend(_arc(2.812, -6.788, 6.8, 35, 140, 42))
    points.extend(_qbez((-2.4, -2.42), (-1.87, 4.74), (2.74, 10.24), 36)[1:])
    points.extend(_arc(0, 0, 10.6, 75, -18, 42)[1:])
    points.extend(_qbez((10.08, -3.28), (9.4, -3.6), (8.38, -2.89), 18)[1:])
    return points


def _cutting_edge():
    return _arc(2.812, -6.788, 6.8, 35, 140, 42)


def _leading_edge():
    return _qbez((-2.4, -2.42), (-1.87, 4.74), (2.74, 10.24), 42)


def _blade_transform(points, N, blade_index=0, swing=SWING_DEG):
    scale = BLADE_SCALE * N / 1024
    rotated_about_pin = _transform_points(points, rotate_deg=swing, pivot=(9.6, 0))
    blade_rotated = _transform_points(rotated_about_pin, rotate_deg=blade_index * 60)
    mechanism_rotated = _transform_points(blade_rotated, rotate_deg=30)
    return _transform_points(mechanism_rotated, scale=scale, translate=(N / 2, N / 2))


def _draw_blade(draw, N, blade_index=0, opacity=1.0):
    def blend(color, alpha):
        return tuple(int(BG[i] * (1 - alpha) + color[i] * alpha) for i in range(3))

    body = _blade_transform(_blade_path(), N, blade_index)
    draw.polygon(body, fill=blend(BLADE, opacity))
    draw.polygon(body, fill=blend(BLADE_ALT, 0.28 * opacity))

    width = 0.22 * BLADE_SCALE * N / 1024
    _draw_polyline(draw, _blade_transform(_leading_edge(), N, blade_index),
                   fill=blend(BEVEL, 0.72 * opacity), width=width)
    _draw_polyline(draw, _blade_transform(_cutting_edge(), N, blade_index),
                   fill=blend(BEVEL, 0.95 * opacity), width=width)


def _draw_iris(img, draw, N):
    for blade_index in range(6):
        _draw_blade(draw, N, blade_index)

    scale = BLADE_SCALE * N / 1024
    patch = [(0, 0), (12.98, -5.25)]
    patch.extend(_arc(0, 0, 14, math.degrees(math.atan2(-5.25, 12.98)),
                      math.degrees(math.atan2(9, 10.72)), 30)[1:])
    patch = _transform_points(_transform_points(patch, rotate_deg=30), scale=scale, translate=(N / 2, N / 2))

    layer = Image.new("RGBA", (N, N), (0, 0, 0, 0))
    layer_draw = ImageDraw.Draw(layer)
    _draw_blade(layer_draw, N, 0, opacity=0.88)
    mask = Image.new("L", (N, N), 0)
    ImageDraw.Draw(mask).polygon(patch, fill=255)
    alpha = ImageChops.multiply(layer.getchannel("A"), mask)
    img.paste(layer.convert("RGB"), (0, 0), alpha)


def render(size):
    N = size * SS
    img = Image.new("RGB", (N, N), BG)
    _draw_fingerprint_face(img, N)
    d = ImageDraw.Draw(img)
    _draw_iris(img, d, N)

    inset = CLIP_INSET * N / 1024
    radius = CLIP_RADIUS * N / 1024
    d.rounded_rectangle([inset + BORDER_W * SS / 2, inset + BORDER_W * SS / 2,
                         N - inset - BORDER_W * SS / 2, N - inset - BORDER_W * SS / 2],
                        radius=radius, outline=BORDER, width=BORDER_W * SS)

    card = Image.new("RGB", (N, N), BG)
    card.paste(img, (0, 0), _rounded_mask(N))
    return card.resize((size, size), Image.LANCZOS)


def _load_font(px):
    for p in ("/System/Library/Fonts/SFNSRounded.ttf",
              "/System/Library/Fonts/SFNS.ttf",
              "/System/Library/Fonts/Helvetica.ttc"):
        try:
            return ImageFont.truetype(p, px)
        except Exception:
            pass
    return ImageFont.load_default()


def _dev_badge_font_size(band_h, label):
    """Pick a font size so the build number stays readable in the red banner."""
    length = len(label)
    if length <= 4:
        return int(band_h * 0.60)
    if length <= 5:
        return int(band_h * 0.52)
    if length <= 6:
        return int(band_h * 0.44)
    return max(int(band_h * 0.36), int(band_h * 0.60 - 0.06 * band_h * (length - 4)))


def render_dev_badge(size, label):
    """The .dev build icon: production mark + red banner showing CFBundleVersion.

    Dev installs stamp the git commit count here (via generate-dev-icon-badge.sh)
    so Carl can tell builds apart on the home screen without opening the app."""
    text = str(label).strip()
    if not text:
        raise ValueError("dev badge label must be non-empty")
    img = render(size).convert("RGB")
    d = ImageDraw.Draw(img)
    band_h = int(size * 0.20)
    d.rectangle([0, size - band_h, size, size], fill=DEV_BAND)
    font = _load_font(_dev_badge_font_size(band_h, text))
    tb = d.textbbox((0, 0), text, font=font)
    tw, th = tb[2] - tb[0], tb[3] - tb[1]
    d.text(((size - tw) / 2 - tb[0], size - band_h + (band_h - th) / 2 - tb[1]),
           text, fill=(255, 255, 255), font=font)
    return img


def render_dev(size):
    """Legacy static DEV banner — kept for manual icon art regen only."""
    return render_dev_badge(size, "DEV")


CONTENTS_JSON = (
    '{\n  "images" : [\n    {\n      "filename" : "icon-1024.png",\n'
    '      "idiom" : "universal",\n      "platform" : "ios",\n'
    '      "size" : "1024x1024"\n    }\n  ],\n'
    '  "info" : {\n    "author" : "xcode",\n    "version" : 1\n  }\n}\n'
)


def _write_set(set_name, image):
    here = os.path.dirname(os.path.abspath(__file__))
    dest = os.path.normpath(os.path.join(here, "..", "MyClick", "Assets.xcassets", set_name))
    os.makedirs(dest, exist_ok=True)
    assert image.mode == "RGB", f"icon must be opaque RGB, got {image.mode}"
    image.save(os.path.join(dest, "icon-1024.png"))
    with open(os.path.join(dest, "Contents.json"), "w") as fh:
        fh.write(CONTENTS_JSON)
    print(f"wrote {set_name}/icon-1024.png (1024x1024, RGB)")


def write_dev_badge_icons(label):
    """Write AppIcon-Dev + BrandIcon-Dev PNGs for the given build number.

    Prefer generate-dev-icon-badge.sh at build time (Swift overlay, no numpy).
    This helper remains for manual regeneration via generate-app-icon.py."""
    img = render_dev_badge(1024, label)
    here = os.path.dirname(os.path.abspath(__file__))
    ios_dir = os.path.normpath(os.path.join(here, ".."))

    app_icon_dir = os.path.join(ios_dir, "MyClick", "Assets.xcassets", "AppIcon-Dev.appiconset")
    brand_icon_dir = os.path.join(
        ios_dir, "StreamLiveActivityExtension", "Assets.xcassets", "BrandIcon-Dev.imageset"
    )
    os.makedirs(app_icon_dir, exist_ok=True)
    os.makedirs(brand_icon_dir, exist_ok=True)

    app_icon_path = os.path.join(app_icon_dir, "icon-1024.png")
    brand_icon_path = os.path.join(brand_icon_dir, "brand-icon-dev-1024.png")
    assert img.mode == "RGB", f"icon must be opaque RGB, got {img.mode}"
    img.save(app_icon_path)
    img.save(brand_icon_path)
    print(f"wrote dev badge icons for build {label}")
    print(f"  {app_icon_path}")
    print(f"  {brand_icon_path}")


def main():
    _write_set("AppIcon.appiconset", render(1024))
    print("AppIcon-Dev is generated at build time — see ios/scripts/generate-dev-icon-badge.sh")


if __name__ == "__main__":
    import sys

    if len(sys.argv) >= 3 and sys.argv[1] == "--dev-badge":
        write_dev_badge_icons(sys.argv[2])
    else:
        main()
