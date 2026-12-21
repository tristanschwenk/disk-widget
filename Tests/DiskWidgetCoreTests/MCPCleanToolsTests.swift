import Foundation
import Testing
@testable import DiskWidgetCore

private struct FakeRunner: CommandRunning {
    let handler: @Sendable (String, [String]) throws -> CommandResult
    func run(_ tool: String, _ args: [String], timeout: TimeInterval) async throws -> CommandResult {
        try handler(tool, args)
    }
}

/// Records every command a fake runner receives.
private final class Calls: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [[String]] = []
    func add(_ tool: String, _ args: [String]) { lock.withLock { items.append([tool] + args) } }
    var all: [[String]] { lock.withLock { items } }
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var n = 0
    func next() -> Int { lock.withLock { n += 1; return n } }
}

private let gitRunner = ProcessRunner(searchPath: ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin"])
private let ok = CommandResult(exitCode: 0, stdout: "", stderr: "")

private func temp(_ prefix: String) throws -> URL {
    // realpath: /var is a symlink to /private/var and git reports resolved paths.
    let raw = FileManager.default.temporaryDirectory.appending(path: "\(prefix)-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: raw, withIntermediateDirectories: true)
    return URL(fileURLWithPath: realpath(raw.path, nil).map { String(cString: $0) } ?? raw.path, isDirectory: true)
}

private func write(_ url: URL, _ text: String) throws {
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try text.write(to: url, atomically: true, encoding: .utf8)
}

private func write(_ url: URL, bytes: Int) throws {
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(repeating: 1, count: bytes).write(to: url)
}

private func settings(base: URL) -> DiskWidgetSettings {
    DiskWidgetSettings(baseFolder: base, warningBytes: 10_000_000_000, criticalBytes: 5_000_000_000,
                       minNodeModulesBytes: 50_000_000, staleAge: StaleAge(value: 6, unit: .months),
                       showImagesInUse: true, showBlockedWorktrees: true)
}

private func context(runner: CommandRunning = FakeRunner { tool, _ in throw CommandError.notFound(tool) },
                     home: URL = FileManager.default.temporaryDirectory,
                     base: URL = URL(fileURLWithPath: "/nonexistent")) -> MCPContext {
    MCPContext(runner: runner, home: home, settings: { settings(base: base) },
               readDisk: { DiskSpace(free: 20_000_000_000, total: 500_000_000_000) }, locks: ToolLocks())
}

private func call(_ ctx: MCPContext, _ name: String, _ args: [String: JSONValue] = [:]) async throws -> JSONValue {
    let tool = try #require(cleanTools(ctx).first { $0.name == name })
    return try await tool.call(args)
}

/// The refusal message a call throws, or nil when it succeeds or throws something else.
private func refusal(_ ctx: MCPContext, _ name: String, _ args: [String: JSONValue] = [:]) async -> String? {
    do {
        _ = try await call(ctx, name, args)
        return nil
    } catch let r as ToolRefusal {
        return r.message
    } catch {
        return nil
    }
}

// MARK: Docker fakes

private let imageA = "sha256:a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1a1"
private let imageA2 = "sha256:a1a1a1a1a1a1ffffffffffffffffffffffffffffffffffffffffffffffffffff"
private let imageB = "sha256:b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2b2"

private func dfVerbose(_ images: [(id: String, repo: String, tag: String)]) -> String {
    let rows = images.map {
        "{\"ID\":\"\($0.id)\",\"Repository\":\"\($0.repo)\",\"Tag\":\"\($0.tag)\",\"UniqueSize\":\"100MB\"}"
    }
    return "{\"Images\":[\(rows.joined(separator: ","))]}"
}

/// A Docker that lists `images` with `ps` rows and records `image rm` calls.
private func dockerRunner(_ images: [(id: String, repo: String, tag: String)], ps: String = "",
                          calls: Calls) -> FakeRunner {
    FakeRunner { tool, args in
        calls.add(tool, args)
        guard tool == "docker" else { throw CommandError.notFound(tool) }
        if args.starts(with: ["system", "df", "-v"]) { return CommandResult(exitCode: 0, stdout: dfVerbose(images), stderr: "") }
        if args.starts(with: ["ps"]) { return CommandResult(exitCode: 0, stdout: ps, stderr: "") }
        if args.starts(with: ["image", "rm"]) { return ok }
        return CommandResult(exitCode: 1, stdout: "", stderr: "unexpected")
    }
}

private func removals(_ calls: Calls) -> [[String]] { calls.all.filter { $0.starts(with: ["docker", "image", "rm"]) } }

// MARK: git helpers (from WorktreesTests)

@discardableResult
private func git(_ dir: URL, _ args: String...) throws -> String {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/git")
    p.arguments = ["-C", dir.path] + args
    var env = ProcessInfo.processInfo.environment
    env["GIT_AUTHOR_NAME"] = "t"; env["GIT_AUTHOR_EMAIL"] = "t@example.com"
    env["GIT_COMMITTER_NAME"] = "t"; env["GIT_COMMITTER_EMAIL"] = "t@example.com"
    env["GIT_CONFIG_GLOBAL"] = "/dev/null"
    p.environment = env
    let out = Pipe()
    p.standardOutput = out
    p.standardError = Pipe()
    try p.run()
    p.waitUntilExit()
    let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    if p.terminationStatus != 0 { throw NSError(domain: "git \(args.joined(separator: " "))", code: Int(p.terminationStatus)) }
    return text
}

/// base/origin.git (bare remote), base/app (main repo, main pushed), base/app-wt (linked worktree on
/// branch feat). `.env` is ignored.
private func makeRepoWithWorktree() throws -> (base: URL, repo: URL, wt: URL) {
    let base = try temp("dw-mcp-wt")
    let remote = base.appending(path: "origin.git")
    try FileManager.default.createDirectory(at: remote, withIntermediateDirectories: true)
    try git(remote, "init", "-q", "--bare", "-b", "main")
    let repo = base.appending(path: "app")
    try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
    try git(repo, "init", "-q", "-b", "main")
    try write(repo.appending(path: ".gitignore"), "node_modules/\n.env\n")
    try write(repo.appending(path: "a.txt"), "a")
    try git(repo, "add", ".")
    try git(repo, "commit", "-q", "-m", "init")
    try git(repo, "remote", "add", "origin", remote.path)
    try git(repo, "push", "-q", "-u", "origin", "main")
    let wt = base.appending(path: "app-wt")
    try git(repo, "worktree", "add", "-q", "-b", "feat", wt.path)
    return (base, repo, wt)
}

@Suite struct MCPCleanToolsTests {
    @Test func listsTheFourDestructiveTools() {
        let tools = cleanTools(context())
        #expect(tools.map(\.name) == ["clean_cache", "remove_docker_image", "delete_node_modules", "remove_worktree"])
        for tool in tools {
            #expect(!tool.readOnly)
            #expect(tool.description.contains("Ask the user and get an explicit yes before calling this."))
        }
        let wt = tools.last?.description ?? ""
        #expect(wt.contains("Name every file in ignored_kept to the user, then pass that list as confirm_ignored."))
        #expect(wt.contains("an ignored folder counts as one entry"))
        #expect(wt.contains("node_modules is deleted without being listed"))
    }

    @Test func missingOrWrongTypedArgumentsRefused() async throws {
        let ctx = context()
        #expect(await refusal(ctx, "clean_cache")?.contains("id") == true)
        #expect(await refusal(ctx, "clean_cache", ["id": .number(1)])?.contains("id") == true)
        #expect(await refusal(ctx, "remove_docker_image")?.contains("id") == true)
        #expect(await refusal(ctx, "delete_node_modules", ["path": .bool(true)])?.contains("path") == true)
        #expect(await refusal(ctx, "remove_worktree", ["confirm_ignored": .array([])])?.contains("path") == true)
        #expect(await refusal(ctx, "remove_worktree", ["path": .string("/x"), "confirm_ignored": .array([.number(1)])])?
            .contains("confirm_ignored") == true)
    }

    // MARK: clean_cache

    @Test func cleanCacheUnknownIdRefused() async throws {
        let calls = Calls()
        let ctx = context(runner: FakeRunner { tool, args in calls.add(tool, args); return ok })
        let message = try #require(await refusal(ctx, "clean_cache", ["id": .string("everything")]))
        #expect(message.contains("everything"))
        for action in CacheAction.allCases { #expect(message.contains(action.id)) }
        #expect(calls.all.isEmpty)
    }

    @Test func cleanCacheReportsFreed() async throws {
        let home = try temp("dw-mcp-home")
        defer { try? FileManager.default.removeItem(at: home) }
        let cache = home.appending(path: ".npm/_cacache")
        try write(cache.appending(path: "content/blob"), bytes: 200_000)
        let calls = Calls()
        let runner = FakeRunner { tool, args in
            calls.add(tool, args)
            if tool == "npm" && args == ["cache", "clean", "--force"] { try FileManager.default.removeItem(at: cache) }
            return ok
        }
        let r = try await call(context(runner: runner, home: home), "clean_cache", ["id": .string("npm")])
        #expect(calls.all == [["npm", "cache", "clean", "--force"]])
        #expect((r["freed_bytes"]?.intValue ?? 0) > 0)
        #expect(r["free_bytes"]?.intValue == 20_000_000_000)
        #expect(r["free_text"]?.stringValue == formatBytes(20_000_000_000))
        #expect(r["done"]?.stringValue != nil)
    }

    @Test func cleanCacheOmitsFreedWhenAfterMeasureFails() async throws {
        let dfCalls = Counter()
        let runner = FakeRunner { tool, args in
            guard tool == "docker" else { throw CommandError.notFound(tool) }
            if args.starts(with: ["system", "df", "-v"]) {
                if dfCalls.next() > 1 { return CommandResult(exitCode: 1, stdout: "", stderr: "gone") }
                return CommandResult(exitCode: 0, stdout: dfVerbose([(imageB, "<none>", "<none>")]), stderr: "")
            }
            if args.starts(with: ["ps"]) { return ok }
            return ok
        }
        let r = try await call(context(runner: runner), "clean_cache", ["id": .string("dockerDanglingImages")])
        #expect(r["freed_bytes"] == nil)
        #expect(r["done"]?.stringValue != nil)
    }

    @Test func cleanCacheFailureRefused() async throws {
        let runner = FakeRunner { _, _ in CommandResult(exitCode: 1, stdout: "", stderr: "boom") }
        let message = try #require(await refusal(context(runner: runner), "clean_cache", ["id": .string("yarn")]))
        #expect(message.contains("boom"))
    }

    // MARK: remove_docker_image

    @Test func dockerImageInUseRefused() async throws {
        let calls = Calls()
        let ps = "{\"Image\":\"web\",\"Names\":\"web-1\"}\n"
        let ctx = context(runner: dockerRunner([(imageA, "web", "latest")], ps: ps, calls: calls))
        let message = try #require(await refusal(ctx, "remove_docker_image", ["id": .string("web:latest")]))
        #expect(message == DockerImageError.inUse(["web-1"]).localizedDescription)
        #expect(removals(calls).isEmpty)
    }

    @Test func dockerImageAmbiguousPrefixRefused() async throws {
        let calls = Calls()
        let ctx = context(runner: dockerRunner([(imageA, "web", "latest"), (imageA2, "api", "1")], calls: calls))
        let message = try #require(await refusal(ctx, "remove_docker_image", ["id": .string("a1a1a1a1a1a1")]))
        #expect(message.lowercased().contains("ambiguous"))
        #expect(removals(calls).isEmpty)
        // A prefix shorter than 12 characters matches nothing.
        let short = try #require(await refusal(ctx, "remove_docker_image", ["id": .string("a1a1a1")]))
        #expect(short == DockerImageError.notFound("a1a1a1").localizedDescription)
        #expect(removals(calls).isEmpty)
    }

    @Test func dockerImageRemovedByIdPrefixOrName() async throws {
        let calls = Calls()
        let ctx = context(runner: dockerRunner([(imageA, "web", "latest"), (imageB, "<none>", "<none>")], calls: calls))
        let r = try await call(ctx, "remove_docker_image", ["id": .string("sha256:b2b2b2b2b2b2")])
        #expect(r["free_bytes"]?.intValue == 20_000_000_000)
        #expect(r["free_text"] != nil)
        _ = try await call(ctx, "remove_docker_image", ["id": .string("web:latest")])
        #expect(removals(calls) == [["docker", "image", "rm", imageB], ["docker", "image", "rm", "web:latest"]])
    }

    @Test func dockerNotRunningRefused() async throws {
        let calls = Calls()
        let down = FakeRunner { tool, args in
            calls.add(tool, args)
            return CommandResult(exitCode: 1, stdout: "", stderr: "Cannot connect to the Docker daemon")
        }
        #expect(await refusal(context(runner: down), "remove_docker_image", ["id": .string("web:latest")])
            == "Docker is not running")
        #expect(await refusal(context(), "remove_docker_image", ["id": .string("web:latest")]) == "Docker is not running")
        #expect(removals(calls).isEmpty)
    }

    @Test func dockerRunnerErrorDuringRemovalIsNotRunning() async throws {
        let images = dfVerbose([(imageA, "web", "latest")])
        let runner = FakeRunner { _, args in
            if args.starts(with: ["system"]) { return CommandResult(exitCode: 0, stdout: images, stderr: "") }
            if args.starts(with: ["ps"]) { return ok }
            throw CommandError.timedOut(seconds: 600)
        }
        #expect(await refusal(context(runner: runner), "remove_docker_image", ["id": .string("web:latest")])
            == "Docker is not running")
    }

    // MARK: delete_node_modules

    @Test func nodeModulesOutsideBaseRefused() async throws {
        let root = try temp("dw-mcp-nm")
        defer { try? FileManager.default.removeItem(at: root) }
        let base = root.appending(path: "base")
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        let outside = root.appending(path: "other/node_modules")
        try write(outside.appending(path: "pkg/index.js"), "x")
        let message = await refusal(context(base: base), "delete_node_modules", ["path": .string(outside.path)])
        #expect(message == DeleteError.outsideBase.localizedDescription)
        #expect(FileManager.default.fileExists(atPath: outside.appending(path: "pkg/index.js").path))
    }

    @Test func nodeModulesSymlinkRefused() async throws {
        let base = try temp("dw-mcp-nm")
        defer { try? FileManager.default.removeItem(at: base) }
        let real = base.appending(path: "real")
        try write(real.appending(path: "keep.txt"), "keep")
        let link = base.appending(path: "proj/node_modules")
        try FileManager.default.createDirectory(at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
        let message = await refusal(context(base: base), "delete_node_modules", ["path": .string(link.path)])
        #expect(message == DeleteError.isSymlink.localizedDescription)
        #expect(FileManager.default.fileExists(atPath: real.appending(path: "keep.txt").path))
    }

    @Test func nodeModulesDeletedWithFreedBytes() async throws {
        let base = try temp("dw-mcp-nm")
        defer { try? FileManager.default.removeItem(at: base) }
        let nm = base.appending(path: "proj/node_modules")
        try write(nm.appending(path: "pkg/blob"), bytes: 100_000)
        let r = try await call(context(base: base), "delete_node_modules", ["path": .string(nm.path)])
        #expect(!FileManager.default.fileExists(atPath: nm.path))
        #expect((r["freed_bytes"]?.intValue ?? 0) >= 100_000)
        #expect(r["free_bytes"]?.intValue == 20_000_000_000)
    }

    @Test func unusableBaseFolderRefused() async throws {
        for base in [URL(fileURLWithPath: ""), URL(fileURLWithPath: "/"), URL(fileURLWithPath: "relative")] {
            let ctx = context(base: base)
            let nm = await refusal(ctx, "delete_node_modules", ["path": .string("/tmp/x/node_modules")])
            #expect(nm?.contains("base folder") == true)
            let wt = await refusal(ctx, "remove_worktree", ["path": .string("/tmp/x"), "confirm_ignored": .array([])])
            #expect(wt?.contains("base folder") == true)
        }
    }

    // MARK: remove_worktree

    @Test func worktreeMissingConfirmRefused() async throws {
        let (base, _, wt) = try makeRepoWithWorktree()
        defer { try? FileManager.default.removeItem(at: base) }
        let message = try #require(await refusal(context(runner: gitRunner, base: base), "remove_worktree",
                                                 ["path": .string(wt.path)]))
        #expect(message.contains("confirm_ignored"))
        #expect(message.contains("list_worktrees"))
        #expect(FileManager.default.fileExists(atPath: wt.path))
    }

    @Test func worktreeLockedRefused() async throws {
        let (base, _, wt) = try makeRepoWithWorktree()
        defer { try? FileManager.default.removeItem(at: base) }
        try write(wt.appending(path: "late.txt"), "l")
        let message = await refusal(context(runner: gitRunner, base: base), "remove_worktree",
                                    ["path": .string(wt.path), "confirm_ignored": .array([])])
        #expect(message == WorktreeError.notRemovable("1 change not committed").localizedDescription)
        #expect(FileManager.default.fileExists(atPath: wt.appending(path: "late.txt").path))
    }

    @Test func worktreeIgnoredMismatchRefused() async throws {
        let (base, _, wt) = try makeRepoWithWorktree()
        defer { try? FileManager.default.removeItem(at: base) }
        try write(wt.appending(path: ".env"), "LOCAL=1")
        let message = try #require(await refusal(context(runner: gitRunner, base: base), "remove_worktree",
                                                 ["path": .string(wt.path), "confirm_ignored": .array([])]))
        #expect(message.contains("ignored files changed"))
        #expect(message.contains(".env"))
        #expect(FileManager.default.fileExists(atPath: wt.appending(path: ".env").path))
    }

    @Test func worktreeRemovedWhenConfirmed() async throws {
        let (base, repo, wt) = try makeRepoWithWorktree()
        defer { try? FileManager.default.removeItem(at: base) }
        try write(wt.appending(path: ".env"), "LOCAL=1")
        try write(wt.appending(path: "node_modules/pkg/index.js"), "x")
        let r = try await call(context(runner: gitRunner, base: base), "remove_worktree",
                               ["path": .string(wt.path + "/"), "confirm_ignored": .array([.string(".env")])])
        #expect(!FileManager.default.fileExists(atPath: wt.path))
        #expect(try git(repo, "branch", "--list", "feat").contains("feat"))
        #expect(r["free_bytes"]?.intValue == 20_000_000_000)
        #expect(r["done"]?.stringValue != nil)
    }
}
