import Foundation
import Testing
@testable import DiskWidgetCore

private struct FakeRunner: CommandRunning {
    let handler: @Sendable (String, [String]) throws -> CommandResult
    func run(_ tool: String, _ args: [String], timeout: TimeInterval) async throws -> CommandResult {
        try handler(tool, args)
    }
}

private func temp(_ prefix: String) throws -> URL {
    let raw = FileManager.default.temporaryDirectory.appending(path: "\(prefix)-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: raw, withIntermediateDirectories: true)
    return URL(fileURLWithPath: realpath(raw.path, nil).map { String(cString: $0) } ?? raw.path, isDirectory: true)
}

private func write(_ url: URL, bytes: Int) throws {
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(repeating: 1, count: bytes).write(to: url)
}

private func settings(base: URL, minMB: Int64 = 50) -> DiskWidgetSettings {
    DiskWidgetSettings(baseFolder: base, warningBytes: 10_000_000_000, criticalBytes: 5_000_000_000,
                       minNodeModulesBytes: minMB * 1_000_000, staleAge: StaleAge(value: 6, unit: .months),
                       showImagesInUse: true, showBlockedWorktrees: true)
}

private func context(runner: CommandRunning = FakeRunner { tool, _ in throw CommandError.notFound(tool) },
                     base: URL = URL(fileURLWithPath: "/nonexistent"), minMB: Int64 = 50,
                     free: Int64 = 20_000_000_000) -> MCPContext {
    MCPContext(runner: runner, home: FileManager.default.temporaryDirectory,
               settings: { settings(base: base, minMB: minMB) },
               readDisk: { DiskSpace(free: free, total: 500_000_000_000) }, locks: ToolLocks())
}

private func call(_ ctx: MCPContext, _ name: String, _ args: [String: JSONValue] = [:]) async throws -> JSONValue {
    let tool = try #require(readTools(ctx).first { $0.name == name })
    return try await tool.call(args)
}

private func git(_ dir: URL, _ args: String...) throws {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/git")
    p.arguments = ["-C", dir.path] + args
    var env = ProcessInfo.processInfo.environment
    env["GIT_AUTHOR_NAME"] = "t"; env["GIT_AUTHOR_EMAIL"] = "t@example.com"
    env["GIT_COMMITTER_NAME"] = "t"; env["GIT_COMMITTER_EMAIL"] = "t@example.com"
    env["GIT_CONFIG_GLOBAL"] = "/dev/null"
    p.environment = env
    p.standardOutput = Pipe(); p.standardError = Pipe()
    try p.run(); p.waitUntilExit()
    if p.terminationStatus != 0 { throw NSError(domain: "git \(args.joined(separator: " "))", code: Int(p.terminationStatus)) }
}

@Suite struct MCPReadToolsTests {
    @Test func listsTheFiveReadTools() {
        let tools = readTools(context())
        #expect(tools.map(\.name) == ["disk_overview", "list_caches", "list_docker_images", "list_node_modules", "list_worktrees"])
        #expect(tools.filter { !$0.readOnly }.isEmpty)
    }

    @Test func overviewLevelUsesSettings() async throws {
        let r = try await call(context(free: 4_000_000_000), "disk_overview")
        #expect(r["level"]?.stringValue == "critical")
        #expect(r["free_bytes"]?.intValue == 4_000_000_000)
        #expect(r["total_bytes"]?.intValue == 500_000_000_000)
        #expect(r["base_folder"]?.stringValue == "/nonexistent")
        #expect(r["free_text"]?.stringValue == formatBytes(4_000_000_000))
        #expect(try await call(context(free: 7_000_000_000), "disk_overview")["level"]?.stringValue == "warning")
        #expect(try await call(context(), "disk_overview")["level"]?.stringValue == "ok")
    }

    @Test func cachesMarkMissingToolUnavailable() async throws {
        let r = try await call(context(), "list_caches")
        let caches = try #require(r["caches"]?.arrayValue)
        #expect(caches.count == CacheAction.allCases.count)
        let yarn = try #require(caches.first { $0["id"]?.stringValue == "yarn" })
        #expect(yarn["available"] == .bool(false))
        #expect(yarn["bytes"] == .null)
        #expect(yarn["title"]?.stringValue == "yarn cache")
    }

    @Test func dockerNotRunningIsReported() async throws {
        let runner = FakeRunner { _, _ in CommandResult(exitCode: 1, stdout: "", stderr: "daemon down") }
        let r = try await call(context(runner: runner), "list_docker_images")
        #expect(r["docker"]?.stringValue == "not running")
        #expect(r["images"] == .array([]))
    }

    @Test func dockerListFailureIsNotAnEmptyList() async throws {
        let runner = FakeRunner { _, args in
            args.first == "info" ? CommandResult(exitCode: 0, stdout: "27", stderr: "") : CommandResult(exitCode: 1, stdout: "", stderr: "boom")
        }
        let r = try await call(context(runner: runner), "list_docker_images")
        #expect(r["docker"]?.stringValue == "not running")
    }

    @Test func danglingIsFalseForAnUntaggedImageInUse() async throws {
        let df = "{\"Images\":[{\"ID\":\"sha256:a1a1a1a1a1a1a1a1\",\"Repository\":\"<none>\",\"Tag\":\"<none>\",\"UniqueSize\":\"100MB\"},"
            + "{\"ID\":\"sha256:b2b2b2b2b2b2b2b2\",\"Repository\":\"<none>\",\"Tag\":\"<none>\",\"UniqueSize\":\"90MB\"}]}"
        let ps = "{\"Image\":\"a1a1a1a1a1a1\",\"Names\":\"job-1\"}\n"
        let runner = FakeRunner { _, args in
            if args.starts(with: ["system", "df", "-v"]) { return CommandResult(exitCode: 0, stdout: df, stderr: "") }
            if args.starts(with: ["ps"]) { return CommandResult(exitCode: 0, stdout: ps, stderr: "") }
            return CommandResult(exitCode: 0, stdout: "27", stderr: "")
        }
        let r = try await call(context(runner: runner), "list_docker_images")
        let rows = try #require(r["images"]?.arrayValue)
        let used = try #require(rows.first { $0["id"]?.stringValue?.hasPrefix("sha256:a1") == true })
        let free = try #require(rows.first { $0["id"]?.stringValue?.hasPrefix("sha256:b2") == true })
        #expect(used["dangling"] == .bool(false))
        #expect(free["dangling"] == .bool(true))
    }

    @Test func nodeModulesUsesSettingsMinSize() async throws {
        let base = try temp("dw-mcp-nm")
        defer { try? FileManager.default.removeItem(at: base) }
        try write(base.appending(path: "small/node_modules/a.bin"), bytes: 10_000_000)
        try write(base.appending(path: "big/node_modules/a.bin"), bytes: 60_000_000)
        let ctx = context(base: base, minMB: 50)
        let r = try await call(ctx, "list_node_modules")
        let entries = try #require(r["entries"]?.arrayValue)
        #expect(entries.count == 1)
        #expect(entries[0]["project"]?.stringValue == "big")
        #expect(r["hidden_count"]?.intValue == 1)
        #expect(r["total_count"]?.intValue == 1)
        let all = try await call(ctx, "list_node_modules", ["min_mb": .number(0)])
        #expect(all["entries"]?.arrayValue?.count == 2)
        #expect(all["hidden_count"]?.intValue == 0)
    }

    @Test func nodeModulesUntouchedDaysFilters() async throws {
        let base = try temp("dw-mcp-nm")
        defer { try? FileManager.default.removeItem(at: base) }
        try write(base.appending(path: "p/node_modules/a.bin"), bytes: 1_000_000)
        let r = try await call(context(base: base), "list_node_modules", ["min_mb": .number(0), "untouched_days": .number(30)])
        #expect(r["entries"]?.arrayValue?.isEmpty == true)
        #expect(r["hidden_count"]?.intValue == 1)
    }

    @Test func nodeModulesBadArgumentIsRefused() async throws {
        let ctx = context()
        for args: [String: JSONValue] in [["min_mb": .string("big")], ["min_mb": .number(-1)],
                                          ["untouched_days": .string("x")], ["untouched_days": .number(1.5)],
                                          ["min_mb": .number(1e13)], ["untouched_days": .number(1e12)]] {
            let name = args.keys.first!
            do {
                _ = try await call(ctx, "list_node_modules", args)
                Issue.record("expected refusal for \(args)")
            } catch let refusal as ToolRefusal {
                #expect(refusal.message.contains(name))
            }
        }
    }

    @Test func nodeModulesMissingBaseIsRefused() async throws {
        await #expect(throws: ToolRefusal.self) { try await call(context(), "list_node_modules") }
    }

    @Test func worktreesExposeIgnoredKept() async throws {
        let base = try temp("dw-mcp-wt")
        defer { try? FileManager.default.removeItem(at: base) }
        let fm = FileManager.default
        let remote = base.appending(path: "origin.git")
        try fm.createDirectory(at: remote, withIntermediateDirectories: true)
        try git(remote, "init", "-q", "--bare", "-b", "main")
        let repo = base.appending(path: "app")
        try fm.createDirectory(at: repo, withIntermediateDirectories: true)
        try git(repo, "init", "-q", "-b", "main")
        try "node_modules/\n.env\n".write(to: repo.appending(path: ".gitignore"), atomically: true, encoding: .utf8)
        try "a".write(to: repo.appending(path: "a.txt"), atomically: true, encoding: .utf8)
        try git(repo, "add", ".")
        try git(repo, "commit", "-q", "-m", "init")
        try git(repo, "remote", "add", "origin", remote.path)
        try git(repo, "push", "-q", "-u", "origin", "main")
        let wt = base.appending(path: "app-wt")
        try git(repo, "worktree", "add", "-q", "-b", "feat", wt.path)
        try "LOCAL=1".write(to: wt.appending(path: ".env"), atomically: true, encoding: .utf8)

        let runner = ProcessRunner(searchPath: ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin"])
        let r = try await call(context(runner: runner, base: base), "list_worktrees")
        let e = try #require(r["worktrees"]?.arrayValue?.first)
        #expect(e["ignored_kept"] == .array([.string(".env")]))
        #expect(e["can_remove"] == .bool(true))
        #expect(e["block_reason"] == .null)
        #expect(e["branch"]?.stringValue == "feat")
        #expect(e["path"]?.stringValue == wt.path)
        #expect(r["total_count"]?.intValue == 1)
    }

    @Test func worktreesGitMissingIsRefused() async throws {
        let base = try temp("dw-mcp-wt")
        defer { try? FileManager.default.removeItem(at: base) }
        await #expect(throws: ToolRefusal.self) { try await call(context(base: base), "list_worktrees") }
    }
}
