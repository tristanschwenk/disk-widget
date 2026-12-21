# MCP server for Disk Widget

Date: 2026-12-21. Status: approved.

## Why

The user runs coding agents (Claude Code and others) all day. They want those agents to see what takes
space on the Mac with the same data Disk Widget shows: free space, caches, Docker images, worktrees,
`node_modules`. An agent can then tell them ("your yarn cache is 14 GB") and, after the user agrees in
the chat, clean it. The user also wants to be informed quickly without opening the panel.

## Goals

- An MCP server that exposes Disk Widget's data and cleanup actions as tools.
- Same safety rules as the app. Anything locked in the panel is refused to agents too, by the same
  Core code, not by a copy of the rule.
- Works whether the app runs or not.
- Ships inside the app bundle: one install, one version.

## Non-goals

- No approval flow in the app. The agent asks the user in the chat, then calls the tool (option A,
  chosen by the user). The MCP server does not try to verify that the user agreed.
- No HTTP server, no network port, no shared state with the running app.
- No push from the server to the agent (no watching, no notifications). Agents ask when they want.
- No human CLI commands (`disk-widget status` and so on) in this version. Our call, to keep the scope
  small; the binary can grow them later with no design change.
- No new cleanup kinds. The server exposes what the app already does.

## Anti-goals

- An agent deletes something the panel would show as locked or refuse.
- The server removes a Docker image in use, removes a worktree with `--force`, touches Docker volumes
  or deletes `node_modules` outside the base folder. The cache cleans run the same commands as the
  panel (`npm cache clean --force`, `docker ... prune -f` included): those flags only skip a prompt,
  they do not override a guard. (Our call, from the builder check.)
- Secrets or file contents leave the machine through tool results. Results carry paths, sizes and
  statuses only.

## Approaches considered

1. **Separate stdio binary in the app bundle (chosen).** A new executable reuses `DiskWidgetCore`,
   reads the app's settings, scans live on each call. Pro: works without the app, stdio is what every
   agent supports, no port and no token. Con: slow scans (10 to 30 s for `node_modules` and
   worktrees with `gh`), and an open panel shows stale data after an agent cleans until its next rescan.
2. **MCP inside the app over localhost HTTP.** Instant answers from the app's cached scans, panel stays
   in sync, shares `ToolLocks`. Rejected: works only while the app runs, and needs an HTTP server plus
   an auth token in an app that deletes files: more code and more attack surface.
3. **Stdio binary that forwards to the running app over a socket.** Combines both, but has the cost of
   both. Rejected.

## Design

### Packaging

- New executable target `DiskWidgetMCP` in `Package.swift`, depending on `DiskWidgetCore`. The binary
  is named `disk-widget-mcp`.
- `scripts/build-app.sh` builds it (both architectures with `--universal`) and copies it to
  `Disk Widget.app/Contents/MacOS/disk-widget-mcp`. It is signed ad hoc before the app is signed.
- The user registers it once:
  `claude mcp add disk-widget -- "$HOME/Applications/Disk Widget.app/Contents/MacOS/disk-widget-mcp"`.
  README gets a section with this command.
- No third-party dependency. The package has none today. MCP over stdio is newline-delimited
  JSON-RPC 2.0 and needs only `initialize`, `notifications/initialized`, `ping`, `tools/list` and
  `tools/call`. It is written by hand with `Codable`/`JSONSerialization`.

### Where the code goes

- Protocol handling and tool handlers live in `DiskWidgetCore` (for example `MCP/MCPServer.swift`,
  `MCP/MCPTools.swift`), so they are unit-tested with `FakeRunner` like the rest. The executable target
  is a thin loop: read a line from stdin, hand it to the server, write the reply to stdout.
  Logs go to stderr only; stdout carries protocol messages only.
- Settings: `SettingsKey` (keys and defaults) moves from the app target to Core so both read the same
  keys. The MCP binary reads them with `UserDefaults(suiteName: "dev.local.disk-widget")`, because
  `UserDefaults.standard` in a helper binary does not map to the app's domain.
- Docker image removal (`docker image rm <target>`, no `-f`, error from stderr) moves from
  `AppModel.deleteImage` into a Core function used by both the app and the MCP server.

