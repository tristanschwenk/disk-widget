import Foundation

private let listCap = 50

private func iso(_ date: Date?) -> JSONValue {
    guard let date else { return .null }
    return .string(ISO8601DateFormatter().string(from: date))
}

func bytes(_ n: Int64) -> JSONValue { .number(Double(n)) }

/// An optional non-negative whole number argument. Absent (or null) gives nil; any other type, a
/// fraction or a negative number is refused, naming the argument.
private func optionalCount(_ args: [String: JSONValue], _ name: String, max: Int) throws -> Int? {
    guard let v = args[name], v != .null else { return nil }
    guard let n = v.intValue, n >= 0, n <= max else {
        throw ToolRefusal(message: "Argument \(name) must be a whole number from 0 to \(max).")
    }
    return n
}

func objectSchema(_ properties: [String: JSONValue]) -> JSONValue {
    .object([
        "type": .string("object"),
        "properties": .object(properties),
        "additionalProperties": .bool(false),
    ])
}

/// Runs blocking file system work off the cooperative thread pool.
func offPool<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
    try await withCheckedThrowingContinuation { cont in
        DispatchQueue.global(qos: .utility).async {
            cont.resume(with: Result { try work() })
        }
    }
}

/// Runs the blocking node_modules scan off the cooperative thread pool.
private func scanNodeModulesOffPool(base: URL) async throws -> [NodeModulesEntry] {
    try await offPool { try scanNodeModules(base: base) }
}

