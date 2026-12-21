import Foundation
import Testing
@testable import DiskWidgetCore

private func fixture(_ name: String) throws -> String {
    let url = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("Fixtures").appendingPathComponent(name)
    return try String(contentsOf: url, encoding: .utf8)
}

private struct FakeRunner: CommandRunning {
    let handler: @Sendable (String, [String]) throws -> CommandResult
    func run(_ tool: String, _ args: [String], timeout: TimeInterval) async throws -> CommandResult {
        try handler(tool, args)
    }
}

private final class LockedCalls: @unchecked Sendable {
    private let lock = NSLock()
    private var calls: [[String]] = []
    func add(_ a: [String]) { lock.lock(); calls.append(a); lock.unlock() }
    var all: [[String]] { lock.lock(); defer { lock.unlock() }; return calls }
}

struct DockerTests {
    @Test func parsesSizes() {
        #expect(parseDockerSize("1.919GB") == 1_919_000_000)
        #expect(parseDockerSize("258.2MB (6%)") == 258_200_000)
        #expect(parseDockerSize("0B") == 0)
        #expect(parseDockerSize("12kB") == 12_000)
        #expect(parseDockerSize("1.5TB") == 1_500_000_000_000)
        #expect(parseDockerSize("garbage") == nil)
        #expect(parseDockerSize("") == nil)
        #expect(parseDockerSize("12XB") == nil)
        #expect(parseDockerSize("infGB") == nil)
        #expect(parseDockerSize("nanMB") == nil)
        #expect(parseDockerSize("1e30GB") == nil)
    }

    @Test func parsesSystemDF() throws {
        let df = parseDockerDF(try fixture("system-df.jsonl"))
        #expect(df.buildCacheReclaimable == 1_919_000_000)
        #expect(df.containersReclaimable == 273_400)
    }

    @Test func imagesSortedAndInUse() throws {
        let images = parseDockerImages(dfVerbose: try fixture("system-df-v.json"), psAll: try fixture("ps-a.jsonl"))
        #expect(images.count == 7)
        let sizes = images.map(\.uniqueSize)
        #expect(sizes == sizes.sorted(by: >))
        #expect(images.first { $0.repository == "web" }?.inUseBy == ["web-1"])
        #expect(images.first { $0.repository == "db" }?.inUseBy.sorted() == ["db-1", "db-2"])
        #expect(images.first { $0.repository == "cache" }?.inUseBy == ["cache-1"])
        #expect(images.first { $0.repository == "app" }?.inUseBy == [])
    }

    @Test func danglingSizeCountsUnusedNoneImages() throws {
        let images = parseDockerImages(dfVerbose: try fixture("system-df-v.json"), psAll: try fixture("ps-a.jsonl"))
        // one <none> image is used by an exited container (by ID), the other is free
        #expect(danglingSize(images) == 52_640_000)
    }

    private func df(_ rows: [(String, String, String)]) -> String {
        let items = rows.map { r in
            "{\"ID\":\"\(r.0)\",\"Repository\":\"\(r.1)\",\"Tag\":\"\(r.2)\",\"UniqueSize\":\"1MB\"}"
        }
        return "{\"Images\":[\(items.joined(separator: ","))]}"
    }

    private func ps(_ rows: [(String, String)]) -> String {
        rows.map { "{\"Image\":\"\($0.0)\",\"Names\":\"\($0.1)\"}" }.joined(separator: "\n")
    }

    @Test func shortAndFullIDsMatchBothWays() {
        let full = String(repeating: "ab12", count: 16)
        let short = String(full.prefix(12))
        let a = parseDockerImages(dfVerbose: df([("sha256:" + short, "<none>", "<none>")]), psAll: ps([(full, "c1")]))
        #expect(a.first?.inUseBy == ["c1"])
        let b = parseDockerImages(dfVerbose: df([("sha256:" + full, "<none>", "<none>")]), psAll: ps([(short, "c2")]))
        #expect(b.first?.inUseBy == ["c2"])
        let tooShort = parseDockerImages(dfVerbose: df([("sha256:" + full, "<none>", "<none>")]), psAll: ps([("ab12", "c3")]))
        #expect(tooShort.first?.inUseBy == [])
    }

