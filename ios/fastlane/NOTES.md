# myClick — TestFlight / Fastlane notes

## Table of contents
1. [What this is](#what-this-is)
2. [One-time setup](#one-time-setup)
3. [Shipping a build](#shipping-a-build)
4. [Bundle identifiers](#bundle-identifiers)
5. [Export compliance](#export-compliance)

## What this is

Fastlane automation so a TestFlight build is a single command and needs no Xcode
clicking and no Apple-ID 2FA. Auth is an App Store Connect API key.

## One-time setup

1. App Store Connect → Users and Access → Integrations → App Store Connect API →
   generate a team key with the **App Manager** role. Download the `.p8` (it can
   only be downloaded once) and note the **Key ID** and **Issuer ID**.
2. Put the `.p8` somewhere outside the repo (it is git-ignored either way) and
   export, before running any lane:
   ```sh
   export ASC_KEY_ID=XXXXXXXXXX
   export ASC_ISSUER_ID=xxxxxxxx-xxxx-xxxx-xxxx-xxxxxxxxxxxx
   export ASC_KEY_PATH=/absolute/path/to/AuthKey_XXXXXXXXXX.p8
   ```
3. Install tooling (from `ios/`): `bundle install` (needs Ruby + the Xcode
   command-line tools; `xcodegen` must be on PATH).
4. Create the App Store Connect record (once): `bundle exec fastlane create_app`.

## Shipping a build

From `ios/`:
```sh
bundle exec fastlane beta
```
This regenerates the Xcode project, builds the Release configuration (production
bundle), and uploads to TestFlight for internal testers. The build number is
stamped automatically from the git commit count.

Must run on a Mac signed into the developer account (automatic signing, team
`J9R837QRR6`).

## Bundle identifiers

- `camera.myclick.ios` — production. Used by the Release build, TestFlight, and
  the App Store.
- `camera.myclick.ios.dev` — Debug builds only (local device development), so a
  test build never collides with the real app or its TestFlight build on the
  same phone.

## Export compliance

`ITSAppUsesNonExemptEncryption` is set to `false` in `project.yml`
(`info.properties`) so TestFlight does not ask the encryption question on every
upload. This is a **provisional** exemption call — myClick uses E2EE for
biometrics. The privacy lawyer must confirm before external/public testing; if
ruled non-exempt, set it to `true` and file the annual self-classification report.
