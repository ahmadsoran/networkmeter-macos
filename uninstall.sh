#!/usr/bin/env bash
set -euo pipefail

APP_NAME="NetworkMeter"
BUNDLE_ID="com.networkmeter.app"
PLIST_PATH="$HOME/Library/LaunchAgents/$BUNDLE_ID.plist"

echo "Stopping $APP_NAME..."
launchctl bootout "gui/$(id -u)/$BUNDLE_ID" >/dev/null 2>&1 || true
pkill -x "$APP_NAME" >/dev/null 2>&1 || true

if [[ -f "$PLIST_PATH" ]]; then
  rm -f "$PLIST_PATH"
  echo "Removed LaunchAgent: $PLIST_PATH"
fi

for dir in "${NETWORKMETER_INSTALL_DIR:-}" "/Applications" "$HOME/Applications"; do
  if [[ -n "$dir" && -d "$dir/$APP_NAME.app" ]]; then
    rm -rf "$dir/$APP_NAME.app"
    echo "Removed app: $dir/$APP_NAME.app"
  fi
done

echo "$APP_NAME uninstalled."
