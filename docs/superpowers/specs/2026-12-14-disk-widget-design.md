# Disk Widget: design

Date: 2026-12-14

## Intent

The developer's Mac has a 228 GB disk that fills up all the time: npm, yarn and pnpm caches, Docker, and `node_modules` folders in every project. On the day this was written, 2.0 GB was free. They want a small tool that runs all day: the menu bar always shows how much space is left, and one click opens a panel where they can free space fast without opening a terminal.

Success: the developer glances at the menu bar and knows the free space, and when it gets low, they free several GB in a few clicks without thinking about commands.

## Goals

- The menu bar always shows the free space on the startup volume.
- Clicking it opens a panel with cleanup actions. Each action shows how much it would free, when that can be measured.
- The panel lists every `node_modules` folder found under one base folder, sorted by size (biggest first), with a delete button on each row.
- The app is light enough to run all day: low RAM, no CPU use between refreshes.

## Non-goals

- A general disk analyser (no treemap, no browsing of arbitrary folders).
- Cleaning other users' data, system files or anything that needs admin rights.
- Distribution to other people (no notarisation, no App Store, no auto-update). It is a personal tool built locally.
- Windows or Linux.

## Anti-goals

- Deleting anything without an explicit click and a confirmation. A wrong click must never delete a project or a Docker volume.
- Touching Docker volumes in any way. The developer decided this: volumes hold local database data. The app never runs `docker volume` commands, `docker system prune`, or any command with `--volumes`/`-v`.
- Deleting a `node_modules` folder outside the base folder, or anything that is not a folder named exactly `node_modules`.
- Showing a confusing number: the free space in the menu bar must match what Finder shows for the disk.
- A heavy app (Electron-like RAM use, or a background scan that keeps the fans spinning).

## Constraints

- macOS 27 (Darwin 27.2), Apple Silicon. Only Command Line Tools are installed, no full Xcode. The app must build with `swift build` (SwiftPM) and a small script that wraps the binary in an `.app` bundle.
- Tools on the machine: Docker (`/usr/local/bin/docker`), Homebrew (`/opt/homebrew/bin/brew`), npm, yarn and pnpm installed through nvm (`~/.nvm/versions/node/<version>/bin`). An app started from Finder or at login does not get the shell's PATH or nvm. The app must find these binaries itself (see "Running commands").
- The app is not sandboxed: it needs to run CLI tools and delete folders in the home directory.

## Approaches considered

1. **Native Swift menu bar app (chosen).** SwiftUI `MenuBarExtra` with a window-style panel. It uses about 20 MB of RAM and gives a full UI: progress, confirmations, a sorted list. It costs more to build than option 2.
2. **SwiftBar plugin (a shell script).** About an hour to build. The menu is plain text rows, with no progress state and only weak confirmations, and SwiftBar must be installed. Rejected: the developer wants a tool they use all day, and the node_modules list needs a real UI.
3. **Tauri or Electron.** Web UI, but heavier for an always-on app. Rejected: it works against "light enough to run all day".

The developer picked option 1.

## What was decided

### Menu bar label

- Shows the free space, for example `2.0 GB`, next to a small disk icon (SF Symbol `internaldrive`).
- "Free" means `volumeAvailableCapacityForImportantUsageKey` on `/`, which is the number Finder shows (it counts purgeable space). Builder's call to confirm on the machine that it matches Finder's "available".
- Refreshes every 30 seconds, and right after every cleanup action.
- Colour: normal above 10 GB, orange from 10 GB down to 5 GB, red below 5 GB. The thresholds are settings.

### Panel

Top: free space and total size of the disk, with a thin usage bar.

**Caches section.** One row per action: name, size it would free (or "?" when it cannot be measured cheaply), and a button. Rows whose tool is not installed are hidden.

| Action | How it measures | How it cleans |
|---|---|---|
| npm cache | size of `~/.npm/_cacache` | `npm cache clean --force` |
| yarn cache | size of the folder `yarn cache dir` prints | `yarn cache clean` |
| pnpm store | size of the folder `pnpm store path` prints | `pnpm store prune` |
| Docker build cache | `docker system df` (Build Cache, reclaimable) | `docker builder prune -f` |
| Docker dangling images | `docker system df` (Images, reclaimable from dangling) | `docker image prune -f` (no `-a`) |
| Docker stopped containers | `docker system df` (Containers, reclaimable) | `docker container prune -f` |
| Xcode DerivedData | size of `~/Library/Developer/Xcode/DerivedData` | delete its contents |
| Homebrew cache | size of the folder `brew --cache` prints | `brew cleanup --prune=all` |

