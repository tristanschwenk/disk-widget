#!/usr/bin/env bash
# Builds the release app bundle at build/Disk Widget.app (signed ad hoc) and prints its path.
# --universal builds for Apple silicon and Intel and merges both with lipo.
set -euo pipefail

cd "$(dirname "$0")/.."

APP="build/Disk Widget.app"
BIN="$APP/Contents/MacOS/DiskWidget"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
cp Resources/Info.plist "$APP/Contents/Info.plist"

if [[ "${1:-}" == "--universal" ]]; then
    swift build -c release --triple arm64-apple-macosx14.0 --scratch-path .build/arm64 >&2
    swift build -c release --triple x86_64-apple-macosx14.0 --scratch-path .build/x86_64 >&2
    lipo -create .build/arm64/release/DiskWidget .build/x86_64/release/DiskWidget -output "$BIN"
else
    swift build -c release >&2
    cp .build/release/DiskWidget "$BIN"
fi

codesign --force --sign - --identifier dev.local.disk-widget "$APP"
echo "$APP"
