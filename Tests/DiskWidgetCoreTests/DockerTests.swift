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
}
