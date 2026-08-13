#!/usr/bin/env node
// Install Chromium for playwright-core. Fails loud when the download cannot
// complete — a missing browser must not become a silent skip later.
import { execFileSync } from "node:child_process";
import { createRequire } from "node:module";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";

const require = createRequire(import.meta.url);
let cli;
try {
  // playwright-core does not export "./cli" via package exports; resolve the
  // package root and use cli.js (the bin target) directly.
  const pkg = dirname(require.resolve("playwright-core/package.json"));
  cli = join(pkg, "cli.js");
} catch (cause) {
  console.error("install-browser: playwright-core is not installed:", cause.message);
  process.exit(1);
}

const cwd = dirname(fileURLToPath(import.meta.url));
try {
  execFileSync(process.execPath, [cli, "install", "chromium"], {
    cwd,
    stdio: "inherit",
    env: process.env,
  });
} catch (cause) {
  console.error("install-browser: chromium install failed");
  process.exit(cause.status ?? 1);
}
