#!/usr/bin/env bash
# Deploy web/ to production, stamping the build so what is on screen can be
# matched to a commit.
#
# The stamp is generated here rather than committed, so deploying never dirties
# the working tree and the repo never carries a number that drifts from reality.
# web/console/version.js is git-ignored; when it is absent -- opening the page
# from a local server without running this script -- the console shows "dev".
#
# Build number is the commit count, the same convention the iOS app uses.

set -euo pipefail

cd "$(dirname "$0")/.."

if [ -n "$(git status --porcelain -- web/ supabase/ 2>/dev/null)" ]; then
  echo "Refusing to deploy: web/ or supabase/ has uncommitted changes."
  echo "Commit them first, so the stamped SHA describes what actually ships."
  git status --short -- web/ supabase/
  exit 1
fi

BUILD="$(git rev-list --count HEAD)"
SHA="$(git rev-parse --short HEAD)"
WHEN="$(date -u '+%Y-%m-%d %H:%M UTC')"

cat > web/console/version.js <<EOF
window.__CONSOLE_BUILD = { build: "${BUILD}", sha: "${SHA}", deployed: "${WHEN}" };
EOF

echo "Stamping build ${BUILD} (${SHA}) deployed ${WHEN}"

cd web

# PIN THE PROJECT. myclick.camera is served by the `myclick-web` Vercel project,
# and .vercel/ is git-ignored -- so a fresh worktree has no link and `vercel
# --prod` will happily deploy to a DIFFERENT project. That is not hypothetical:
# on 2026-08-08 this script, run from a clean worktree, put a production
# deployment on the unrelated `web` project. It reported success, the canary
# passed, and the live build never changed -- because the domain was never
# involved. Linking is idempotent, so this costs nothing when already linked.
vercel link --project "${VERCEL_PROJECT:-myclick-web}" --yes

vercel --prod

echo
echo "Verifying the passkey canary -- if this is not application/json, STOP."
curl -sSI https://myclick.camera/.well-known/apple-app-site-association | grep -i '^content-type'

# The live build must be the one we just stamped. Without this the script can
# report a clean deploy that went somewhere else entirely -- exactly what
# happened above, where the only symptom was an unchanged build number in
# output nobody was reading closely.
echo "Live build:"
LIVE="$(curl -sS "https://myclick.camera/console/version.js?cachebust=$(date +%s)")"
echo "${LIVE}"
if ! printf '%s' "${LIVE}" | grep -q "\"${SHA}\""; then
    echo
    echo "DEPLOY DID NOT LAND. Expected sha ${SHA}, and myclick.camera is serving"
    echo "something else. Check which Vercel project the deployment went to before"
    echo "re-running -- a success message here means nothing on its own."
    exit 1
fi
echo "Confirmed: myclick.camera is serving ${SHA}."
