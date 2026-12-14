# Disk Widget Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A macOS menu bar app that always shows free disk space and opens a panel to clean dev caches, delete Docker images one by one, and delete `node_modules` folders one by one.

**Architecture:** A SwiftPM package with two targets. `DiskWidgetCore` is a library that holds all the logic the tests can reach: disk space, command running, folder sizes, the node_modules scanner, the safety check before deletion, Docker output parsing, and the cache actions. `DiskWidget` is the SwiftUI executable: a `MenuBarExtra` with `.window` style, an observable model, the views, settings, notifications and login item. `scripts/bundle.sh` wraps the release binary into `Disk Widget.app`.

**Tech Stack:** Swift 6 toolchain in Swift 5 language mode, SwiftUI `MenuBarExtra` (macOS 14+), swift-testing (`import Testing`; XCTest is not in the Command Line Tools), `Process`, `FileManager`, `UserNotifications`, `ServiceManagement`.

**Spec:** `docs/superpowers/specs/2026-12-14-disk-widget-design.md`

## Global Constraints

- Builds with Command Line Tools only (no Xcode): `swift build`, `swift test`. The tools must be 27.x (Swift 6.4). On this Mac, three files left over from a 2023-2024 install broke the build and must be gone: `usr/include/swift/module.modulemap` (dated Aug 2023, causes `redefinition of module 'SwiftBridging'`) and the two `PackageDescription.swiftmodule/*.private.swiftinterface` (Swift 5.10, cause `extra argument 'swiftLanguageModes'`).
- `Package.swift`: `// swift-tools-version:6.0`, `platforms: [.macOS(.v14)]`, `swiftLanguageModes: [.v5]`.
- Bundle ID `dev.local.disk-widget`, `LSUIElement = true`, ad hoc signature (`codesign --force --sign -`), installed at `~/Applications/Disk Widget.app`.
- Free space = `volumeAvailableCapacityForImportantUsageKey` on `/`.
- Defaults: base folder `~/Documents`, orange below 10 GB, red below 5 GB, refresh every 30 s.
- Commands run with `Process` and an argument array, never a shell string. Timeouts: 600 s for Docker commands, 120 s for the others.
- The app never runs `docker volume`, `docker system prune`, or any argument `--volumes` or `-v` (except `docker system df -v`, which only reads). No `docker image rm --force`, no `image prune -a`.
- `node_modules` deletion: the folder is removed for good (no Trash). It is deleted only after `validateNodeModulesPath` passes.
- Every destructive action shows a confirmation with what is removed and its size.
- Actions on the same tool run one at a time; different tools may run in parallel.
- Docker here is OrbStack (`/usr/local/bin/docker`, socket under `~/.orbstack`). It is often stopped: that is a normal state, not an error.
- Sizes are formatted with `ByteCountFormatter`, `.file` count style (`2.0 GB`).

## Review Focus

1. **Base folder missing or not readable** (renamed, permission denied): the node_modules section shows the error and a button to the Privacy settings; nothing crashes. Test in Task 3.
2. **Docker stopped** (OrbStack not running): Docker cache rows collapse into one grey "Docker not running" row and the images section is hidden. Test in Task 5.
3. **A folder vanished between scan and click** (deleted in Finder or by `git worktree remove`): the delete reports "already gone", and the row disappears. Test in Task 4.
4. **A tool is not found** (pnpm missing, nvm version changed): its row is hidden; no error dialog. Test in Task 2.
5. **A command hangs** (Docker prune stuck): it is killed at its timeout, the row shows the error, and other rows keep working. Test in Task 2.

## File Structure

```
Package.swift
Sources/DiskWidgetCore/
  ByteFormat.swift        formatBytes
  DiskSpace.swift         DiskSpace, readDiskSpace, SpaceLevel, spaceLevel, LowSpaceAlert
  CommandRunner.swift     CommandResult, CommandRunning, ProcessRunner, toolSearchPath, resolveTool
  FolderSize.swift        FolderSize, measureFolder
  NodeModules.swift       NodeModulesEntry, findNodeModules, scanNodeModules
  SafeDelete.swift        DeleteError, validateNodeModulesPath, deleteNodeModules
  Docker.swift            DockerStatus, DockerImage, parseDockerSize, parseDockerDF, parseDockerImages, inUseNames
  CacheActions.swift      CacheAction, measure, clean
  ToolLocks.swift         ToolLocks actor
Sources/DiskWidget/
  DiskWidgetApp.swift     @main, MenuBarExtra
  AppModel.swift          @Observable model, timers, action state
  Settings.swift          UserDefaults keys and defaults
  PanelView.swift         header, sections, quit and gear buttons
  CacheSectionView.swift
  ImagesSectionView.swift
  NodeModulesSectionView.swift
  SettingsView.swift
  Notifier.swift          low-space notification
  LoginItem.swift         SMAppService, LaunchAgent fallback
Resources/Info.plist
scripts/bundle.sh
Tests/DiskWidgetCoreTests/  one file per Core file
Tests/Fixtures/             captured docker output
```

