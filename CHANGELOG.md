# Changelog

All notable changes to Disk Widget are listed here.
The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and versions follow [Semantic Versioning](https://semver.org/).

## [Unreleased]

## [1.4.0] - 2026-12-27

### Added

- Update check: Disk Widget looks for a newer release on GitHub once a day and when you click Check for updates in Settings, then shows a Download row in the panel and one notification.
- Rescan button at the bottom of the panel: reads free space, caches, Docker images, node_modules and worktrees again at once.

## [1.3.0] - 2026-12-21

### Added

- MCP server `disk-widget-mcp` inside the app bundle. Agents can read free space, caches, Docker images, `node_modules` and worktrees, and run the same cleanups as the panel, with the same guards.

### Fixed

- The dangling images figure leaves out untagged images that a container still uses.

## [1.2.0] - 2026-12-14

### Added

- Settings "Show Docker images in use" and "Show worktrees that cannot be removed" (both on by default). Turned off, the panel lists only what can be deleted and counts the hidden rows.

### Changed

- Settings window redone as a grouped form (Free space, node_modules, Panel), with labels on the left and values on the right, so long labels are no longer cut off.

## [1.1.0] - 2026-12-14

### Added

- Worktrees section: every linked git worktree of the repositories under the base folder, sorted by size, with branch, last commit and status (merged or PR state, uncommitted changes, unpushed commits, locked). A worktree with nothing uncommitted and nothing unpushed can be removed with `git worktree remove` after confirmation; its branch is kept.
- node_modules filter: a panel checkbox lists only projects not touched for a set time (setting "Not touched for", default 1 month, in days, weeks or months), still sorted by size.

### Changed

- Warnings and errors use the normal text colour, with a coloured icon, so they stay readable.

## [1.0.0] - 2026-12-14

First release.

### Added

- Menu bar label with the free space on the startup disk, refreshed every 30 s. It turns orange below 10 GB and red below 5 GB.
- One notification when free space drops below the critical level.
- Cache cleanup with an inline confirmation: npm, yarn and pnpm caches, Docker build cache, dangling images, stopped containers, Xcode DerivedData and the Homebrew cache. Each row shows its size and the space freed.
- Docker images list sorted by size. Images in use show their containers and cannot be deleted; others are deleted one by one, never forced. Docker volumes are never touched.
- node_modules list under a base folder (default `~/Documents`), sorted by size, with delete after confirmation. Paths are checked before deletion: inside the base folder, named `node_modules`, not a symlink.
- Folders smaller than a threshold (default 50 MB) are hidden from the list, with a count of hidden folders.
- Settings window: base folder, warning and critical thresholds, refresh interval, node_modules threshold, Open at login.
- Universal app (Apple silicon and Intel), macOS 14 or later.

[Unreleased]: https://github.com/tristanschwenk/disk-widget/compare/v1.4.0...HEAD
[1.4.0]: https://github.com/tristanschwenk/disk-widget/compare/v1.3.0...v1.4.0
[1.3.0]: https://github.com/tristanschwenk/disk-widget/compare/v1.2.0...v1.3.0
[1.2.0]: https://github.com/tristanschwenk/disk-widget/compare/v1.1.0...v1.2.0
[1.1.0]: https://github.com/tristanschwenk/disk-widget/compare/v1.0.0...v1.1.0
[1.0.0]: https://github.com/tristanschwenk/disk-widget/releases/tag/v1.0.0
