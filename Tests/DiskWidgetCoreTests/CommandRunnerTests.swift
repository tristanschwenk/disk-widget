import Foundation
import Testing
@testable import DiskWidgetCore

struct CommandRunnerTests {
    @Test func runsEcho() async throws {
        let r = try await ProcessRunner(searchPath: ["/bin"]).run("echo", ["hi"], timeout: 5)
        #expect(r.exitCode == 0 && r.stdout == "hi\n")
    }

    @Test func missingToolThrowsNotFound() async {
        await #expect(throws: CommandError.notFound("pnpm-nope")) {
            try await ProcessRunner(searchPath: ["/bin"]).run("pnpm-nope", [], timeout: 5)
        }
    }

    @Test func missingAbsolutePathThrowsNotFound() async {
        await #expect(throws: CommandError.notFound("/nope/pnpm-nope")) {
            try await ProcessRunner(searchPath: ["/bin"]).run("/nope/pnpm-nope", [], timeout: 5)
        }
    }

    @Test func errorsHaveReadableDescriptions() {
        #expect(CommandError.notFound("pnpm").errorDescription == "pnpm not found")
        #expect(CommandError.timedOut(seconds: 120).errorDescription == "Timed out after 120 s")
    }

    @Test func resolveToolNilWhenAbsent() {
        #expect(resolveTool("pnpm-nope", searchPath: ["/bin"]) == nil)
    }

    @Test func resolveToolFindsEcho() {
        #expect(resolveTool("echo", searchPath: ["/nope", "/bin"]) == "/bin/echo")
    }

    @Test func timeoutKillsProcess() async {
        let start = Date()
        await #expect(throws: CommandError.timedOut(seconds: 1)) {
            try await ProcessRunner(searchPath: ["/bin"]).run("sleep", ["30"], timeout: 1)
        }
        #expect(Date().timeIntervalSince(start) < 5)
    }

    @Test func timeoutReturnsEvenWhenGrandchildHoldsPipes() async {
        let start = Date()
        await #expect(throws: CommandError.timedOut(seconds: 1)) {
            try await ProcessRunner(searchPath: ["/bin"]).run("sh", ["-c", "sleep 30 & wait"], timeout: 1)
        }
        #expect(Date().timeIntervalSince(start) < 5)
    }

    @Test func largeOutputDoesNotBlock() async throws {
        let r = try await ProcessRunner(searchPath: ["/bin", "/usr/bin"])
            .run("sh", ["-c", "head -c 500000 /dev/zero | tr '\\0' a; head -c 500000 /dev/zero | tr '\\0' b >&2"], timeout: 10)
        #expect(r.stdout.count == 500000 && r.stderr.count == 500000)
    }

    @Test func childGetsSearchPathAsPATH() async throws {
        let r = try await ProcessRunner(searchPath: ["/bin", "/usr/bin"]).run("sh", ["-c", "echo $PATH"], timeout: 5)
        #expect(r.stdout == "/bin:/usr/bin\n")
    }

    @Test func nvmPicksHighestVersion() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        for v in ["v9.0.0", "v24.22.2", "v26.13.1"] {
            try FileManager.default.createDirectory(
                at: home.appendingPathComponent(".nvm/versions/node/\(v)/bin"), withIntermediateDirectories: true)
        }
        let path = toolSearchPath(home: home)
        #expect(path.contains { $0.hasSuffix("/v26.13.1/bin") })
        #expect(!path.contains { $0.contains("/v9.0.0/") || $0.contains("/v24.22.2/") })
        #expect(Array(path.prefix(2)) == ["/opt/homebrew/bin", "/usr/local/bin"])
        #expect(Array(path.suffix(4)) == ["/usr/bin", "/bin", "/usr/sbin", "/sbin"])
    }

    @Test func noNvmStillHasSystemPaths() {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        #expect(toolSearchPath(home: home) == ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin"])
    }
}
