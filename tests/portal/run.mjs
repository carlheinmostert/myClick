#!/usr/bin/env node
// A19 portal E2E runner.
//
// Without staging secrets: runs harness smoke only (always CI-green).
// With PORTAL_SUPABASE_URL + SERVICE_ROLE_KEY + ADMIN_EMAIL: runs the live cases
// against the console (local static server by default).
//
// Usage:
//   cd tests/portal && npm install && npm test
//   PORTAL_*=... npm test

import { chromium } from "playwright-core";
import { spawn } from "node:child_process";
import { fileURLToPath } from "node:url";
import { dirname, join } from "node:path";

import { hasStagingSecrets, stagingConfig } from "./harness/env.mjs";
import { startStaticServer } from "./harness/static-server.mjs";
import { signIn } from "./harness/auth.mjs";
import { ensureTestOrganisation } from "./harness/org.mjs";
import { userRpc } from "./harness/db.mjs";

import * as signinOverview from "./cases/signin-overview.mjs";
import * as inviteMintRevoke from "./cases/invite-mint-revoke.mjs";
import * as licenceAllocateReturn from "./cases/licence-allocate-return.mjs";

const HERE = dirname(fileURLToPath(import.meta.url));
const CASES = [signinOverview, inviteMintRevoke, licenceAllocateReturn];

async function runSmoke() {
  return new Promise((resolve, reject) => {
    const child = spawn(
      process.execPath,
      ["--test", join(HERE, "harness", "env.test.mjs")],
      { stdio: "inherit" },
    );
    child.on("exit", (code) => {
      if (code === 0) resolve();
      else reject(new Error(`portal-e2e smoke failed with exit ${code}`));
    });
  });
}

async function runLive() {
  const cfg = stagingConfig();
  const useLocal = cfg.baseUrl.includes("127.0.0.1") || cfg.baseUrl.includes("localhost");
  let server = null;
  if (useLocal) {
    const port = Number(new URL(cfg.baseUrl).port || 4177);
    server = await startStaticServer({ port });
    console.log(`portal-e2e: serving web/ at ${server.baseUrl}`);
  }

  const browser = await chromium.launch({ headless: true });
  const results = [];
  try {
    for (const c of CASES) {
      const page = await browser.newPage();
      const started = Date.now();
      try {
        const detail = await c.run({
          page,
          signIn,
          ensureOrg: ensureTestOrganisation,
          adminEmail: cfg.adminEmail,
          baseUrl: cfg.baseUrl,
          userRpc,
        });
        results.push({ name: c.name, ok: true, ms: Date.now() - started, detail });
        console.log(`PASS ${c.name} (${Date.now() - started}ms)`);
      } catch (cause) {
        const msg = cause?.message || String(cause);
        if (msg.includes("SKIP_NO_SEATS")) {
          results.push({ name: c.name, ok: true, skipped: true, ms: Date.now() - started, msg });
          console.log(`SKIP ${c.name}: ${msg}`);
        } else {
          results.push({ name: c.name, ok: false, ms: Date.now() - started, msg });
          console.error(`FAIL ${c.name}: ${msg}`);
        }
      } finally {
        await page.close().catch(() => {});
      }
    }
  } finally {
    await browser.close().catch(() => {});
    if (server) await server.close().catch(() => {});
  }

  const failed = results.filter((r) => !r.ok);
  if (failed.length) {
    throw new Error(
      `portal-e2e: ${failed.length} case(s) failed: ${failed.map((f) => f.name).join(", ")}`,
    );
  }
  console.log(`portal-e2e: ${results.length} case(s) finished`);
}

await runSmoke();

if (!hasStagingSecrets()) {
  console.log(
    "portal-e2e: staging secrets unset — live cases not run. " +
      "Set PORTAL_SUPABASE_URL, PORTAL_SUPABASE_SERVICE_ROLE_KEY, PORTAL_ADMIN_EMAIL to run them.",
  );
  process.exit(0);
}

await runLive();
