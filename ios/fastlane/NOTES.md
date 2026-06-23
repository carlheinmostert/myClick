# myClick — TestFlight / Fastlane notes

## Table of contents
1. [What this is](#what-this-is)
2. [One-time setup](#one-time-setup)
3. [Shipping a build](#shipping-a-build)
4. [Dev vs production flavours](#dev-vs-production-flavours)
5. [Testers](#testers)
6. [Build number](#build-number)
7. [Export compliance](#export-compliance)

## What this is

Fastlane automation so a TestFlight build is a single command and needs no Xcode
clicking and no Apple-ID 2FA. Auth is an App Store Connect API key.

Install fastlane with **Homebrew** (`brew install fastlane`) — it vendors its own Ruby.
Do NOT `bundle install` fastlane; the system Ruby (4.x) is too new for its gem set.

## One-time setup

1. App Store Connect → Users and Access → Integrations → App Store Connect API →
   generate a team key with the **App Manager** role. Download the `.p8` (one download
   only) and note the **Key ID** and **Issuer ID**.
2. Export, before running any lane:
   ```sh
   export ASC_KEY_ID=XXXXXXXXXX
   export ASC_ISSUER_ID=xxxxxxxx-xxxx-xxxx-xxxx-xxxxxxxxxxxx
   export ASC_KEY_PATH=/absolute/path/to/AuthKey_XXXXXXXXXX.p8
   export LANG=en_US.UTF-8 LC_ALL=en_US.UTF-8
   ```
3. Create the app record once in the App Store Connect UI (Apple does not allow app
   creation via the API key): Apps → + → New App → iOS → name `myClick` → bundle
   `camera.myclick.ios` → SKU `myclick-ios-001`.

Must run on a Mac signed into the developer account (team `J9R837QRR6`).

## Shipping a build

From `ios/`, on `main`:
```sh
fastlane beta
```
Regenerates the project, builds the Release configuration (production bundle), signs,
and uploads to TestFlight. `beta` refuses to run unless you are on `main`. Use
`build_only` / `upload_only` to run the two halves separately.

## Dev vs production flavours

Discriminated by **build configuration**, not branch:

| Configuration | Bundle ID | App name | Icon | Goes to |
|---|---|---|---|---|
| Debug | `camera.myclick.ios.dev` | myClick dev | AppIcon-Dev (red DEV banner) | device only (Xcode / cable) |
| Release | `camera.myclick.ios` | myClick | AppIcon | TestFlight / App Store |

The two bundle IDs mean a dev build and the real app coexist on one phone with separate
data, and the DEV-badged icon + name make them impossible to confuse. Production
TestFlight only ever comes from `main` via `fastlane beta` (enforced by the lane).

A third, locked-down flavour (public App Store, with `MYCLICK_DEVELOPER` compiled out —
see ADR-0004) is still to be added before public release.

## Testers

Added in the App Store Connect UI — fastlane 2.236's tester APIs are broken against the
current App Store Connect API (internal-group creation, the bulk-assign endpoint, and
external review submission all fail). It is a few clicks per tester:
- Internal (team members, instant): TestFlight → Internal Testing → group → add user.
- External (anyone, first build needs Apple Beta App Review ≈ hours): TestFlight →
  external group → add email → fill Test Information → Submit for Review.

## Build number

`CFBundleVersion` / the on-screen readout derive from the git commit count, stamped by
`scripts/generate-build-info.sh`. The build lanes run it before building (where git is
reachable); the in-build script phase is preserve-on-failure and
`ENABLE_USER_SCRIPT_SANDBOXING` is off, so the real count survives the archive sandbox.

## Export compliance

`ITSAppUsesNonExemptEncryption` is `false` in `project.yml` so TestFlight stops asking
each upload. **Provisional** — myClick uses E2EE for biometrics; the privacy lawyer must
confirm before external/public testing. If non-exempt, set it `true` and file the annual
self-classification report.
