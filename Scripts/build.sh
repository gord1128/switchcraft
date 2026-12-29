#!/bin/zsh
# Builds Switchcraft.app (Release) into build/Switchcraft.app.
#   Scripts/build.sh            # Release
#   Scripts/build.sh Debug      # Debug
#   Scripts/build.sh Release SETTING=value …   # extra build settings go to xcodebuild
set -euo pipefail
cd "$(dirname "$0")/.."
CONFIG="${1:-Release}"
shift $(( $# > 0 ? 1 : 0 ))

if command -v xcodegen >/dev/null; then
  xcodegen generate --quiet
fi

xcodebuild -project Switchcraft.xcodeproj -scheme Switchcraft -configuration "$CONFIG" \
  -derivedDataPath build/DerivedData "$@" build | grep -E '(error|warning): |BUILD (SUCCEEDED|FAILED)' || true

APP="build/DerivedData/Build/Products/$CONFIG/Switchcraft.app"
[[ -d "$APP" ]] || { echo "Build failed: $APP not found" >&2; exit 1; }
rm -rf build/Switchcraft.app
ditto "$APP" build/Switchcraft.app

# Sign with an Apple Development identity, or the local one from Scripts/setup-signing.sh: a stable
# identity keeps the Input Monitoring permission across rebuilds. Otherwise the ad-hoc signature stays.
IDENTITY=$(security find-identity -p codesigning "$HOME/Library/Keychains/login.keychain-db" 2>/dev/null \
  | awk '/"Apple Development: |"Switchcraft Local Signing"/ {print $2; exit}')
if [[ -n "$IDENTITY" ]]; then
  codesign --force --sign "$IDENTITY" build/Switchcraft.app/Contents/Frameworks/SwitchcraftCore.framework
  codesign --force --sign "$IDENTITY" build/Switchcraft.app
  codesign --verify --strict build/Switchcraft.app
  echo "Signed with $IDENTITY"
else
  echo "Ad-hoc signed (run Scripts/setup-signing.sh once to keep permissions across rebuilds)"
fi
echo "Built $(pwd)/build/Switchcraft.app"
