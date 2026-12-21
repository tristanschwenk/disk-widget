# MCP Server Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Ship `disk-widget-mcp`, a stdio MCP server inside the app bundle that gives agents Disk Widget's data and cleanup actions, with the same guards as the panel.

**Architecture:** All protocol handling and tool logic live in `DiskWidgetCore` (tested with fake runners). A thin executable target `DiskWidgetMCP` reads newline-delimited JSON-RPC from stdin and writes replies to stdout. Settings keys and Docker image listing/removal move from the app target to Core so the app and the server share them.

**Tech Stack:** Swift 6.4 (Command Line Tools 27.x), Swift package, `swiftLanguageModes: [.v5]`, swift-testing, Foundation only. No third-party dependency.

**Spec:** `docs/superpowers/specs/2026-12-21-mcp-server-design.md`

## Global Constraints

- macOS 14+. No SwiftUI macros. Tests use swift-testing (`import Testing`), run with `scripts/test.sh`, never plain `swift test`.
- No third-party dependency in `Package.swift`.
- stdout of `disk-widget-mcp` carries protocol messages only; logs go to stderr.
- Settings are read with `UserDefaults(suiteName: "dev.local.disk-widget")` in the MCP binary.
- Never `--force` on `git worktree remove`, never `-f` on `docker image rm`, never touch Docker volumes. Cache cleans use `CacheAction.cleanCommand` unchanged.
- Keep every existing deletion guard and its tests (`SafeDeleteTests`, `WorktreesTests`).
- Tool results carry paths, sizes and statuses only, never file contents.
- Destructive tool descriptions contain the sentence: "Ask the user and get an explicit yes before calling this."
- Commit messages: Conventional Commits, no AI attribution trailer.

## Review Focus

1. `remove_worktree` with a path given through a symlink, with `..`, or with a trailing slash: it must resolve to the same worktree as the listing, not be refused or mismatched. Test in Task 3.
2. `delete_node_modules` with a path outside the base folder, or a symlink named `node_modules`: refused with the `SafeDelete` reason, nothing deleted. Test in Task 6.
3. A request line that is not valid JSON, or a `tools/call` with missing or wrong-typed arguments: a JSON-RPC error (or `isError` result), the server keeps running. Test in Task 4 and Task 5.
4. Docker not running or not installed: list and remove tools return a plain "Docker is not running" result, not a crash or an empty list that reads as "no images". Test in Task 2 and Task 5.
5. `confirm_ignored` given in a different order than `ignoredKept`, or with duplicates: compared as sets, order does not matter. Test in Task 3.

---

### Task 1: Settings in Core

Move `SettingsKey` to Core and add a reader the MCP server can use on any `UserDefaults`.

**Files:**
- Create: `Sources/DiskWidgetCore/Settings.swift`
- Delete: `Sources/DiskWidget/Settings.swift`
- Modify: `Sources/DiskWidget/*` call sites only if the move breaks them (they already `import DiskWidgetCore`)
- Test: `Tests/DiskWidgetCoreTests/SettingsTests.swift`

**Interfaces:**
- Produces:
  - `public enum SettingsKey` with the same keys and defaults as today, plus `public static let domain = "dev.local.disk-widget"`. `int(_:default:)` and `bool(_:default:)` gain a `defaults: UserDefaults = .standard` parameter.
  - `public struct DiskWidgetSettings: Sendable, Equatable { baseFolder: URL; warningBytes: Int64; criticalBytes: Int64; minNodeModulesBytes: Int64; staleAge: StaleAge; showImagesInUse: Bool; showBlockedWorktrees: Bool }`
  - `public static func DiskWidgetSettings.read(from defaults: UserDefaults) -> DiskWidgetSettings`. `StaleAge` falls back to the default when `staleUnit` is not a valid `AgeUnit`.

