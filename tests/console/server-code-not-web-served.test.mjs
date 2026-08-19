// Server-side code must not be readable as a static asset.
//
// web/ is the Vercel deploy root -- scripts/deploy-console.sh runs
// `cd web && vercel --prod` -- so every file under it is uploaded, and everything
// outside api/ is served to anyone who asks for its path. On 2026-08-19
// https://myclick.camera/.help-review-server/review_store.js answered 200 with
// 32216 bytes of server-side CommonJS: the Help review tool's collaborator
// authorisation flow, its AES-256-GCM session sealing, the myclick-help repo name
// and the full label taxonomy. No secret was in it -- the session secret is read
// from env at call time -- so it was disclosure rather than breach. Publishing an
// auth path is still reconnaissance, not untidiness.
//
// The two help-contract leaks before this one were fixed by moving the file out of
// web/ entirely, which is the stronger route because a file that is not under web/
// cannot be uploaded by a deploy run from web/. That route is NOT available here:
// web/api/help-review.js requires this module at runtime, and a module outside the
// deploy root is not in the deployment at all. Moving it out, or excluding it with
// .vercelignore, breaks the function with MODULE_NOT_FOUND instead of protecting it.
//
// So the module lives in api/ instead, and this test is what keeps it there. Two
// properties are load-bearing, and neither is visible to any other check:
//
//   1. api/ IS NOT SERVED STATICALLY. Verified against production rather than
//      assumed: /api/help-review.js returns 404 while /help/review-core.js returns
//      200, and /api/help-review executes (it answers
//      {"error":"Help Review Mode is not enabled."}). Source under api/ is input to
//      the function builder, never a downloadable asset.
//   2. THE LEADING UNDERSCORE keeps it from becoming a function of its own. Vercel's
//      "Adding utility files to the /api directory" says files beginning with `_`
//      (also `.`, also `.d.ts`) are not turned into functions.
//
// WHAT ONLY A DEPLOY CAN PROVE. This test asserts placement in the repository. It
// cannot prove what the Edge Network serves, because that is decided by a deploy.
// After the next production deploy a reviewer confirms the fix with:
//
//   curl -si https://myclick.camera/.help-review-server/review_store.js | head -1   -> 404
//   curl -si https://myclick.camera/api/_review_store.js               | head -1   -> 404
//   curl -si https://myclick.camera/api/_review_store                  | head -1   -> 404
//   curl -s  https://myclick.camera/api/help-review                              -> still answers
//
// The last line is the one that matters most: it proves the move did not break the
// function it was protecting. Until that deploy runs, the old URL keeps answering
// 200 -- the leak closes when the deploy lands, not when this branch merges.

