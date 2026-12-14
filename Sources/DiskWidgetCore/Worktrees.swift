import Foundation

/// One record of `git worktree list --porcelain`.
public struct WorktreeRef: Equatable, Sendable {
    public let path: String
    public let head: String
    /// Short branch name (`refs/heads/` dropped); nil for a detached HEAD.
    public let branch: String?
    public let locked: Bool
    /// Git reports the worktree folder as missing.
    public let prunable: Bool
}

/// Parses `git worktree list --porcelain`. The first record is the main worktree.
public func parseWorktreeList(_ text: String) -> [WorktreeRef] {
    var refs: [WorktreeRef] = []
    for block in text.components(separatedBy: "\n\n") {
        var path: String?, head = "", branch: String?, locked = false, prunable = false
        for line in block.split(separator: "\n", omittingEmptySubsequences: true) {
            if line.hasPrefix("worktree ") { path = String(line.dropFirst("worktree ".count)) }
            else if line.hasPrefix("HEAD ") { head = String(line.dropFirst("HEAD ".count)) }
            else if line.hasPrefix("branch ") {
                let ref = String(line.dropFirst("branch ".count))
                branch = ref.hasPrefix("refs/heads/") ? String(ref.dropFirst("refs/heads/".count)) : ref
            }
            else if line == "locked" || line.hasPrefix("locked ") { locked = true }
            else if line == "prunable" || line.hasPrefix("prunable ") { prunable = true }
        }
        if let path { refs.append(WorktreeRef(path: path, head: head, branch: branch, locked: locked, prunable: prunable)) }
    }
    return refs
}

/// `owner/repo` for a GitHub remote URL (SSH, scp-like or HTTPS), else nil.
public func githubRepo(fromRemote url: String) -> String? {
    var rest: Substring
    if let r = url.range(of: "github.com:") , url.hasPrefix("git@") { rest = url[r.upperBound...] }
    else if let r = url.range(of: "github.com/"), url.contains("://") { rest = url[r.upperBound...] }
    else { return nil }
    if rest.hasSuffix(".git") { rest = rest.dropLast(4) }
    let parts = rest.split(separator: "/")
    guard parts.count == 2 else { return nil }
    return "\(parts[0])/\(parts[1])"
}

public enum PRState: String, Equatable, Sendable {
    case open, merged, closed
}

public struct WorktreeStatus: Equatable, Sendable {
    /// Lines of `git status --porcelain` (tracked changes and untracked files; ignored files excluded).
    public let changes: Int
    /// Commits on HEAD that no remote-tracking branch contains.
    public let unpushed: Int
    /// HEAD is contained in the remote default branch.
    public let merged: Bool
    /// State of the branch's GitHub pull request, looked up only when not merged.
    public let pr: PRState?
    public let locked: Bool

    public init(changes: Int, unpushed: Int, merged: Bool, pr: PRState?, locked: Bool) {
        self.changes = changes
        self.unpushed = unpushed
        self.merged = merged
        self.pr = pr
        self.locked = locked
    }

    /// Removal loses nothing: no uncommitted change, no commit that exists only here, not locked.
    public var canRemove: Bool { changes == 0 && unpushed == 0 && !locked }

    /// Why removal is refused, or nil.
    public var blockReason: String? {
        canRemove ? nil : summary.filter { $0 != "clean" && !Self.mergeLabels.contains($0) }.joined(separator: ", ")
    }

    private static let mergeLabels: Set<String> = ["merged", "PR merged", "PR closed", "PR open", "not merged"]

    /// Status words for the row, merge state first.
    public var summary: [String] {
        var parts: [String] = []
        if merged { parts.append("merged") }
        else if let pr { parts.append("PR \(pr.rawValue)") }
        else { parts.append("not merged") }
        if changes == 0 { parts.append("clean") }
        else { parts.append("\(changes) \(changes == 1 ? "change" : "changes") not committed") }
        if unpushed > 0 { parts.append("\(unpushed) \(unpushed == 1 ? "commit" : "commits") not pushed") }
        if locked { parts.append("locked") }
        return parts
    }
}

public struct WorktreeEntry: Identifiable, Equatable, Sendable {
    public var id: String { url.path }
    public let url: URL
    /// The repository's main worktree, where `git worktree remove` runs.
    public let mainRepo: URL
    /// Path relative to the base folder, or with `~` when outside it.
    public let name: String
    public let branch: String?
    public let status: WorktreeStatus
    public let size: FolderSize
    public let lastCommit: Date?