---

### Task 1: Package, byte format, disk space, alert state

Model: haiku, because it is a mechanical setup with exact values.

**Files:**
- Create: `Package.swift`, `Sources/DiskWidgetCore/ByteFormat.swift`, `Sources/DiskWidgetCore/DiskSpace.swift`, `Sources/DiskWidget/DiskWidgetApp.swift` (placeholder `@main` with an empty `MenuBarExtra`, so the executable target builds), `Tests/DiskWidgetCoreTests/DiskSpaceTests.swift`, `README.md` (build, test and install commands)

**Interfaces:**
- Produces:
  - `public func formatBytes(_ bytes: Int64) -> String`
  - `public struct DiskSpace: Equatable { public let free: Int64; public let total: Int64 }`
  - `public func readDiskSpace(at url: URL = URL(fileURLWithPath: "/")) throws -> DiskSpace`
  - `public enum SpaceLevel { case normal, warning, critical }`
  - `public func spaceLevel(free: Int64, warningBelow: Int64, criticalBelow: Int64) -> SpaceLevel`
  - `public struct LowSpaceAlert { public init(); public mutating func shouldNotify(free: Int64, criticalBelow: Int64) -> Bool }`

- [ ] **Step 1: Check the toolchain**

Run: `pkgutil --pkg-info=com.apple.pkg.CLTools_Executables | grep version`
Expected: `version: 27.` followed by digits. If it is 16.x, stop and report: the build cannot work.

- [ ] **Step 2: Write the failing tests**

```swift
import Testing
@testable import DiskWidgetCore

let GB: Int64 = 1_000_000_000

@Test func formatsGigabytes() { #expect(formatBytes(2_000_000_000) == "2 GB" || formatBytes(2_000_000_000) == "2.0 GB") }
@Test func levelNormal() { #expect(spaceLevel(free: 11 * GB, warningBelow: 10 * GB, criticalBelow: 5 * GB) == .normal) }
@Test func levelWarningAtTen() { #expect(spaceLevel(free: 10 * GB - 1, warningBelow: 10 * GB, criticalBelow: 5 * GB) == .warning) }
@Test func levelCritical() { #expect(spaceLevel(free: 4 * GB, warningBelow: 10 * GB, criticalBelow: 5 * GB) == .critical) }
@Test func readsRootVolume() throws {
    let s = try readDiskSpace()
    #expect(s.total > 0 && s.free > 0 && s.free <= s.total)
}
@Test func alertFiresOnceUntilRecovered() {
    var a = LowSpaceAlert()
    #expect(a.shouldNotify(free: 4 * GB, criticalBelow: 5 * GB) == true)
    #expect(a.shouldNotify(free: 3 * GB, criticalBelow: 5 * GB) == false)
    #expect(a.shouldNotify(free: 6 * GB, criticalBelow: 5 * GB) == false)
    #expect(a.shouldNotify(free: 4 * GB, criticalBelow: 5 * GB) == true)
}
```

- [ ] **Step 3: Run the tests to check they fail**

Run: `swift test`
Expected: compile errors for the missing symbols.

- [ ] **Step 4: Implement the interfaces above**

`readDiskSpace` reads `volumeAvailableCapacityForImportantUsageKey` and `volumeTotalCapacityKey` from `URL.resourceValues`.

- [ ] **Step 5: Run the tests and the build**

Run: `swift test && swift build`
Expected: all tests pass and the build succeeds.

- [ ] **Step 6: Check the number against Finder**

Run: `swift run` is not needed. Compare `readDiskSpace().free` (print it from a test with `print`) with Finder > Get Info on Macintosh HD > Available. They should match within 100 MB. Write the result in the commit message.

- [ ] **Step 7: Commit**

```bash
git add Package.swift Sources Tests README.md
git commit -m "feat: package, disk space and low-space alert state"
```

### Task 2: Command runner and tool lookup

Model: sonnet, because it is normal code with process and timeout handling.

