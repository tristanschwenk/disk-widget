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
    if let r = url.range(of: "github.com:"), url.hasPrefix("git@") { rest = url[r.upperBound...] }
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

public enum MergeState: Equatable, Sendable {
    /// The branch has commits of its own and HEAD is in the remote default branch.
    case merged
    /// HEAD is still the commit the branch was created on (nothing to merge).
    case noNewCommits
    case notMerged
}

public struct WorktreeStatus: Equatable, Sendable {
    /// Lines of `git status --porcelain --untracked-files=all` (ignored files excluded).
    public let changes: Int
    /// Commits on HEAD that no remote-tracking branch contains.
    public let unpushed: Int
    public let merge: MergeState
    /// State of the branch's GitHub pull request, looked up only when not merged.
    public let pr: PRState?
    public let locked: Bool
    /// Tracked files marked assume-unchanged or skip-worktree: git status cannot see their edits.
    public let hiddenFlags: Int
    /// Ignored files or folders that removal deletes and that are not rebuildable output
    /// (for example `.env`, a local database), as git lists them.
    public let ignoredKept: [String]
    /// Set when git could not read the status; removal is then refused.
    public let error: String?

    public init(changes: Int, unpushed: Int, merge: MergeState, pr: PRState?, locked: Bool,
                hiddenFlags: Int = 0, ignoredKept: [String] = [], error: String? = nil) {
        self.changes = changes
        self.unpushed = unpushed
        self.merge = merge
        self.pr = pr
        self.locked = locked
        self.hiddenFlags = hiddenFlags
        self.ignoredKept = ignoredKept
        self.error = error
    }

    /// A status that could not be read.
    public static func unknown(_ error: String, locked: Bool) -> WorktreeStatus {
        WorktreeStatus(changes: 0, unpushed: 0, merge: .notMerged, pr: nil, locked: locked, error: error)
    }

    /// Removal loses no versioned work: no uncommitted or hidden change, no commit that exists only
    /// here, not locked, status known. Ignored files are named in the confirmation instead.
    public var canRemove: Bool { error == nil && changes == 0 && unpushed == 0 && hiddenFlags == 0 && !locked }

    /// Why removal is refused, or nil.
    public var blockReason: String? {
        guard !canRemove else { return nil }
        if let error { return "status unknown (\(error))" }
        return summary.dropFirst().filter { $0 != "clean" }.joined(separator: ", ")
    }

