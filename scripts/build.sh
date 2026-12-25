#!/bin/bash
# Build the Mac app. Needs Xcode 26 or newer and xcodegen (brew install xcodegen).
#   scripts/build.sh            Release build
#   scripts/build.sh Debug      Debug build, the one scripts/shot.sh captures
# Set DEVELOPMENT_TEAM to sign with your own Apple Development certificate.
set -euo pipefail
cd "$(dirname "$0")/../App"
CONFIG="${1:-Release}"
command -v xcodegen >/dev/null || { echo "xcodegen is missing. Run: brew install xcodegen" >&2; exit 1; }
SIGN=()
if [ -n "${DEVELOPMENT_TEAM:-}" ]; then
  SIGN=(CODE_SIGN_IDENTITY="Apple Development" DEVELOPMENT_TEAM="$DEVELOPMENT_TEAM")
fi
xcodegen generate --quiet
xcodebuild -project SlopBeGone.xcodeproj -scheme SlopBeGone -configuration "$CONFIG" \
  -derivedDataPath ../.build/xcode build -quiet ${SIGN[@]+"${SIGN[@]}"}
echo "Built: $(cd .. && pwd)/.build/xcode/Build/Products/$CONFIG/Slop Be Gone.app"
