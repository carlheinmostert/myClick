# Vendored: @supabase/supabase-js

- **Version:** 2.111.0
- **Source:** https://cdn.jsdelivr.net/npm/@supabase/supabase-js@2/dist/umd/supabase.js
- **SHA-256:** `7396012594aa6d23bb373ebc25d1080bf3672fa847c3713f756520b40fd13453`
- **Size:** 210,547 bytes
- **Vendored on:** 2026-07-29

## Why this is here rather than on a CDN

The console must make no external request. A CDN reference would put a third
party in the path of an Organisation administrator's session, and would break
the property the marketing splash already holds. It would also mean a third
party could change the code running on `myclick.camera` without a commit.

`tests/console/no-external-requests.test.mjs` enforces this.

## Why the UMD build

It is one self-contained file with no imports of its own. The ESM build is a
tree of relative imports and cannot be vendored as a single file without a
bundler, and this repo has no build step.

The file is a top-level `var supabase = ...`, so in a browser it becomes
`window.supabase`. It must therefore be loaded as a **classic** script tag
before the module graph:

    <script src="../vendor/supabase-js/supabase.js"></script>
    <script type="module" src="main.js"></script>

Note this means it does not export under Node's CommonJS wrapper. To exercise it
outside a browser, evaluate it the way a browser does:

    node -e "require('node:vm').runInThisContext(require('node:fs').readFileSync('web/vendor/supabase-js/supabase.js','utf8')); console.log(typeof supabase.createClient)"

## Re-vendoring

**This file does not update itself and receives no security patches until
someone repeats the steps below.** It is third-party code sitting in the sign-in
path of a product whose whole pitch is auditability, so re-vendor when Supabase
publishes a security advisory, and read the diff rather than trusting the tag.

    curl -fsSL -o web/vendor/supabase-js/supabase.js \
      "https://cdn.jsdelivr.net/npm/@supabase/supabase-js@2/dist/umd/supabase.js"
    shasum -a 256 web/vendor/supabase-js/supabase.js
    curl -fsSI "https://cdn.jsdelivr.net/npm/@supabase/supabase-js@2/dist/umd/supabase.js" | grep -i '^x-jsd-version'
    node --test tests/console/*.test.mjs

Update the version, checksum, size and date above in the same commit.

**Use the glob, not the bare directory.** `node --test tests/console/` fails on
Node 24 with `Cannot find module .../tests/console` and reports `fail 1` — which
reads exactly like a broken suite rather than a mistyped command, and is how
somebody concludes the console tests are red when they are green.

`tests/console/vendored-sdk.test.mjs` asserts the four methods the console
depends on are still present, so a re-vendor that changes the surface fails
loudly instead of at sign-in.
