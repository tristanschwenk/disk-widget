import Foundation

public struct CommandResult: Sendable {
    public let exitCode: Int32
    public let stdout: String
    public let stderr: String

    public init(exitCode: Int32, stdout: String, stderr: String) {
        self.exitCode = exitCode
        self.stdout = stdout
        self.stderr = stderr
    }
}

public enum CommandError: Error, Equatable {
    case notFound(String)
    case timedOut(seconds: Int)
}

extension CommandError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .notFound(let tool): return "\(tool) not found"
        case .timedOut(let seconds): return "Timed out after \(seconds) s"
        }
    }
}

public protocol CommandRunning: Sendable {
    func run(_ tool: String, _ args: [String], timeout: TimeInterval) async throws -> CommandResult
}

/// Folders to look for tools in, for an app launched outside a shell (no Homebrew or nvm PATH).
public func toolSearchPath(home: URL) -> [String] {
    var path = ["/opt/homebrew/bin", "/usr/local/bin"]
    let nodeRoot = home.appendingPathComponent(".nvm/versions/node")
    if let names = try? FileManager.default.contentsOfDirectory(atPath: nodeRoot.path),
       let best = names.compactMap({ name in versionNumbers(name).map { (name, $0) } })
           .max(by: { $0.1.lexicographicallyPrecedes($1.1) }) {
        path.append(nodeRoot.appendingPathComponent(best.0).appendingPathComponent("bin").path)
    }
    path += ["/usr/bin", "/bin", "/usr/sbin", "/sbin"]
    return path
}

private func versionNumbers(_ name: String) -> [Int]? {
    let trimmed = name.hasPrefix("v") ? String(name.dropFirst()) : name
    let parts = trimmed.split(separator: ".").map { Int($0) }
    guard !parts.isEmpty, !parts.contains(where: { $0 == nil }) else { return nil }
    return parts.compactMap { $0 }
}

/// Returns the absolute path of an executable named `name` found on `searchPath`, or nil.
public func resolveTool(_ name: String, searchPath: [String]) -> String? {
    let fm = FileManager.default
    if name.hasPrefix("/") {
        return fm.isExecutableFile(atPath: name) ? name : nil
    }
    for dir in searchPath {
        let candidate = (dir as NSString).appendingPathComponent(name)
        var isDir: ObjCBool = false
        if fm.fileExists(atPath: candidate, isDirectory: &isDir), !isDir.boolValue, fm.isExecutableFile(atPath: candidate) {
            return candidate
        }
    }
    return nil
}

public struct ProcessRunner: CommandRunning {
    private let searchPath: [String]

    public init(searchPath: [String]) {
        self.searchPath = searchPath
    }

    public func run(_ tool: String, _ args: [String], timeout: TimeInterval) async throws -> CommandResult {
        guard let executable = resolveTool(tool, searchPath: searchPath) else {
            throw CommandError.notFound(tool)
        }
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = searchPath.joined(separator: ":")
        let environment = env
        return try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global().async {
                continuation.resume(with: Result {
                    try Self.runBlocking(executable, args, environment: environment, timeout: timeout)
                })
            }
        }
    }

    private static func runBlocking(
        _ executable: String, _ args: [String], environment: [String: String], timeout: TimeInterval
    ) throws -> CommandResult {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = args
        process.environment = environment
        process.standardInput = FileHandle.nullDevice
        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe

        do { try process.run() } catch { throw CommandError.notFound(executable) }

        // Drain both pipes concurrently so a large output cannot fill a pipe and block the child.
        var outData = Data()
        var errData = Data()
        let group = DispatchGroup()
        group.enter()
        DispatchQueue.global().async {
            outData = outPipe.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }
        group.enter()
        DispatchQueue.global().async {
            errData = errPipe.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }

        let lock = NSLock()
        var timedOut = false
        let pid = process.processIdentifier
        let timer = DispatchWorkItem {
            lock.lock(); timedOut = true; lock.unlock()
            process.terminate()
            DispatchQueue.global().asyncAfter(deadline: .now() + 2) {
                if process.isRunning { kill(pid, SIGKILL) }
            }
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: timer)

        process.waitUntilExit()
        timer.cancel()

        lock.lock(); let didTimeOut = timedOut; lock.unlock()
        if didTimeOut {
            // A grandchild may still hold the pipes open; do not wait for it past a short grace period.
            // The reader threads are left to finish on their own when the pipes close.
            _ = group.wait(timeout: .now() + 2)
            throw CommandError.timedOut(seconds: Int(timeout.rounded(.up)))
        }
        group.wait()
        return CommandResult(
            exitCode: process.terminationStatus,
            stdout: String(decoding: outData, as: UTF8.self),
            stderr: String(decoding: errData, as: UTF8.self))
    }
}
