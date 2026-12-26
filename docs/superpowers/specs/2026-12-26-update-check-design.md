# Update check: design

Short design (small change).

## Intent

People who installed Disk Widget from a GitHub release do not know when a new version is out. The app should tell them: either by itself (a notification) or when they click "Check for updates". Installing stays manual: the app opens the release page, the user downloads the zip and replaces the app.

## Approaches

1. **GitHub Releases API check, notify, open the release page (picked).** No dependency, no signing key, little code. Install stays manual.
2. Sparkle. One-click install, but the first dependency of the package, a framework to embed and sign without Xcode, an EdDSA key to keep and an appcast to publish on each release. The app is not notarized, so the gain is smaller.
3. Own installer (download, check SHA-256, replace, relaunch). Same result as Sparkle with more risk: replacing a running app, permissions, Gatekeeper quarantine.

The user picked 1. Option 2 can come later without throwing away 1's UI.

## Goals

- Automatic check once a day, on by default, with a toggle in Settings.
- "Check for updates" button in Settings with its result shown next to it (up to date, new version, error).
- When a newer version exists: a row at the top of the panel ("Disk Widget 1.4.0 is available" + "Download" button that opens the release page), and one notification per new version.

## Non-goals

- Downloading or installing anything.
- Pre-releases and drafts (`releases/latest` already skips them).
- A check from the MCP server.

## Design

- **Core (`Sources/DiskWidgetCore/UpdateCheck.swift`, tested):**
  - `parseLatestRelease(_ data: Data) throws -> LatestRelease` reads `tag_name` and `html_url` from the GitHub JSON.
  - `isNewer(_ remote: String, than local: String) -> Bool` compares dotted numeric versions, ignores a leading `v`, treats missing parts as 0 (`1.3` == `1.3.0`). An unparsable version is never newer.
  - `checkForUpdate(current:fetch:) async throws -> LatestRelease?` returns the release only when it is newer. `fetch` is injected so tests need no network.
  - The real fetch: `GET https://api.github.com/repos/tristanschwenk/disk-widget/releases/latest`, `Accept: application/vnd.github+json`, `User-Agent: Disk-Widget/<version>`, 15 s timeout, no token. A non-200 status is an error.
- **Settings keys:** `checkUpdates` (Bool, default true), `lastUpdateCheck` (Date), `notifiedUpdateVersion` (String, so each version notifies once).
- **App (`AppModel`):**
  - `availableUpdate: LatestRelease?`, `updateStatus` for the Settings text, `checkingUpdate` flag.
  - Automatic: on launch and on each existing refresh tick, check when `checkUpdates` is on and the last check is older than 24 h. Errors are silent.
  - Manual: `checkForUpdates()` ignores the 24 h limit and shows errors.
  - Notification through `Notifier.updateAvailable(version:)`, only when the version differs from `notifiedUpdateVersion`.
- **UI:** panel row with "Download" (opens `html_url` with `NSWorkspace`). Settings section "Updates": toggle, button, status text, current version.
- **Docs:** CHANGELOG entry; README line saying the app contacts api.github.com once a day and how to turn it off.

## Left to the builder

Exact wording of the status texts, placement of the panel row, and whether the refresh tick or a separate timer drives the daily check.