**Files:**
- Create: `Sources/DiskWidgetCore/CommandRunner.swift`, `Tests/DiskWidgetCoreTests/CommandRunnerTests.swift`

**Interfaces:**
- Produces:
  - `public struct CommandResult { public let exitCode: Int32; public let stdout: String; public let stderr: String }`
  - `public enum CommandError: Error { case notFound(String), timedOut(seconds: Int) }`
  - `public protocol CommandRunning: Sendable { func run(_ tool: String, _ args: [String], timeout: TimeInterval) async throws -> CommandResult }`
  - `public struct ProcessRunner: CommandRunning { public init(searchPath: [String]) }`. `tool` is a bare name (`docker`) resolved on `searchPath`, or an absolute path. The child's `PATH` environment is `searchPath` joined by `:`.
  - `public func toolSearchPath(home: URL) -> [String]`: `/opt/homebrew/bin`, `/usr/local/bin`, the `bin` folder of the highest version under `home/.nvm/versions/node/` (compare versions numerically: v26 > v24 > v9), then `/usr/bin`, `/bin`, `/usr/sbin`, `/sbin`.
  - `public func resolveTool(_ name: String, searchPath: [String]) -> String?`

- [ ] **Step 1: Write the failing tests**

```swift
@Test func runsEcho() async throws {
    let r = try await ProcessRunner(searchPath: ["/bin"]).run("echo", ["hi"], timeout: 5)
    #expect(r.exitCode == 0 && r.stdout == "hi\n")
}
@Test func missingToolThrowsNotFound() async {
    await #expect(throws: CommandError.self) { try await ProcessRunner(searchPath: ["/bin"]).run("pnpm-nope", [], timeout: 5) }
}
@Test func resolveToolNilWhenAbsent() { #expect(resolveTool("pnpm-nope", searchPath: ["/bin"]) == nil) }
@Test func timeoutKillsProcess() async {
    let start = Date()
    await #expect(throws: CommandError.self) { try await ProcessRunner(searchPath: ["/bin"]).run("sleep", ["30"], timeout: 1) }
    #expect(Date().timeIntervalSince(start) < 5)
}
@Test func nvmPicksHighestVersion() throws {
    // temp home with .nvm/versions/node/v9.0.0/bin, v24.22.2/bin, v26.13.1/bin
    // expect toolSearchPath(home:) contains ".../v26.13.1/bin" and not v9 or v24
}
```

- [ ] **Step 2: Run them to check they fail**

Run: `swift test --filter CommandRunnerTests`
Expected: compile errors.

- [ ] **Step 3: Implement the interfaces above**

Read stdout and stderr through pipes, draining both while the process runs, so a large output does not block. On timeout, send `terminate()`, then `kill(pid, SIGKILL)` after 2 s.

- [ ] **Step 4: Run the tests**

Run: `swift test --filter CommandRunnerTests`
Expected: PASS.

- [ ] **Step 5: Commit**

`git commit -m "feat: command runner with timeout and tool lookup"`

### Task 3: Folder size and node_modules scanner

Model: sonnet, because it is normal file-system code with the edge cases spelled out.

**Files:**
- Create: `Sources/DiskWidgetCore/FolderSize.swift`, `Sources/DiskWidgetCore/NodeModules.swift`, `Tests/DiskWidgetCoreTests/NodeModulesTests.swift`

**Interfaces:**
- Produces:
  - `public struct FolderSize: Equatable { public let freeable: Int64; public let linked: Int64 }`. `freeable` is the allocated size of regular files with `st_nlink == 1`. `linked` is the allocated size of files with `st_nlink > 1`.
  - `public func measureFolder(_ url: URL) -> FolderSize`. Does not follow symbolic links.
  - `public struct NodeModulesEntry: Identifiable, Equatable { public var id: URL { url }; public let url: URL; public let projectPath: String; public let size: FolderSize; public let lastModified: Date }`
  - `public var mostlyLinked: Bool` on `NodeModulesEntry`: true when `linked > freeable`. The UI shows "pnpm, mostly linked" when it is true.
  - `public enum ScanError: Error { case baseMissing(URL), baseUnreadable(URL) }`
  - `public func findNodeModules(base: URL, maxDepth: Int = 8) throws -> [URL]`
  - `public func scanNodeModules(base: URL, maxDepth: Int = 8) throws -> [NodeModulesEntry]`: sorted by `size.freeable`, largest first.