    public init(url: URL, mainRepo: URL, name: String, branch: String?, status: WorktreeStatus,
                size: FolderSize, lastCommit: Date?) {
        self.url = url
        self.mainRepo = mainRepo
        self.name = name
        self.branch = branch
        self.status = status
        self.size = size
        self.lastCommit = lastCommit
    }
}

public enum WorktreeError: Error, Equatable, LocalizedError {
    case notAWorktree
    case notRemovable(String)
    case gitFailed(String)

    public var errorDescription: String? {
        switch self {
        case .notAWorktree: return "Not a worktree of this repository anymore; rescan"
        case .notRemovable(let reason): return "Not removed: \(reason)"
        case .gitFailed(let message): return message
        }
    }
}

/// Folders under `base` that hold a `.git` directory. Skips `node_modules` and hidden folders,
/// does not follow symlinks and does not descend into a repository.
public func findGitRepos(base: URL, maxDepth: Int = 4,
                         shouldContinue: @escaping @Sendable () -> Bool = { true }) -> [URL] {
    let fm = FileManager.default
    var repos: [URL] = []
    func walk(_ dir: URL, depth: Int) {
        guard depth <= maxDepth, shouldContinue() else { return }
        var isDir: ObjCBool = false
        if fm.fileExists(atPath: dir.appendingPathComponent(".git").path, isDirectory: &isDir), isDir.boolValue {
            repos.append(dir)
            return
        }
        guard let names = try? fm.contentsOfDirectory(atPath: dir.path) else { return }
        for name in names where !name.hasPrefix(".") && name != "node_modules" {
            let child = dir.appendingPathComponent(name)
            guard let attrs = try? fm.attributesOfItem(atPath: child.path),
                  attrs[.type] as? FileAttributeType == .typeDirectory else { continue }
            walk(child, depth: depth + 1)
        }
    }
    walk(base, depth: 0)
    return repos.sorted { $0.path < $1.path }
}

private let gitTimeout: TimeInterval = 15

private func git(_ runner: CommandRunning, _ dir: URL, _ args: [String]) async throws -> CommandResult {
    try await runner.run("git", ["-C", dir.path] + args, timeout: gitTimeout)
}

private func gitOK(_ runner: CommandRunning, _ dir: URL, _ args: [String]) async throws -> String {
    let r = try await git(runner, dir, args)
    guard r.exitCode == 0 else {
        let text = r.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        throw WorktreeError.gitFailed(text.isEmpty ? "git \(args.first ?? "") failed" : text)
    }
    return r.stdout
}

/// The remote default branch ref (`origin/HEAD` target, else `origin/main`, else `origin/master`).
private func defaultRemoteBranch(_ runner: CommandRunning, repo: URL) async -> String? {
    if let r = try? await git(runner, repo, ["rev-parse", "--abbrev-ref", "origin/HEAD"]), r.exitCode == 0 {
        let name = r.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        if !name.isEmpty, name != "origin/HEAD" { return name }
    }
    for candidate in ["origin/main", "origin/master"] {
        if let r = try? await git(runner, repo, ["rev-parse", "--verify", "-q", candidate]), r.exitCode == 0 {
            return candidate
        }
    }
    return nil
}

private func pullRequestState(_ runner: CommandRunning, repo: URL, branch: String) async -> PRState? {
    guard let remote = try? await gitOK(runner, repo, ["remote", "get-url", "origin"]),
          let slug = githubRepo(fromRemote: remote.trimmingCharacters(in: .whitespacesAndNewlines)),
          let r = try? await runner.run("gh", ["pr", "list", "-R", slug, "--head", branch, "--state", "all",
                                              "--json", "state", "--limit", "1"], timeout: 10),
          r.exitCode == 0,
          let rows = try? JSONSerialization.jsonObject(with: Data(r.stdout.utf8)) as? [[String: Any]],
          let state = rows.first?["state"] as? String else { return nil }
    return PRState(rawValue: state.lowercased())
}

