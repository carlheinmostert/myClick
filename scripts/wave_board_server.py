#!/usr/bin/env python3
"""Local wave-board server: Status JSON + Map snapshot + inbox API.

Port 8792. Serves docs/engineering/ for the existing viewer and Map mode.
"""

from __future__ import annotations

import argparse
import json
import sys
import threading
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from typing import Any
from urllib.parse import parse_qs, urlparse

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(Path(__file__).resolve().parent))

import git_map  # noqa: E402

PORT = 8792
ENGINEERING = ROOT / "docs" / "engineering"

_cache_lock = threading.Lock()
_cache: dict[str, Any] = {"key": None, "data": None}


def snapshot_cached(
    *, view: str, depth: int, fetch: bool, prs: bool, force: bool
) -> dict[str, Any]:
    key = f"{view}:{depth}:{prs}"
    with _cache_lock:
        if not force and not fetch and _cache["key"] == key and _cache["data"] is not None:
            return _cache["data"]
    data = git_map.build_snapshot(
        ROOT, view=view, depth=depth, fetch=fetch, prs=prs
    )
    with _cache_lock:
        if not fetch:
            _cache["key"] = key
            _cache["data"] = data
        else:
            # After fetch, refresh default cache too
            _cache["key"] = key
            _cache["data"] = data
    return data


class Handler(SimpleHTTPRequestHandler):
    def __init__(self, *args, **kwargs):
        super().__init__(*args, directory=str(ENGINEERING), **kwargs)

    def log_message(self, fmt: str, *args: Any) -> None:
        sys.stderr.write("%s - %s\n" % (self.address_string(), fmt % args))

    def _json(self, code: int, payload: Any) -> None:
        body = json.dumps(payload).encode("utf-8")
        self.send_response(code)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.send_header("Access-Control-Allow-Origin", "*")
        self.end_headers()
        self.wfile.write(body)

    def _read_json(self) -> dict[str, Any]:
        length = int(self.headers.get("Content-Length") or 0)
        raw = self.rfile.read(length) if length else b"{}"
        try:
            return json.loads(raw.decode("utf-8") or "{}")
        except json.JSONDecodeError:
            return {}

    def do_OPTIONS(self) -> None:  # noqa: N802
        self.send_response(204)
        self.send_header("Access-Control-Allow-Origin", "*")
        self.send_header("Access-Control-Allow-Methods", "GET, POST, OPTIONS")
        self.send_header("Access-Control-Allow-Headers", "Content-Type")
        self.end_headers()

    def do_GET(self) -> None:  # noqa: N802
        parsed = urlparse(self.path)
        if parsed.path in ("/api/health", "/api/health/"):
            self._json(200, {"ok": True, "service": "wave-board"})
            return
        if parsed.path in ("/api/git-map", "/api/git-map/"):
            qs = parse_qs(parsed.query)
            view = (qs.get("view") or ["attention"])[0]
            if view not in ("attention", "all"):
                view = "attention"
            depth = int((qs.get("depth") or [str(git_map.DEFAULT_DEPTH)])[0])
            fetch = (qs.get("fetch") or ["0"])[0] in ("1", "true", "yes")
            prs = (qs.get("prs") or ["0"])[0] in ("1", "true", "yes")
            force = (qs.get("refresh") or ["0"])[0] in ("1", "true", "yes")
            try:
                data = snapshot_cached(
                    view=view, depth=depth, fetch=fetch, prs=prs, force=force or fetch
                )
                self._json(200, data)
            except git_map.GitMapError as e:
                self._json(500, {"error": str(e)})
            except Exception as e:  # noqa: BLE001
                self._json(500, {"error": f"snapshot failed: {e}"})
            return

        if parsed.path in ("/api/inbox", "/api/inbox/"):
            try:
                self._json(200, git_map.load_inbox())
            except git_map.GitMapError as e:
                self._json(500, {"error": str(e)})
            return

        if parsed.path in ("/", "/index.html"):
            self.path = "/wave-board-viewer.html"
        return super().do_GET()

    def do_POST(self) -> None:  # noqa: N802
        parsed = urlparse(self.path)
        body = self._read_json()

        if parsed.path in ("/api/inbox", "/api/inbox/"):
            action = body.get("action") or "set"
            try:
                if action == "clear":
                    data = git_map.clear_marks(body.get("branch"), body.get("kind"))
                elif action == "set":
                    mark = body.get("mark")
                    if mark == "clear":
                        mark = None
                    data = git_map.upsert_mark(
                        body["branch"],
                        body.get("kind") or "remote",
                        mark,
                        body.get("note") or "",
                        body.get("tip"),
                    )
                else:
                    self._json(400, {"error": f"unknown action {action}"})
                    return
                # Invalidate snapshot cache so marks show up
                with _cache_lock:
                    _cache["key"] = None
                    _cache["data"] = None
                self._json(200, data)
            except KeyError:
                self._json(400, {"error": "branch required"})
            except git_map.GitMapError as e:
                self._json(500, {"error": str(e)})
            return

        if parsed.path in ("/api/inbox/act", "/api/inbox/act/"):
            try:
                self._json(
                    200,
                    {"proposeOnly": True, "proposals": git_map.propose_act(ROOT)},
                )
            except git_map.GitMapError as e:
                self._json(500, {"error": str(e)})
            return

        self._json(404, {"error": "not found"})


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--port", type=int, default=PORT)
    parser.add_argument("--bind", default="127.0.0.1")
    args = parser.parse_args()
    if not ENGINEERING.is_dir():
        print(f"missing {ENGINEERING}", file=sys.stderr)
        return 1
    httpd = ThreadingHTTPServer((args.bind, args.port), Handler)
    print(f"wave-board server on http://{args.bind}:{args.port}/")
    print(f"  Status: http://{args.bind}:{args.port}/wave-board-viewer.html")
    print(f"  Map:    http://{args.bind}:{args.port}/wave-board-map.html")
    print(f"  API:    http://{args.bind}:{args.port}/api/git-map")
    try:
        httpd.serve_forever()
    except KeyboardInterrupt:
        print("\nbye")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
