// Serve web/ for local portal E2E. Absolute /console/... paths match vercel.json.

import { createServer } from "node:http";
import { readFile } from "node:fs/promises";
import { extname, join, normalize } from "node:path";
import { fileURLToPath } from "node:url";

const ROOT = fileURLToPath(new URL("../../../web", import.meta.url));

const TYPES = {
  ".html": "text/html; charset=utf-8",
  ".js": "text/javascript; charset=utf-8",
  ".css": "text/css; charset=utf-8",
  ".json": "application/json; charset=utf-8",
  ".svg": "image/svg+xml",
  ".png": "image/png",
  ".ico": "image/x-icon",
};

function safePath(urlPath) {
  const decoded = decodeURIComponent(urlPath.split("?")[0] || "/");
  const cleaned = normalize(decoded).replace(/^(\.\.[/\\])+/, "");
  const rel = cleaned === "/" ? "/index.html" : cleaned;
  const full = join(ROOT, rel);
  if (!full.startsWith(ROOT)) {
    throw new Error(`portal-e2e: refused path outside web/: ${urlPath}`);
  }
  return full;
}

export function startStaticServer({ host = "127.0.0.1", port = 4177 } = {}) {
  const server = createServer(async (req, res) => {
    try {
      let path = req.url || "/";
      if (path === "/console" || path === "/console/") path = "/console/index.html";
      const file = safePath(path);
      const body = await readFile(file);
      const type = TYPES[extname(file)] || "application/octet-stream";
      res.writeHead(200, { "content-type": type, "cache-control": "no-store" });
      res.end(body);
    } catch (cause) {
      const status = cause?.code === "ENOENT" ? 404 : 500;
      res.writeHead(status, { "content-type": "text/plain; charset=utf-8" });
      res.end(`${status} ${cause.message}`);
    }
  });

  return new Promise((resolve, reject) => {
    server.once("error", reject);
    server.listen(port, host, () => {
      const baseUrl = `http://${host}:${port}`;
      resolve({
        baseUrl,
        close: () =>
          new Promise((resClose, rejClose) => {
            server.close((err) => (err ? rejClose(err) : resClose()));
          }),
      });
    });
  });
}