- [ ] **Step 1: Write failing tests** in `SettingsTests`:
  - `readsDefaultsWhenEmpty`: a fresh `UserDefaults(suiteName: "test-\(UUID())")!` gives `baseFolder.path == NSHomeDirectory() + "/Documents"`, `warningBytes == 10_000_000_000`, `criticalBytes == 5_000_000_000`, `minNodeModulesBytes == 50_000_000`, `staleAge == StaleAge(value: 1, unit: .months)`, both `show*` true.
  - `readsStoredValues`: set `baseFolder` "/tmp/x", `warningGB` 20, `minNodeModulesMB` 0, `staleValue` 2, `staleUnit` "weeks", `showBlockedWorktrees` false; expect those values.
  - `badStaleUnitFallsBack`: `staleUnit` "years" gives `.months`.
  - Remove the suite with `removePersistentDomain(forName:)` in each test.
- [ ] **Step 2: Run** `scripts/test.sh --filter SettingsTests`. Expected: FAIL, `DiskWidgetSettings` not found.
- [ ] **Step 3: Move the file and implement `read(from:)`.** Make `SettingsKey` and its members `public`.
- [ ] **Step 4: Run** `scripts/test.sh` and `swift build`. Expected: all tests pass, app builds.
- [ ] **Step 5: Commit** `refactor: move settings keys to core and add a settings reader`.

### Task 2: Docker image listing and removal in Core

**Files:**
- Modify: `Sources/DiskWidgetCore/Docker.swift`
- Modify: `Sources/DiskWidget/AppModel.swift` (`loadImages`, `deleteImage`, remove `ImageDeleteError` if defined there)
- Test: `Tests/DiskWidgetCoreTests/DockerTests.swift`

**Interfaces:**
- Produces:
  - `DockerImage` becomes `Sendable`.
  - `public func loadDockerImages(runner: CommandRunning) async -> [DockerImage]?`: nil when either docker command fails or Docker is unavailable. Same two commands as `AppModel.loadImages` today.
  - `public enum DockerImageError: Error, Equatable, LocalizedError { case notRunning; case notFound(String); case inUse([String]); case failed(String) }`. Messages: "Docker is not running", "No image with ID <id>", "In use by <containers joined by \", \">", the stderr text (or "docker image rm failed").
  - `public func removeDockerImage(_ image: DockerImage, runner: CommandRunning) async throws`: refuses `inUse` when `image.inUseBy` is not empty, runs `docker image rm <removeArgument(for:)>` (no `-f`), throws `.failed` on a non-zero exit.

- [ ] **Step 1: Write failing tests** (reuse the fixtures and a `FakeRunner` like the other test files):
  - `loadImagesParsesFixtures`: runner returns `system-df-v.json` and `ps-a.jsonl`; result equals `parseDockerImages(...)` of the same fixtures.
  - `loadImagesNilWhenDockerFails`: runner exits 1; result nil.
  - `removeRefusesImageInUse`: image with `inUseBy: ["web"]`; throws `.inUse(["web"])` and the runner received no `image rm` call.
  - `removeRunsWithoutForce`: records args; expect exactly `["image", "rm", removeArgument(for: image)]`.
  - `removeReportsStderr`: exit 1, stderr "conflict"; throws `.failed("conflict")`.
- [ ] **Step 2: Run** `scripts/test.sh --filter DockerTests`. Expected: FAIL, functions not found.
- [ ] **Step 3: Implement** in `Docker.swift`, then make `AppModel` call them (inside its existing `locks.run(tool: "docker")`).
- [ ] **Step 4: Run** `scripts/test.sh` and `swift build`. Expected: pass.
- [ ] **Step 5: Commit** `refactor: move docker image listing and removal to core`.

### Task 3: Worktree lookup by path and confirmed ignored files

**Files:**
- Modify: `Sources/DiskWidgetCore/Worktrees.swift`
- Test: `Tests/DiskWidgetCoreTests/WorktreesTests.swift`

