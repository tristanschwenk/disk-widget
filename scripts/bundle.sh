#!/usr/bin/env bash
# Builds the release app bundle, installs it to ~/Applications and launches it.
set -euo pipefail

cd "$(dirname "$0")/.."

APP=$(scripts/build-app.sh)
DEST=~/Applications

pkill -x DiskWidget || true

mkdir -p "$DEST"
rm -rf "$DEST/Disk Widget.app"
ditto "$APP" "$DEST/Disk Widget.app"
open "$DEST/Disk Widget.app"
