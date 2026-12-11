#!/bin/bash
# Builds "Mac Hub.app" into build/, signs it, and with --install puts it in
# ~/Applications and (re)starts it.
#
#   scripts/build-app.sh            build and sign only
#   scripts/build-app.sh --install  build, sign, install, restart app and helper
#
# Signing: uses the first "Apple Development" identity in the keychain, or
# MACHUB_SIGN_IDENTITY if set. A stable identity keeps macOS permissions (login
# items, notifications) across rebuilds. With no identity it falls back to ad hoc
# signing, which works but may ask for those permissions again after each build.
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION="0.1.0"
BUILD=$(git rev-list --count HEAD 2>/dev/null || echo 0)
APP="build/Mac Hub.app"
HELPER_LABEL="io.github.daniel-beachy.machub.awake"
MENU_LABEL="io.github.daniel-beachy.machub.menu"
APP_ID="io.github.daniel-beachy.machub"

echo "==> swift build (release)"
swift build -c release --product MacHub
swift build -c release --product MacHubAwake
BIN=$(swift build -c release --show-bin-path)

echo "==> assembling $APP"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Library/LaunchAgents" "$APP/Contents/Resources"
cp "$BIN/MacHub" "$BIN/MacHubAwake" "$APP/Contents/MacOS/"
sed -e "s/__VERSION__/$VERSION/" -e "s/__BUILD__/$BUILD/" Resources/Info.plist > "$APP/Contents/Info.plist"
cp "Resources/$HELPER_LABEL.plist" "Resources/$MENU_LABEL.plist" "$APP/Contents/Library/LaunchAgents/"
cp Resources/AppIcon.icns "$APP/Contents/Resources/"  # drawn by scripts/make-icon.swift
plutil -lint -s "$APP/Contents/Info.plist" "$APP/Contents/Library/LaunchAgents/$HELPER_LABEL.plist" \
  "$APP/Contents/Library/LaunchAgents/$MENU_LABEL.plist"

IDENTITY="${MACHUB_SIGN_IDENTITY:-}"
if [[ -z "$IDENTITY" ]]; then
  IDENTITY=$(security find-identity -v -p codesigning | awk -F'"' '/Apple Development/ {print $2; exit}')
fi
if [[ -z "$IDENTITY" ]]; then
  echo "warning: no Apple Development identity found; signing ad hoc"
  IDENTITY="-"
fi
echo "==> signing"
codesign --force --timestamp=none --options runtime --identifier "$HELPER_LABEL" \
  --sign "$IDENTITY" "$APP/Contents/MacOS/MacHubAwake"
codesign --force --timestamp=none --options runtime --identifier "$APP_ID" \
  --sign "$IDENTITY" "$APP"
codesign --verify --strict "$APP"
echo "built $APP ($VERSION, build $BUILD)"

if [[ "${1:-}" == "--install" ]]; then
  DEST="$HOME/Applications/Mac Hub.app"
  echo "==> installing to $DEST"
  DOMAIN="gui/$(id -u)"
  MENU_LOADED=false
  if launchctl print "$DOMAIN/$MENU_LABEL" >/dev/null 2>&1; then MENU_LOADED=true; fi
  # Without its launch agent yet, the menu app is quit by hand (the helper keeps
  # the Mac awake meanwhile). With it, kickstart below restarts it.
  if [[ "$MENU_LOADED" == false ]]; then pkill -x MacHub 2>/dev/null || true; fi
  mkdir -p "$HOME/Applications"
  rm -rf "$DEST"
  ditto "$APP" "$DEST"
  # Restart both processes on the new binaries; launchd keeps them alive.
  if launchctl print "$DOMAIN/$HELPER_LABEL" >/dev/null 2>&1; then
    launchctl kickstart -k "$DOMAIN/$HELPER_LABEL"
  fi
  if [[ "$MENU_LOADED" == true ]]; then
    launchctl kickstart -k "$DOMAIN/$MENU_LABEL"
  else
    # First install: the app loads its launch agent and hands over to launchd's copy.
    open "$DEST"
  fi
  echo "installed and started"
fi
