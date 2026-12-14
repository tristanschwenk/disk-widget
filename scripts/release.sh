#!/usr/bin/env bash
# Publishes the version in Resources/Info.plist as a GitHub release.
#
# Before running: set CFBundleShortVersionString (and bump CFBundleVersion) in
# Resources/Info.plist, add a "## [<version>] - <date>" section to CHANGELOG.md,
# commit both on main and push.
#
# The script checks the tree, runs the tests, builds a universal app, zips it,
# tags v<version>, pushes the tag and creates the release with the changelog
# section as notes and the zip and its SHA-256 as downloads.
set -euo pipefail

cd "$(dirname "$0")/.."

fail() { echo "release: $*" >&2; exit 1; }

VERSION=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" Resources/Info.plist)
TAG="v$VERSION"

[[ "$(git branch --show-current)" == "main" ]] || fail "run from main"
[[ -z "$(git status --porcelain)" ]] || fail "working tree not clean"
git fetch -q origin main
[[ "$(git rev-parse HEAD)" == "$(git rev-parse origin/main)" ]] || fail "main differs from origin/main: push or pull first"
git rev-parse -q --verify "refs/tags/$TAG" >/dev/null && fail "tag $TAG already exists"

# Notes: the CHANGELOG section of this version, without its heading.
NOTES=$(awk -v v="$VERSION" '
    $0 ~ "^## \\[" v "\\]" { on = 1; next }
    on && /^## \[/ { exit }
    on && /^\[[^]]+\]: / { exit }
    on { print }
' CHANGELOG.md)
[[ -n "${NOTES//[[:space:]]/}" ]] || fail "CHANGELOG.md has no section for [$VERSION]"

scripts/test.sh

APP=$(scripts/build-app.sh --universal)
ZIP="build/Disk-Widget-$VERSION.zip"
rm -f "$ZIP"
ditto -c -k --keepParent "$APP" "$ZIP"
(cd build && shasum -a 256 "$(basename "$ZIP")" > "$(basename "$ZIP").sha256")

git tag -a "$TAG" -m "Disk Widget $VERSION"
git push -q origin "$TAG"

INSTALL_NOTE='
### Install

1. Download `Disk-Widget-'"$VERSION"'.zip` below and unzip it.
2. Move `Disk Widget.app` to `Applications`.
3. The app is not notarized. The first time, open it, then go to System Settings > Privacy & Security and click **Open Anyway**. Or run once: `xattr -dr com.apple.quarantine "/Applications/Disk Widget.app"`.

Requires macOS 14 or later. Universal: Apple silicon and Intel.'

env -u GITHUB_TOKEN -u GH_TOKEN gh release create "$TAG" "$ZIP" "$ZIP.sha256" \
    --title "Disk Widget $VERSION" \
    --notes "$NOTES
$INSTALL_NOTE"
