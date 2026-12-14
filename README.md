# Disk Widget

A macOS menu bar app that shows the free space on the startup disk as a label. Its panel offers:

- one-click cleanup (after a confirmation) of the npm, yarn and pnpm caches, the Docker build cache, dangling images and stopped containers, Xcode DerivedData and the Homebrew cache;
- a list of Docker images, each deletable;
- a list of `node_modules` folders under a base folder, each deleted permanently (no Trash).

Docker volumes are never touched.

Requires macOS 14 or later and the Xcode Command Line Tools 27.x (Swift 6.4).

Leftover files from older Command Line Tools installs can break the build (`redefinition of module 'SwiftBridging'`, `extra argument 'swiftLanguageModes'`). If you see these errors, move the stale files aside.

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
scripts/bundle.sh
```

`swift run DiskWidget` also works, but without notifications (there is no app bundle).

## Install

```sh
scripts/bundle.sh
```

Builds the release binary, signs it ad hoc, installs `~/Applications/Disk Widget.app` and launches it.

## Settings

The gear button in the panel opens the settings window: base folder for the node_modules scan, warning and critical thresholds (GB, critical is kept below warning), refresh interval (10 to 300 s) and Open at login.

## Open at login

The toggle tries `SMAppService.mainApp.register()` first. If that throws (typical for an ad hoc signed app) or the status is not `.enabled` afterwards, it falls back to writing a LaunchAgent at `~/Library/LaunchAgents/dev.local.disk-widget.plist` (`RunAtLoad`, running the bundle's executable). Turning it off unregisters and removes the plist. If both fail, the settings window shows the error.

To see which mechanism is active:

- LaunchAgent: `ls ~/Library/LaunchAgents/dev.local.disk-widget.plist` and `launchctl list dev.local.disk-widget` (the plist loads at the next login).
- SMAppService: System Settings > General > Login Items, "Disk Widget" listed and on.

The toggle shows the real state (service status or plist present), not only the stored value.