/// Reads the status of one linked worktree. `defaultBranch` is the main repo's remote default branch.
func worktreeStatus(_ ref: WorktreeRef, repo: URL, defaultBranch: String?, runner: CommandRunning,
                    lookUpPR: Bool) async throws -> WorktreeStatus {
    let url = URL(fileURLWithPath: ref.path, isDirectory: true)
    let porcelain = try await gitOK(runner, url, ["status", "--porcelain"])
    let changes = porcelain.split(separator: "\n", omittingEmptySubsequences: true).count
    let count = try await gitOK(runner, url, ["rev-list", "--count", "HEAD", "--not", "--remotes"])
    let unpushed = Int(count.trimmingCharacters(in: .whitespacesAndNewlines)) ?? Int.max
    var merged = false
    if let defaultBranch, let r = try? await git(runner, url, ["merge-base", "--is-ancestor", "HEAD", defaultBranch]) {
        merged = r.exitCode == 0
    }
    var pr: PRState?
    if !merged, lookUpPR, let branch = ref.branch {
        pr = await pullRequestState(runner, repo: repo, branch: branch)
    }
    return WorktreeStatus(changes: changes, unpushed: unpushed, merged: merged, pr: pr, locked: ref.locked)
}

/// Symlinks resolved (`/var` and `/private/var` compare equal); the path itself when it does not exist.
private func resolvedPath(_ path: String) -> String {
    guard let p = realpath(path, nil) else { return path }
    defer { free(p) }
    return String(cString: p)
}

private func displayName(_ path: String, base: URL) -> String {
    let prefix = resolvedPath(base.path) + "/"
    if path.hasPrefix(prefix) { return String(path.dropFirst(prefix.count)) }
    let home = FileManager.default.homeDirectoryForCurrentUser.path
    if path.hasPrefix(home + "/") { return "~" + path.dropFirst(home.count) }
    return path
}

/// Every linked worktree of every repository under `base`, largest first. Worktrees git reports
/// as prunable (folder gone) are skipped. A repository whose git commands fail is skipped.
public func scanWorktrees(base: URL, runner: CommandRunning, lookUpPR: Bool = true,
                          shouldContinue: @escaping @Sendable () -> Bool = { true }) async throws -> [WorktreeEntry] {
    guard FileManager.default.fileExists(atPath: base.path) else { throw ScanError.baseMissing(base) }
    let repos = findGitRepos(base: base, shouldContinue: shouldContinue)
    return await withTaskGroup(of: [WorktreeEntry].self) { group in
        for repo in repos {
            group.addTask {
                guard shouldContinue(),
                      let list = try? await gitOK(runner, repo, ["worktree", "list", "--porcelain"]) else { return [] }
                let linked = parseWorktreeList(list).dropFirst().filter { !$0.prunable }
                guard !linked.isEmpty else { return [] }
                let defaultBranch = await defaultRemoteBranch(runner, repo: repo)
                return await withTaskGroup(of: WorktreeEntry?.self) { inner in
                    for ref in linked {
                        inner.addTask {
                            guard shouldContinue(),
                                  let status = try? await worktreeStatus(ref, repo: repo, defaultBranch: defaultBranch,
                                                                         runner: runner, lookUpPR: lookUpPR) else { return nil }
                            let url = URL(fileURLWithPath: ref.path, isDirectory: true)
                            var last: Date?
                            if let r = try? await gitOK(runner, url, ["log", "-1", "--format=%ct"]),
                               let seconds = TimeInterval(r.trimmingCharacters(in: .whitespacesAndNewlines)) {
                                last = Date(timeIntervalSince1970: seconds)
                            }
                            let size = measureFolder(url, shouldContinue: shouldContinue)
                            return WorktreeEntry(url: url, mainRepo: repo, name: displayName(ref.path, base: base),
                                                 branch: ref.branch, status: status, size: size, lastCommit: last)
                        }
                    }
                    var entries: [WorktreeEntry] = []
                    for await e in inner { if let e { entries.append(e) } }
                    return entries
                }
            }
        }
        var all: [WorktreeEntry] = []
        for await part in group { all += part }
        return all.sorted { $0.size.freeable > $1.size.freeable }
    }
}

/// Removes a linked worktree with `git worktree remove` (never `--force`). Re-reads the worktree
/// list and the status first and refuses if the worktree is gone from the list or is no longer
/// clean and fully pushed. The branch is kept.
public func removeWorktree(_ entry: WorktreeEntry, runner: CommandRunning) async throws {
    let list = try await gitOK(runner, entry.mainRepo, ["worktree", "list", "--porcelain"])
    let target = resolvedPath(entry.url.path)
    guard let ref = parseWorktreeList(list).dropFirst().first(where: { resolvedPath($0.path) == target }), !ref.prunable else {
        throw WorktreeError.notAWorktree
    }
    let status = try await worktreeStatus(ref, repo: entry.mainRepo, defaultBranch: nil, runner: runner, lookUpPR: false)
    if let reason = status.blockReason { throw WorktreeError.notRemovable(reason) }
    _ = try await gitOK(runner, entry.mainRepo, ["worktree", "remove", target])
}
