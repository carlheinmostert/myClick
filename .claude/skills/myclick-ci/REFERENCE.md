# myClick CI/CD — reference & troubleshooting

The map for when a step in [SKILL.md](SKILL.md) trips. Most of this was learned the hard way bringing up the first-ever dev-flavour TestFlight deploy (2026-07-07) — every entry is a real failure with its real fix.

## Table of contents
1. [Cheat-sheet: IDs, paths, lanes](#cheat-sheet)
2. [The signing model](#signing-model)
3. [The six-layer archive peel (the map for prod)](#the-peel)
4. [Build config layout (Debug / Release / ReleaseDev)](#build-configs)
5. [Version & icon stamping](#stamping)
6. [TestFlight distribution traps](#distribution)
7. [The deploy-chain recipe](#deploy-chain)
8. [Read-only ASC API recipe](#asc-api)
9. [Porting the peel to prod](#prod-port)

---

## Cheat-sheet

| Thing | Value |
|-------|-------|
| Repo | `carlheinmostert/myClick` |
| Self-hosted runner | `chm-mac-mini` (ARM64; **not SSH-reachable**; must be awake) |
| Deploy workflow | `.github/workflows/ios-deploy.yml` (on staging) — tag `deploy-staging-*` → dev; push `main` → prod |
| Tag prefixes | `schema-check-*` = plan only · `apply-staging-*` = schema + edge functions, no app · `deploy-staging-*` = both, plus TestFlight |
| Edge functions | `Deploy edge functions` job — deploy-all from the repo root with `--project-ref` (so `supabase/config.toml` supplies per-function `verify_jwt`); CLI pinned `2.90.0`; staging ref asserted `gjwsgizrruxhviuffhqj`; does **not** gate the TestFlight upload |
| CI test check | `ios-ci.yml` → `Build & test (iOS simulator)` — PRs to staging/main only |
| Dev app (TestFlight) | `camera.myclick.ios.dev`, ASC id **6783680000** |
| Prod app (TestFlight) | `camera.myclick.ios`, ASC id **6783194176** |
| Dev internal tester group | name `Internal`, id **9775ca56-3ac1-47fa-8226-96ffa2d70a34** |
| App extensions | `…dev.StreamLiveActivity`, `…dev.NotificationService` (each its own bundle id + profile) |
| Fastlane lanes | `beta_dev` (dev, any branch) · `beta` (prod, `main`-gated) · `build_only_dev`/`upload_only_dev` |
| Dev build config | **`ReleaseDev`** (dev flavour) · `Release` (prod) · `Debug` (sim/CI test) |
| CI signing cert | Apple Distribution **V54LDP7RWZ** (CI-only) — SHA-1 `F2160FB8253C5D6CE7676D3E329BBC0796671D4F` |
| Laptop signing cert | **V768895Y7Y** — the laptop's; **never revoke** (team capped at 2 dist certs) |
| Staging Supabase | `gjwsgizrruxhviuffhqj` (migrations here) |
| Prod Supabase | `wmfunnzchykqkkeuqmev` — **HOLD, do not touch** |
| ASC creds (laptop) | `~/.config/myclick/asc.env` (`ASC_KEY_ID`/`ASC_ISSUER_ID`/`ASC_KEY_PATH`) — read-only API use |
| GH Actions secrets | `SIGNING_CERT_P12_BASE64`, `SIGNING_CERT_P12_PASSWORD`, `ASC_KEY_ID`, `ASC_ISSUER_ID`, `ASC_KEY_P8_BASE64` |
| Flaky-test issue | **#659** |

<a name="signing-model"></a>
## The signing model

The runner is not reachable, so signing is provisioned **at build time from encrypted GitHub Actions secrets**, not hand-installed:

1. The workflow imports the CI cert `.p12` into a **throwaway keychain** (create → import → `set-key-partition-list` → make default), and writes the ASC `.p8`. Both are torn down after the run.
2. It extracts the imported cert's **SHA-1** into `SIGNING_IDENTITY_SHA` (the runner's login keychain holds several certs sharing the CN "Apple Distribution: carl-hein Mostert (J9R837QRR6)", so signing-by-name is ambiguous — the SHA-1 disambiguates).
3. `sigh` mints the app-store provisioning profiles (one per bundle id: app + 2 extensions), named `"<bundle_id> AppStore"`.
4. The archive signs **manually**, pinned to the SHA-1 + the per-target profiles.

Distribution certs are **per-team, not per-app**, so the `.dev` app reuses the same cert; only the profile differs. Never let fastlane `cert` run on the keyless mini (it would mint a brand-new cert; Apple caps at 2). `MYCLICK_CI=1` skips `cert` and forces `sigh`.

<a name="the-peel"></a>
## The six-layer archive peel (the map for prod)

The dev archive failed six times, each a distinct layer. A Debug-simulator CI build validates **none** of these — only a real Release archive does. All six are fixed for **dev (`ReleaseDev`)**; **prod (`Release`) will hit every one on its first CI archive**.

| # | Symptom (log) | Cause | Fix | PR |
|---|---------------|-------|-----|-----|
| 1 | `SSL_read: unexpected eof while reading` at cert/sigh/upload | Runner's connection to developer.apple.com drops mid-request | `with_apple_retry` (5 tries, 20s) wraps every Apple call | #635 |
| 2 | `Found more than one code signing identity. Choosing the first one` → codesign fails on `.appex` | Login keychain has 2 certs with the same CN; auto signing picks the wrong one | Pin `CODE_SIGN_IDENTITY` to the CI cert's **SHA-1** (extracted in the workflow) + `CODE_SIGN_STYLE=Manual` + per-target `PROVISIONING_PROFILE_SPECIFIER` in `ReleaseDev` | #650 |
| 3 | `swift-crypto_Crypto … requires a development team` | The global identity makes SPM **resource bundles** evaluate signing; they don't inherit the app's team | Pass `DEVELOPMENT_TEAM=J9R837QRR6` in the archive xcargs | #652 |
| 4 | `… is automatically signed, but code signing identity … manually specified` | SPM bundles default to `CODE_SIGN_STYLE=Automatic`, clashing with the pinned identity | Add `CODE_SIGN_STYLE=Manual` to the global archive xcargs (bundles sign with identity+team, no profile) | #656 |
| 5 | altool: `CFBundleVersion is empty` | `ReleaseDev` wasn't in the three `configFiles` blocks mapping `BuildNumber.xcconfig`, so `CURRENT_PROJECT_VERSION` was unset | Add `ReleaseDev: MyClick/BuildNumber.xcconfig` to all 3 blocks (app + 2 extensions) | #657 |
| 6 | altool: `Missing required icon file` / `CFBundleIconName is missing` | `AppIcon-Dev` is generated at build time by `generate-dev-icon-badge.sh`, which only ran for `Debug` | Run it for `ReleaseDev` too (`Debug\|ReleaseDev`) | #658 |

Earlier related fix: the dev flavour originally overrode `PRODUCT_BUNDLE_IDENTIFIER` globally via xcargs, forcing one id onto the extensions (collision). Solved by the dedicated **`ReleaseDev`** build config where each target keeps its own `.dev` id + a `provision_all` helper that fetches all 3 profiles (#634).

<a name="build-configs"></a>
## Build config layout

`ios/project.yml` declares three configs: `Debug` (sim/CI test), `Release` (prod), **`ReleaseDev`** (dev flavour, based on release). `ReleaseDev` per target sets: the `.dev` bundle ids, `myclickdev` URL scheme, `myClick dev` display name, `MYCLICK_DEVELOPER`+`MYCLICK_STAGING` conditions, `AppIcon-Dev`, `APS_ENVIRONMENT=development`, `CODE_SIGN_STYLE=Manual` + `PROVISIONING_PROFILE_SPECIFIER`, and the `BuildNumber.xcconfig` `configFiles` mapping. `SWIFT_ACTIVE_COMPILATION_CONDITIONS` must be appended with `$(inherited)` (single-quoted so the shell doesn't expand it) — replacing it wipes swift-crypto's own `CRYPTO_IN_SWIFTPM` defines and breaks the C module.

<a name="stamping"></a>
## Version & icon stamping

- **Build number = git commit count**, stamped by `scripts/generate-build-info.sh` into `MyClick/BuildNumber.xcconfig` (`CURRENT_PROJECT_VERSION`) and `BuildInfo.swift`. Both are git-ignored + regenerated (`regenerate_project` runs the stamp then `xcodegen generate`). `CFBundleVersion = $(CURRENT_PROJECT_VERSION)` — never hardcode it. A config only picks it up if it's listed in that target's `configFiles` (peel #5).
- **Dev icon** = a build-number-badged variant of the prod 1024 icon, generated by `scripts/generate-dev-icon-badge.sh` into `AppIcon-Dev.appiconset/icon-1024.png`. Committed empty (just `Contents.json`); if the generator doesn't run for the archived config, the icon is empty and altool rejects it (peel #6).

<a name="distribution"></a>
## TestFlight distribution traps

**Uploading a build does NOT distribute it.** `upload_to_testflight` uploads the binary but attaches it to no group, so internal testers never see it. Two hard facts:
- A beta group's **`hasAccessToAllBuilds` is create-time-only** — `PATCH` returns `409 ENTITY_ERROR.ATTRIBUTE.NOT_ALLOWED`. You cannot retrofit an existing group to auto-receive all builds; either recreate it that way or attach each build.
- So `upload_only_dev` **attaches each build itself** after upload (`attach_latest_dev_build_to_internal_group`): mint an ES256 JWT, resolve the app (by bundle) + group (by name), then attach **the exact version just stamped** (read from `BuildNumber.xcconfig`, polled via `filter[version]`) — NOT "the newest build", because a fresh upload takes up to a minute to register and you'd attach the previous one (that bug: #660 attached 1482 instead of 1484; fixed to poll by exact version in #661). Best-effort + non-fatal: the binary is already uploaded, so a hiccup logs and the deploy still succeeds; attach by hand if needed.
- **A first-time internal tester must accept the emailed invite once** ("View in TestFlight"), signed in with their tester Apple ID. `usesNonExemptEncryption=false` is set in the Info.plist so there's **no export-compliance prompt** and **no Apple review** for internal builds.

Attach a build by hand (build already `VALID`):
```
POST /v1/betaGroups/9775ca56-3ac1-47fa-8226-96ffa2d70a34/relationships/builds
     {"data":[{"type":"builds","id":"<buildId>"}]}    → 204
```

<a name="deploy-chain"></a>
## The deploy-chain recipe

`gh pr checks --watch` and `gh run watch` are **flaky in this gh version** (they return early on a not-yet-registered check). **Poll `status`/`conclusion` in a loop** instead:
```bash
poll(){ for i in $(seq 1 75); do s=$(gh run view "$1" --repo carlheinmostert/myClick --json status,conclusion -q '.status+"/"+(.conclusion//"")'); case "$s" in completed/*) echo "$s"; return;; esac; sleep 20; done; }
```
Full chain for a promotion: wait for the CI check to **register** (poll until a run id exists), poll it to completion, **auto-re-run once** on failure (flaky guard), merge on green, then tag + poll the deploy. Verify the deploy log ends with `Successfully uploaded` + `Attached dev build …`.

<a name="asc-api"></a>
## Read-only ASC API recipe

No PyJWT/fastlane needed — sign an ES256 JWT directly. Python (uses `cryptography`) and Ruby (uses `OpenSSL`) both work; source `~/.config/myclick/asc.env` first. Pattern: header+payload `{iss,iat,exp:+900,aud:"appstoreconnect-v1"}`, ES256 over `header.payload`, signature is **raw r‖s (64 bytes)** not DER. Useful GETs:
- Builds: `/v1/builds?filter[app]=6783680000&sort=-uploadedDate&fields[builds]=version,processingState`
- A build's groups: `/v1/betaGroups/<gid>/builds` (the build→betaGroups relationship is not `GET_RELATED`-able — query from the group side)
- Groups + testers: `/v1/apps/6783680000/betaGroups` then `/v1/betaGroups/<gid>/betaTesters` (can't `include` on that path)

<a name="prod-port"></a>
## Porting the peel to prod

When wiring the `main` → prod auto-deploy (Mode 2), the prod `Release` config + `build_only`/`beta` lanes need the dev-flavour fixes applied to prod values:
1. **Signing** — pin `CODE_SIGN_IDENTITY` to the CI cert SHA-1 + `CODE_SIGN_STYLE=Manual` + `DEVELOPMENT_TEAM` in the prod archive xcargs; per-target `PROVISIONING_PROFILE_SPECIFIER` (`"camera.myclick.ios AppStore"`, `"…StreamLiveActivity AppStore"`, `"…NotificationService AppStore"`) in the `Release` config.
2. **Version** — `Release` already maps `BuildNumber.xcconfig` (peel #5 was ReleaseDev-only), so verify, don't assume.
3. **Icon** — prod uses `AppIcon` (a real committed 1024), not the generated dev badge, so peel #6 doesn't apply — but confirm `CFBundleIconName` resolves.
4. **Distribution** — prod's tester groups differ; wire a prod equivalent of the auto-attach or accept manual distribution.
5. Until this is done, **leave prod shipping from the laptop** (`fastlane beta`) and keep the `main`-push trigger guarded, or the first prod merge to main will fire a failing deploy.
