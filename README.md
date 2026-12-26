# Disk Widget

A small macOS menu bar app for developers whose disk keeps filling up.

The menu bar always shows the free space on the startup disk (for example `15,02 GB`). The label turns orange below 10 GB and red below 5 GB, and a notification fires once when free space drops below the critical level.

Click the label to open the panel:

- **Caches**: the size of the npm, yarn and pnpm caches, the Docker build cache, dangling images, stopped containers, Xcode DerivedData and the Homebrew cache. Each one has a Clean button, and every clean asks for confirmation in the row itself.
- **Docker images**: every image sorted by size. Images in use show which container uses them and cannot be deleted. Other images can be deleted one by one; nothing is ever forced. Turn off **Show Docker images in use** in the settings to list only the images that can be deleted.
- **Worktrees**: every linked git worktree of the repositories under the base folder, sorted by size, with its branch, last commit and status: merged (or the GitHub PR state when `gh` is installed), uncommitted changes, unpushed commits, locked. A worktree with no uncommitted change and no unpushed commit can be removed after confirmation; the app runs `git worktree remove` (never `--force`) and keeps the branch. Others show a lock and the reason; turn off **Show worktrees that cannot be removed** in the settings to hide them.
- **node_modules**: every `node_modules` folder under a base folder (default `~/Documents`), sorted by size, with the date it was last modified. Folders smaller than 50 MB are hidden (setting). The **Only untouched for 1 month or more** checkbox lists only the projects not modified for that long (setting), still sorted by size; untick it to see every folder again. Each folder can be deleted after confirmation. **Deletion is permanent, there is no Trash**: run `npm install` (or yarn/pnpm) again to restore it.

Docker volumes are never touched.

## Requirements

- macOS 14 (Sonoma) or later, Apple silicon or Intel.
- To build from source: Xcode Command Line Tools 27.x (Swift 6.4). The full Xcode app is not needed.
- Optional: Docker (Docker Desktop or OrbStack), Homebrew, npm, yarn, pnpm. A cache row whose tool is not installed is hidden; the Docker section says "Docker not installed" or "Docker not running".

## Install

### Download (recommended)