**Interfaces:**
- Produces:
  - `removeWorktree(_ entry: WorktreeEntry, runner: CommandRunning, expectedIgnored: [String]? = nil) async throws`. When `expectedIgnored` is not nil and `Set(expectedIgnored) != Set(status.ignoredKept)` of the status it re-reads, it throws `WorktreeError.notRemovable("ignored files changed: <current list joined by \", \", or \"none\">")` before running `git worktree remove`. App call sites unchanged (nil).
  - `public func findWorktree(path: String, base: URL, runner: CommandRunning) async throws -> WorktreeEntry`: resolves `path` with `realPathOrSelf`; gets the main repository from `git -C <path> rev-parse --path-format=absolute --git-common-dir` (parent of the returned `.git` folder); checks that the repository's real path is the real base folder or strictly inside it; lists that repository's worktrees (`worktree list --porcelain`, skip the first and prunable entries) and matches by real path; reads the status with `worktreeStatus(..., lookUpPR: false)` and the size with `measureFolder`. Throws `WorktreeError.notAWorktree` when not found, `ScanError.baseMissing` when the base is missing, and `WorktreeError.notRemovable("repository is outside the base folder")` when outside.

- [ ] **Step 1: Write failing tests** (real git in temp folders, like the existing worktree tests, or the existing fake-runner style when that suite uses it; follow what `WorktreesTests` does):
  - `removeRefusesWhenIgnoredFilesDiffer`: worktree with an ignored `.env`; `expectedIgnored: []` throws `notRemovable` naming `.env`; folder still exists.
  - `removeAcceptsIgnoredInAnyOrder`: ignored `.env` and `db.sqlite`; `expectedIgnored: ["db.sqlite", ".env", ".env"]` removes it.
  - `findWorktreeThroughSymlinkAndDots`: a symlink to the worktree and a `wt/../wt/` form both return an entry whose `url` real path equals the worktree's.
  - `findWorktreeOutsideBaseAllowedWhenRepoInside`: worktree created outside the base folder, repository inside it; found.
  - `findWorktreeRefusesRepoOutsideBase`: repository outside the base; throws "repository is outside the base folder".
  - `findWorktreeRefusesMainWorktree`: path of the main worktree; throws `notAWorktree`.
- [ ] **Step 2: Run** `scripts/test.sh --filter WorktreesTests`. Expected: the new tests fail.
- [ ] **Step 3: Implement** both changes.
- [ ] **Step 4: Run** `scripts/test.sh`. Expected: all pass, existing worktree tests unchanged.
- [ ] **Step 5: Commit** `feat: find a worktree by path and confirm its ignored files before removal`.

### Task 4: MCP protocol core

**Files:**
- Create: `Sources/DiskWidgetCore/MCP/JSONValue.swift`
- Create: `Sources/DiskWidgetCore/MCP/MCPServer.swift`
- Test: `Tests/DiskWidgetCoreTests/MCPServerTests.swift`

**Interfaces:**
- Produces:
  - `public enum JSONValue: Codable, Equatable, Sendable { case null, bool(Bool), number(Double), string(String), array([JSONValue]), object([String: JSONValue]) }` with subscript `[String] -> JSONValue?`, accessors `stringValue`, `intValue`, `arrayValue`, and `public static func encodable<T: Encodable>(_ v: T) throws -> JSONValue`.
  - `public struct ToolRefusal: Error, Equatable { public let message: String }`: a tool error returned to the agent as `isError: true`.
  - `public struct MCPTool: Sendable { name: String; description: String; inputSchema: JSONValue; readOnly: Bool; call: @Sendable (_ arguments: [String: JSONValue]) async throws -> JSONValue }`
  - `public actor MCPServer { init(name: String, version: String, tools: [MCPTool]); func handle(_ line: String) async -> String? }`. Returns nil for notifications (no `id`) and for empty lines.
