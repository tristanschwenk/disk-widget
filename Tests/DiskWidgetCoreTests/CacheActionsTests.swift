import Foundation
import Testing
@testable import DiskWidgetCore

private struct FakeRunner: CommandRunning {
    let handler: @Sendable (String, [String]) throws -> CommandResult
    func run(_ tool: String, _ args: [String], timeout: TimeInterval) async throws -> CommandResult {
        try handler(tool, args)
    }
}

private func ok(_ out: String = "") -> CommandResult { CommandResult(exitCode: 0, stdout: out, stderr: "") }

private func tempHome() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("cache-actions-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

private func write(_ bytes: Int, to url: URL) throws {
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(count: bytes).write(to: url)
}

private func fixture(_ name: String) throws -> String {
    let url = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Fixtures").appendingPathComponent(name)
    return try String(contentsOf: url, encoding: .utf8)
}

private final class Recorder<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var items: [T] = []
    func add(_ item: T) { lock.lock(); items.append(item); lock.unlock() }
    var all: [T] { lock.lock(); defer { lock.unlock() }; return items }
}

struct CacheActionsTests {
    @Test func noVolumeCommandEver() {
        for a in CacheAction.allCases {
            let args = a.cleanCommand ?? []
            #expect(!args.contains("volume") && !args.contains("--volumes") && !args.contains("-v") && !args.contains("-a"))
            #expect(!(args.first == "system" && args.contains("prune")))
        }
    }

    @Test func exactCommands() {
        #expect(CacheAction.dockerBuildCache.cleanCommand == ["builder", "prune", "-f"])
        #expect(CacheAction.dockerDanglingImages.cleanCommand == ["image", "prune", "-f"])
        #expect(CacheAction.dockerStoppedContainers.cleanCommand == ["container", "prune", "-f"])
        #expect(CacheAction.npm.cleanCommand == ["cache", "clean", "--force"])
        #expect(CacheAction.yarn.cleanCommand == ["cache", "clean"])
        #expect(CacheAction.pnpm.cleanCommand == ["store", "prune"])
        #expect(CacheAction.homebrew.cleanCommand == ["cleanup", "--prune=all"])
        #expect(CacheAction.xcodeDerivedData.cleanCommand == nil)
    }

