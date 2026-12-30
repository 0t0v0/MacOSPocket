#!/usr/bin/env bash
# Builds MacOSPocket for iPhone and exports an IPA (signed if DEVELOPMENT_TEAM is set,
# or an unsigned Payload/.ipa suitable for sideloading tools like AltStore/SideStore/Sideloadly).
#
# Run on macOS with Xcode 15+ installed:
#   DEVELOPMENT_TEAM=YOURTEAMID bash scripts/build_ipa.sh
#   UNSIGNED=1 bash scripts/build_ipa.sh
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP_DIR="$ROOT/App"
BUILD_DIR="$ROOT/build"
mkdir -p "$BUILD_DIR"

if [[ "$(uname -s)" != "Darwin" ]]; then
  echo "Building an iOS IPA requires macOS with Xcode installed." >&2
  exit 1
fi

if command -v xcodegen >/dev/null 2>&1; then
  echo "==> Regenerating MacOSPocket.xcodeproj via XcodeGen..."
  (cd "$APP_DIR" && xcodegen generate)
fi

if [[ "${UNSIGNED:-0}" == "1" ]]; then
  echo "==> Building unsigned Release .app for iphoneos..."
  xcodebuild -project "$APP_DIR/MacOSPocket.xcodeproj" \
    -scheme MacOSPocket \
    -configuration Release \
    -sdk iphoneos \
    -derivedDataPath "$BUILD_DIR/DerivedData" \
    CODE_SIGNING_ALLOWED=NO \
    CODE_SIGNING_REQUIRED=NO \
    CODE_SIGN_IDENTITY="" \
    clean build

  APP_PATH="$BUILD_DIR/DerivedData/Build/Products/Release-iphoneos/MacOSPocket.app"
  rm -rf "$BUILD_DIR/Payload" "$BUILD_DIR/MacOSPocket-unsigned.ipa"
  mkdir -p "$BUILD_DIR/Payload"
  cp -R "$APP_PATH" "$BUILD_DIR/Payload/"
  (cd "$BUILD_DIR" && zip -qry MacOSPocket-unsigned.ipa Payload)
  echo "==> Created unsigned IPA: $BUILD_DIR/MacOSPocket-unsigned.ipa"
  echo "    Install with AltStore, SideStore, or Sideloadly (no jailbreak or JIT required)."
else
  if [[ -z "${DEVELOPMENT_TEAM:-}" ]]; then
    echo "Set DEVELOPMENT_TEAM=<Apple Team ID> for a signed IPA, or run with UNSIGNED=1." >&2
    exit 1
  fi
  echo "==> Archiving signed Release build (Team: $DEVELOPMENT_TEAM)..."
  xcodebuild -project "$APP_DIR/MacOSPocket.xcodeproj" \
    -scheme MacOSPocket \
    -configuration Release \
    -destination "generic/platform=iOS" \
    -archivePath "$BUILD_DIR/MacOSPocket.xcarchive" \
    DEVELOPMENT_TEAM="$DEVELOPMENT_TEAM" \
    PRODUCT_BUNDLE_IDENTIFIER="${BUNDLE_ID:-com.macospocket.app}" \
    -allowProvisioningUpdates \
    clean archive

  echo "==> Exporting signed IPA..."
  xcodebuild -exportArchive \
    -archivePath "$BUILD_DIR/MacOSPocket.xcarchive" \
    -exportOptionsPlist "$APP_DIR/ExportOptions.plist" \
    -exportPath "$BUILD_DIR/export" \
    -allowProvisioningUpdates

  echo "==> Signed IPA exported under: $BUILD_DIR/export/"
fi