1. Open the [latest release](https://github.com/tristanschwenk/disk-widget/releases/latest) and download `Disk-Widget-<version>.zip`.
2. Unzip it and move `Disk Widget.app` to `Applications` (or `~/Applications`).
3. Open it. The app is signed ad hoc and not notarized, so macOS blocks the first launch. Go to System Settings > Privacy & Security and click **Open Anyway**. Or run once:

   ```sh
   xattr -dr com.apple.quarantine "/Applications/Disk Widget.app"
   ```

4. Optional: open the panel, click the gear button and turn on **Open at login**.

To update, download the new release and replace the app. Your settings are kept.

### Build from source

1. Install or update the Command Line Tools:

   ```sh
   xcode-select --install
   ```

   If they are already installed, update them from System Settings > General > Software Update. Check the version with `swift --version` (it must say Swift 6.4 or later).

2. Clone the repository:

   ```sh
   git clone https://github.com/tristanschwenk/disk-widget.git
   cd disk-widget
   ```

3. Build, install and launch:

   ```sh
   scripts/bundle.sh
   ```

   This builds the release binary, wraps it in `Disk Widget.app`, signs it ad hoc, copies it to `~/Applications/Disk Widget.app` and launches it. The disk label appears in the menu bar.

4. Optional: open the panel, click the gear button and turn on **Open at login**.

5. Optional: allow notifications. macOS asks the first time; you can change it later in System Settings > Notifications > Disk Widget.

### If macOS blocks access to a folder

The app reads the base folder to find `node_modules`. If macOS refuses (the panel shows "No permission to read ..."), click **Open Privacy settings** in the panel and allow Disk Widget under Files and Folders (or Full Disk Access).

## Update a source install

```sh
cd disk-widget
git pull
scripts/bundle.sh
```

The script quits the running app, replaces it in `~/Applications` and launches the new one. Your settings are kept.

## Uninstall

```sh
pkill -x DiskWidget
rm -rf ~/Applications/"Disk Widget.app" /Applications/"Disk Widget.app"
launchctl unload ~/Library/LaunchAgents/dev.local.disk-widget.plist 2>/dev/null
rm -f ~/Library/LaunchAgents/dev.local.disk-widget.plist
defaults delete dev.local.disk-widget
```

If Open at login used a login item, also remove "Disk Widget" from System Settings > General > Login Items.

## Settings

The gear button in the panel opens the settings window:

| Setting | Default | Range |
|---|---|---|
| Base folder for the node_modules scan | `~/Documents` | any folder |
| Warning below | 10 GB | 2 to 100 GB |
| Critical below | 5 GB | 1 to 99 GB, always below Warning |
| Refresh every | 30 s | 10 to 300 s |
| Hide node_modules under | 50 MB | 0 (show all) to 1000 MB |
| Not touched for | 1 month | 1 to 365 days, weeks or months |
| Show Docker images in use | on | |
| Show worktrees that cannot be removed | on | |
| Check for updates automatically | on | |
| Open at login | off | |

Sizes use decimal units, like Finder (1 GB = 1,000,000,000 bytes), and follow your language settings.

### Updates

At launch, once a day, and when you click "Check for updates" in Settings, the app asks `api.github.com` for the latest release of this repository. No token or personal data is sent. When a newer version exists, the panel shows a row with a Download button that opens the release page, and you get one notification for that version. The app downloads and installs nothing by itself: download the zip and replace the app as in Install. A failed automatic check waits one hour before the next try. Turn the automatic check off in Settings.

### Open at login

The toggle tries `SMAppService.mainApp.register()` first. If that throws (typical for an ad hoc signed app) or the status is not `.enabled` afterwards, it falls back to a LaunchAgent at `~/Library/LaunchAgents/dev.local.disk-widget.plist`. Turning it off removes both. If both fail, the settings window shows the error.

To see which one is active:

- LaunchAgent: `launchctl list dev.local.disk-widget`.
- Login item: System Settings > General > Login Items, "Disk Widget" listed and on.

## Use from agents (MCP)

The app bundle contains `disk-widget-mcp`, an MCP server (stdio) that gives agents the data the panel shows and the same cleanups. It reads your settings (base folder, thresholds) from the app, so both always agree.

Tools: `disk_overview` (free space and thresholds), `list_caches`, `list_docker_images`, `list_node_modules`, `list_worktrees`, and the cleanup tools `clean_cache`, `remove_docker_image`, `delete_node_modules` and `remove_worktree`.

Register it in Claude Code:

```sh
claude mcp add disk-widget -- "/Applications/Disk Widget.app/Contents/MacOS/disk-widget-mcp"
```

Use the path of the folder where you installed the app: `/Applications` as above, or `$HOME/Applications` (`"$HOME/Applications/Disk Widget.app/Contents/MacOS/disk-widget-mcp"`) if you put it there.

Any other MCP client takes the same path as its server `command`, with no arguments.

The cleanup tools expect the agent to ask you first. The panel's guards apply to them too: images in use and worktrees with uncommitted changes or unpushed commits (locked in the panel) are refused, and nothing is forced.

## Development

```sh
swift build          # debug build
scripts/test.sh      # run the tests
scripts/bundle.sh    # release build, install and launch
```

Use `scripts/test.sh`, not plain `swift test`: on Command Line Tools 27.x, plain `swift test` fails with "plugin for module 'TestingMacros' not found". The script passes the plugin folder shipped with the tools.

`swift run DiskWidget` also works, but without notifications (there is no app bundle).

The code is split in two targets:

- `Sources/DiskWidgetCore`: disk space, command runner, cache actions, Docker parsing, node_modules scan and safe delete. Fully unit tested.
- `Sources/DiskWidget`: the SwiftUI app (menu bar label, panel, settings).

Design and plan: `docs/superpowers/specs/` and `docs/superpowers/plans/`.

## Versions and releases

The version lives in `Resources/Info.plist` (`CFBundleShortVersionString`, with `CFBundleVersion` as the build number). Changes are listed in [CHANGELOG.md](CHANGELOG.md).

To publish a release:

1. Move the `[Unreleased]` entries of `CHANGELOG.md` to a new `## [x.y.z] - YYYY-MM-DD` section and update the links at the bottom.
2. Set `CFBundleShortVersionString` to `x.y.z` and increase `CFBundleVersion` by one.
3. Commit on `main` and push.
4. Run `scripts/release.sh`.

The script checks that `main` is clean and pushed, runs the tests, builds a universal app (`scripts/build-app.sh --universal`), zips it, tags `vx.y.z`, pushes the tag and creates the GitHub release. The release notes are the changelog section plus install steps; the downloads are `Disk-Widget-x.y.z.zip` and its `.sha256`.

## Troubleshooting

- **Build fails with `redefinition of module 'SwiftBridging'` or `extra argument 'swiftLanguageModes'`**: leftover files from an older Command Line Tools install. Move them aside (needs `sudo`):
  - `/Library/Developer/CommandLineTools/usr/include/swift/module.modulemap`
  - the `*.private.swiftinterface` files in `/Library/Developer/CommandLineTools/usr/lib/swift/pm/ManifestAPI/PackageDescription.swiftmodule/`

  Then clear the module cache (`rm -rf ~/Library/Caches/org.swift.swiftpm .build`) and build again.
- **The label shows a different number than Finder**: Finder counts "purgeable" space (local Time Machine snapshots, iCloud caches) as free. Disk Widget shows the space available for important usage, which is close to what `df -h /` reports.
- **The Docker section says Docker is not running**: start Docker Desktop or OrbStack, then reopen the panel.

## License

MIT, see [LICENSE](LICENSE). Disk Widget deletes files you choose; it comes with no warranty.
