#!/bin/zsh
set -euo pipefail

ROOT="${0:A:h:h}"
CONFIGURATION="${1:-release}"
OUTPUT_DIR="$ROOT/build"
FINAL_APP="$OUTPUT_DIR/AirCodex.app"
SIGNING_IDENTITY="${AIRCODEX_SIGNING_IDENTITY:-}"
if [[ -z "$SIGNING_IDENTITY" ]]; then
  SIGNING_IDENTITY="$(
    security find-identity -v -p codesigning 2>/dev/null \
      | sed -n 's/.*"\(Apple Development:.*\)"/\1/p' \
      | head -n 1
  )"
fi
SIGNING_IDENTITY="${SIGNING_IDENTITY:--}"
TEMP_ROOT="$(mktemp -d /tmp/aircodex-app.XXXXXX)"
APP="$TEMP_ROOT/AirCodex.app"

cleanup() {
  rm -rf "$TEMP_ROOT"
}
trap cleanup EXIT

cd "$ROOT"
if [[ "$CONFIGURATION" == "release" ]]; then
  ARM_SCRATCH="$ROOT/.build/aircodex-arm64"
  INTEL_SCRATCH="$ROOT/.build/aircodex-x86_64"
  ARM_TRIPLE="arm64-apple-macosx14.0"
  INTEL_TRIPLE="x86_64-apple-macosx14.0"

  ARM_BIN_DIR="$(swift build -c release --scratch-path "$ARM_SCRATCH" --triple "$ARM_TRIPLE" --product AirCodex --show-bin-path)"
  INTEL_BIN_DIR="$(swift build -c release --scratch-path "$INTEL_SCRATCH" --triple "$INTEL_TRIPLE" --product AirCodex --show-bin-path)"
  swift build -c release --scratch-path "$ARM_SCRATCH" --triple "$ARM_TRIPLE" --product AirCodex
  swift build -c release --scratch-path "$INTEL_SCRATCH" --triple "$INTEL_TRIPLE" --product AirCodex
  BIN_DIR="$ARM_BIN_DIR"
else
  BIN_DIR="$(swift build -c "$CONFIGURATION" --product AirCodex --show-bin-path)"
  swift build -c "$CONFIGURATION" --product AirCodex
fi

mkdir -p "$OUTPUT_DIR"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$APP/Contents/Frameworks"
if [[ "$CONFIGURATION" == "release" ]]; then
  lipo -create "$ARM_BIN_DIR/AirCodex" "$INTEL_BIN_DIR/AirCodex" -output "$APP/Contents/MacOS/AirCodex"
  chmod 755 "$APP/Contents/MacOS/AirCodex"
else
install -m 755 "$BIN_DIR/AirCodex" "$APP/Contents/MacOS/AirCodex"
fi
install -m 644 "$ROOT/Config/Info.plist" "$APP/Contents/Info.plist"
install -m 644 "$ROOT/Sources/AirCodexApp/Resources/AirCodex.icns" "$APP/Contents/Resources/AirCodex.icns"
install -m 644 "$ROOT/Sources/AirCodexApp/Resources/air75-v3-black-clean-plate.png" "$APP/Contents/Resources/air75-v3-black-clean-plate.png"

if [[ -d "$BIN_DIR/Sparkle.framework" ]]; then
  ditto --noextattr --noqtn "$BIN_DIR/Sparkle.framework" "$APP/Contents/Frameworks/Sparkle.framework"
fi

if [[ -n "${AIRCODEX_APPCAST_URL:-}" ]]; then
  plutil -replace SUFeedURL -string "$AIRCODEX_APPCAST_URL" "$APP/Contents/Info.plist" 2>/dev/null \
    || plutil -insert SUFeedURL -string "$AIRCODEX_APPCAST_URL" "$APP/Contents/Info.plist"
fi
if [[ -n "${AIRCODEX_SPARKLE_PUBLIC_KEY:-}" ]]; then
  plutil -replace SUPublicEDKey -string "$AIRCODEX_SPARKLE_PUBLIC_KEY" "$APP/Contents/Info.plist" 2>/dev/null \
    || plutil -insert SUPublicEDKey -string "$AIRCODEX_SPARKLE_PUBLIC_KEY" "$APP/Contents/Info.plist"
fi

if ! otool -l "$APP/Contents/MacOS/AirCodex" | rg -q '@executable_path/../Frameworks'; then
  install_name_tool -add_rpath '@executable_path/../Frameworks' "$APP/Contents/MacOS/AirCodex"
fi

plutil -lint "$APP/Contents/Info.plist"
xattr -cr "$APP"
codesign \
  --force \
  --sign "$SIGNING_IDENTITY" \
  --options runtime \
  --entitlements "$ROOT/Config/AirCodex-AdHoc.entitlements" \
  "$APP"
codesign --verify --deep --strict --verbose=2 "$APP"
file "$APP/Contents/MacOS/AirCodex"

rm -rf "$FINAL_APP"
ditto --noextattr --noqtn "$APP" "$FINAL_APP"
xattr -cr "$FINAL_APP"
codesign --verify --deep --strict --verbose=2 "$FINAL_APP"
print "$FINAL_APP"
