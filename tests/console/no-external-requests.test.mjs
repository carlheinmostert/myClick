// The console must make no external request of any kind. That is a property the
// marketing splash already holds and which the Organisation console design
// commits to: no CDN, no fonts, no analytics, no third party in the path of an
// administrator's session.
//
// This test enforces it rather than leaving it to good intentions. It lives
// outside web/ so it is never deployed.
//
// What counts as a violation is a resource the PAGE LOADS -- a script src, a
// stylesheet link, an @import, a fetch. A plain <a href> to an external site is
// NOT a violation: it is somewhere the user may choose to go, not a request the
// page makes on their behalf.
//
// This paragraph used to cite web/join/index.html's "Get myClick" button, which
// linked out to TestFlight, as the live example of that distinction. That button
// was removed on 2026-08-15 (founder decision; the reasoning is in the page), and
// with it went the LAST external <a href> anywhere under web/ -- verified:
// `grep -rn 'href="http' web/index.html web/join/ web/org-invite/ web/console/`
// returns nothing. The distinction still stands and is still the reason the
// LOADERS patterns below do not match a bare anchor; it simply has no example in
// the tree right now. Do not "tighten" the guard to flag anchors on the strength
// of that emptiness.

import { test } from "node:test";
import assert from "node:assert/strict";
import { readdirSync, readFileSync, statSync } from "node:fs";
import { join } from "node:path";
import { fileURLToPath } from "node:url";

const ROOT = fileURLToPath(new URL("../../web/", import.meta.url));

// help/ is a vendored snapshot synced from the myclick-help repo -- governed
// there, edits here vanish silently, and it legitimately loads a font.
// api/ is Vercel serverless code that runs on a server, not in a browser.
// .help-review-server is a local-only review tool, never deployed.
const SKIP = new Set(["help", "api", ".help-review-server", ".vercel"]);

const ALLOWED_PREFIXES = [
  "https://myclick.camera",
  "https://gjwsgizrruxhviuffhqj.supabase.co", // the API the console talks to
];

// Each pattern captures a URL in a position that causes the browser to fetch it.
const LOADERS = [
  /\bsrc\s*=\s*["']([^"']+)["']/gi,
  /<link\b[^>]*?\bhref\s*=\s*["']([^"']+)["']/gi,
  /@import\s+(?:url\()?\s*["']?([^"');]+)/gi,
  /\bfetch\s*\(\s*["'`]([^"'`]+)["'`]/gi,
  /\bimport\s*\(\s*["'`]([^"'`]+)["'`]/gi,
  /\bfrom\s+["']([^"']+)["']/gi,
];

function walk(dir, out = []) {
  for (const entry of readdirSync(dir)) {
    if (SKIP.has(entry)) continue;
    const full = join(dir, entry);
    if (statSync(full).isDirectory()) walk(full, out);
    else if (/\.(html|js|css|mjs)$/.test(entry)) out.push(full);
  }
  return out;
}

test("nothing under web/ loads a resource from an external host", () => {
  const offenders = [];
  for (const file of walk(ROOT)) {
    const text = readFileSync(file, "utf8");
    for (const pattern of LOADERS) {
      for (const match of text.matchAll(pattern)) {
        const url = match[1].trim();
        if (!/^https?:\/\//i.test(url) && !url.startsWith("//")) continue; // relative, same-origin
        if (ALLOWED_PREFIXES.some((p) => url.startsWith(p))) continue;
        offenders.push(`${file.replace(ROOT, "web/")}: ${url}`);
      }
    }
  }
  assert.deepEqual(
    offenders,
    [],
    `external resource loads found under web/:\n${offenders.join("\n")}`,
  );
});

test("the guard actually catches a CDN reference", () => {
  // Guards that cannot fail are worthless. This proves the patterns bite.
  const sample = `<script src="https://cdn.jsdelivr.net/npm/thing.js"></script>`;
  const hits = [];
  for (const pattern of LOADERS) {
    for (const match of sample.matchAll(pattern)) {
      const url = match[1].trim();
      if (!/^https?:\/\//i.test(url)) continue;
      if (ALLOWED_PREFIXES.some((p) => url.startsWith(p))) continue;
      hits.push(url);
    }
  }
  assert.equal(hits.length, 1, "the guard failed to catch a CDN script tag");
});