    @Test func titlesToolsTimeouts() {
        #expect(CacheAction.allCases.map(\.title) == ["npm cache", "yarn cache", "pnpm store", "Docker build cache",
            "Docker dangling images", "Docker stopped containers", "Xcode DerivedData", "Homebrew cache"])
        #expect(CacheAction.allCases.map(\.tool) == ["npm", "yarn", "pnpm", "docker", "docker", "docker", "xcode", "brew"])
        #expect(CacheAction.dockerBuildCache.timeout == 600)
        #expect(CacheAction.npm.timeout == 120)
    }

    @Test func measureNilWhenToolMissing() async throws {
        let home = try tempHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let runner = FakeRunner { tool, _ in throw CommandError.notFound(tool) }
        #expect(await measure(.pnpm, runner: runner, home: home) == nil)
        #expect(await measure(.yarn, runner: runner, home: home) == nil)
        #expect(await measure(.homebrew, runner: runner, home: home) == nil)
    }

    @Test func measureNpmFolder() async throws {
        let home = try tempHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let runner = FakeRunner { _, _ in ok() }
        #expect(await measure(.npm, runner: runner, home: home) == nil)
        let cache = home.appendingPathComponent(".npm/_cacache")
        try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
        #expect(await measure(.npm, runner: runner, home: home) == 0)
        try write(100_000, to: cache.appendingPathComponent("a/file"))
        let size = await measure(.npm, runner: runner, home: home)
        #expect((size ?? 0) >= 100_000)
    }

    @Test func measureUsesPrintedFolder() async throws {
        let home = try tempHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let dir = home.appendingPathComponent("somewhere")
        try write(50_000, to: dir.appendingPathComponent("f"))
        let runner = FakeRunner { _, _ in ok(dir.path + "\n") }
        for a in [CacheAction.yarn, .pnpm, .homebrew] {
            let size = await measure(a, runner: runner, home: home)
            #expect((size ?? 0) >= 50_000)
        }
    }

    @Test func measurePnpmCountsOnlyUnlinkedFiles() async throws {
        let home = try tempHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let dir = home.appendingPathComponent("store")
        try write(50_000, to: dir.appendingPathComponent("free"))
        let linkedFile = dir.appendingPathComponent("linked")
        try write(200_000, to: linkedFile)
        try FileManager.default.linkItem(at: linkedFile, to: home.appendingPathComponent("project-link"))
        let runner = FakeRunner { _, _ in ok(dir.path + "\n") }
        let pnpm = await measure(.pnpm, runner: runner, home: home) ?? 0
        let yarn = await measure(.yarn, runner: runner, home: home) ?? 0
        #expect(pnpm >= 50_000 && pnpm < 200_000)
        #expect(yarn >= 250_000)
    }

    @Test func measureXcode() async throws {
        let home = try tempHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let runner = FakeRunner { _, _ in ok() }
        #expect(await measure(.xcodeDerivedData, runner: runner, home: home) == nil)
        try write(70_000, to: home.appendingPathComponent("Library/Developer/Xcode/DerivedData/App/x"))
        let size = await measure(.xcodeDerivedData, runner: runner, home: home)
        #expect((size ?? 0) >= 70_000)
    }

    @Test func measureDocker() async throws {
        let home = try tempHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let df = try fixture("system-df.jsonl")
        let dfv = try fixture("system-df-v.json")
        let ps = try fixture("ps-a.jsonl")
        let running = FakeRunner { _, args in
            if args.first == "info" { return ok("27.0") }
            if args == ["system", "df", "--format", "{{json .}}"] { return ok(df) }
            if args == ["system", "df", "-v", "--format", "{{json .}}"] { return ok(dfv) }
            if args == ["ps", "-a", "--no-trunc", "--format", "{{json .}}"] { return ok(ps) }
            return CommandResult(exitCode: 1, stdout: "", stderr: "unexpected")
        }
        #expect(await measure(.dockerBuildCache, runner: running, home: home) == 1_919_000_000)
        #expect(await measure(.dockerStoppedContainers, runner: running, home: home) == 273_400)
        let images = parseDockerImages(dfVerbose: dfv, psAll: ps)
        #expect(await measure(.dockerDanglingImages, runner: running, home: home) == danglingSize(images))

        let stopped = FakeRunner { _, _ in CommandResult(exitCode: 1, stdout: "", stderr: "daemon down") }
        #expect(await measure(.dockerBuildCache, runner: stopped, home: home) == nil)
        #expect(await measure(.dockerDanglingImages, runner: stopped, home: home) == nil)
        let missing = FakeRunner { tool, _ in throw CommandError.notFound(tool) }
        #expect(await measure(.dockerStoppedContainers, runner: missing, home: home) == nil)
    }

    @Test func cleanRunsExactCommand() async throws {
        let home = try tempHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let calls = Recorder<String>()
        let runner = FakeRunner { tool, args in calls.add(tool + " " + args.joined(separator: " ")); return ok() }
        try await clean(.dockerBuildCache, runner: runner, home: home)
        try await clean(.homebrew, runner: runner, home: home)
        #expect(calls.all == ["docker builder prune -f", "brew cleanup --prune=all"])
    }

    @Test func cleanThrowsOnNonZeroExit() async throws {
        let home = try tempHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let runner = FakeRunner { _, _ in CommandResult(exitCode: 1, stdout: "", stderr: "  boom\n") }
        do {
            try await clean(.npm, runner: runner, home: home)
            Issue.record("expected a throw")
        } catch {
            #expect(error.localizedDescription.contains("boom"))
            #expect((error as? CleanError)?.action == .npm)
        }
    }

    @Test func cleanXcodeDeletesContentsOnly() async throws {
        let home = try tempHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let runner = FakeRunner { _, _ in
            Issue.record("no command expected")
            return ok()
        }
        try await clean(.xcodeDerivedData, runner: runner, home: home) // missing: no-op
        let derived = home.appendingPathComponent("Library/Developer/Xcode/DerivedData")
        try write(10, to: derived.appendingPathComponent("App/x"))
        try write(10, to: derived.appendingPathComponent("top"))
        try await clean(.xcodeDerivedData, runner: runner, home: home)
        var isDir: ObjCBool = false
        #expect(FileManager.default.fileExists(atPath: derived.path, isDirectory: &isDir) && isDir.boolValue)
        #expect(try FileManager.default.contentsOfDirectory(atPath: derived.path).isEmpty)
    }

    @Test func sameToolSerialized() async {
        let locks = ToolLocks()
        let log = Recorder<(Date, Date)>()
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<2 {
                group.addTask {
                    await locks.run(tool: "docker") {
                        let s = Date()
                        try? await Task.sleep(nanoseconds: 200_000_000)
                        log.add((s, Date()))
                    }
                }
            }
        }
        let items = log.all.sorted { $0.0 < $1.0 }
        #expect(items.count == 2)
        #expect(items[0].1 <= items[1].0)
    }

    @Test func differentToolsParallel() async {
        // Overlap, not wall time: a timing threshold failed under load when other suites ran.
        let locks = ToolLocks()
        let log = Recorder<(Date, Date)>()
        await withTaskGroup(of: Void.self) { group in
            for tool in ["docker", "npm"] {
                group.addTask {
                    await locks.run(tool: tool) {
                        let s = Date()
                        try? await Task.sleep(nanoseconds: 300_000_000)
                        log.add((s, Date()))
                    }
                }
            }
        }
        let items = log.all.sorted { $0.0 < $1.0 }
        #expect(items.count == 2)
        #expect(items[1].0 < items[0].1)
    }

    @Test func lockReleasedAfterThrow() async {
        struct Boom: Error {}
        let locks = ToolLocks()
        do { try await locks.run(tool: "x") { throw Boom() } } catch {}
        let v = await locks.run(tool: "x") { 7 }
        #expect(v == 7)
    }
}
