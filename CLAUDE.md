# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

Disk Widget is a macOS 14+ menu bar app (SwiftUI `MenuBarExtra`, Swift package, no Xcode project). It shows free disk space and lets the user clean caches, Docker images, git worktrees and `node_modules` folders. See README.md for user-facing behaviour.

## Commands

```sh
swift build                                   # debug build
scripts/test.sh                               # all tests
scripts/test.sh --filter SafeDeleteTests      # one suite (extra args go to swift test)
scripts/test.sh --filter SafeDeleteTests/deletesValidFolder   # one test
scripts/build-app.sh [--universal]            # release bundle at build/Disk Widget.app, signed ad hoc
scripts/bundle.sh                             # build, install to ~/Applications, relaunch
```

- The toolchain is Command Line Tools 27.x (Swift 6.4), not full Xcode. Never use plain `swift test`: it fails with "plugin for module 'TestingMacros' not found". `scripts/test.sh` passes the plugin path.
- The SwiftUI macro plugin is missing from the Command Line Tools, so SwiftUI macros (for example `#Preview`) do not build. `DiskWidgetApp` holds its models as plain `let` for this reason.
- `swift run DiskWidget` works but has no notifications (no app bundle).
- Tests use swift-testing (`import Testing`, `@Suite`, `@Test`), not XCTest.
- The package uses `swiftLanguageModes: [.v5]`.

## Architecture

Three targets (`Package.swift`):

- `Sources/DiskWidgetCore`: all logic, no UI. Every external tool call goes through the `CommandRunning` protocol (`CommandRunner.swift`). `ProcessRunner` resolves tools on `toolSearchPath(home:)` (Homebrew, newest nvm Node, system dirs), because an app launched from Finder has no shell PATH. Tests inject fake runners (`FakeRunner` in the test files) and use fixtures in `Tests/Fixtures/` for Docker JSON output. This target is the only one under test.
- `Sources/DiskWidgetCore/MCP/`: the MCP server logic (protocol handling, `MCPContext`, read and cleanup tools). The cleanup tools reuse the panel's guards.
- `Sources/DiskWidgetMCP`: `disk-widget-mcp`, a stdio executable bundled in `Contents/MacOS/`. It reads settings through `UserDefaults(suiteName: SettingsKey.domain)`, since it is not the app process. stdout carries only protocol lines.
- `Sources/DiskWidget`: the SwiftUI app. `AppModel` (`@MainActor @Observable`) owns all state and runs the core functions in detached tasks. Each panel section has its own view file. `SettingsKey` holds the `UserDefaults` keys and defaults; `SettingsModel`/`SettingsView` is the settings window.

Patterns in `AppModel` to keep when adding work:

- Background scans are guarded by a generation counter plus a `CancelFlag`. A result from an older generation is dropped, so a rescan or a base-folder change never shows stale data.
- `ToolLocks` (actor) runs one operation per tool at a time (for example two `docker` commands never overlap); different tools run in parallel.
- Each destructive action has a `confirming*` state shown inline in its row (`ConfirmRow`), plus per-item busy sets and error maps. `clearConfirmations()` resets them when the panel opens.

## Safety rules for deletions

The app deletes user files, so the core keeps strict guards. Keep them and their tests when changing this code:

- `SafeDelete.swift`: `deleteNodeModules` deletes only a real `node_modules` directory strictly inside the base folder. It resolves paths with `realpath(3)`, refuses symlinks, and deletes the resolved path that was checked. The doc comment lists the order of checks.
- `Worktrees.swift`: `removeWorktree` runs `git worktree remove` without `--force` and keeps the branch. A worktree with uncommitted changes or unpushed commits is locked in the UI.
- Docker images in use are never removed and removal is never forced. Docker volumes are never touched.

## Docs and releases

- Design specs and plans: `docs/superpowers/specs/` and `docs/superpowers/plans/`.
- Add user-visible changes under `## [Unreleased]` in `CHANGELOG.md`.
- The version is in `Resources/Info.plist` (`CFBundleShortVersionString`, build number in `CFBundleVersion`). To release: move the changelog entries to a `## [x.y.z] - YYYY-MM-DD` section and update the links at the bottom, bump both plist values, commit and push `main`, then run `scripts/release.sh`. The script checks that `main` is clean and pushed, runs the tests, builds a universal zip, tags `vx.y.z` and creates the GitHub release with `gh`.
- Bundle identifier and defaults domain: `dev.local.disk-widget`.
