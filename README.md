# Disk Widget

A macOS menu bar app that shows the free space on the startup disk.

Requires macOS 14 or later and the Xcode Command Line Tools (Swift 6).

## Build

```sh
swift build
```

## Test

```sh
swift test -Xswiftc -plugin-path -Xswiftc /Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing
```

The plain `swift test` fails on Command Line Tools 27.x with "plugin for module 'TestingMacros' not found" (the swift-testing macro plugin is not found when the test target is compiled). The flag above points the compiler at the plugin folder shipped with the tools.

## Run

```sh
swift run DiskWidget
```

Installation as a login item is not set up yet.