- Behaviour (values pinned):
  - `initialize`: result `{"protocolVersion": <client's protocolVersion if it is one of ["2025-06-18", "2025-03-26", "2024-11-05"], else "2025-06-18">, "capabilities": {"tools": {}}, "serverInfo": {"name", "version"}}`.
  - `ping`: result `{}`.
  - `tools/list`: `{"tools": [{"name", "description", "inputSchema", "annotations": {"readOnlyHint": readOnly, "destructiveHint": !readOnly}}]}` in registration order.
  - `tools/call`: success gives `{"content": [{"type": "text", "text": <result as compact JSON>}], "structuredContent": <result when it is an object>, "isError": false}`. `ToolRefusal` or any other thrown error gives `{"content": [{"type": "text", "text": message}], "isError": true}`. Unknown tool name gives `isError: true` with "Unknown tool: <name>".
  - Errors: invalid JSON gives `{"jsonrpc":"2.0","id":null,"error":{"code":-32700,"message":"Parse error"}}`; unknown method -32601; missing or non-object `params` where required -32602.

- [ ] **Step 1: Write failing tests:** `initializeEchoesKnownVersion`, `initializeFallsBackOnUnknownVersion`, `notificationGetsNoReply` (`notifications/initialized`), `toolsListHasAnnotations`, `toolsCallWrapsResult`, `toolsCallRefusalIsError`, `unknownToolIsError`, `parseErrorKeepsServing` (a bad line, then a valid `ping` still answers), `unknownMethodIs32601`. Decode replies with `JSONDecoder` into `JSONValue` and assert on fields.
- [ ] **Step 2: Run** `scripts/test.sh --filter MCPServerTests`. Expected: FAIL.
- [ ] **Step 3: Implement.** Numbers in JSON-RPC ids are echoed as received (string or number).
- [ ] **Step 4: Run** `scripts/test.sh --filter MCPServerTests`. Expected: PASS.
- [ ] **Step 5: Commit** `feat: MCP protocol handling in core`.

### Task 5: Read tools

**Files:**
- Create: `Sources/DiskWidgetCore/MCP/MCPContext.swift`
- Create: `Sources/DiskWidgetCore/MCP/ReadTools.swift`
- Test: `Tests/DiskWidgetCoreTests/MCPReadToolsTests.swift`

**Interfaces:**
- Consumes: Task 1 `DiskWidgetSettings`, Task 2 `loadDockerImages`, Task 4 `MCPTool`, `JSONValue`, `ToolRefusal`; existing `measure`, `readDiskSpace`, `scanNodeModules`, `largeNodeModules`, `untouchedNodeModules`, `scanWorktrees`, `spaceLevel`, `dockerStatus`.
- Produces:
  - `public struct MCPContext: Sendable { runner: CommandRunning; home: URL; settings: @Sendable () -> DiskWidgetSettings; readDisk: @Sendable () throws -> DiskSpace; locks: ToolLocks }`. Settings are read on every call so changes in the app apply without restarting the server.
  - `public func readTools(_ ctx: MCPContext) -> [MCPTool]`: `disk_overview`, `list_caches`, `list_docker_images`, `list_node_modules`, `list_worktrees`.
- Result fields (sizes in bytes as integers, plus a `*_text` field from `formatBytes`; dates ISO 8601):
  - `disk_overview`: `free_bytes`, `total_bytes`, `free_text`, `level` ("ok" | "warning" | "critical"), `base_folder`.
  - `list_caches`: `caches: [{id, title, bytes, bytes_text, available}]`; `available: false` and `bytes: null` when `measure` returns nil. Measures run in parallel, each under `locks.run(tool: action.tool)`.
  - `list_docker_images`: `docker: "running" | "not running"`, `images: [{id, repository, tag, unique_bytes, in_use_by, dangling}]` sorted by `unique_bytes` descending. `dangling` is `repository == "<none>"`.
  - `list_node_modules`: input `min_mb` (integer), `untouched_days` (integer); defaults from settings (`untouched_days` absent means no age filter). Output `base_folder`, `entries: [{path, project, freeable_bytes, linked_bytes, last_modified}]`, `hidden_count`, capped at 50 entries with `total_count`.
  - `list_worktrees`: `worktrees: [{path, branch, size_bytes, last_commit, summary, can_remove, block_reason, ignored_kept}]`, capped at 50 with `total_count`. Uses `scanWorktrees(..., lookUpPR: true)`.
  - Scan errors (`ScanError`, git missing) become `ToolRefusal(error.localizedDescription)`.

