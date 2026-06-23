#!/bin/bash
# Build the SwiftPM executable and assemble a .app bundle (no Xcode required).
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

CONFIG="${1:-release}"
APP_NAME="ClaudeUsageNotch"
APP="$ROOT/build/$APP_NAME.app"

echo "==> swift build -c $CONFIG"
swift build -c "$CONFIG"

BIN="$(swift build -c "$CONFIG" --show-bin-path)/$APP_NAME"

echo "==> assembling $APP"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/$APP_NAME"
cp "$ROOT/Resources/Info.plist" "$APP/Contents/Info.plist"
[ -f "$ROOT/Resources/AppIcon.icns" ] && cp "$ROOT/Resources/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"

# Stable signing keeps the Keychain "Always Allow" valid across rebuilds.
# Set CODESIGN_IDENTITY to your self-signed code-signing cert name; defaults to ad-hoc.
IDENTITY="${CODESIGN_IDENTITY:--}"
echo "==> codesign (identity: $IDENTITY)"
codesign --force --sign "$IDENTITY" "$APP" || echo "   (codesign failed; app still runnable locally)"

echo "==> done: $APP"
echo "    run with: open \"$APP\"   (or: $APP/Contents/MacOS/$APP_NAME for logs)"
