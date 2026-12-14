#!/usr/bin/env bash
# Builds the release binary, wraps it in an app bundle, installs it to ~/Applications and launches it.
set -euo pipefail

cd "$(dirname "$0")/.."

swift build -c release

APP="build/Disk Widget.app"
DEST=~/Applications
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp .build/release/DiskWidget "$APP/Contents/MacOS/DiskWidget"

codesign --force --sign - --identifier dev.local.disk-widget "$APP"

pkill -x DiskWidget || true

mkdir -p "$DEST"
rm -rf "$DEST/Disk Widget.app"
ditto "$APP" "$DEST/Disk Widget.app"
open "$DEST/Disk Widget.app"
