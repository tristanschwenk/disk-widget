# Disk Widget

A macOS menu bar app that shows the free space on the startup disk.

Requires macOS 14 or later and the Xcode Command Line Tools (Swift 6).

## Build

```sh
swift build
```

## Test

```sh
scripts/test.sh
```

Use this script, not plain `swift test`: on Command Line Tools 27.x plain `swift test` fails with "plugin for module 'TestingMacros' not found". The script passes the plugin folder shipped with the tools.

## Run

```sh
swift run DiskWidget
```

Installation as a login item is not set up yet.