- Rules: the scan does not descend into a found `node_modules`. It skips folders whose name starts with `.`. It does not follow symbolic links. `projectPath` is the parent folder relative to `base` (`shop/api`). `lastModified` is the newest `contentModificationDate` among the project folder itself, its `package.json`, and its `.git` folder when present.

- [ ] **Step 1: Write the failing tests**

All of them build a tree under `FileManager.default.temporaryDirectory`.

```swift
@Test func findsTopLevelOnly() throws {
    // base/a/node_modules/x/node_modules, base/b/c/node_modules
    #expect(Set(try findNodeModules(base: base).map(\.lastPathComponent)) == ["node_modules"])
    #expect(try findNodeModules(base: base).count == 2)
}
@Test func skipsHiddenAndSymlinks() throws {
    // base/.trash/p/node_modules, base/link -> base/a (symlink), base/a/node_modules
    #expect(try findNodeModules(base: base).count == 1)
}
@Test func respectsMaxDepth() throws {
    // base/1/2/3/node_modules with maxDepth 2 -> none
    #expect(try findNodeModules(base: base, maxDepth: 2).isEmpty)
}
@Test func hardLinkedFilesNotFreeable() throws {
    // store/f (100_000 bytes), base/p/node_modules/f = hard link to store/f, base/p/node_modules/g plain (100_000 bytes)
    let s = measureFolder(base.appending(path: "p/node_modules"))
    #expect(s.linked > 0 && s.freeable > 0 && s.freeable < s.freeable + s.linked)
}
@Test func sortedBySizeDesc() throws {
    // small/node_modules 10 KB, big/node_modules 1 MB
    #expect(try scanNodeModules(base: base).map(\.projectPath) == ["big", "small"])
}
@Test func missingBaseThrows() {
    #expect(throws: ScanError.self) { try scanNodeModules(base: URL(fileURLWithPath: "/nope-\(UUID())")) }
}
```

- [ ] **Step 2: Run them to check they fail**

Run: `swift test --filter NodeModulesTests`
Expected: compile errors.

- [ ] **Step 3: Implement the interfaces above**

Walk with `FileManager.enumerator(at:includingPropertiesForKeys:options:)` and call `skipDescendants()` on matches and hidden folders. Use `lstat` for `st_nlink` and `st_blocks * 512` for the allocated size.

- [ ] **Step 4: Run the tests**

Run: `swift test --filter NodeModulesTests`
Expected: PASS.

- [ ] **Step 5: Time a real scan**

Time `scanNodeModules(base: ~/Documents)` from a temporary test, or with a `swift run` flag. Write the duration in the commit message. If it takes over 60 s, report it before you go on.

- [ ] **Step 6: Commit**

`git commit -m "feat: node_modules scanner with hard-link aware sizes"`

### Task 4: Safe delete

Model: opus, because a wrong check deletes a project.

**Files:**
- Create: `Sources/DiskWidgetCore/SafeDelete.swift`, `Tests/DiskWidgetCoreTests/SafeDeleteTests.swift`

**Interfaces:**
- Produces:
  - `public enum DeleteError: Error, Equatable { case notNodeModules, outsideBase, isSymlink, notDirectory, alreadyGone }`
  - `public func validateNodeModulesPath(_ url: URL, base: URL) throws`
  - `public func deleteNodeModules(_ url: URL, base: URL) throws`: calls `validateNodeModulesPath`, then `FileManager.removeItem`.
- Rules: compare paths after `standardizedFileURL` and `resolvingSymlinksInPath()` of the **parent** (the folder itself must not be a symbolic link). The path must start with `base` resolved + `/`. The last component must be exactly `node_modules`. A path equal to `base` is refused.

- [ ] **Step 1: Write the failing tests**

```swift
@Test func deletesValidFolder() throws { /* base/p/node_modules exists -> deleted, base/p still exists */ }
@Test func refusesWrongName() { #expect(throws: DeleteError.notNodeModules) { try deleteNodeModules(base.appending(path: "p/src"), base: base) } }
@Test func refusesOutsideBase() { #expect(throws: DeleteError.outsideBase) { try deleteNodeModules(other.appending(path: "q/node_modules"), base: base) } }
@Test func refusesDotDotEscape() { #expect(throws: DeleteError.outsideBase) { try deleteNodeModules(base.appending(path: "../q/node_modules"), base: base) } }
@Test func refusesSiblingPrefix() { /* base = /tmp/x/Doc, target /tmp/x/Documents2/p/node_modules -> outsideBase */ }
@Test func refusesSymlink() { /* base/p/node_modules is a symlink to other/real -> isSymlink, other/real untouched */ }
@Test func refusesSymlinkedParentEscape() { /* base/p -> other (symlink), base/p/node_modules -> outsideBase, other/node_modules untouched */ }
@Test func missingIsAlreadyGone() { #expect(throws: DeleteError.alreadyGone) { try deleteNodeModules(base.appending(path: "gone/node_modules"), base: base) } }
```

