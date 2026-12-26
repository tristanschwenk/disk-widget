# Update Check Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** The app tells the user when a newer GitHub release exists, by a daily automatic check and a "Check for updates" button, and opens the release page to download it.

**Architecture:** Parsing, version comparison and the "is a check due" rule live in `DiskWidgetCore` with tests; the network fetch is injected. `AppModel` holds the update state and drives the daily check from its existing refresh timer. The panel shows a row when an update exists; Settings gets an "Updates" section.

**Tech Stack:** Swift 6.4 (language mode 5), SwiftUI, Foundation `URLSession`, UserNotifications, swift-testing.

**Spec:** `docs/superpowers/specs/2026-12-26-update-check-design.md`

## Global Constraints

- No new package dependency.
- Endpoint: `https://api.github.com/repos/tristanschwenk/disk-widget/releases/latest`, headers `Accept: application/vnd.github+json` and `User-Agent: Disk-Widget/<version>`, timeout 15 s, no token. Non-200 is an error.
- The app downloads and installs nothing. "Download" opens the release `html_url` with `NSWorkspace.shared.open`.
- Automatic check: on by default, at most once every 24 h, errors silent. Manual check: ignores the 24 h limit, shows errors.
- One notification per new version (`notifiedUpdateVersion`).
- Tests run with `scripts/test.sh`, never plain `swift test`. No SwiftUI macros.
- Commits: no `Co-Authored-By` or AI attribution.
- Do not run `scripts/bundle.sh` (it relaunches the user's app).

## Review Focus

- `1.10.0` vs `1.9.0`: must compare numerically, not as strings (test in Task 1).
- A dev run (`swift run`) has version `dev`: never shows an update (test: unparsable local is never older).
- GitHub rate limit or offline (HTTP 403, no network): automatic check stays silent and keeps the last known update row; manual check shows the error (test: non-200 throws).
- After the user installs the new version, the row must disappear: `availableUpdate` is set only from a fresh comparison against the running version, never restored from defaults.
- JSON without `html_url` or `tag_name` throws instead of showing an empty row (test in Task 1).

---

### Task 1: Core update logic

**Files:**
- Create: `Sources/DiskWidgetCore/UpdateCheck.swift`
- Modify: `Sources/DiskWidgetCore/Settings.swift` (keys only)
- Test: `Tests/DiskWidgetCoreTests/UpdateCheckTests.swift`

**Interfaces:**
- Produces:
  - `public struct LatestRelease: Sendable, Equatable { public let version: String; public let url: URL }` (`version` is `tag_name` without a leading `v`).
  - `public enum UpdateCheckError: Error, Equatable { case badStatus(Int); case badResponse }`
  - `public func parseLatestRelease(_ data: Data) throws -> LatestRelease`
  - `public func isNewer(_ remote: String, than local: String) -> Bool`
  - `public func checkForUpdate(current: String, fetch: @Sendable () async throws -> (Data, Int)) async throws -> LatestRelease?` (`Int` is the HTTP status).
  - `public func fetchLatestRelease(current: String) async throws -> (Data, Int)` (real `URLSession` call with the Global Constraints values).
  - `public func updateCheckDue(enabled: Bool, lastCheck: Date?, now: Date) -> Bool`, interval `public let updateCheckInterval: TimeInterval = 86_400`.
  - `SettingsKey.checkUpdates = "checkUpdates"`, `SettingsKey.lastUpdateCheck = "lastUpdateCheck"`, `SettingsKey.notifiedUpdateVersion = "notifiedUpdateVersion"`.

- [ ] **Step 1: Write the failing tests** (`@Suite struct UpdateCheckTests`)

```swift
@Test func parsesTagAndURL() throws {
    let json = #"{"tag_name":"v1.4.0","html_url":"https://github.com/tristanschwenk/disk-widget/releases/tag/v1.4.0","draft":false}"#
    let r = try parseLatestRelease(Data(json.utf8))
    #expect(r.version == "1.4.0")
    #expect(r.url.absoluteString == "https://github.com/tristanschwenk/disk-widget/releases/tag/v1.4.0")
}
@Test func missingFieldsThrow() {
    #expect(throws: UpdateCheckError.badResponse) { try parseLatestRelease(Data(#"{"tag_name":"v1.4.0"}"#.utf8)) }
    #expect(throws: UpdateCheckError.badResponse) { try parseLatestRelease(Data("not json".utf8)) }
}
@Test func comparesVersionsNumerically() {
    #expect(isNewer("1.4.0", than: "1.3.0"))
    #expect(isNewer("v1.10.0", than: "1.9.0"))
    #expect(isNewer("2.0", than: "1.9.9"))
    #expect(!isNewer("1.3", than: "1.3.0"))
    #expect(!isNewer("1.3.0", than: "1.3.1"))
    #expect(!isNewer("1.4.0", than: "dev"))
    #expect(!isNewer("latest", than: "1.3.0"))
}
@Test func returnsReleaseOnlyWhenNewer() async throws {
    let json = Data(#"{"tag_name":"v1.4.0","html_url":"https://example.com/r"}"#.utf8)
    #expect(try await checkForUpdate(current: "1.3.0") { (json, 200) }?.version == "1.4.0")
    #expect(try await checkForUpdate(current: "1.4.0") { (json, 200) } == nil)
}
@Test func nonOKStatusThrows() async {
    await #expect(throws: UpdateCheckError.badStatus(403)) {
        try await checkForUpdate(current: "1.3.0") { (Data(), 403) }
    }
}
@Test func checkIsDueAfterOneDay() {
    let now = Date(timeIntervalSince1970: 1_000_000)
    #expect(updateCheckDue(enabled: true, lastCheck: nil, now: now))
    #expect(!updateCheckDue(enabled: true, lastCheck: now.addingTimeInterval(-3_600), now: now))
    #expect(updateCheckDue(enabled: true, lastCheck: now.addingTimeInterval(-86_400), now: now))
    #expect(!updateCheckDue(enabled: false, lastCheck: nil, now: now))
}
```

- [ ] **Step 2: Run** `scripts/test.sh --filter UpdateCheckTests`. Expected: build failure, symbols not defined.
- [ ] **Step 3: Implement** the Interfaces above. `isNewer`: strip one leading `v`, split on `.`, every part must be a non-negative `Int` (else return false), pad the shorter with zeros, compare in order. A `lastCheck` in the future counts as due.
- [ ] **Step 4: Run** `scripts/test.sh`. Expected: all tests pass (157 + 6).
- [ ] **Step 5: Commit** `feat: update check logic against GitHub releases`

### Task 2: App wiring, UI and docs

**Files:**
- Modify: `Sources/DiskWidget/AppModel.swift`, `Sources/DiskWidget/Notifier.swift`, `Sources/DiskWidget/PanelView.swift`, `Sources/DiskWidget/SettingsView.swift`, `CHANGELOG.md`, `README.md`

**Interfaces:**
- Consumes: everything Task 1 produces.
- Produces (in `AppModel`):
  - `let currentVersion: String` from `Bundle.main.infoDictionary?["CFBundleShortVersionString"]`, `"dev"` when absent.
  - `var availableUpdate: LatestRelease?`, `var checkingUpdate = false`, `var updateStatus: String?` (text for Settings).
  - `func checkForUpdates(manual: Bool)`; `func autoCheckForUpdatesIfDue()`; `func openUpdate()`.
  - `Notifier.updateAvailable(version: String)`, identifier `"update-available"`, title `"Disk Widget \(version) is available"`, body `"Open the panel to download it."`.

- [ ] **Step 1: AppModel.** Call `autoCheckForUpdatesIfDue()` at the end of `init()` and in the existing timer tick. It runs `checkForUpdates(manual: false)` when `updateCheckDue(enabled: SettingsKey.bool(SettingsKey.checkUpdates, default: true), lastCheck: UserDefaults.standard.object(forKey: SettingsKey.lastUpdateCheck) as? Date, now: Date())` and no check is running. `checkForUpdates` sets `checkingUpdate`, runs `checkForUpdate(current:fetch:)` with `fetchLatestRelease` in a detached task, then on the main actor: stores `lastUpdateCheck = Date()` on success, sets `availableUpdate` (nil when up to date), and sets `updateStatus` to `"Disk Widget \(currentVersion) is up to date."` or `"Version \(v) is available."`. On error: automatic keeps state and status untouched; manual sets `updateStatus = "Could not check for updates: \(error.localizedDescription)"` and keeps `availableUpdate`. When an update is found and its version differs from `notifiedUpdateVersion`, call `Notifier.updateAvailable` and store the version.
- [ ] **Step 2: Panel row.** At the top of the scroll content, before `CacheSectionView`, when `model.availableUpdate` is set: `HStack { Image(systemName: "arrow.down.circle"); Text("Disk Widget \(version) is available"); Spacer(); Button("Download") { model.openUpdate() } }`.
- [ ] **Step 3: Settings.** In `SettingsModel` add `var checkUpdates: Bool` and `setCheckUpdates(_:)` (write the key, then call `app.autoCheckForUpdatesIfDue()`). New `Section("Updates")` before the "Open at login" section: `Toggle("Check for updates automatically", ...)`, a row with `Button("Check for updates") { app.checkForUpdates(manual: true) }` disabled while `checkingUpdate`, a small `ProgressView` while checking, and `updateStatus` text; footer `"Version \(currentVersion). Checks github.com once a day."`. Pass the `AppModel` to `SettingsView` the way `SettingsModel` already reaches it (expose `app` read-only if needed).
- [ ] **Step 4: Docs.** CHANGELOG under `## [Unreleased]` / `### Added`: "Update check: Disk Widget looks for a newer release on GitHub once a day and when you click Check for updates in Settings, then shows a Download row in the panel and one notification." README: a short "Updates" note saying the app contacts api.github.com once a day, downloads nothing by itself, and the check can be turned off in Settings.
- [ ] **Step 5: Verify** `swift build` and `scripts/test.sh` pass.
- [ ] **Step 6: Commit** `feat: update check in the panel and settings`