### Tools

Read tools (annotation `readOnlyHint: true`):

| Tool | Returns |
|------|---------|
| `disk_overview` | Free and total bytes of `/`, level (ok / warning / critical from the app's thresholds), base folder. Fast: no scans. |
| `list_caches` | Each `CacheAction`: id (`yarn`, `npm`, ...), title, bytes. Rows the app hides (tool missing, Docker stopped) come back as unavailable. |
| `list_docker_images` | Images with id, repository:tag, unique size, in use, dangling. Docker status when not running. |
| `list_node_modules` | Entries under the base folder with project path, freeable bytes, linked bytes, last modified. Parameters `min_mb` and `untouched_days` default to the app's settings. |
| `list_worktrees` | Worktrees under the base folder with path, branch, size, last commit, status summary, `can_remove`, `block_reason` and `ignored_kept` (the ignored files removal deletes, as the panel names them). |

Destructive tools (annotation `destructiveHint: true`). Each description says: "Ask the user and get
an explicit yes before calling this." Each returns what it did and the new free space.

| Tool | Input | Calls | Refuses when |
|------|-------|-------|--------------|
| `clean_cache` | `id` | Core `clean` | unknown id; reports bytes freed (measure before and after) |
| `remove_docker_image` | `id` | new Core image removal | image in use (checked from a fresh listing), Docker not running |
| `delete_node_modules` | `path` | Core `deleteNodeModules(path, base:)` with the base folder from settings | every `SafeDelete` check |
| `remove_worktree` | `path`, `confirm_ignored` | Core `removeWorktree` | path is not a linked worktree of a repository under the base folder, or Core's `blockReason` is set (same rule as the panel lock), or `confirm_ignored` is not exactly the current `ignoredKept` list |

`remove_worktree` takes a path, but Core needs a `WorktreeEntry`. The server resolves the path with
`realpath`, finds its main repository (`git rev-parse --git-common-dir`), checks that this repository
is under the base folder (resolved the same way), and looks the path up in a fresh
`git worktree list --porcelain` of that repository. `removeWorktree` then re-reads the status itself,
as it does for the app. The worktree itself may live outside the base folder, as the panel allows.
(Our call, from the builder check: it matches what the panel lists and removes.)

Ignored files (user's choice, option c): `git worktree remove` deletes ignored files that are not
rebuildable (`.env`, a local database). The panel names them in its confirmation. For agents,
`list_worktrees` returns them, the `remove_worktree` description tells the agent to name them to the
user, and `remove_worktree` takes `confirm_ignored`, an array of paths (empty when there are none).
The check runs inside Core, right before `git worktree remove`, on the `ignoredKept` it re-reads with
the status: `removeWorktree` gains an optional `expectedIgnored: [String]?` parameter (nil for the
app, which confirms in the panel) and throws `notRemovable` with the current list when the sets
differ. So a file that appeared after the user said yes blocks the removal.

Tool errors (refusals, failed commands) come back as tool results with `isError: true` and a plain
reason, so the agent can tell the user why. Protocol errors use JSON-RPC error codes.

### Concurrency

- Inside the server, a `ToolLocks` instance keeps one operation per tool, as in the app.
- The app and the server do not share locks. A `docker` or `yarn` command from each could overlap.
  Accepted: these tools handle concurrent calls, and the guards re-check state right before deleting.

## Constraints

- macOS 14+, Command Line Tools 27.x / Swift 6.4, `swiftLanguageModes: [.v5]`, tests with
  swift-testing through `scripts/test.sh`. No SwiftUI macros.
- Keep every deletion guard and its tests (see CLAUDE.md, "Safety rules for deletions").
- A tool called from Finder-less context has no shell PATH: the server uses `ProcessRunner`, which
  already resolves tools on `toolSearchPath(home:)`.
- Changelog entry under `## [Unreleased]`.

## Left to the builder

- Exact file split inside Core, JSON field names in tool results, the text of tool descriptions.
- Which MCP protocol version string to answer with (latest the agents accept; echo the client's when
  supported).
- Whether `list_*` results are sorted and capped (for example top 50 by size, with a total count).
- How the scan timeouts are set for tool calls.