- [ ] **Step 2: Run them to check they fail**

Run: `swift test --filter SafeDeleteTests`
Expected: compile errors.

- [ ] **Step 3: Implement the interfaces above**

- [ ] **Step 4: Run the tests**

Run: `swift test --filter SafeDeleteTests`
Expected: PASS.

- [ ] **Step 5: Commit**

`git commit -m "feat: guarded node_modules deletion"`

### Task 5: Docker parsing

Model: sonnet, because it is parsing against captured fixtures.

**Files:**
- Create: `Sources/DiskWidgetCore/Docker.swift`, `Tests/DiskWidgetCoreTests/DockerTests.swift`, `Tests/Fixtures/system-df.jsonl`, `Tests/Fixtures/system-df-v.json`, `Tests/Fixtures/ps-a.jsonl`
- Modify: `Package.swift` (add `resources: [.copy("../Fixtures")]` to the test target, or load fixtures by path from `#filePath`)

**Interfaces:**
- Produces:
  - `public enum DockerStatus: Equatable { case running, notRunning, notInstalled }`
  - `public func dockerStatus(runner: CommandRunning) async -> DockerStatus`: `notInstalled` when `docker` is not found; `notRunning` when `docker info --format '{{.ServerVersion}}'` exits non-zero; else `running`.
  - `public func parseDockerSize(_ s: String) -> Int64?`: Docker uses decimal units: `B`, `kB`, `MB`, `GB`, `TB`. `"1.919GB"` → `1_919_000_000`. It ignores a trailing ` (83%)`.
  - `public struct DockerDF: Equatable { public let buildCacheReclaimable: Int64; public let containersReclaimable: Int64 }`
  - `public func parseDockerDF(_ jsonLines: String) -> DockerDF`: input from `docker system df --format '{{json .}}'`.
  - `public struct DockerImage: Identifiable, Equatable { public let id: String; public let repository: String; public let tag: String; public let uniqueSize: Int64; public var inUseBy: [String] }`
  - `public func parseDockerImages(dfVerbose: String, psAll: String) -> [DockerImage]`: `dfVerbose` from `docker system df -v --format '{{json .}}'`, `psAll` from `docker ps -a --no-trunc --format '{{json .}}'`. Sorted by `uniqueSize`, largest first. `inUseBy` lists the container names whose `Image` equals `repository:tag`, or `repository` when the tag is `latest`, or a prefix of the image ID.
  - `public var danglingReclaimable: Int64` computed by `public func danglingSize(_ images: [DockerImage]) -> Int64`: the sum of `uniqueSize` where `repository == "<none>"` and `inUseBy` is empty.

- [ ] **Step 1: Capture fixtures**

Start OrbStack, then run the three commands above and save their output to the fixture files. Replace every image name, container name and ID with fake ones (`web`, `db`, `app:1.0`), so no client project name enters the repo. Keep the size strings as they are.

- [ ] **Step 2: Write the failing tests**

```swift
@Test func parsesSizes() {
    #expect(parseDockerSize("1.919GB") == 1_919_000_000)
    #expect(parseDockerSize("258.2MB (6%)") == 258_200_000)
    #expect(parseDockerSize("0B") == 0)
    #expect(parseDockerSize("12kB") == 12_000)
}
@Test func parsesSystemDF() { /* fixture -> buildCacheReclaimable and containersReclaimable equal the fixture's values */ }
@Test func imagesSortedAndInUse() { /* fixture -> sorted desc; the image a container uses has inUseBy == [its name] */ }
@Test func notRunningStatus() async {
    // fake CommandRunning: "docker" resolves, "info" returns exitCode 1
    #expect(await dockerStatus(runner: fake) == .notRunning)
}
@Test func notInstalledStatus() async { /* fake throws CommandError.notFound -> .notInstalled */ }
```

- [ ] **Step 3: Run them to check they fail**

Run: `swift test --filter DockerTests`
Expected: compile errors.

- [ ] **Step 4: Implement the interfaces above**

Decode with `JSONDecoder` into private structs that mirror the fixture fields.

- [ ] **Step 5: Run the tests**

