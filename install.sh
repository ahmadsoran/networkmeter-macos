#!/usr/bin/env bash
set -euo pipefail

APP_NAME="NetworkMeter"
BUNDLE_ID="com.networkmeter.app"
REPO="${NETWORKMETER_REPO:-ahmadsoran/networkmeter-macos}"
REF="${NETWORKMETER_REF:-main}"

if [[ "$(uname -s)" != "Darwin" ]]; then
  echo "Error: $APP_NAME only supports macOS." >&2
  exit 1
fi

if [[ -n "${NETWORKMETER_INSTALL_DIR:-}" ]]; then
  INSTALL_DIR="$NETWORKMETER_INSTALL_DIR"
elif [[ -w "/Applications" ]]; then
  INSTALL_DIR="/Applications"
else
  INSTALL_DIR="$HOME/Applications"
fi

APP_DEST="$INSTALL_DIR/$APP_NAME.app"
LAUNCH_AGENTS_DIR="$HOME/Library/LaunchAgents"
PLIST_PATH="$LAUNCH_AGENTS_DIR/$BUNDLE_ID.plist"

TMP_DIR="$(mktemp -d)"
cleanup() {
  rm -rf "$TMP_DIR"
}
trap cleanup EXIT

SCRIPT_DIR=""
if [[ -n "${BASH_SOURCE[0]:-}" && -f "${BASH_SOURCE[0]}" ]]; then
  SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
fi

if [[ -n "$SCRIPT_DIR" && -f "$SCRIPT_DIR/Sources/NetworkMeter/main.swift" && -f "$SCRIPT_DIR/Resources/Info.plist" ]]; then
  SRC_DIR="$SCRIPT_DIR"
  echo "Installing $APP_NAME from local source..."
else
  echo "Downloading $APP_NAME ($REPO@$REF)..."
  TARBALL="$TMP_DIR/source.tar.gz"
  ARCHIVE_URL="https://github.com/$REPO/archive/refs/heads/$REF.tar.gz"
  if ! curl -fsSL "$ARCHIVE_URL" -o "$TARBALL"; then
    echo "Error: Failed to download $ARCHIVE_URL" >&2
    echo "If installing from a fork or custom repo, set NETWORKMETER_REPO=owner/repo." >&2
    exit 1
  fi
  tar -xzf "$TARBALL" -C "$TMP_DIR"
  SRC_DIR="$(find "$TMP_DIR" -mindepth 1 -maxdepth 1 -type d | head -n 1)"
  if [[ -z "$SRC_DIR" || ! -f "$SRC_DIR/Sources/NetworkMeter/main.swift" ]]; then
    echo "Error: Unexpected archive layout." >&2
    exit 1
  fi
fi

if ! command -v swiftc >/dev/null 2>&1; then
  echo "Error: swiftc not found. Install Xcode Command Line Tools first:" >&2
  echo "  xcode-select --install" >&2
  exit 1
fi

BUILD_OUT="$TMP_DIR/build"
APP_BUNDLE="$BUILD_OUT/$APP_NAME.app"
mkdir -p "$APP_BUNDLE/Contents/MacOS"
cp "$SRC_DIR/Resources/Info.plist" "$APP_BUNDLE/Contents/Info.plist"

ARCH="$(uname -m)"
SWIFT_TARGET="${ARCH}-apple-macos13.0"

echo "Compiling $APP_NAME ($SWIFT_TARGET)..."
swiftc \
  -O \
  -whole-module-optimization \
  -target "$SWIFT_TARGET" \
  -framework AppKit \
  -framework Foundation \
  "$SRC_DIR/Sources/NetworkMeter/main.swift" \
  -o "$APP_BUNDLE/Contents/MacOS/$APP_NAME"

chmod +x "$APP_BUNDLE/Contents/MacOS/$APP_NAME"
codesign --force --deep --sign - "$APP_BUNDLE" >/dev/null 2>&1 || true

# Stop any running instance before replacing bundle
launchctl bootout "gui/$(id -u)/$BUNDLE_ID" >/dev/null 2>&1 || true
pkill -x "$APP_NAME" >/dev/null 2>&1 || true
sleep 0.2

mkdir -p "$INSTALL_DIR"
rm -rf "$APP_DEST"
cp -R "$APP_BUNDLE" "$APP_DEST"

# Register LaunchAgent for login autostart
if [[ "${NETWORKMETER_NO_AUTOSTART:-0}" != "1" ]]; then
  mkdir -p "$LAUNCH_AGENTS_DIR"
  cat > "$PLIST_PATH" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>Label</key>
	<string>$BUNDLE_ID</string>
	<key>ProgramArguments</key>
	<array>
		<string>$APP_DEST/Contents/MacOS/$APP_NAME</string>
	</array>
	<key>RunAtLoad</key>
	<true/>
	<key>KeepAlive</key>
	<false/>
</dict>
</plist>
EOF
fi

echo "Starting $APP_NAME..."
open -a "$APP_DEST"

sleep 0.5
if pgrep -x "$APP_NAME" >/dev/null 2>&1; then
  echo "$APP_NAME installed to $APP_DEST and running in your menu bar."
else
  "$APP_DEST/Contents/MacOS/$APP_NAME" >/dev/null 2>&1 &
  disown || true
  echo "$APP_NAME installed to $APP_DEST and launched."
fi