    /// Status words for the row, merge state first.
    public var summary: [String] {
        if let error { return ["status unknown: \(error)"] }
        var parts: [String] = []
        switch merge {
        case .merged: parts.append("merged")
        case .noNewCommits: parts.append("no new commits")
        case .notMerged: parts.append(pr.map { "PR \($0.rawValue)" } ?? "not merged")
        }
        if changes == 0 && hiddenFlags == 0 { parts.append("clean") }
        if changes > 0 { parts.append("\(changes) \(changes == 1 ? "change" : "changes") not committed") }
        if hiddenFlags > 0 {
            parts.append("\(hiddenFlags) \(hiddenFlags == 1 ? "file" : "files") marked assume-unchanged or skip-worktree")
        }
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

/// Keeps every worktree, or only the removable ones when `showBlocked` is false, and counts the others.
public func listedWorktrees(_ entries: [WorktreeEntry], showBlocked: Bool) -> (shown: [WorktreeEntry], hiddenCount: Int) {
    let shown = showBlocked ? entries : entries.filter { $0.status.canRemove }
    return (shown, entries.count - shown.count)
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

/// Names of ignored, rebuildable output and caches, wherever they sit in the path: removal may
/// delete them without mention.
private let rebuildableAnywhere: Set<String> = [
    "node_modules", ".next", ".nuxt", ".output", ".svelte-kit", ".turbo", ".cache", ".parcel-cache",
    ".vite", ".angular", ".build", "coverage", ".nyc_output", "__pycache__", ".pytest_cache",
    ".mypy_cache", ".ruff_cache", ".gradle", "DerivedData", ".DS_Store", ".eslintcache",
]

/// Generic names, rebuildable only when the ignored entry is that folder itself: a file under
/// `tmp/` that git lists on its own (a database dump, say) is still named.
private let rebuildableEntry: Set<String> = ["dist", "build", "out", "target", "tmp", ".tmp", "logs"]

/// Ignored entries (`!! path`) of `git status --porcelain --ignored` that are not rebuildable output.
public func preciousIgnored(_ porcelain: String) -> [String] {
    porcelain.split(separator: "\n").compactMap { line -> String? in
        guard line.hasPrefix("!! ") else { return nil }
        var path = String(line.dropFirst(3))
        if path.hasPrefix("\""), path.hasSuffix("\""), path.count >= 2 { path = String(path.dropFirst().dropLast()) }
        let parts = path.split(separator: "/").map(String.init)
        if parts.contains(where: { rebuildableAnywhere.contains($0) }) { return nil }
        if let last = parts.last, rebuildableEntry.contains(last) { return nil }
        if let last = parts.last, last.hasSuffix(".log") || last.hasSuffix(".tsbuildinfo") { return nil }
        return path
    }
}

/// Count of `git ls-files -v` lines for files marked assume-unchanged (lowercase tag) or
/// skip-worktree (`S`).
public func hiddenFlagCount(_ lsFilesV: String) -> Int {
    lsFilesV.split(separator: "\n").filter { line in
        guard let tag = line.first else { return false }
        return tag.isLowercase || tag == "S"
    }.count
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

/// Runs git in `dir` for reading. `--no-optional-locks`: the scan must not take `index.lock`
/// and make the user's own git commands fail meanwhile.
private func git(_ runner: CommandRunning, _ dir: URL, _ args: [String]) async throws -> CommandResult {
    // core.quotePath=false: names with accents come out as text, not octal escapes.
    try await runner.run("git", ["--no-optional-locks", "-c", "core.quotePath=false", "-C", dir.path] + args,
                         timeout: gitTimeout)
}

private func gitOK(_ runner: CommandRunning, _ dir: URL, _ args: [String]) async throws -> String {
    let r = try await git(runner, dir, args)
    guard r.exitCode == 0 else {
        let text = trimmed(r.stderr)
        throw WorktreeError.gitFailed(text.isEmpty ? "git \(args.first ?? "") failed" : text)
    }
    return r.stdout
}

private func trimmed(_ s: String) -> String { s.trimmingCharacters(in: .whitespacesAndNewlines) }

/// The remote default branch ref (`origin/HEAD` target, else `origin/main`, else `origin/master`).
private func defaultRemoteBranch(_ runner: CommandRunning, repo: URL) async -> String? {
    if let r = try? await git(runner, repo, ["rev-parse", "--abbrev-ref", "origin/HEAD"]), r.exitCode == 0 {
        let name = trimmed(r.stdout)
        if !name.isEmpty, name != "origin/HEAD" { return name }
    }
    for candidate in ["origin/main", "origin/master"] {
        if let r = try? await git(runner, repo, ["rev-parse", "--verify", "-q", candidate]), r.exitCode == 0 {
            return candidate
        }
    }
    return nil
}

private func pullRequestState(_ runner: CommandRunning, worktree: URL, repo: URL, branch: String) async -> PRState? {
    // The PR head is the upstream branch name, which can differ from the local one.
    var head = branch
    if let up = try? await gitOK(runner, worktree, ["rev-parse", "--abbrev-ref", "\(branch)@{upstream}"]) {
        let name = trimmed(up)
        if let slash = name.firstIndex(of: "/") { head = String(name[name.index(after: slash)...]) }
    }
    guard let remote = try? await gitOK(runner, repo, ["remote", "get-url", "origin"]),
          let slug = githubRepo(fromRemote: trimmed(remote)),
          let r = try? await runner.run("gh", ["pr", "list", "-R", slug, "--head", head, "--state", "all",
                                              "--json", "state", "--limit", "1"], timeout: 10),
          r.exitCode == 0,
          let rows = try? JSONSerialization.jsonObject(with: Data(r.stdout.utf8)) as? [[String: Any]],
          let state = rows.first?["state"] as? String else { return nil }
    return PRState(rawValue: state.lowercased())
}

/// Merge state of HEAD against the remote default branch. A branch whose HEAD is still the commit
/// it was created on (oldest entry of its reflog) has no new commits, though it is an ancestor.
private func mergeState(_ runner: CommandRunning, worktree: URL, branch: String?, defaultBranch: String?) async -> MergeState {
    guard let defaultBranch,
          let r = try? await git(runner, worktree, ["merge-base", "--is-ancestor", "HEAD", defaultBranch]),
          r.exitCode == 0 else { return .notMerged }
    if let branch,
       let log = try? await gitOK(runner, worktree, ["log", "-g", "--format=%H", "refs/heads/\(branch)"]),
       let created = log.split(separator: "\n").last,
       let head = try? await gitOK(runner, worktree, ["rev-parse", "HEAD"]),
       trimmed(head) == String(created) {
        return .noNewCommits
    }
    return .merged
}

/// Reads the status of one linked worktree. Throws when git cannot read it.
func worktreeStatus(_ ref: WorktreeRef, repo: URL, defaultBranch: String?, runner: CommandRunning,
                    lookUpPR: Bool) async throws -> WorktreeStatus {
    let url = URL(fileURLWithPath: ref.path, isDirectory: true)
    // Explicit flags: config such as status.showUntrackedFiles=no must not hide changes.
    let porcelain = try await gitOK(runner, url, ["status", "--porcelain", "--untracked-files=all",
                                                  "--ignore-submodules=none", "--ignored=matching"])
    // --ignored=matching lists an ignored folder as one line; =traditional with -uall lists every
    // file in it (300k lines for a big node_modules) and can pass the timeout.
    let lines = porcelain.split(separator: "\n", omittingEmptySubsequences: true)
    let changes = lines.filter { !$0.hasPrefix("!! ") }.count
    let ignoredKept = preciousIgnored(porcelain)
    let flags = hiddenFlagCount(try await gitOK(runner, url, ["ls-files", "-v"]))
    let count = try await gitOK(runner, url, ["rev-list", "--count", "HEAD", "--not", "--remotes"])
    let unpushed = Int(trimmed(count)) ?? Int.max
    let merge = await mergeState(runner, worktree: url, branch: ref.branch, defaultBranch: defaultBranch)
    var pr: PRState?
    if merge == .notMerged, lookUpPR, let branch = ref.branch {
        pr = await pullRequestState(runner, worktree: url, repo: repo, branch: branch)
    }
    return WorktreeStatus(changes: changes, unpushed: unpushed, merge: merge, pr: pr, locked: ref.locked,
                          hiddenFlags: flags, ignoredKept: ignoredKept)
}

/// Symlinks resolved (`/var` and `/private/var` compare equal); the path itself when it does not exist.
public func realPathOrSelf(_ path: String) -> String {
    guard let p = realpath(path, nil) else { return path }
    defer { free(p) }
    return String(cString: p)
}

private func displayName(_ path: String, base: URL) -> String {
    let prefix = realPathOrSelf(base.path) + "/"
    if path.hasPrefix(prefix) { return String(path.dropFirst(prefix.count)) }
    let home = FileManager.default.homeDirectoryForCurrentUser.path
    if path.hasPrefix(home + "/") { return "~" + path.dropFirst(home.count) }
    return path
}

/// Lets at most `limit` operations run at once.
private actor Gate {
    private var free: Int
    private var waiting: [CheckedContinuation<Void, Never>] = []

    init(_ limit: Int) { free = limit }

    func run<T: Sendable>(_ op: @Sendable () async -> T) async -> T {
        if free > 0 { free -= 1 } else { await withCheckedContinuation { waiting.append($0) } }
        let value = await op()
        if waiting.isEmpty { free += 1 } else { waiting.removeFirst().resume() }
        return value
    }
}

/// Measures off the cooperative thread pool: the walk blocks its thread.
private func measureOffPool(_ url: URL, shouldContinue: @escaping @Sendable () -> Bool) async -> FolderSize {
    await withCheckedContinuation { done in
        DispatchQueue.global(qos: .utility).async {
            done.resume(returning: measureFolder(url, shouldContinue: shouldContinue))
        }
    }
}

/// Every linked worktree of every repository under `base`, largest first, at most 4 at a time.
/// Worktrees git reports as prunable (folder gone) are skipped. A worktree whose status git cannot
/// read stays in the list with an unknown status. Throws when the base folder is missing or git
/// cannot run.
public func scanWorktrees(base: URL, runner: CommandRunning, lookUpPR: Bool = true,
                          shouldContinue: @escaping @Sendable () -> Bool = { true }) async throws -> [WorktreeEntry] {
    guard FileManager.default.fileExists(atPath: base.path) else { throw ScanError.baseMissing(base) }
    // Git must run at all; else every worktree would vanish and the section would wrongly say "No worktrees".
    let version = try await runner.run("git", ["--version"], timeout: gitTimeout)
    guard version.exitCode == 0 else {
        throw WorktreeError.gitFailed("git does not run: \(trimmed(version.stderr).prefix(200))")
    }
    let repos = findGitRepos(base: base, shouldContinue: shouldContinue)
    let gate = Gate(4)
    return await withTaskGroup(of: [WorktreeEntry].self) { group in
        for repo in repos {
            group.addTask {
                let found: (list: [WorktreeRef], defaultBranch: String?)? = await gate.run {
                    guard shouldContinue(),
                          let text = try? await gitOK(runner, repo, ["worktree", "list", "--porcelain"]) else { return nil }
                    let linked = Array(parseWorktreeList(text).dropFirst().filter { !$0.prunable })
                    guard !linked.isEmpty else { return nil }
                    return (linked, await defaultRemoteBranch(runner, repo: repo))
                }
                guard let found else { return [] }
                return await withTaskGroup(of: WorktreeEntry?.self) { inner in
                    for ref in found.list {
                        inner.addTask {
                            await gate.run {
                                guard shouldContinue() else { return nil }
                                let url = URL(fileURLWithPath: ref.path, isDirectory: true)
                                let status: WorktreeStatus
                                do {
                                    status = try await worktreeStatus(ref, repo: repo, defaultBranch: found.defaultBranch,
                                                                      runner: runner, lookUpPR: lookUpPR)
                                } catch {
                                    status = .unknown(error.localizedDescription, locked: ref.locked)
                                }
                                var last: Date?
                                if let r = try? await gitOK(runner, url, ["log", "-1", "--format=%ct"]),
                                   let seconds = TimeInterval(trimmed(r)) {
                                    last = Date(timeIntervalSince1970: seconds)
                                }
                                let size = await measureOffPool(url, shouldContinue: shouldContinue)
                                return WorktreeEntry(url: url, mainRepo: repo, name: displayName(ref.path, base: base),
                                                     branch: ref.branch, status: status, size: size, lastCommit: last)
                            }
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

/// The linked worktree at `path` (symlinks, `..` and a trailing slash resolved), with its status
/// (no pull request lookup) and size. Its repository must be the base folder or inside it; the
/// worktree folder itself may be anywhere. Throws `ScanError.baseMissing` when the base folder is
/// missing, `WorktreeError.notAWorktree` when `path` is not a linked worktree (the main worktree
/// is not one), and `WorktreeError.notRemovable` when the repository is outside the base folder.
public func findWorktree(path: String, base: URL, runner: CommandRunning) async throws -> WorktreeEntry {
    guard FileManager.default.fileExists(atPath: base.path) else { throw ScanError.baseMissing(base) }
    let target = realPathOrSelf(path)
    let targetURL = URL(fileURLWithPath: target, isDirectory: true)
    var isDir: ObjCBool = false
    guard FileManager.default.fileExists(atPath: target, isDirectory: &isDir), isDir.boolValue,
          let r = try? await git(runner, targetURL, ["rev-parse", "--path-format=absolute", "--git-common-dir"]),
          r.exitCode == 0 else {
        throw WorktreeError.notAWorktree
    }
    // A repository with a working tree keeps its data in `<repo>/.git`; a bare one has no main
    // worktree to run from and is not scanned either.
    let commonDir = URL(fileURLWithPath: realPathOrSelf(trimmed(r.stdout)), isDirectory: true)
    guard commonDir.lastPathComponent == ".git" else { throw WorktreeError.notAWorktree }
    let repoPath = commonDir.deletingLastPathComponent().path
    let realBase = realPathOrSelf(base.path)
    let basePrefix = realBase.hasSuffix("/") ? realBase : realBase + "/"
    guard repoPath == realBase || repoPath.hasPrefix(basePrefix) else {
        throw WorktreeError.notRemovable("repository is outside the base folder")
    }
    let repo = URL(fileURLWithPath: repoPath, isDirectory: true)
    let list = try await gitOK(runner, repo, ["worktree", "list", "--porcelain"])
    guard let ref = parseWorktreeList(list).dropFirst().first(where: { realPathOrSelf($0.path) == target }),
          !ref.prunable else {
        throw WorktreeError.notAWorktree
    }
    let url = URL(fileURLWithPath: ref.path, isDirectory: true)
    let status: WorktreeStatus
    do {
        status = try await worktreeStatus(ref, repo: repo, defaultBranch: await defaultRemoteBranch(runner, repo: repo),
                                          runner: runner, lookUpPR: false)
    } catch {
        status = .unknown(error.localizedDescription, locked: ref.locked)
    }
    var last: Date?
    if let out = try? await gitOK(runner, url, ["log", "-1", "--format=%ct"]),
       let seconds = TimeInterval(trimmed(out)) {
        last = Date(timeIntervalSince1970: seconds)
    }
    let size = await measureOffPool(url, shouldContinue: { true })
    return WorktreeEntry(url: url, mainRepo: repo, name: displayName(ref.path, base: base),
                         branch: ref.branch, status: status, size: size, lastCommit: last)
}

/// Removes a linked worktree with `git worktree remove` (never `--force`). Re-reads the worktree
/// list and the status first and refuses if the worktree is gone from the list or is no longer
/// clean and fully pushed. The branch is kept.
///
/// When `expectedIgnored` is given (the ignored files the user confirmed), removal is also refused
/// unless the ignored files that removal would delete are that same set, in any order.
///
/// A commit made on a detached HEAD in the moment between this check and the removal would lose
/// its only reference; the window is a few milliseconds and commits on a branch are always kept.
public func removeWorktree(_ entry: WorktreeEntry, runner: CommandRunning,
                           expectedIgnored: [String]? = nil) async throws {
    let list = try await gitOK(runner, entry.mainRepo, ["worktree", "list", "--porcelain"])
    let target = realPathOrSelf(entry.url.path)
    guard let ref = parseWorktreeList(list).dropFirst().first(where: { realPathOrSelf($0.path) == target }),
          !ref.prunable else {
        throw WorktreeError.notAWorktree
    }
    let status = try await worktreeStatus(ref, repo: entry.mainRepo, defaultBranch: nil, runner: runner, lookUpPR: false)
    if let reason = status.blockReason { throw WorktreeError.notRemovable(reason) }
    if let expectedIgnored, Set(expectedIgnored) != Set(status.ignoredKept) {
        let current = status.ignoredKept.isEmpty ? "none" : status.ignoredKept.joined(separator: ", ")
        throw WorktreeError.notRemovable("ignored files changed: \(current)")
    }
    // A write: runs without --no-optional-locks.
    // Long timeout: a kill mid-delete would leave a half-removed worktree.
    let r = try await runner.run("git", ["-C", entry.mainRepo.path, "worktree", "remove", target], timeout: 1800)
    guard r.exitCode == 0 else {
        let text = trimmed(r.stderr)
        throw WorktreeError.gitFailed(text.isEmpty ? "git worktree remove failed" : text)
    }
}
