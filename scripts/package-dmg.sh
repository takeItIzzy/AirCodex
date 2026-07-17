#!/bin/zsh
set -euo pipefail

ROOT="${0:A:h:h}"
APP="$ROOT/build/AirCodex.app"
DMG="$ROOT/build/AirCodex-0.1.0.dmg"
TEMP_ROOT="$(mktemp -d /tmp/aircodex-dmg.XXXXXX)"
STAGING="$TEMP_ROOT/root"
TEMP_DMG="$TEMP_ROOT/AirCodex-0.1.0.dmg"
MOUNT="$TEMP_ROOT/mount"

cleanup() {
  if mount | rg -q "on $MOUNT "; then
    hdiutil detach "$MOUNT" >/dev/null || true
  fi
  rm -rf "$TEMP_ROOT"
}
trap cleanup EXIT

if [[ ! -d "$APP" ]]; then
  "$ROOT/scripts/build-app.sh" release >/dev/null
fi

mkdir -p "$STAGING"
ditto --noextattr --noqtn "$APP" "$STAGING/AirCodex.app"
ln -s /Applications "$STAGING/Applications"
xattr -cr "$STAGING/AirCodex.app"
codesign --verify --deep --strict --verbose=2 "$STAGING/AirCodex.app"

hdiutil create \
  -volname "AirCodex" \
  -srcfolder "$STAGING" \
  -ov \
  -format UDZO \
  "$TEMP_DMG"

mkdir -p "$MOUNT"
hdiutil attach -nobrowse -readonly -mountpoint "$MOUNT" "$TEMP_DMG" >/dev/null
codesign --verify --deep --strict --verbose=2 "$MOUNT/AirCodex.app"
hdiutil detach "$MOUNT" >/dev/null

install -m 644 "$TEMP_DMG" "$DMG"

print "$DMG"