public func readTools(_ ctx: MCPContext) -> [MCPTool] {
    [
        MCPTool(
            name: "disk_overview",
            description: "Returns free and total space of the Mac's disk, the level (ok, warning or critical) against the user's thresholds, and the folder the app scans. Fast.",
            inputSchema: objectSchema([:]), readOnly: true,
            call: { _ in
                let settings = ctx.settings()
                let disk: DiskSpace
                do { disk = try ctx.readDisk() } catch {
                    throw ToolRefusal(message: "Cannot read disk space: \(error.localizedDescription)")
                }
                let level = switch spaceLevel(free: disk.free, warningBelow: settings.warningBytes,
                                              criticalBelow: settings.criticalBytes) {
                case .normal: "ok"
                case .warning: "warning"
                case .critical: "critical"
                }
                return .object([
                    "free_bytes": bytes(disk.free), "total_bytes": bytes(disk.total),
                    "free_text": .string(formatBytes(disk.free)), "level": .string(level),
                    "base_folder": .string(settings.baseFolder.path),
                ])
            }),
        MCPTool(
            name: "list_caches",
            description: "Returns the size of each cleanable cache (npm, yarn, pnpm, Homebrew, Xcode DerivedData, Docker build cache, stopped containers and dangling images). A cache is unavailable when its tool is missing or not running. Fast.",
            inputSchema: objectSchema([:]), readOnly: true,
            call: { _ in
                let actions = CacheAction.allCases
                let sizes = await withTaskGroup(of: (Int, Int64?).self) { group in
                    for (i, action) in actions.enumerated() {
                        group.addTask {
                            (i, await ctx.locks.run(tool: action.tool) {
                                await measure(action, runner: ctx.runner, home: ctx.home)
                            })
                        }
                    }
                    var out = [Int64?](repeating: nil, count: actions.count)
                    for await (i, size) in group { out[i] = size }
                    return out
                }
                let rows = actions.enumerated().map { i, action -> JSONValue in
                    let size = sizes[i]
                    return .object([
                        "id": .string(action.id), "title": .string(action.title),
                        "bytes": size.map(bytes) ?? .null,
                        "bytes_text": size.map { .string(formatBytes($0)) } ?? .null,
                        "available": .bool(size != nil),
                    ])
                }
                return .object(["caches": .array(rows)])
            }),
        MCPTool(
            name: "list_docker_images",
            description: "Returns the Docker images with their unique size, the containers using them and whether they are dangling, largest first. Reports \"not running\" when Docker is stopped or missing. Fast.",
            inputSchema: objectSchema([:]), readOnly: true,
            call: { _ in
                let images: [DockerImage]? = await ctx.locks.run(tool: "docker") {
                    guard await dockerStatus(runner: ctx.runner) == .running else { return nil }
                    return await loadDockerImages(runner: ctx.runner)
                }
                guard let images else {
                    return .object(["docker": .string("not running"), "images": .array([])])
                }
                let rows = images.sorted { $0.uniqueSize > $1.uniqueSize }.map { img in
                    JSONValue.object([
                        "id": .string(img.id), "repository": .string(img.repository), "tag": .string(img.tag),
                        "unique_bytes": bytes(img.uniqueSize),
                        "in_use_by": .array(img.inUseBy.map { .string($0) }),
                        "dangling": .bool(img.repository == "<none>"),
                    ])
                }
                return .object(["docker": .string("running"), "images": .array(rows)])
            }),
        MCPTool(
            name: "list_node_modules",
            description: "Returns the node_modules folders under the base folder, largest first, with the space deleting them frees. May take up to a minute.",
            inputSchema: objectSchema([
                "min_mb": .object(["type": .string("integer"), "minimum": .number(0),
                                   "description": .string("Hide folders freeing less than this many MB. Defaults to the app setting.")]),
                "untouched_days": .object(["type": .string("integer"), "minimum": .number(0),
                                           "description": .string("Only projects not modified for this many days. Absent means no age filter.")]),
            ]), readOnly: true,
            call: { args in
                let minMB = try optionalCount(args, "min_mb", max: 10_000_000)
                let days = try optionalCount(args, "untouched_days", max: 36_500)
                let settings = ctx.settings()
                let minBytes = minMB.map { Int64($0) * SettingsKey.bytesPerMB } ?? settings.minNodeModulesBytes
                let all: [NodeModulesEntry]
                do { all = try await scanNodeModulesOffPool(base: settings.baseFolder) } catch {
                    throw ToolRefusal(message: error.localizedDescription)
                }
                var kept = largeNodeModules(all, minBytes: minBytes).shown
                if let days {
                    guard let cutoff = Calendar.current.date(byAdding: .day, value: -days, to: Date()) else {
                        throw ToolRefusal(message: "Argument untouched_days is out of range.")
                    }
                    kept = untouchedNodeModules(kept, before: cutoff)
                }
                let rows = kept.prefix(listCap).map { e in
                    JSONValue.object([
                        "path": .string(e.url.path), "project": .string(e.projectPath),
                        "freeable_bytes": bytes(e.size.freeable), "linked_bytes": bytes(e.size.linked),
                        "last_modified": iso(e.lastModified),
                    ])
                }
                return .object([
                    "base_folder": .string(settings.baseFolder.path),
                    "entries": .array(Array(rows)),
                    "total_count": .number(Double(kept.count)),
                    "hidden_count": .number(Double(all.count - kept.count)),
                ])
            }),
        MCPTool(
            name: "list_worktrees",
            description: "Returns the git worktrees under the base folder, largest first, with their status and whether each can be removed safely. May take up to a minute.",
            inputSchema: objectSchema([:]), readOnly: true,
            call: { _ in
                let settings = ctx.settings()
                let entries: [WorktreeEntry]
                do { entries = try await scanWorktrees(base: settings.baseFolder, runner: ctx.runner, lookUpPR: true) }
                catch { throw ToolRefusal(message: error.localizedDescription) }
                let rows = entries.prefix(listCap).map { e in
                    JSONValue.object([
                        "path": .string(e.url.path),
                        "branch": e.branch.map { .string($0) } ?? .null,
                        "size_bytes": bytes(e.size.freeable),
                        "last_commit": iso(e.lastCommit),
                        "summary": .array(e.status.summary.map { .string($0) }),
                        "can_remove": .bool(e.status.canRemove),
                        "block_reason": e.status.blockReason.map { .string($0) } ?? .null,
                        "ignored_kept": .array(e.status.ignoredKept.map { .string($0) }),
                    ])
                }
                return .object(["worktrees": .array(Array(rows)), "total_count": .number(Double(entries.count))])
            }),
    ]
}