Run: `swift test --filter DockerTests`
Expected: PASS.

- [ ] **Step 6: Commit**

`git commit -m "feat: docker status, df and image list parsing"`

### Task 6: Cache actions and per-tool locks

Model: sonnet, because it is normal code with exact commands from the spec.

**Files:**
- Create: `Sources/DiskWidgetCore/CacheActions.swift`, `Sources/DiskWidgetCore/ToolLocks.swift`, `Tests/DiskWidgetCoreTests/CacheActionsTests.swift`

**Interfaces:**
- Consumes: `CommandRunning`, `CommandResult`, `measureFolder`, `parseDockerDF`, `parseDockerImages`, `danglingSize`.
- Produces:
  - `public enum CacheAction: String, CaseIterable, Identifiable { case npm, yarn, pnpm, dockerBuildCache, dockerDanglingImages, dockerStoppedContainers, xcodeDerivedData, homebrew }`
  - `public var title: String`, with these exact titles: `npm cache`, `yarn cache`, `pnpm store`, `Docker build cache`, `Docker dangling images`, `Docker stopped containers`, `Xcode DerivedData`, `Homebrew cache`.
  - `public var tool: String`: `npm`, `yarn`, `pnpm`, `docker`, `docker`, `docker`, `xcode` (no binary), `brew`.
  - `public var cleanCommand: [String]?`: exact args. `npm`: `["cache","clean","--force"]`. `yarn`: `["cache","clean"]`. `pnpm`: `["store","prune"]`. `dockerBuildCache`: `["builder","prune","-f"]`. `dockerDanglingImages`: `["image","prune","-f"]`. `dockerStoppedContainers`: `["container","prune","-f"]`. `xcodeDerivedData`: `nil` (it deletes the contents of `~/Library/Developer/Xcode/DerivedData`). `homebrew`: `["cleanup","--prune=all"]`.
  - `public var timeout: TimeInterval`: 600 for `docker`, 120 for the others.
  - `public func measure(_ action: CacheAction, runner: CommandRunning, home: URL) async -> Int64?`: `nil` when the tool is not found (the row is hidden). Paths: npm `home/.npm/_cacache`; yarn: the folder `yarn cache dir` prints; pnpm: the folder `pnpm store path` prints; Xcode: the DerivedData folder (`nil` if missing); Homebrew: the folder `brew --cache` prints. Docker sizes come from `parseDockerDF` and `danglingSize`.
  - `public func clean(_ action: CacheAction, runner: CommandRunning, home: URL) async throws`: throws when the exit code is not zero, with stderr in the error.
  - `public actor ToolLocks { public init(); public func run<T: Sendable>(tool: String, _ op: @Sendable () async throws -> T) async rethrows -> T }`: one operation per tool at a time.

- [ ] **Step 1: Write the failing tests**

```swift
@Test func noVolumeCommandEver() {
    for a in CacheAction.allCases {
        let args = a.cleanCommand ?? []
        #expect(!args.contains("volume") && !args.contains("--volumes") && !args.contains("-v") && !args.contains("-a"))
        #expect(!(args.first == "system" && args.contains("prune")))
    }
}
@Test func exactCommands() {
    #expect(CacheAction.dockerBuildCache.cleanCommand == ["builder","prune","-f"])
    #expect(CacheAction.npm.cleanCommand == ["cache","clean","--force"])
}
@Test func measureNilWhenToolMissing() async { /* fake runner throws notFound for "pnpm" -> measure(.pnpm) == nil */ }
@Test func cleanThrowsOnNonZeroExit() async { /* fake returns exitCode 1, stderr "boom" -> throws, error description contains "boom" */ }
@Test func sameToolSerialized() async {
    // two ops on "docker" that each sleep 200 ms and record start/end times -> intervals do not overlap
}
@Test func differentToolsParallel() async {
    // "docker" and "npm" ops of 300 ms each -> total < 500 ms
}
```

- [ ] **Step 2: Run them to check they fail**

Run: `swift test --filter CacheActionsTests`
Expected: compile errors.

- [ ] **Step 3: Implement the interfaces above**

- [ ] **Step 4: Run the full suite**

Run: `swift test`
Expected: all tests pass.

- [ ] **Step 5: Commit**

`git commit -m "feat: cache actions and per-tool locks"`

### Task 7: App bundle and menu bar label

Model: sonnet, because it is app glue that needs a manual check.

