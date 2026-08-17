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

// THE ORDER THINGS HAPPENED IN, which the page state alone cannot tell you.
//
// A dialog found shut can be one that never opened, one that opened and was
// confirmed, or one that opened twice; a write that was refused can be the only
// write or the second of two. Those are different defects and they look identical in
// a state dump, so this records the two things that separate them: every open and
// close of a <dialog>, and every RPC the page issues, in order.
//
// It records the RPC NAME off the URL and nothing else -- no bodies, no headers, no
// tokens -- because this is printed into a public CI log.
function traceScript() {
  globalThis.__portalTrace = [];
  const at = () => `+${Math.round(performance.now())}ms`;
  const show = HTMLDialogElement.prototype.showModal;
  HTMLDialogElement.prototype.showModal = function () {
    globalThis.__portalTrace.push(`${at()} showModal(${this.id}) alreadyOpen=${this.open}`);
    try {
      return show.call(this);
    } catch (e) {
      globalThis.__portalTrace.push(`${at()} showModal(${this.id}) THREW ${e.name}`);
      throw e;
    }
  };
  addEventListener(
    "close",
    (event) => {
      const d = event.target;
      if (d instanceof HTMLDialogElement) {
        globalThis.__portalTrace.push(`${at()} close(${d.id}) returnValue=${d.returnValue}`);
      }
    },
    true,
  );
  const realFetch = globalThis.fetch;
  globalThis.fetch = function (input, init) {
    const url = String(typeof input === "string" ? input : input?.url ?? "");
    const rpc = url.match(/\/rest\/v1\/rpc\/([a-z_]+)/)?.[1];
    if (rpc) {
      // The PRODUCT a licence write asked for, and nothing else off the body. It is
      // one of three words and it is the thing that separates "the write was wrong"
      // from "the state was wrong"; the ids beside it are already in the state dump
      // and the token never leaves the header.
      let what = "";
      if (rpc.endsWith("_licence")) {
        try {
          const body = JSON.parse(String(init?.body ?? "{}"));
          what = ` product=${JSON.stringify(body.p_product)}`;
        } catch {
          what = " product=(unreadable)";
        }
      }
      globalThis.__portalTrace.push(`${at()} rpc ${rpc}${what}`);
    }
    return realFetch.call(this, input, init);
  };
}

// WHAT THE PAGE LOOKED LIKE WHEN THE CASE GAVE UP.
//
// A Playwright timeout says which locator it was waiting on and nothing about why
// the page disagreed -- "element is not visible" on a button that exists is the same
// sentence whether a dialog never opened, opened and closed, or opened somewhere off
// screen. Every one of those is a different defect, and telling them apart from a CI
// log was impossible until this existed.
//
// It reads only what the console already puts in the DOM: no screenshots to upload
// and nothing that could carry an address or a token into a public log. The
// notices are the console's own words to the administrator, which is exactly what a
// reader of this log needs.
async function pageState(page) {
  try {
    const state = await page.evaluate(() => {
      const dialog = (id) => {
        const d = document.getElementById(id);
        if (!d) return "absent";
        return `open=${d.open} contentBytes=${d.innerHTML.length} label=${
          d.querySelector("strong")?.textContent ?? "-"
        }`;
      };
      const notice = (id) => document.getElementById(id)?.innerText?.trim().slice(0, 200) || "";
      const rooms = ["screen-signin", "screen-picker", "screen-org", "admin-region", "members-room"]
        .map((id) => `${id}=${document.getElementById(id)?.hidden === false ? "shown" : "hidden"}`)
        .join(" ");
      // A35: what each row HOLDS is the pressed toggle, and a row holding nothing has
      // neither pressed -- so the rows are listed by group and the empty ones say
      // "none" rather than disappearing from the log, which is the state a failing
      // licence case most often needs to see.
      const held = new Map();
      for (const button of document.querySelectorAll("#member-rows button[data-licence]")) {
        const who = button.dataset.account ?? button.dataset.invitation ?? "?";
        if (!held.has(who)) held.set(who, "none");
        if (button.getAttribute("aria-pressed") === "true") held.set(who, button.dataset.product);
      }
      const licences = [...held].map(([who, product]) => `${who}:${product}`).join(" ");
      return [
        `  rooms: ${rooms}`,
        `  confirm-dialog: ${dialog("confirm-dialog")}`,
        `  invite-dialog: ${dialog("invite-dialog")}`,
        `  active element: ${document.activeElement?.tagName ?? "-"}`,
        `  checked licences: ${licences || "(none painted)"}`,
        `  members-notice: ${notice("members-notice")}`,
        `  dashboard-notice: ${notice("dashboard-notice")}`,
        `  trace:`,
        ...(globalThis.__portalTrace ?? ["    (not recorded)"]).slice(-40).map((l) => `    ${l}`),
      ].join("\n");
    });
    return `  page state at failure:\n${state}`;
  } catch (e) {
    return `  page state unavailable: ${e.message}`;
  }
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
  const traces = [];
  try {
    for (const c of CASES) {
      const page = await browser.newPage();
      await page.addInitScript(traceScript);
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
        // ANY SKIP_ MARKER, not one hard-coded name. A case skips when it hits a
        // condition on shared staging that it cannot fix and must not pretend it
        // did -- no spare seats, a seat held in another Organisation -- and each of
        // those is a different sentence with the same standing. Matching one name
        // meant the second such condition read as a failure of the console.
        if (/\bSKIP_[A-Z_]+\b/.test(msg)) {
          results.push({ name: c.name, ok: true, skipped: true, ms: Date.now() - started, msg });
          console.log(`SKIP ${c.name}: ${msg}`);
        } else {
          results.push({ name: c.name, ok: false, ms: Date.now() - started, msg });
          console.error(`FAIL ${c.name}: ${msg}`);
          console.error(await pageState(page));
        }
      } finally {
        // THE TRACE OF EVERY CASE, KEPT PAST ITS PAGE. Each case gets a fresh page
        // and closes it, so by the time one fails the earlier pages are gone --
        // and a write a LATER case is refused for can only have been made by an
        // EARLIER one. Collected here so the whole run can be read at once.
        traces.push({
          name: c.name,
          lines: await page.evaluate(() => globalThis.__portalTrace ?? []).catch(() => []),
        });
        await page.close().catch(() => {});
      }
    }
  } finally {
    await browser.close().catch(() => {});
    if (server) await server.close().catch(() => {});
  }

  const failed = results.filter((r) => !r.ok);
  if (failed.length) {
    // Every case's trace, in order, so a refusal in one can be read against what
    // the ones before it actually did.
    for (const t of traces) {
      console.error(`  trace ${t.name}:`);
      for (const line of t.lines) console.error(`    ${line}`);
    }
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
