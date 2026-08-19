// No help contract may sit under web/, because web/ is the Vercel deploy root.
// scripts/deploy-console.sh runs `cd web && vercel --prod`, so every file under
// that tree is uploaded and served. A contract is a build input to the contract
// system, not a web asset.
//
// This is not hypothetical and it is not a one-off. web/help/help-contract.yaml
// and web/join/help-contract.yaml both answered 200 with text/yaml on
// myclick.camera until 2026-08-18, handing out the internal source and test
// paths in their `evidence` blocks. They were moved under help-contracts/web/.
// A third, web/console/help-contract.yaml, was written on a branch cut BEFORE
// that move and merged AFTER it, so the assembled branch reinstated the same
// leak at a new path -- 220 lines and eight evidence blocks of internal paths --
// without a single conflict, because the two branches never touched a shared
// line. Git could not see it and no test looked.
//
// That is what this test is for. Every other check in the system is blind to
// WHERE a contract sits: contract_paths() discovers them with ROOT.rglob, so
// `validate` reports zero gaps wherever the file lives, and the projection is
// byte-identical either way. Placement is exactly the property nothing else
// asserts, so it is asserted here.
//
// It lives in tests/console/ because that suite runs on every PR
// (.github/workflows/console-tests.yml, pull_request with no branches filter).
// The subject is web/ rather than the console alone -- the same honest caveat
// no-external-requests.test.mjs carries, and for the same reason.

import { test } from "node:test";
import assert from "node:assert/strict";
import { mkdtempSync, mkdirSync, readdirSync, writeFileSync } from "node:fs";
import { join, relative } from "node:path";
import { tmpdir } from "node:os";
import { fileURLToPath } from "node:url";

const CONTRACT_NAME = "help-contract.yaml";
const WEB = fileURLToPath(new URL("../../web/", import.meta.url));
const REPO = fileURLToPath(new URL("../../", import.meta.url));

// Deliberately NOT the SKIP set from no-external-requests.test.mjs. That test
// skips help/ and api/ because a vendored Help snapshot may legitimately load a
// font and serverless code never runs in a browser. Neither excuse applies to a
// contract: a contract under web/help/ or web/api/ is served exactly as
// publicly as one under web/console/, so both are walked here.
//
// .vercel is the Vercel CLI's own link and config directory. It is git-ignored,
// so nothing in it can reach production through the repo, and it is absent on a
// fresh CI checkout. Skipped so a developer who has run a deploy locally does
// not get a red test for a file they never wrote.
const SKIP = new Set([".vercel"]);

function findContracts(root, dir = root, out = []) {
  for (const entry of readdirSync(dir, { withFileTypes: true })) {
    if (SKIP.has(entry.name)) continue;
    const full = join(dir, entry.name);
    if (entry.isDirectory()) findContracts(root, full, out);
    else if (entry.name === CONTRACT_NAME) out.push(full);
  }
  return out;
}

test("no help contract sits under web/, which is the deploy root", () => {
  const offenders = findContracts(WEB).map((file) => relative(REPO, file));

  const remedy = offenders
    .map((path) => `  git mv ${path} help-contracts/${path}`)
    .join("\n");

  assert.deepEqual(
    offenders,
    [],
    `A help contract is sitting in the Vercel deploy root:\n\n` +
      `${offenders.map((p) => `  ${p}`).join("\n")}\n\n` +
      `web/ is the deploy root -- scripts/deploy-console.sh runs ` +
      `\`cd web && vercel --prod\` -- so every file under it is uploaded and ` +
      `served publicly. A contract's evidence blocks name internal source and ` +
      `test paths, so publishing one hands out free reconnaissance against a ` +
      `product whose whole posture is that the company holding the servers ` +
      `learns as little as possible.\n\n` +
      `Hold it outside the deploy root instead, mirroring the paths it owns:\n` +
      `${remedy}\n\n` +
      `Nothing else needs to change. contract_paths() finds contracts anywhere ` +
      `in the repo, and owns globs and evidence paths resolve from the repo ` +
      `root rather than the contract's own directory -- so no owns glob goes ` +
      `dead, no inventory gap opens, and the projection stays byte-identical.`,
  );
});

test("the guard actually finds a contract nested under a deploy root", () => {
  // A guard that cannot fail is worthless, and this one spends most of its life
  // asserting an empty list. Prove the walk descends by giving it a tree that
  // does contain a contract -- built in a temp directory, so proving the guard
  // bites never puts a contract under the real web/ even for an instant.
  const root = mkdtempSync(join(tmpdir(), "help-contract-guard-"));
  mkdirSync(join(root, "console", "nested"), { recursive: true });
  writeFileSync(join(root, "console", "nested", CONTRACT_NAME), "id: sample\n");
  writeFileSync(join(root, "console", "views.js"), "// not a contract\n");

  const found = findContracts(root).map((file) => relative(root, file));

  assert.deepEqual(found, [join("console", "nested", CONTRACT_NAME)]);
});