**Files:**
- Create: `Resources/Info.plist`, `scripts/bundle.sh`, `Sources/DiskWidget/Settings.swift`, `Sources/DiskWidget/AppModel.swift`, `Sources/DiskWidget/Notifier.swift`
- Modify: `Sources/DiskWidget/DiskWidgetApp.swift`

**Interfaces:**
- Consumes: `readDiskSpace`, `spaceLevel`, `LowSpaceAlert`, `formatBytes`.
- Produces:
  - `enum SettingsKey` with these keys and defaults: `baseFolder` (`~/Documents`, stored as a path string), `warningGB` (10), `criticalGB` (5), `refreshSeconds` (30), `openAtLogin` (false).
  - `@MainActor @Observable final class AppModel` with `var disk: DiskSpace?`, `var level: SpaceLevel`, `func refreshDisk()`. A `Timer` calls `refreshDisk()` every `refreshSeconds`.
  - `Notifier.lowSpace(free: Int64)`: one `UNUserNotificationCenter` notification titled "Disk almost full" with body "<size> free". `AppModel` calls it when `LowSpaceAlert.shouldNotify` returns true.
- Label: `Label(formatBytes(free), systemImage: "internaldrive")`, tinted `.orange` for `.warning` and `.red` for `.critical`. If the tint does not show in the menu bar, render the text as a coloured `Image` from `ImageRenderer`. Builder's choice.
- `Info.plist`: `CFBundleIdentifier` `dev.local.disk-widget`, `CFBundleName` `Disk Widget`, `CFBundleExecutable` `DiskWidget`, `LSUIElement` true, `LSMinimumSystemVersion` `14.0`, `NSDocumentsFolderUsageDescription` "Disk Widget scans this folder for node_modules."
- `scripts/bundle.sh` (`set -euo pipefail`):
  1. Runs `swift build -c release`.
  2. Assembles `build/Disk Widget.app/Contents/{MacOS,Info.plist}`.
  3. Runs `codesign --force --sign - --identifier dev.local.disk-widget` on it.
  4. Quits a running copy (`pkill -x DiskWidget || true`).
  5. Copies the app to `~/Applications/`, then `open`s it.

- [ ] **Step 1: Implement the files above**

- [ ] **Step 2: Build and install**

Run: `scripts/bundle.sh`
Expected: the menu bar shows the free space; there is no Dock icon.

- [ ] **Step 3: Check the label by hand**

Open Finder > Get Info on the disk. The two numbers match within the 30 s refresh. Temporarily set `defaults write dev.local.disk-widget criticalGB -int 500` and relaunch: the label is red and one notification appears. Reset with `defaults delete dev.local.disk-widget criticalGB`.

- [ ] **Step 4: Commit**

`git commit -m "feat: menu bar label, refresh and low-space notification"`

### Task 8: Panel with caches section

Model: sonnet, because it is SwiftUI on top of tested Core code.

**Files:**
- Create: `Sources/DiskWidget/PanelView.swift`, `Sources/DiskWidget/CacheSectionView.swift`
- Modify: `Sources/DiskWidget/AppModel.swift`, `Sources/DiskWidget/DiskWidgetApp.swift`

**Interfaces:**
- Consumes: `CacheAction`, `measure`, `clean`, `ToolLocks`, `dockerStatus`, `ProcessRunner`, `toolSearchPath`.
- Produces on `AppModel`:
  - `enum RowState { case measuring, ready(Int64?), running, done(freed: Int64), failed(String) }`
  - `var cacheRows: [CacheAction: RowState]`
  - `var docker: DockerStatus`
  - `func panelOpened()`: measures in the background, at most once every 60 s.
  - `func runClean(_ action: CacheAction)`
- Panel:
  - Width 380 pt, at most 600 pt tall; the sections scroll.
  - Header: free / total and a thin `ProgressView(value:)` usage bar.
  - The caches section hides rows whose `measure` returned `nil`. Docker rows are replaced by one grey row "Docker not running" when `docker == .notRunning`.
  - The confirmation is a SwiftUI `.confirmationDialog`: "Clean <title>? This removes about <size>." with a destructive button "Clean".
  - After success, the row shows "freed ≈ <size measured before>" and `refreshDisk()` runs.
  - Footer: a gear button (opens settings, wired in Task 10) and "Quit".

- [ ] **Step 1: Implement the code above**

- [ ] **Step 2: Check by hand**

Run `scripts/bundle.sh`, open the panel, then:
- Rows show spinners, then sizes.
- Clean "npm cache": a confirmation appears, then "freed ≈ …".
- Stop OrbStack and reopen the panel: one "Docker not running" row.
- During a long Docker build cache prune, the npm row still works.

