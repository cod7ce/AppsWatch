#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PROFILE="${1:-debug}"
if [[ "$PROFILE" == dev ]]; then
  PROFILE="debug"
fi
if [[ "$#" -gt 1 || ( "$PROFILE" != debug && "$PROFILE" != release ) ]]; then
  printf '%s\n' 'Usage: bash scripts/build-app.sh [debug|release]' >&2
  exit 1
fi
cd "$ROOT"
if [[ "$(uname -s)" != Darwin || "$(uname -m)" != arm64 ]]; then
  printf '%s\n' 'AppsWatch · ONES bundles currently require an Apple Silicon Mac.' >&2
  exit 1
fi

export MACOSX_DEPLOYMENT_TARGET=14.0
python3 -I "$ROOT/scripts/version.py" >/dev/null
APP_NAME="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleName' "$ROOT/Info.plist")"
EXECUTABLE="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$ROOT/Info.plist")"
SPARKLE_SDK="$(bash "$ROOT/scripts/fetch-sparkle.sh")"

swift build --package-path "$ROOT" -c "$PROFILE"
BIN_DIR="$(swift build --package-path "$ROOT" -c "$PROFILE" --show-bin-path)"

if [[ "$PROFILE" == release ]]; then
  OUTPUT_DIR="$ROOT/dist"
else
  OUTPUT_DIR="$ROOT/dist/development"
fi

mkdir -p "$OUTPUT_DIR"
STAGING="$(mktemp -d "$OUTPUT_DIR/.bundle.XXXXXX")"
DESTINATION="$OUTPUT_DIR/$APP_NAME.app"
PREVIOUS="$STAGING/previous.app"
cleanup() {
  if [[ -d "$PREVIOUS" && ! -e "$DESTINATION" ]]; then
    mv "$PREVIOUS" "$DESTINATION"
  fi
  rm -rf "$STAGING"
}
trap cleanup EXIT

APP="$STAGING/$APP_NAME.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Frameworks" "$APP/Contents/Resources"
cp "$BIN_DIR/AppsWatch" "$APP/Contents/MacOS/$EXECUTABLE"
cp "$BIN_DIR/appwatch" "$APP/Contents/MacOS/appwatch"
chmod 755 "$APP/Contents/MacOS/$EXECUTABLE" "$APP/Contents/MacOS/appwatch"
cp "$ROOT/Info.plist" "$APP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Add :AppsWatchBuildProfile string $PROFILE" "$APP/Contents/Info.plist"
if [[ ! -f "$ROOT/assets/AppIcon.icns" ]]; then
  printf '%s\n' 'Missing assets/AppIcon.icns.' >&2
  exit 1
fi
cp "$ROOT/assets/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"
if [[ -f "$ROOT/LICENSE" ]]; then
  cp "$ROOT/LICENSE" "$APP/Contents/Resources/LICENSE.txt"
fi

# Keep framework symlinks intact and never modify the SDK input.
/usr/bin/ditto "$SPARKLE_SDK/Sparkle.framework" "$APP/Contents/Frameworks/Sparkle.framework"
cp "$SPARKLE_SDK/LICENSE" "$APP/Contents/Resources/SPARKLE-LICENSE.txt"

if [[ "$(xcrun lipo -archs "$APP/Contents/MacOS/$EXECUTABLE")" != arm64 ]]; then
  printf '%s\n' 'Expected an arm64-only AppsWatch · ONES executable.' >&2
  exit 1
fi
if [[ "$(xcrun lipo -archs "$APP/Contents/MacOS/appwatch")" != arm64 ]]; then
  printf '%s\n' 'Expected an arm64-only appwatch CLI executable.' >&2
  exit 1
fi

# Sparkle's downloader runs sandboxed even though the host app is not sandboxed.
DOWNLOADER_ENTITLEMENTS="$STAGING/downloader-entitlements.plist"
python3 -I - "$DOWNLOADER_ENTITLEMENTS" <<'PY'
import plistlib
import sys

with open(sys.argv[1], "wb") as destination:
    plistlib.dump({"com.apple.security.app-sandbox": True,
                  "com.apple.security.network.client": True}, destination)
PY

IDENTITY="${CODE_SIGN_IDENTITY:-${SIGN_IDENTITY:--}}"
SIGNING_ARGS=(--force --sign "$IDENTITY")
if [[ "$IDENTITY" != - ]]; then
  SIGNING_ARGS+=(--options runtime --timestamp)
fi
sign_code() {
  case "$1" in
    */Downloader.xpc|*/Downloader.xpc/Contents/MacOS/Downloader)
      codesign "${SIGNING_ARGS[@]}" --entitlements "$DOWNLOADER_ENTITLEMENTS" "$1"
      ;;
    *)
      if codesign --display "$1" >/dev/null 2>&1; then
        codesign "${SIGNING_ARGS[@]}" --preserve-metadata=entitlements "$1"
      else
        codesign "${SIGNING_ARGS[@]}" "$1"
      fi
      ;;
  esac
}

# Thin and sign Mach-O leaves, then sign nested bundles from deepest to outermost.
while IFS= read -r -d '' FILE; do
  case "$(/usr/bin/file -b "$FILE")" in
    *Mach-O*)
      ARCHES="$(xcrun lipo -archs "$FILE")"
      if [[ " $ARCHES " != *" arm64 "* ]]; then
        printf '%s\n' "Missing arm64 architecture: $FILE" >&2
        exit 1
      fi
      if [[ "$ARCHES" != arm64 ]]; then
        xcrun lipo "$FILE" -thin arm64 -output "$FILE.thin"
        chmod "$(stat -f '%Lp' "$FILE")" "$FILE.thin"
        mv -f "$FILE.thin" "$FILE"
      fi
      sign_code "$FILE"
      ;;
  esac
done < <(find "$APP" -type f -print0)
while IFS= read -r -d '' BUNDLE; do
  sign_code "$BUNDLE"
done < <(find "$APP" -depth -type d \( -name '*.app' -o -name '*.xpc' -o -name '*.framework' \) -print0)

codesign --verify --deep --strict "$APP"
python3 -I "$ROOT/scripts/version.py" --bundle "$APP" >/dev/null

# Publish by rename on the same filesystem.
if [[ -e "$DESTINATION" ]]; then
  mv "$DESTINATION" "$PREVIOUS"
fi
mv "$APP" "$DESTINATION"
touch "$DESTINATION"
LSREGISTER=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
if [[ -x "$LSREGISTER" ]]; then
  "$LSREGISTER" -f "$DESTINATION" || printf '%s\n' 'Could not refresh the AppsWatch · ONES application registration.' >&2
fi
printf '%s\n' "Built: $DESTINATION ($PROFILE, arm64, signing identity: $IDENTITY)"
