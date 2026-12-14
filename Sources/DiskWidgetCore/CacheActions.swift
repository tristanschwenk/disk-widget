import Foundation

public enum CacheAction: String, CaseIterable, Identifiable, Sendable {
    case npm, yarn, pnpm, dockerBuildCache, dockerDanglingImages, dockerStoppedContainers, xcodeDerivedData, homebrew

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .npm: return "npm cache"
        case .yarn: return "yarn cache"
        case .pnpm: return "pnpm store"
        case .dockerBuildCache: return "Docker build cache"
        case .dockerDanglingImages: return "Docker dangling images"
        case .dockerStoppedContainers: return "Docker stopped containers"
        case .xcodeDerivedData: return "Xcode DerivedData"
        case .homebrew: return "Homebrew cache"
        }
    }

    /// The binary to run, or "xcode" for the action that needs none. Also the lock key.
    public var tool: String {
        switch self {
        case .npm: return "npm"
        case .yarn: return "yarn"
        case .pnpm: return "pnpm"
        case .dockerBuildCache, .dockerDanglingImages, .dockerStoppedContainers: return "docker"
        case .xcodeDerivedData: return "xcode"
        case .homebrew: return "brew"
        }
    }

    public var cleanCommand: [String]? {
        switch self {
        case .npm: return ["cache", "clean", "--force"]
        case .yarn: return ["cache", "clean"]
        case .pnpm: return ["store", "prune"]
        case .dockerBuildCache: return ["builder", "prune", "-f"]
        case .dockerDanglingImages: return ["image", "prune", "-f"]
        case .dockerStoppedContainers: return ["container", "prune", "-f"]
        case .xcodeDerivedData: return nil
        case .homebrew: return ["cleanup", "--prune=all"]
        }
    }

    public var timeout: TimeInterval { tool == "docker" ? 600 : 120 }
}

public struct CleanError: LocalizedError {
    public let action: CacheAction
    public let stderr: String

    public init(action: CacheAction, stderr: String) {
        self.action = action
        self.stderr = stderr
    }

    public var errorDescription: String? {
        let text = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? "\(action.title): the clean command failed" : "\(action.title): \(text)"
    }
}

private func derivedDataURL(_ home: URL) -> URL {
    home.appendingPathComponent("Library/Developer/Xcode/DerivedData")
}

/// Bytes the cache holds, or nil when the row should be hidden (tool missing, folder missing, Docker not running).
public func measure(_ action: CacheAction, runner: CommandRunning, home: URL) async -> Int64? {
    switch action {
    case .npm:
        return folderBytes(home.appendingPathComponent(".npm/_cacache"))
    case .xcodeDerivedData:
        return folderBytes(derivedDataURL(home))
    case .yarn:
        return await printedFolderBytes(runner, "yarn", ["cache", "dir"])
    case .pnpm:
        // Store files linked into projects are not freed by `store prune`: count only the unlinked ones.
        return await printedFolderBytes(runner, "pnpm", ["store", "path"], freeableOnly: true)
    case .homebrew:
        return await printedFolderBytes(runner, "brew", ["--cache"])
    case .dockerBuildCache, .dockerStoppedContainers:
        guard await dockerStatus(runner: runner) == .running,
              let out = await commandOutput(runner, ["system", "df", "--format", "{{json .}}"]) else { return nil }
        let df = parseDockerDF(out)
        return action == .dockerBuildCache ? df.buildCacheReclaimable : df.containersReclaimable
    case .dockerDanglingImages:
        guard await dockerStatus(runner: runner) == .running,
              let dfv = await commandOutput(runner, ["system", "df", "-v", "--format", "{{json .}}"]),
              let ps = await commandOutput(runner, ["ps", "-a", "--no-trunc", "--format", "{{json .}}"]) else { return nil }
        return danglingSize(parseDockerImages(dfVerbose: dfv, psAll: ps))
    }
}

/// Runs the clean command. Throws `CleanError` (with stderr) on a non-zero exit.
public func clean(_ action: CacheAction, runner: CommandRunning, home: URL) async throws {
    guard let args = action.cleanCommand else {
        try emptyFolder(derivedDataURL(home))
        return
    }
    let result = try await runner.run(action.tool, args, timeout: action.timeout)
    if result.exitCode != 0 {
        throw CleanError(action: action, stderr: result.stderr)
    }
}

private func folderBytes(_ url: URL, freeableOnly: Bool = false) -> Int64? {
    var isDir: ObjCBool = false
    guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue else { return nil }
    let size = measureFolder(url)
    return freeableOnly ? size.freeable : size.freeable + size.linked
}

private func printedFolderBytes(_ runner: CommandRunning, _ tool: String, _ args: [String], freeableOnly: Bool = false) async -> Int64? {
    guard let out = await commandOutput(runner, args, tool: tool) else { return nil }
    let path = out.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !path.isEmpty else { return nil }
    return folderBytes(URL(fileURLWithPath: path), freeableOnly: freeableOnly)
}

private func commandOutput(_ runner: CommandRunning, _ args: [String], tool: String = "docker") async -> String? {
    guard let r = try? await runner.run(tool, args, timeout: 30), r.exitCode == 0 else { return nil }
    return r.stdout
}

private func emptyFolder(_ url: URL) throws {
    let fm = FileManager.default
    guard let names = try? fm.contentsOfDirectory(atPath: url.path) else { return }
    for name in names {
        try fm.removeItem(at: url.appendingPathComponent(name))
    }
}
