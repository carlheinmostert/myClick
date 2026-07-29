// The vendored SDK is pinned and receives no updates on its own. When someone
// re-vendors it, this is what catches a changed surface -- at test time rather
// than at sign-in, on a page a school administrator is looking at.
//
// The bundle is a top-level `var supabase = ...`, so in a browser it lands on
// window. Under Node's CommonJS wrapper it would stay module-local, which is why
// this evaluates it with vm.runInThisContext -- the same way a browser does.

import { test } from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { runInThisContext } from "node:vm";
import { fileURLToPath } from "node:url";

const BUNDLE = fileURLToPath(new URL("../../web/vendor/supabase-js/supabase.js", import.meta.url));

const sdk = (() => {
  runInThisContext(readFileSync(BUNDLE, "utf8"));
  // eslint-disable-next-line no-undef
  return supabase;
})();

test("the bundle exposes createClient on the global, as a browser would see it", () => {
  assert.equal(typeof sdk, "object");
  assert.equal(typeof sdk.createClient, "function");
});

test("a client exposes every method the console depends on", () => {
  const client = sdk.createClient("https://example.supabase.co", "sb_publishable_test");
  assert.equal(typeof client.rpc, "function", "api.js calls client.rpc");
  assert.equal(typeof client.auth.verifyOtp, "function", "session.js redeems the ticket with verifyOtp");
  assert.equal(typeof client.auth.getSession, "function", "session.js restores a session on refresh");
  assert.equal(typeof client.auth.signOut, "function", "session.js signs out");
});

test("the pinned version and checksum in PROVENANCE.md still describe this file", async () => {
  const { createHash } = await import("node:crypto");
  const provenance = readFileSync(
    fileURLToPath(new URL("../../web/vendor/supabase-js/PROVENANCE.md", import.meta.url)),
    "utf8",
  );
  const actual = createHash("sha256").update(readFileSync(BUNDLE)).digest("hex");
  assert.ok(
    provenance.includes(actual),
    `PROVENANCE.md does not record this bundle's checksum.\nActual: ${actual}\nRe-vendor means updating the record too.`,
  );
});