- [ ] **Step 1: Write failing tests** with a fake runner and temp folders: `overviewLevelUsesSettings` (free 4 GB with critical 5 GB gives "critical"), `cachesMarkMissingToolUnavailable` (runner throws `notFound`: yarn `available == false`), `dockerNotRunningIsReported` (`docker info` fails gives `docker == "not running"`, empty `images`), `nodeModulesUsesSettingsMinSize` (two folders 10 MB and 60 MB, settings min 50 MB: one entry, `hidden_count == 1`; `min_mb: 0` returns both), `nodeModulesBadArgumentIsRefused` (`min_mb: "big"` gives `ToolRefusal`), `worktreesExposeIgnoredKept` (use the Task 3 test setup with an ignored `.env`: entry has `ignored_kept == [".env"]`, `can_remove == true`).
- [ ] **Step 2: Run** `scripts/test.sh --filter MCPReadToolsTests`. Expected: FAIL.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run** `scripts/test.sh --filter MCPReadToolsTests`. Expected: PASS.
- [ ] **Step 5: Commit** `feat: MCP read tools`.

### Task 6: Destructive tools

**Files:**
- Create: `Sources/DiskWidgetCore/MCP/CleanTools.swift`
- Test: `Tests/DiskWidgetCoreTests/MCPCleanToolsTests.swift`

**Interfaces:**
- Consumes: Task 2 `loadDockerImages`, `removeDockerImage`; Task 3 `findWorktree`, `removeWorktree(_:runner:expectedIgnored:)`; Task 5 `MCPContext`; existing `measure`, `clean`, `deleteNodeModules`.
- Produces: `public func cleanTools(_ ctx: MCPContext) -> [MCPTool]`: `clean_cache`, `remove_docker_image`, `delete_node_modules`, `remove_worktree`. Each description starts with what it deletes and contains the sentence from Global Constraints; `remove_worktree` also says: "Name every file in ignored_kept to the user, then pass that list as confirm_ignored."
- Behaviour:
  - Every success returns `{done: <what>, freed_bytes (when measured), free_bytes, free_text}` with the free space read after the action.
  - `clean_cache {id}`: unknown id refused with the list of valid ids. Measure, clean, measure, all under `locks.run(tool: action.tool)`. `freed_bytes = max(0, before - after)`.
  - `remove_docker_image {id}`: under the `docker` lock, `loadDockerImages` (nil gives "Docker is not running"), match `id` against the image ID, with or without `sha256:` and as a prefix of at least 12 characters, or against `repository:tag`; more than one match is refused as ambiguous; then `removeDockerImage`.
  - `delete_node_modules {path}`: `deleteNodeModules(URL(fileURLWithPath: path), base: settings.baseFolder)`; `DeleteError` gives `ToolRefusal` with its description. Freed bytes measured before deleting.
  - `remove_worktree {path, confirm_ignored}`: `confirm_ignored` required (array of strings; missing gives a refusal telling the agent to call `list_worktrees` first). Under the `git` lock: `findWorktree`, then `removeWorktree(entry, runner:, expectedIgnored: confirm_ignored)`. `WorktreeError` gives `ToolRefusal`.

