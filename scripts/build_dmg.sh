#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

echo "==> 1. Generating Xcode project via XcodeGen"
if command -v xcodegen >/dev/null 2>&1; then
  xcodegen generate --spec project.yml
elif [[ ! -d "TidyMac.xcodeproj" ]]; then
  echo "ERROR: xcodegen is not installed and TidyMac.xcodeproj does not exist." >&2
  exit 1
fi

echo "==> 2. Building Release TidyMac.app"
rm -rf ./build
xcodebuild \
  -project TidyMac.xcodeproj \
  -scheme TidyMac \
  -configuration Release \
  -derivedDataPath ./build \
  clean build

APP_PATH="./build/Build/Products/Release/TidyMac.app"
if [[ ! -d "$APP_PATH" ]]; then
  echo "ERROR: Expected built bundle at $APP_PATH" >&2
  exit 1
fi

echo "==> 3. Ad-hoc signing TidyMac.app and verifying signature"
codesign --force --deep --sign - "$APP_PATH"
codesign --verify --deep --strict --verbose=2 "$APP_PATH"

echo "==> 4. Staging TidyMac.app and Applications symlink for DMG"
STAGING_DIR="$(mktemp -d "${TMPDIR:-/tmp}/tidymac-dmg-stage.XXXXXX")"
cleanup() {
  rm -rf "$STAGING_DIR"
}
trap cleanup EXIT

cp -R "$APP_PATH" "$STAGING_DIR/TidyMac.app"
ln -s /Applications "$STAGING_DIR/Applications"

DMG_PATH="$ROOT_DIR/TidyMac.dmg"
rm -f "$DMG_PATH"

echo "==> 5. Creating compressed UDZO disk image: $DMG_PATH"
hdiutil create \
  -volname "AgentTidy" \
  -srcfolder "$STAGING_DIR" \
  -ov \
  -format UDZO \
  "$DMG_PATH"

echo "==> 6. Verifying TidyMac.dmg mounts cleanly and contains expected items"
MOUNT_POINT="$(mktemp -d "${TMPDIR:-/tmp}/tidymac-dmg-verify.XXXXXX")"
hdiutil attach "$DMG_PATH" -mountpoint "$MOUNT_POINT" -nobrowse -readonly

ls -la "$MOUNT_POINT"
if [[ ! -d "$MOUNT_POINT/TidyMac.app" ]]; then
  echo "ERROR: TidyMac.app missing inside mounted TidyMac.dmg!" >&2
  hdiutil detach "$MOUNT_POINT" -force || true
  rmdir "$MOUNT_POINT" || true
  exit 1
fi

if [[ ! -L "$MOUNT_POINT/Applications" ]]; then
  echo "ERROR: Applications symlink missing inside mounted TidyMac.dmg!" >&2
  hdiutil detach "$MOUNT_POINT" -force || true
  rmdir "$MOUNT_POINT" || true
  exit 1
fi

hdiutil detach "$MOUNT_POINT"
rmdir "$MOUNT_POINT"

echo "==> SUCCESS: Verified $DMG_PATH ($(du -h "$DMG_PATH" | awk '{print $1}'))"
