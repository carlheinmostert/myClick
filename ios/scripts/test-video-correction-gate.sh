#!/usr/bin/env bash
set -euo pipefail

# Runs the deterministic pre-device video-correction gate on an iOS Simulator.
# It never builds an installable archive and never installs to a physical device.
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
IOS_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
DESTINATION="${MYCLICK_SIMULATOR_DESTINATION:-platform=iOS Simulator,name=iPhone 17}"
DERIVED_DATA_PATH="${MYCLICK_VIDEO_CORRECTION_DERIVED_DATA:-${IOS_ROOT}/DerivedDataVideoCorrectionGate}"

cd "${IOS_ROOT}"
xcodegen generate
xcodebuild test \
  -project MyClick.xcodeproj \
  -scheme MyClick \
  -derivedDataPath "${DERIVED_DATA_PATH}" \
  -destination "${DESTINATION}" \
  -only-testing:MyClickTests/VideoCorrectionVerificationGateTests \
  -only-testing:MyClickTests/VideoShowAnywayScrubTests \
  -only-testing:MyClickTests/EmbeddedRenderMovieSurfaceTests \
  -only-testing:MyClickTests/VideoRenderWorkerTests
