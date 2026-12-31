#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

swift build -c release --product Octet
BIN_DIR="$(swift build -c release --show-bin-path)"
# Stage outside iCloud Drive, which may add FinderInfo before codesign runs.
STAGE="$(mktemp -d "$TMPDIR/Octet.XXXXXXXX")"
trap 'rm -rf "$STAGE"' EXIT
APP="$STAGE/Octet.app"
ICONSET="$PWD/.build/Octet.iconset"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" dist
swift Scripts/AppIcon.swift "$ICONSET"
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/Octet.icns"
install -m 755 "$BIN_DIR/Octet" "$APP/Contents/MacOS/Octet"
install -m 644 Resources/Info.plist "$APP/Contents/Info.plist"
plutil -lint "$APP/Contents/Info.plist"
codesign --force --sign - "$APP"
codesign --verify --strict --verbose=2 "$APP"
ditto -c -k --keepParent --norsrc "$APP" "$PWD/dist/Octet.zip"
ditto --norsrc "$APP" "$PWD/dist/Octet.app"
codesign --verify "$PWD/dist/Octet.app"
printf 'Built %s/dist/Octet.app and Octet.zip\n' "$PWD"
