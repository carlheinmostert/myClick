#!/usr/bin/env python3
"""Generate the three vector sticker glyph PDFs (smiley / star / heart) into the asset catalog.

Raw minimal PDFs (one page, 120x120pt, vector path content) so no external tooling is needed.
Artwork is PROVISIONAL pending the brand sprint (spec section 11) — friendly, flat, simple shapes.
Run from ios/:  python3 scripts/make-sticker-glyphs.py
"""
import json
import math
import os

K = 0.552284749831  # bezier circle constant

def circle(cx, cy, r):
    """A filled-path circle as PDF path operators (call before 'f')."""
    return (
        f"{cx+r:.2f} {cy:.2f} m "
        f"{cx+r:.2f} {cy+K*r:.2f} {cx+K*r:.2f} {cy+r:.2f} {cx:.2f} {cy+r:.2f} c "
        f"{cx-K*r:.2f} {cy+r:.2f} {cx-r:.2f} {cy+K*r:.2f} {cx-r:.2f} {cy:.2f} c "
        f"{cx-r:.2f} {cy-K*r:.2f} {cx-K*r:.2f} {cy-r:.2f} {cx:.2f} {cy-r:.2f} c "
        f"{cx+K*r:.2f} {cy-r:.2f} {cx+r:.2f} {cy-K*r:.2f} {cx+r:.2f} {cy:.2f} c "
    )

def smiley():
    ops = "1 0.84 0.31 rg " + circle(60, 60, 55) + "f "                # face disc
    ops += "0.17 0.14 0.12 rg " + circle(42, 72, 7) + "f "             # left eye
    ops += circle(78, 72, 7) + "f "                                    # right eye
    ops += "0.17 0.14 0.12 RG 7 w 1 J 1 j "                            # mouth stroke
    ops += "38 44 m 46 28 74 28 82 44 c S "
    return ops

def star():
    pts = []
    for i in range(10):
        ang = math.radians(90 + i * 36)
        r = 56 if i % 2 == 0 else 24
        pts.append((60 + r * math.cos(ang), 60 + r * math.sin(ang)))
    ops = "1 0.72 0.20 rg "
    ops += f"{pts[0][0]:.2f} {pts[0][1]:.2f} m "
    for x, y in pts[1:]:
        ops += f"{x:.2f} {y:.2f} l "
    ops += "h f "
    return ops

def heart():
    ops = "0.93 0.26 0.33 rg "
    ops += "60 18 m "                                   # bottom tip
    ops += "18 50 22 96 45 98 c "                       # left lobe up
    ops += "54 99 60 90 60 78 c "                       # into the notch
    ops += "60 90 66 99 75 98 c "                       # out of the notch
    ops += "98 96 102 50 60 18 c "                      # right lobe down
    ops += "h f "
    return ops

def write_pdf(path, content_ops):
    content = f"q {content_ops} Q".encode("ascii")
    objs = [
        b"<< /Type /Catalog /Pages 2 0 R >>",
        b"<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
        b"<< /Type /Page /Parent 2 0 R /MediaBox [0 0 120 120] /Contents 4 0 R >>",
        b"<< /Length " + str(len(content)).encode() + b" >>\nstream\n" + content + b"\nendstream",
    ]
    out = bytearray(b"%PDF-1.4\n")
    offsets = []
    for i, body in enumerate(objs, start=1):
        offsets.append(len(out))
        out += f"{i} 0 obj\n".encode() + body + b"\nendobj\n"
    xref_at = len(out)
    out += f"xref\n0 {len(objs)+1}\n0000000000 65535 f \n".encode()
    for off in offsets:
        out += f"{off:010d} 00000 n \n".encode()
    out += (f"trailer\n<< /Size {len(objs)+1} /Root 1 0 R >>\n"
            f"startxref\n{xref_at}\n%%EOF\n").encode()
    with open(path, "wb") as f:
        f.write(out)

CATALOG = os.path.join(os.path.dirname(__file__), "..", "MyClick", "Assets.xcassets")

for name, ops in [("StickerSmiley", smiley()), ("StickerStar", star()), ("StickerHeart", heart())]:
    d = os.path.join(CATALOG, f"{name}.imageset")
    os.makedirs(d, exist_ok=True)
    write_pdf(os.path.join(d, "glyph.pdf"), ops)
    with open(os.path.join(d, "Contents.json"), "w") as f:
        json.dump({
            "images": [{"filename": "glyph.pdf", "idiom": "universal"}],
            "info": {"author": "xcode", "version": 1},
            "properties": {"preserves-vector-representation": True},
        }, f, indent=2)
    print(f"wrote {d}")