    @Test func tagsSharingAnIDShareContainers() {
        let id = "sha256:" + String(repeating: "cd34", count: 16)
        let images = parseDockerImages(
            dfVerbose: df([(id, "repo", "1.0"), (id, "repo", "latest"), ("sha256:" + String(repeating: "ef56", count: 16), "other", "1")]),
            psAll: ps([("repo:1.0", "one"), ("repo", "two"), ("repo:1.0", "three")]))
        let repo = images.filter { $0.repository == "repo" }
        #expect(repo.count == 2)
        for r in repo { #expect(r.inUseBy.sorted() == ["one", "three", "two"]) }
        #expect(images.first { $0.repository == "other" }?.inUseBy == [])
    }

    @Test func rowIDsAreUniquePerTagAndRemoveArgument() {
        let id = "sha256:" + String(repeating: "cd34", count: 16)
        let images = parseDockerImages(
            dfVerbose: df([(id, "repo", "1.0"), (id, "repo", "latest"), (id, "<none>", "<none>")]), psAll: "")
        #expect(Set(images.map(\.rowID)).count == 3)
        #expect(images.allSatisfy { $0.id == id })
        let tagged = images.first { $0.tag == "1.0" }!
        #expect(removeArgument(for: tagged) == "repo:1.0")
        let none = images.first { $0.repository == "<none>" }!
        #expect(removeArgument(for: none) == id)
    }

    @Test func notRunningStatus() async {
        let fake = FakeRunner { _, args in
            CommandResult(exitCode: args.first == "info" ? 1 : 0, stdout: "", stderr: "")
        }
        #expect(await dockerStatus(runner: fake) == .notRunning)
    }

    @Test func runningStatus() async {
        let fake = FakeRunner { _, _ in CommandResult(exitCode: 0, stdout: "29.8.2\n", stderr: "") }
        #expect(await dockerStatus(runner: fake) == .running)
    }

    @Test func notInstalledStatus() async {
        let fake = FakeRunner { tool, _ in throw CommandError.notFound(tool) }
        #expect(await dockerStatus(runner: fake) == .notInstalled)
    }

    @Test func hidesImagesInUseOnRequest() {
        let used = DockerImage(id: "sha256:a", repository: "postgres", tag: "16", uniqueSize: 300, inUseBy: ["db"])
        let free = DockerImage(id: "sha256:b", repository: "node", tag: "22", uniqueSize: 200, inUseBy: [])
        let all = listedImages([used, free], showInUse: true)
        #expect(all.shown == [used, free])
        #expect(all.hiddenCount == 0)
        let removable = listedImages([used, free], showInUse: false)
        #expect(removable.shown == [free])
        #expect(removable.hiddenCount == 1)
    }

    // MARK: loading and removing images

    private func result(_ code: Int32, _ out: String = "", _ err: String = "") -> CommandResult {
        CommandResult(exitCode: code, stdout: out, stderr: err)
    }

    @Test func loadImagesParsesFixtures() async throws {
        let df = try fixture("system-df-v.json"), ps = try fixture("ps-a.jsonl")
        let runner = FakeRunner { _, args in result(0, args.first == "system" ? df : ps) }
        let loaded = await loadDockerImages(runner: runner)
        #expect(loaded == parseDockerImages(dfVerbose: df, psAll: ps))
    }

    @Test func loadImagesNilWhenDockerFails() async {
        let runner = FakeRunner { _, _ in result(1) }
        #expect(await loadDockerImages(runner: runner) == nil)
        let missing = FakeRunner { tool, _ in throw CommandError.notFound(tool) }
        #expect(await loadDockerImages(runner: missing) == nil)
    }

    @Test func removeRefusesImageInUse() async {
        let calls = LockedCalls()
        let runner = FakeRunner { _, args in calls.add(args); return result(0) }
        let image = DockerImage(id: "sha256:abc", repository: "web", tag: "1", uniqueSize: 1, inUseBy: ["web"])
        await #expect(throws: DockerImageError.inUse(["web"])) {
            try await removeDockerImage(image, runner: runner)
        }
        #expect(calls.all.isEmpty)
    }

    @Test func removeRunsWithoutForce() async throws {
        let calls = LockedCalls()
        let runner = FakeRunner { _, args in calls.add(args); return result(0) }
        let image = DockerImage(id: "sha256:abc", repository: "app", tag: "2", uniqueSize: 1, inUseBy: [])
        try await removeDockerImage(image, runner: runner)
        #expect(calls.all == [["image", "rm", removeArgument(for: image)]])
    }

    @Test func removeReportsStderr() async {
        let runner = FakeRunner { _, _ in result(1, "", "conflict\n") }
        let image = DockerImage(id: "sha256:abc", repository: "app", tag: "2", uniqueSize: 1, inUseBy: [])
        await #expect(throws: DockerImageError.failed("conflict")) {
            try await removeDockerImage(image, runner: runner)
        }
    }
}