- [ ] **Step 3: Commit**

`git commit -m "feat: panel with cache cleanup actions"`

### Task 9: Docker images and node_modules sections

Model: sonnet, because it is SwiftUI on top of tested Core code.

**Files:**
- Create: `Sources/DiskWidget/ImagesSectionView.swift`, `Sources/DiskWidget/NodeModulesSectionView.swift`
- Modify: `Sources/DiskWidget/AppModel.swift`, `Sources/DiskWidget/PanelView.swift`

**Interfaces:**
- Consumes: `parseDockerImages`, `scanNodeModules`, `deleteNodeModules`, `DeleteError`, `ScanError`.
- Produces on `AppModel`:
  - `var images: [DockerImage]`
  - `func deleteImage(_ id: String)`: runs `docker image rm <id>` through `ToolLocks` with tool `docker`, then reloads the images.
  - `var nodeModules: Result<[NodeModulesEntry], Error>?` (`nil` until the first scan)
  - `var scanning: Bool`
  - `func rescan()`: runs off the main actor.
  - `func deleteNodeModules(_ entry: NodeModulesEntry)`
- Images section:
  - Hidden unless `docker == .running`. It loads when the panel opens.
  - Each row shows `repository:tag` (or `<none>` plus the first 12 characters of the ID), the size, and either a trash button or "in use by <names>".
  - Confirmation: "Delete image <name> (<size>)?".
- node_modules section:
  - Header: the base folder name, the total of `freeable`, and a "Rescan" button.
  - The first scan runs the first time the panel opens; later openings reuse the cached results.
  - Each row shows `projectPath`, the size (plus "pnpm, mostly linked" when `mostlyLinked`), "modified 3 days ago" (`RelativeDateTimeFormatter`), and a trash button.
  - Confirmation: "Delete <projectPath>/node_modules (<size>)? This cannot be undone; run install again to restore it."
  - On `DeleteError.alreadyGone`, remove the row with no error.
  - On `ScanError` or a permission error, show the message and a button that opens `x-apple.systempreferences:com.apple.preference.security?Privacy_FilesAndFolders`.

- [ ] **Step 1: Implement the code above**

- [ ] **Step 2: Check by hand**

Run `scripts/bundle.sh`, then:
- Make a throwaway project `~/Documents/zz-dw-test` with `npm init -y && npm i left-pad`. It appears in the list. Delete it from the panel: the folder is gone, and `package.json` stays.
- Delete one row's folder in Finder, then click its trash in the panel: the row disappears with no error.
- With OrbStack running, pull `hello-world`. It is listed; delete it. An image used by a stopped container shows "in use by".
- Remove `~/Documents/zz-dw-test` afterwards.

- [ ] **Step 3: Commit**

`git commit -m "feat: docker image list and node_modules list with delete"`

### Task 10: Settings and open at login

Model: sonnet, because it is app glue with one platform fallback.

**Files:**
- Create: `Sources/DiskWidget/SettingsView.swift`, `Sources/DiskWidget/LoginItem.swift`
- Modify: `Sources/DiskWidget/DiskWidgetApp.swift`, `Sources/DiskWidget/PanelView.swift`

**Interfaces:**
- Consumes: `SettingsKey`, `AppModel.rescan()`.
- Produces: a `Settings` scene (or a `Window` opened from the gear button with `NSApp.activate`) with these controls:
  - Base folder: an `NSOpenPanel` folder picker. Changing it triggers `rescan()`.
  - Warning and critical GB: steppers.
  - Refresh seconds: a stepper, 10 to 300.
  - Open at login: a toggle.
- `LoginItem.set(_ on: Bool) throws`: `SMAppService.mainApp.register()` / `unregister()`. If `register()` throws, write `~/Library/LaunchAgents/dev.local.disk-widget.plist` with `ProgramArguments` = the bundle's executable path and `RunAtLoad` true. Turning the setting off removes that plist.

- [ ] **Step 1: Implement the code above**

- [ ] **Step 2: Check by hand**

Run `scripts/bundle.sh`, then:
- Change the base folder: the list rescans.
- Turn on "Open at login", log out and log in again: the widget is in the menu bar.
- Check which mechanism worked with `launchctl list | grep disk-widget` (the LaunchAgent) or System Settings > General > Login Items (SMAppService), and note it in the README.

- [ ] **Step 3: Commit**

`git commit -m "feat: settings window and open at login"`
