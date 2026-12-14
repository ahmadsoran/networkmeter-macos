#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP_NAME="NetworkMeter"
BUILD_DIR="${1:-$ROOT_DIR/build}"
APP_BUNDLE="$BUILD_DIR/$APP_NAME.app"
CONTENTS_DIR="$APP_BUNDLE/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"

rm -rf "$APP_BUNDLE"
mkdir -p "$MACOS_DIR"

cp "$ROOT_DIR/Resources/Info.plist" "$CONTENTS_DIR/Info.plist"

ARCH="$(uname -m)"
SWIFT_TARGET="${ARCH}-apple-macos13.0"

echo "Building $APP_NAME ($SWIFT_TARGET)..."
swiftc \
  -O \
  -whole-module-optimization \
  -target "$SWIFT_TARGET" \
  -framework AppKit \
  -framework Foundation \
  "$ROOT_DIR/Sources/NetworkMeter/main.swift" \
  -o "$MACOS_DIR/$APP_NAME"

chmod +x "$MACOS_DIR/$APP_NAME"

# Ad-hoc sign so macOS allows immediate local launch without warnings
codesign --force --deep --sign - "$APP_BUNDLE" >/dev/null 2>&1 || true

echo "Built: $APP_BUNDLE"
