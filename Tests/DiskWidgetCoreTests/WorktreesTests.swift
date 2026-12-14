import Foundation
import Testing
@testable import DiskWidgetCore

private let runner = ProcessRunner(searchPath: ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin"])

/// Runs git synchronously for test setup; fails the test on a non-zero exit.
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

private func makeBase() throws -> URL {
    // realpath: /var is a symlink to /private/var and git reports resolved paths.
    let raw = FileManager.default.temporaryDirectory.appending(path: "dw-wt-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: raw, withIntermediateDirectories: true)
    return URL(fileURLWithPath: realpath(raw.path, nil).map { String(cString: $0) } ?? raw.path, isDirectory: true)
}

private func write(_ url: URL, _ text: String) throws {
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try text.write(to: url, atomically: true, encoding: .utf8)
}

/// base/origin.git (bare remote), base/app (main repo, main pushed), base/app-wt (linked worktree on branch feat).
private func makeRepoWithWorktree() throws -> (base: URL, repo: URL, wt: URL) {
    let base = try makeBase()
    let remote = base.appending(path: "origin.git")
    try FileManager.default.createDirectory(at: remote, withIntermediateDirectories: true)
    try git(remote, "init", "-q", "--bare", "-b", "main")
    let repo = base.appending(path: "app")
    try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
    try git(repo, "init", "-q", "-b", "main")
    try write(repo.appending(path: ".gitignore"), "node_modules/\n")
    try write(repo.appending(path: "a.txt"), "a")
    try git(repo, "add", ".")
    try git(repo, "commit", "-q", "-m", "init")
    try git(repo, "remote", "add", "origin", remote.path)
    try git(repo, "push", "-q", "-u", "origin", "main")
    let wt = base.appending(path: "app-wt")
    try git(repo, "worktree", "add", "-q", "-b", "feat", wt.path)
    return (base, repo, wt)
}

@Suite struct WorktreesTests {
    @Test func parsesPorcelainList() {
        let text = """
        worktree /x/app
        HEAD 1111111111111111111111111111111111111111
        branch refs/heads/main

        worktree /x/app-wt
        HEAD 2222222222222222222222222222222222222222
        branch refs/heads/feat/one

        worktree /x/app/.wt/detached
        HEAD 3333333333333333333333333333333333333333
        detached
        locked reason here

        worktree /x/gone
        HEAD 4444444444444444444444444444444444444444
        branch refs/heads/old
        prunable gitdir file points to non-existent location

        """
        let refs = parseWorktreeList(text)
        #expect(refs.map(\.path) == ["/x/app", "/x/app-wt", "/x/app/.wt/detached", "/x/gone"])
        #expect(refs.map(\.branch) == ["main", "feat/one", nil, "old"])
        #expect(refs.map(\.locked) == [false, false, true, false])
        #expect(refs.map(\.prunable) == [false, false, false, true])
    }

    @Test func githubRepoFromRemoteURL() {
        #expect(githubRepo(fromRemote: "git@github.com:acme/shop.git") == "acme/shop")
        #expect(githubRepo(fromRemote: "https://github.com/acme/shop.git") == "acme/shop")
        #expect(githubRepo(fromRemote: "https://github.com/acme/shop") == "acme/shop")
        #expect(githubRepo(fromRemote: "ssh://git@github.com/acme/shop.git") == "acme/shop")
        #expect(githubRepo(fromRemote: "git@gitlab.com:acme/shop.git") == nil)
        #expect(githubRepo(fromRemote: "/local/path.git") == nil)
    }

    @Test func statusRulesAndSummary() {
        let clean = WorktreeStatus(changes: 0, unpushed: 0, merged: true, pr: nil, locked: false)
        #expect(clean.canRemove)
        #expect(clean.summary == ["merged", "clean"])
        let dirty = WorktreeStatus(changes: 3, unpushed: 2, merged: false, pr: .open, locked: false)
        #expect(!dirty.canRemove)
        #expect(dirty.summary == ["PR open", "3 changes not committed", "2 commits not pushed"])
        #expect(!WorktreeStatus(changes: 0, unpushed: 1, merged: false, pr: nil, locked: false).canRemove)
        let locked = WorktreeStatus(changes: 0, unpushed: 0, merged: false, pr: .closed, locked: true)
        #expect(!locked.canRemove)
        #expect(locked.summary == ["PR closed", "clean", "locked"])
        #expect(WorktreeStatus(changes: 1, unpushed: 0, merged: false, pr: nil, locked: false).summary
            == ["not merged", "1 change not committed"])
    }

    @Test func findsReposWithoutDescendingIntoThem() throws {
        let base = try makeBase()
        defer { try? FileManager.default.removeItem(at: base) }
        for dir in ["a/.git", "group/b/.git", "a/nested/.git", "x/node_modules/c/.git", ".hidden/d/.git"] {
            try FileManager.default.createDirectory(at: base.appending(path: dir), withIntermediateDirectories: true)
        }
        try write(base.appending(path: "linked/.git"), "gitdir: /elsewhere")  // a linked worktree, not a repo
        let repos = findGitRepos(base: base).map { $0.path.replacingOccurrences(of: base.path + "/", with: "") }
        #expect(Set(repos) == ["a", "group/b"])
    }

    @Test func scansLinkedWorktreeWithStatus() async throws {
        let (base, repo, wt) = try makeRepoWithWorktree()
        defer { try? FileManager.default.removeItem(at: base) }
        try write(wt.appending(path: "node_modules/pkg/index.js"), String(repeating: "x", count: 5000))

        var entries = try await scanWorktrees(base: base, runner: runner)
        #expect(entries.count == 1)
        var e = try #require(entries.first)
        #expect(e.url.path == wt.path)
        #expect(e.mainRepo.path == repo.path)
        #expect(e.name == "app-wt", "name=\(e.name) url=\(e.url.path) base=\(base.path)")
        #expect(e.branch == "feat")
        #expect(e.status == WorktreeStatus(changes: 0, unpushed: 0, merged: true, pr: nil, locked: false))
        #expect(e.size.freeable >= 5000)
        #expect(e.lastCommit != nil)

        try write(wt.appending(path: "new.txt"), "n")
        try git(wt, "add", "new.txt")
        try git(wt, "commit", "-q", "-m", "work")
        try write(wt.appending(path: "dirty.txt"), "d")
        entries = try await scanWorktrees(base: base, runner: runner)
        e = try #require(entries.first)
        #expect(e.status.changes == 1)
        #expect(e.status.unpushed == 1)
        #expect(e.status.merged == false)
        #expect(!e.status.canRemove)
    }

    @Test func skipsPrunableWorktrees() async throws {
        let (base, _, wt) = try makeRepoWithWorktree()
        defer { try? FileManager.default.removeItem(at: base) }
        try FileManager.default.removeItem(at: wt)
        #expect(try await scanWorktrees(base: base, runner: runner).isEmpty)
    }

    @Test func removesCleanWorktreeKeepsBranchAndIgnoredFilesGo() async throws {
        let (base, repo, wt) = try makeRepoWithWorktree()
        defer { try? FileManager.default.removeItem(at: base) }
        try write(wt.appending(path: "node_modules/pkg/index.js"), "x")
        let entry = try #require(try await scanWorktrees(base: base, runner: runner).first)
        try await removeWorktree(entry, runner: runner)
        #expect(!FileManager.default.fileExists(atPath: wt.path))
        #expect(try git(repo, "branch", "--list", "feat").contains("feat"))
        #expect(try await scanWorktrees(base: base, runner: runner).isEmpty)
    }

    @Test func refusesWhenWorktreeChangedSinceScan() async throws {
        let (base, _, wt) = try makeRepoWithWorktree()
        defer { try? FileManager.default.removeItem(at: base) }
        let entry = try #require(try await scanWorktrees(base: base, runner: runner).first)
        try write(wt.appending(path: "late.txt"), "l")
        await #expect(throws: WorktreeError.notRemovable("1 change not committed")) {
            try await removeWorktree(entry, runner: runner)
        }
        #expect(FileManager.default.fileExists(atPath: wt.appending(path: "late.txt").path))
    }

    @Test func refusesUnpushedAndUnknownWorktree() async throws {
        let (base, _, wt) = try makeRepoWithWorktree()
        defer { try? FileManager.default.removeItem(at: base) }
        let entry = try #require(try await scanWorktrees(base: base, runner: runner).first)
        try write(wt.appending(path: "c.txt"), "c")
        try git(wt, "add", "c.txt")
        try git(wt, "commit", "-q", "-m", "local only")
        await #expect(throws: WorktreeError.notRemovable("1 commit not pushed")) {
            try await removeWorktree(entry, runner: runner)
        }
        let stranger = WorktreeEntry(url: base.appending(path: "origin.git"), mainRepo: entry.mainRepo, name: "x",
                                     branch: nil, status: entry.status, size: entry.size, lastCommit: nil)
        await #expect(throws: WorktreeError.notAWorktree) {
            try await removeWorktree(stranger, runner: runner)
        }
    }
}