import { test } from "node:test";
import assert from "node:assert/strict";
import { readdirSync, readFileSync, statSync, existsSync, mkdtempSync, mkdirSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { tmpdir } from "node:os";
import { fileURLToPath } from "node:url";

const ROOT = fileURLToPath(new URL("../../web/", import.meta.url));

// .vercel is local CLI link state, git-ignored and never part of the source tree.
// api/ is deliberately NOT skipped for the placement walk below -- it is the one
// place server code is allowed to be, so the walk needs to see it to confirm that.
const SKIP = new Set([".vercel"]);

// `require(` is the reliable tell for a CommonJS module meant for a server. Browsers
// have no require, so no legitimately static file under web/ contains a call to it.
// Deliberately NOT matching a bare `module.exports`: web/help/review-core.js is a
// browser file with a UMD guard (`typeof module === "object" && module.exports`) so
// the same source can be loaded by a test, and flagging that would be a false alarm.
const REQUIRE_CALL = /\brequire\s*\(/;

function walk(dir, out = []) {
  for (const entry of readdirSync(dir)) {
    if (SKIP.has(entry)) continue;
    const full = join(dir, entry);
    if (statSync(full).isDirectory()) walk(full, out);
    else if (/\.(js|mjs|cjs)$/.test(entry)) out.push(full);
  }
  return out;
}

test("no server-side module sits where web/ serves it statically", () => {
  const offenders = [];
  for (const file of walk(ROOT)) {
    const relative = file.replace(ROOT, "web/");
    if (relative.startsWith("web/api/")) continue; // the one directory Vercel does not serve
    if (REQUIRE_CALL.test(readFileSync(file, "utf8"))) offenders.push(relative);
  }
  assert.deepEqual(
    offenders,
    [],
    "Server-side CommonJS found in the statically-served part of the Vercel deploy root.\n" +
      "Everything under web/ except api/ is downloadable by anyone who guesses the path.\n" +
      "Offending files:\n  " +
      offenders.join("\n  ") +
      "\nMove it under web/api/ with a leading underscore, e.g.\n" +
      "  git mv web/<path>/<name>.js web/api/_<name>.js\n" +
      "and fix the require in the function that loads it. Do NOT move it outside web/\n" +
      "and do NOT .vercelignore it -- a deploy runs from web/, so either one removes the\n" +
      "module from the deployment and the function fails with MODULE_NOT_FOUND.",
  );
});

test("the review store is in api/ and named so Vercel will not publish it as a function", () => {
  const store = join(ROOT, "api", "_review_store.js");
  assert.ok(
    existsSync(store),
    "web/api/_review_store.js is missing. If it was renamed or moved, the Help review\n" +
      "tool's authorisation flow may be publicly readable again -- see the header of this file.",
  );
  assert.ok(
    !existsSync(join(ROOT, ".help-review-server")),
    "web/.help-review-server/ is back. That directory was served at 200 in production;\n" +
      "the module belongs at web/api/_review_store.js.",
  );

  // The function must actually load it from the new path, or the move broke the tool.
  const fn = readFileSync(join(ROOT, "api", "help-review.js"), "utf8");
  assert.match(
    fn,
    /require\(["']\.\/_review_store["']\)/,
    "web/api/help-review.js no longer requires ./_review_store -- the store and its only\n" +
      "caller have drifted apart, which breaks the tool at runtime rather than at build time.",
  );
});

test("every file directly under web/api/ is either a function or underscore-prefixed", () => {
  // A helper dropped into api/ without the underscore becomes its own endpoint. That is
  // not a disclosure -- api/ source is never served -- but it publishes a route nobody
  // designed, so it is worth failing on. help-review.js is the intended function.
  const FUNCTIONS = new Set(["help-review.js"]);
  const stray = readdirSync(join(ROOT, "api")).filter(
    (name) => /\.(js|mjs|cjs)$/.test(name) && !name.startsWith("_") && !FUNCTIONS.has(name),
  );
  assert.deepEqual(
    stray,
    [],
    `Unexpected file(s) directly under web/api/: ${stray.join(", ")}.\n` +
      "Either it is a new intended endpoint -- add it to FUNCTIONS here -- or it is a helper,\n" +
      "in which case prefix it with _ so Vercel does not turn it into a route.",
  );
});

test("the walk descends, and the guard bites on server code below the top level", () => {
  // Guards that cannot fail are worthless, and this one has to be shown to look deeper
  // than web/'s immediate children -- the real leak was two levels down. Proved on a
  // temp tree so no server file is ever placed under web/ to prove it.
  const fixture = mkdtempSync(join(tmpdir(), "myclick-web-served-"));
  mkdirSync(join(fixture, "nested", "deeper"), { recursive: true });
  mkdirSync(join(fixture, "api"), { recursive: true });
  writeFileSync(join(fixture, "nested", "deeper", "leaky.js"), 'const c = require("node:crypto");\n');
  writeFileSync(join(fixture, "api", "_helper.js"), 'const c = require("node:crypto");\n');
  writeFileSync(join(fixture, "nested", "browser.js"), 'if (typeof module === "object" && module.exports) module.exports = {};\n');

  const found = [];
  for (const file of walk(fixture)) {
    const relative = file.replace(fixture + "/", "");
    if (relative.startsWith("api/")) continue;
    if (REQUIRE_CALL.test(readFileSync(file, "utf8"))) found.push(relative);
  }

  assert.deepEqual(
    found,
    ["nested/deeper/leaky.js"],
    "the guard must catch server code nested below web/, must ignore api/, and must not " +
      "flag a browser file whose only CommonJS is a UMD export guard",
  );
});
