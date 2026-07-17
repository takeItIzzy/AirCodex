#!/bin/zsh
set -euo pipefail

ROOT="${0:A:h:h}"
CONFIGURATION="${1:-release}"
SOURCE_APP="$ROOT/build/AirCodex.app"
DESTINATION="${AIRCODEX_INSTALL_PATH:-/Applications/AirCodex.app}"
DESTINATION_DIR="${DESTINATION:h}"
SKIP_LAUNCH="${AIRCODEX_SKIP_LAUNCH:-0}"
LSREGISTER="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"

if [[ "$CONFIGURATION" != "debug" && "$CONFIGURATION" != "release" ]]; then
  print -u2 "Usage: $0 [debug|release]"
  exit 2
fi

if [[ "$DESTINATION" != /* || "${DESTINATION:e}" != "app" ]]; then
  print -u2 "AIRCODEX_INSTALL_PATH must be an absolute .app path."
  exit 2
fi

if [[ ! -d "$DESTINATION_DIR" ]]; then
  print -u2 "Install directory does not exist: $DESTINATION_DIR"
  exit 2
fi

"$ROOT/scripts/build-app.sh" "$CONFIGURATION"
codesign --verify --deep --strict --verbose=2 "$SOURCE_APP"

if [[ ! -w "$DESTINATION_DIR" ]]; then
  print -u2 "Install directory is not writable: $DESTINATION_DIR"
  print -u2 "Run the install from an administrator account or choose AIRCODEX_INSTALL_PATH."
  exit 3
fi

TEMP_ROOT="$(mktemp -d "$DESTINATION_DIR/.aircodex-install.XXXXXX")"
STAGED_APP="$TEMP_ROOT/AirCodex.app"
BACKUP_APP="$TEMP_ROOT/Previous-AirCodex.app"

cleanup() {
  rm -rf "$TEMP_ROOT"
}
trap cleanup EXIT

ditto --noextattr --noqtn "$SOURCE_APP" "$STAGED_APP"
xattr -cr "$STAGED_APP"
codesign --verify --deep --strict --verbose=2 "$STAGED_APP"

if codesign -dvv "$STAGED_APP" 2>&1 | rg -q '^Signature=adhoc$'; then
  print -u2 "Warning: this build is ad-hoc signed; macOS may request permissions again after an update."
fi

if pgrep -x AirCodex >/dev/null 2>&1; then
  osascript -e 'tell application id "com.zhaoyuxuan.aircodex" to quit' >/dev/null 2>&1 || true
  for _ in {1..30}; do
    if ! pgrep -x AirCodex >/dev/null 2>&1; then
      break
    fi
    sleep 0.1
  done
fi

if pgrep -x AirCodex >/dev/null 2>&1; then
  pkill -TERM -x AirCodex
  for _ in {1..20}; do
    if ! pgrep -x AirCodex >/dev/null 2>&1; then
      break
    fi
    sleep 0.1
  done
fi

if pgrep -x AirCodex >/dev/null 2>&1; then
  print -u2 "AirCodex is still running; installation was not changed."
  exit 4
fi

HAD_PREVIOUS=0
if [[ -e "$DESTINATION" ]]; then
  if [[ ! -d "$DESTINATION" ]]; then
    print -u2 "Install destination exists but is not an app directory: $DESTINATION"
    exit 5
  fi
  mv "$DESTINATION" "$BACKUP_APP"
  HAD_PREVIOUS=1
fi

if ! mv "$STAGED_APP" "$DESTINATION"; then
  if (( HAD_PREVIOUS )); then
    mv "$BACKUP_APP" "$DESTINATION"
  fi
  print -u2 "Unable to install AirCodex; the previous app was restored."
  exit 6
fi

if ! codesign --verify --deep --strict --verbose=2 "$DESTINATION"; then
  rm -rf "$DESTINATION"
  if (( HAD_PREVIOUS )); then
    mv "$BACKUP_APP" "$DESTINATION"
  fi
  print -u2 "Installed app failed signature verification; the previous app was restored."
  exit 7
fi

if (( HAD_PREVIOUS )); then
  rm -rf "$BACKUP_APP"
fi

touch "$DESTINATION"
if [[ -x "$LSREGISTER" ]]; then
  "$LSREGISTER" -f "$DESTINATION" >/dev/null
fi

if [[ "$SKIP_LAUNCH" != "1" ]]; then
  open -na "$DESTINATION"
fi

print "$DESTINATION"
