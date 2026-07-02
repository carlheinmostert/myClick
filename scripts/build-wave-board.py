#!/usr/bin/env python3
"""Embed integration-wave-board.json into wave-board-viewer.html (offline-safe snapshot)."""

from __future__ import annotations

import json
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
JSON_PATH = ROOT / "docs/engineering/integration-wave-board.json"
HTML_PATH = ROOT / "docs/engineering/wave-board-viewer.html"

EMBED_START = "<!-- WAVE_BOARD_EMBED_START -->"
EMBED_END = "<!-- WAVE_BOARD_EMBED_END -->"


def main() -> int:
    if not JSON_PATH.is_file():
        print(f"Missing {JSON_PATH}", file=sys.stderr)
        return 1
    if not HTML_PATH.is_file():
        print(f"Missing {HTML_PATH}", file=sys.stderr)
        return 1

    data = json.loads(JSON_PATH.read_text(encoding="utf-8"))
    payload = json.dumps(data, indent=2, ensure_ascii=False)
    embed = (
        f'{EMBED_START}\n'
        f'<script type="application/json" id="wave-board-embedded">\n{payload}\n</script>\n'
        f"{EMBED_END}"
    )

    html = HTML_PATH.read_text(encoding="utf-8")
    pattern = re.compile(
        re.escape(EMBED_START) + r".*?" + re.escape(EMBED_END),
        re.DOTALL,
    )
    if not pattern.search(html):
        print("Embed markers not found in wave-board-viewer.html", file=sys.stderr)
        return 1

    HTML_PATH.write_text(pattern.sub(embed, html, count=1), encoding="utf-8")
    print(f"Embedded {JSON_PATH.name} into {HTML_PATH.name}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
