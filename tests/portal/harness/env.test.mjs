import assert from "node:assert/strict";
import { test } from "node:test";
import { readFileSync } from "node:fs";
import { fileURLToPath } from "node:url";
import { hasStagingSecrets, optionalEnv } from "./env.mjs";

test("env.js ships as a no-op unless the E2E marker is set", () => {
  const path = fileURLToPath(new URL("../../../web/console/env.js", import.meta.url));
  const src = readFileSync(path, "utf8");
  assert.match(src, /__MYCLICK_PORTAL_E2E__/);
  assert.match(src, /__MYCLICK_PORTAL_TEST__/);
  const lines = src.split("\n").filter((l) => l.trim() && !l.trim().startsWith("//"));
  assert.ok(lines.length <= 8, `env.js should stay tiny; code lines=${lines.length}`);
});

test("index.html loads env.js before main.js", () => {
  const path = fileURLToPath(new URL("../../../web/console/index.html", import.meta.url));
  const html = readFileSync(path, "utf8");
  const envAt = html.indexOf('src="/console/env.js"');
  const mainAt = html.indexOf('src="/console/main.js"');
  assert.ok(envAt >= 0, "env.js script tag missing");
  assert.ok(mainAt > envAt, "env.js must load before main.js");
});

test("hasStagingSecrets is false when unset (CI smoke stays green)", () => {
  const prior = {
    u: process.env.PORTAL_SUPABASE_URL,
    k: process.env.PORTAL_SUPABASE_SERVICE_ROLE_KEY,
    e: process.env.PORTAL_ADMIN_EMAIL,
  };
  delete process.env.PORTAL_SUPABASE_URL;
  delete process.env.PORTAL_SUPABASE_SERVICE_ROLE_KEY;
  delete process.env.PORTAL_ADMIN_EMAIL;
  try {
    assert.equal(hasStagingSecrets(), false);
    assert.equal(optionalEnv("PORTAL_BASE_URL", "http://127.0.0.1:4177"), "http://127.0.0.1:4177");
  } finally {
    if (prior.u !== undefined) process.env.PORTAL_SUPABASE_URL = prior.u;
    else delete process.env.PORTAL_SUPABASE_URL;
    if (prior.k !== undefined) process.env.PORTAL_SUPABASE_SERVICE_ROLE_KEY = prior.k;
    else delete process.env.PORTAL_SUPABASE_SERVICE_ROLE_KEY;
    if (prior.e !== undefined) process.env.PORTAL_ADMIN_EMAIL = prior.e;
    else delete process.env.PORTAL_ADMIN_EMAIL;
  }
});
