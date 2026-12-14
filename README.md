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

## Install

```sh
scripts/bundle.sh
```

Builds the release binary, signs it ad hoc, installs `~/Applications/Disk Widget.app` and launches it.

## Settings

The gear button in the panel opens the settings window: base folder for the node_modules scan, warning and critical thresholds (GB, critical is kept below warning), refresh interval (10 to 300 s) and Open at login.

## Open at login

The toggle tries `SMAppService.mainApp.register()` first. If that throws (typical for an ad hoc signed app), it writes a LaunchAgent at `~/Library/LaunchAgents/dev.local.disk-widget.plist` (`RunAtLoad`, running the bundle's executable). Turning it off unregisters and removes the plist. If both fail, the settings window shows the error.

To see which mechanism is active:

- LaunchAgent: `ls ~/Library/LaunchAgents/dev.local.disk-widget.plist` and `launchctl list dev.local.disk-widget` (the plist loads at the next login).
- SMAppService: System Settings > General > Login Items, "Disk Widget" listed and on.

The toggle shows the real state (service status or plist present), not only the stored value.