- Docker rows show only when the Docker daemon answers. If Docker is installed but not running, show one greyed row "Docker not running".
- Every action asks for confirmation first, stating what will be removed and the size.
- While an action runs, its row shows a spinner and the other rows stay usable. Builder's call: actions on the same tool run one at a time (one Docker action at a time, for example); actions on different tools may run in parallel.
- When an action ends, the row shows "freed ≈ <size measured before>" and the menu bar refreshes. Builder's call: the app does not compute free-before minus free-after, because purgeable space and APFS snapshots make that number noisy and sometimes negative. On failure, the row shows the error output.
- Sizes are measured when the panel opens, in the background. The panel shows at once with spinners in place of sizes.

**Docker images section.** The developer picked a list over a bulk prune.

- Lists every local image: repository:tag (or `<none>` plus a short ID), its size, and the containers that use it, stopped ones included.
- Size shown is the image's unique size, from `docker system df -v`, because layers shared with other images are not freed. Builder's call.
- Sorted by size, biggest first. A delete button sits on each row and asks for confirmation.
- Delete runs `docker image rm <id>`, never with `--force`. Images used by any container, running or stopped, show "in use by <name>" and have no delete button.
- The section is hidden when Docker is not running, and it loads when the panel opens.

**node_modules section.**

- Base folder: a setting, default `~/Documents`.
- The scan finds every folder named `node_modules` under the base folder. It does not descend into a `node_modules` it found (nested ones are part of the parent). It skips hidden folders (`.git`, `.Trash`, ...) and does not follow symbolic links.
- Size counts only what deleting the folder would really free. Files with more than one hard link (pnpm links its store into `node_modules`) are not counted. When a folder has many linked files, the row says "pnpm, mostly linked". Builder's call, because the goal is GB actually freed.
- Each row shows the project path relative to the base folder (for example `shop/api`), the size of its `node_modules`, and how long ago the project was last modified (helps pick old ones). Builder's call on how "last modified" is computed, as long as it is cheap.
- Sorted by size, biggest first. A total at the top of the section.
- Delete button on each row, with a confirmation. Deletion moves nothing to the Trash: it removes the folder for good (the Trash would not free space). Before deleting, the app checks that the path still ends with `/node_modules` and lies inside the base folder.
- The scan runs when the panel is opened the first time, then on a "Rescan" button. Results are cached in memory between openings. Builder's call whether to also cache to disk.

### Panel size

Builder's call: the panel has a fixed width of about 380 pt and a height of at most 600 pt. The node_modules list scrolls inside it.

### Permissions and signing

Builder's call:
- `scripts/bundle.sh` gives the app a fixed bundle ID (`dev.local.disk-widget`) and signs it ad hoc (`codesign -s -`). It installs the app to `~/Applications`.
- macOS asks once for access to `~/Documents`. A rebuild changes the code signature, so macOS may ask again after a rebuild; that is accepted.
- If a scan or a delete fails because access was denied, the row or the section shows the error and a button that opens the Privacy settings.
- "Open at login" is checked by hand after the first install. If `SMAppService` refuses an ad-hoc-signed app, the fallback is a LaunchAgent plist in `~/Library/LaunchAgents`.

### Settings

A small settings window (from a gear button in the panel): base folder (folder picker), colour thresholds, refresh interval, and "Open at login" (via `SMAppService.mainApp`). Stored in `UserDefaults`.

A "Quit" item sits in the panel too.

### Low-space notification

When free space drops below the red threshold, send one macOS notification. Do not send it again until free space has gone back above the threshold. The developer said yes to it. The notification needs a fixed bundle ID and the signed bundle (see Permissions and signing).

### Running commands

- Commands run with `Process`, never through a shell string, with arguments as an array.
- The app builds a PATH that includes `/opt/homebrew/bin`, `/usr/local/bin`, the newest `~/.nvm/versions/node/*/bin`, and the standard system paths. Builder's call: reading the login shell's PATH once at start (`zsh -lc 'echo $PATH'`) is an acceptable alternative.
- Every command has a timeout (Docker prune can be slow: 10 minutes; others: 2 minutes).

## Where it lives

- Own repository: `~/Documents/disk-widget` (git), separate from other projects.
- Built with `swift build -c release`, then a script `scripts/bundle.sh` makes `Disk Widget.app` and copies it to `~/Applications`.
- `LSUIElement = true` in `Info.plist`, so the app has no Dock icon.

## Left to the builder

- Code structure, file names, the exact look of the panel within the description above.
- How sizes are computed (for example `FileManager` enumeration with `totalFileAllocatedSizeKey`, or `du -sk`), as long as the scan of `~/Documents` does not block the UI and does not run when the panel is closed.
- Tests: unit tests for the pure parts (parsing `docker system df` output, the node_modules finder on a temporary folder tree, the safety check before deletion, byte formatting).
- Whether the scan of node_modules is limited in depth (a sensible limit such as 8 levels is fine).
