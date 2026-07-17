#!/bin/zsh
set -euo pipefail

ROOT="${0:A:h:h}"
APP="${1:-$ROOT/build/AirCodex.app}"
IDENTITY="${DEVELOPER_ID_APPLICATION:-}"
NOTARY_PROFILE="${NOTARY_PROFILE:-}"

if [[ -z "$IDENTITY" || -z "$NOTARY_PROFILE" ]]; then
  print -u2 "Set DEVELOPER_ID_APPLICATION and NOTARY_PROFILE before release signing."
  exit 2
fi

if [[ ! -d "$APP" ]]; then
  "$ROOT/scripts/build-app.sh" release >/dev/null
fi

TEMP_ROOT="$(mktemp -d /tmp/aircodex-notary.XXXXXX)"
STAGED_APP="$TEMP_ROOT/AirCodex.app"
ZIP="$TEMP_ROOT/AirCodex-notarization.zip"

cleanup() {
  rm -rf "$TEMP_ROOT"
}
trap cleanup EXIT

ditto --noextattr --noqtn "$APP" "$STAGED_APP"
xattr -cr "$STAGED_APP"
codesign \
  --force \
  --deep \
  --timestamp \
  --options runtime \
  --sign "$IDENTITY" \
  "$STAGED_APP/Contents/Frameworks/Sparkle.framework"
codesign \
  --force \
  --timestamp \
  --options runtime \
  --sign "$IDENTITY" \
  "$STAGED_APP"
codesign --verify --deep --strict --verbose=2 "$STAGED_APP"
spctl --assess --type execute --verbose=2 "$STAGED_APP"

ditto -c -k --keepParent "$STAGED_APP" "$ZIP"
xcrun notarytool submit "$ZIP" --keychain-profile "$NOTARY_PROFILE" --wait
xcrun stapler staple "$STAGED_APP"
xcrun stapler validate "$STAGED_APP"

rm -rf "$APP"
ditto --noextattr --noqtn "$STAGED_APP" "$APP"

print "$APP"
