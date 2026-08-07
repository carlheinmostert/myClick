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
vercel --prod

echo
echo "Verifying the passkey canary -- if this is not application/json, STOP."
curl -sSI https://myclick.camera/.well-known/apple-app-site-association | grep -i '^content-type'
echo "Live build:"
curl -sS https://myclick.camera/console/version.js
