#!/usr/bin/env bash
# Runs the test suite. Plain `swift test` fails on Command Line Tools 27.x because the swift-testing
# macro plugin is not found; this passes the plugin folder shipped with the tools. Extra arguments go to swift test.
set -euo pipefail

cd "$(dirname "$0")/.."
swift test -Xswiftc -plugin-path -Xswiftc /Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing "$@"