- [ ] **Step 1: Write failing tests:** `cleanCacheUnknownIdRefused`, `cleanCacheReportsFreed` (npm cache folder in a temp home, fake runner recording `npm cache clean --force`; deleting the folder in the handler gives `freed_bytes > 0`), `dockerImageInUseRefused`, `dockerImageAmbiguousPrefixRefused`, `dockerNotRunningRefused`, `nodeModulesOutsideBaseRefused` (folder named `node_modules` outside the base: refused, still exists), `nodeModulesSymlinkRefused`, `worktreeMissingConfirmRefused`, `worktreeLockedRefused` (uncommitted change: refused with the panel's reason text), `worktreeIgnoredMismatchRefused`, `worktreeRemovedWhenConfirmed`.
- [ ] **Step 2: Run** `scripts/test.sh --filter MCPCleanToolsTests`. Expected: FAIL.
- [ ] **Step 3: Implement.**
- [ ] **Step 4: Run** `scripts/test.sh`. Expected: all pass.
- [ ] **Step 5: Commit** `feat: MCP cleanup tools with the panel's guards`.

### Task 7: Executable, bundle, docs

**Files:**
- Modify: `Package.swift`
- Create: `Sources/DiskWidgetMCP/main.swift`
- Modify: `scripts/build-app.sh`
- Modify: `README.md`, `CHANGELOG.md`, `CLAUDE.md` (Architecture: three targets)

**Interfaces:**
- Consumes: Task 1 `DiskWidgetSettings.read`, `SettingsKey.domain`; Task 4 `MCPServer`; Task 5 `MCPContext`, `readTools`; Task 6 `cleanTools`.

- [ ] **Step 1: Add the target and product.** `.executableTarget(name: "DiskWidgetMCP", dependencies: ["DiskWidgetCore"])` and `products: [.executable(name: "disk-widget-mcp", targets: ["DiskWidgetMCP"])]`. Keep the existing app executable buildable (add it as a product too if a products list is required).
- [ ] **Step 2: Write `main.swift`.** Build `MCPContext` with `ProcessRunner`, the real home, `{ DiskWidgetSettings.read(from: UserDefaults(suiteName: SettingsKey.domain) ?? .standard) }`, `{ try readDiskSpace() }` and a new `ToolLocks`. Server name `disk-widget`, version from the enclosing app's `Info.plist` (`CFBundleShortVersionString`, found from the executable path `../Info.plist`) or `"dev"`. Loop over `readLine(strippingNewline: true)` until EOF; print each non-nil reply on one line and flush stdout. Handle requests one at a time in order.
- [ ] **Step 3: Smoke-test from the shell.**
  ```sh
  swift build
  printf '%s\n' '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"t","version":"1"}}}' \
    '{"jsonrpc":"2.0","method":"notifications/initialized"}' \
    '{"jsonrpc":"2.0","id":2,"method":"tools/list"}' \
    '{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"disk_overview","arguments":{}}}' \
    | .build/debug/disk-widget-mcp
  ```
  Expected: three JSON lines (ids 1, 2, 3), nine tools listed, `disk_overview` shows the real free space and the base folder set in the app (check it matches Settings).
- [ ] **Step 4: Bundle it.** In `build-app.sh`, build the `disk-widget-mcp` product next to `DiskWidget` (both triples with `--universal`, `lipo` merge), copy it to `$APP/Contents/MacOS/disk-widget-mcp`, run `codesign --force --sign - --identifier dev.local.disk-widget.mcp` on it before signing the app. Run `scripts/build-app.sh` and `codesign --verify --deep --strict "build/Disk Widget.app"`. Expected: no error.
- [ ] **Step 5: Docs.** README section "Use from agents (MCP)": what the tools do, the `claude mcp add disk-widget -- "$HOME/Applications/Disk Widget.app/Contents/MacOS/disk-widget-mcp"` command, that cleanup tools expect the agent to ask first and that the panel's locks apply. CHANGELOG `## [Unreleased]` → `### Added`: the MCP server. CLAUDE.md Architecture: the `DiskWidgetMCP` target and `Sources/DiskWidgetCore/MCP/`.
- [ ] **Step 6: Run** `scripts/test.sh`. Expected: all pass.
- [ ] **Step 7: Commit** `feat: disk-widget-mcp executable in the app bundle`.
