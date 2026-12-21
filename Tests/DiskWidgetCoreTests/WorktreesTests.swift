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

/// `makeRepoWithWorktree` with `.env` and `*.sqlite` ignored on main, merged into the worktree, and
/// an ignored `.env` and `db.sqlite` written in the worktree.
private func makeWorktreeWithIgnoredFiles() throws -> (base: URL, repo: URL, wt: URL) {
    let (base, repo, wt) = try makeRepoWithWorktree()
    try write(repo.appending(path: ".gitignore"), "node_modules/\n.env\n*.sqlite\n")
    try git(repo, "commit", "-q", "-am", "ignore env")
    try git(repo, "push", "-q", "origin", "main")
    try git(wt, "merge", "-q", "--ff-only", "main")
    try write(wt.appending(path: ".env"), "LOCAL=1")
    try write(wt.appending(path: "db.sqlite"), "data")
    return (base, repo, wt)
}

@Suite struct WorktreesTests {
    @Test func hidesBlockedWorktreesOnRequest() {
        func entry(_ name: String, _ status: WorktreeStatus) -> WorktreeEntry {
            WorktreeEntry(url: URL(fileURLWithPath: "/tmp/\(name)"), mainRepo: URL(fileURLWithPath: "/tmp/repo"),
                          name: name, branch: name, status: status,
                          size: FolderSize(freeable: 1, linked: 0), lastCommit: nil)
        }
        let clean = entry("clean", WorktreeStatus(changes: 0, unpushed: 0, merge: .merged, pr: nil, locked: false))
        let dirty = entry("dirty", WorktreeStatus(changes: 2, unpushed: 0, merge: .notMerged, pr: nil, locked: false))
        let locked = entry("locked", WorktreeStatus(changes: 0, unpushed: 0, merge: .merged, pr: nil, locked: true))
        let unknown = entry("unknown", .unknown("timed out", locked: false))
        let all = listedWorktrees([clean, dirty, locked, unknown], showBlocked: true)
        #expect(all.shown.map(\.name) == ["clean", "dirty", "locked", "unknown"])
        #expect(all.hiddenCount == 0)
        let removable = listedWorktrees([clean, dirty, locked, unknown], showBlocked: false)
        #expect(removable.shown.map(\.name) == ["clean"])
        #expect(removable.hiddenCount == 3)
    }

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
        let clean = WorktreeStatus(changes: 0, unpushed: 0, merge: .merged, pr: nil, locked: false)
        #expect(clean.canRemove)
        #expect(clean.summary == ["merged", "clean"])
        let dirty = WorktreeStatus(changes: 3, unpushed: 2, merge: .notMerged, pr: .open, locked: false)
        #expect(!dirty.canRemove)
        #expect(dirty.summary == ["PR open", "3 changes not committed", "2 commits not pushed"])
        #expect(dirty.blockReason == "3 changes not committed, 2 commits not pushed")
        #expect(!WorktreeStatus(changes: 0, unpushed: 1, merge: .notMerged, pr: nil, locked: false).canRemove)
        let locked = WorktreeStatus(changes: 0, unpushed: 0, merge: .notMerged, pr: .closed, locked: true)
        #expect(!locked.canRemove)
        #expect(locked.summary == ["PR closed", "clean", "locked"])
        #expect(WorktreeStatus(changes: 1, unpushed: 0, merge: .noNewCommits, pr: nil, locked: false).summary
            == ["no new commits", "1 change not committed"])
        let hidden = WorktreeStatus(changes: 0, unpushed: 0, merge: .merged, pr: nil, locked: false, hiddenFlags: 1)
        #expect(!hidden.canRemove)
        #expect(hidden.summary == ["merged", "1 file marked assume-unchanged or skip-worktree"])
        let unknown = WorktreeStatus.unknown("Timed out after 15 s", locked: false)
        #expect(!unknown.canRemove)
        #expect(unknown.summary == ["status unknown: Timed out after 15 s"])
        #expect(unknown.blockReason == "status unknown (Timed out after 15 s)")
        // Ignored files do not block removal; they are named in the confirmation.
        #expect(WorktreeStatus(changes: 0, unpushed: 0, merge: .merged, pr: nil, locked: false, ignoredKept: [".env"]).canRemove)
    }

    @Test func preciousIgnoredSkipsRebuildableOutput() {
        let text = """
        !! .env
        !! node_modules/
        !! web/.nuxt/
        !! data/dev.sqlite
        !! "my notes.md"
        !! dist/
        !! npm-debug.log
        !! tmp/
        !! tmp/dump.sql
        ?? new.txt
        """
        #expect(preciousIgnored(text) == [".env", "data/dev.sqlite", "my notes.md", "tmp/dump.sql"])
    }

    @Test func hiddenFlagsCountAssumeUnchangedAndSkipWorktree() {
        #expect(hiddenFlagCount("H a.txt\nh b.txt\nS c.txt\nH d.txt\n") == 2)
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
        #expect(e.name == "app-wt")
        #expect(e.branch == "feat")
        // A branch just created from main is an ancestor of origin/main but has no commits of its own.
        #expect(e.status == WorktreeStatus(changes: 0, unpushed: 0, merge: .noNewCommits, pr: nil, locked: false))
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
        #expect(e.status.merge == .notMerged)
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

    @Test func mergedBranchWithOwnCommits() async throws {
        let (base, repo, wt) = try makeRepoWithWorktree()
        defer { try? FileManager.default.removeItem(at: base) }
        try write(wt.appending(path: "f.txt"), "f")
        try git(wt, "add", "f.txt")
        try git(wt, "commit", "-q", "-m", "feature")
        try git(repo, "merge", "-q", "--ff-only", "feat")
        try git(repo, "push", "-q", "origin", "main")
        let e = try #require(try await scanWorktrees(base: base, runner: runner).first)
        #expect(e.status.merge == .merged)
        #expect(e.status.canRemove)
    }

    @Test func untrackedFileBlocksEvenWithShowUntrackedNo() async throws {
        let (base, repo, wt) = try makeRepoWithWorktree()
        defer { try? FileManager.default.removeItem(at: base) }
        try git(repo, "config", "status.showUntrackedFiles", "no")
        try write(wt.appending(path: "sub/untracked.txt"), "u")
        let e = try #require(try await scanWorktrees(base: base, runner: runner).first)
        #expect(e.status.changes == 1)
        #expect(!e.status.canRemove)
        await #expect(throws: WorktreeError.self) { try await removeWorktree(e, runner: runner) }
        #expect(FileManager.default.fileExists(atPath: wt.appending(path: "sub/untracked.txt").path))
    }

    @Test func assumeUnchangedEditBlocksRemoval() async throws {
        let (base, _, wt) = try makeRepoWithWorktree()
        defer { try? FileManager.default.removeItem(at: base) }
        try git(wt, "update-index", "--assume-unchanged", "a.txt")
        try write(wt.appending(path: "a.txt"), "edited")
        let e = try #require(try await scanWorktrees(base: base, runner: runner).first)
        #expect(e.status.changes == 0)
        #expect(e.status.hiddenFlags == 1)
        #expect(!e.status.canRemove)
        await #expect(throws: WorktreeError.notRemovable("1 file marked assume-unchanged or skip-worktree")) {
            try await removeWorktree(e, runner: runner)
        }
    }

    @Test func ignoredEnvIsListedNodeModulesIsNot() async throws {
        let (base, repo, wt) = try makeRepoWithWorktree()
        defer { try? FileManager.default.removeItem(at: base) }
        try write(repo.appending(path: ".gitignore"), "node_modules/\n.env\n")
        try git(repo, "commit", "-q", "-am", "ignore env")
        try git(repo, "push", "-q", "origin", "main")
        try git(wt, "merge", "-q", "--ff-only", "main")
        try write(wt.appending(path: ".env"), "LOCAL=1")
        try write(wt.appending(path: "node_modules/p/i.js"), "x")
        let e = try #require(try await scanWorktrees(base: base, runner: runner).first)
        #expect(e.status.ignoredKept == [".env"])
        #expect(e.status.canRemove)
    }

    @Test func detachedHeadPushedVsLocalOnly() async throws {
        let (base, repo, wt) = try makeRepoWithWorktree()
        defer { try? FileManager.default.removeItem(at: base) }
        try git(wt, "checkout", "-q", "--detach")
        var e = try #require(try await scanWorktrees(base: base, runner: runner).first)
        #expect(e.branch == nil)
        #expect(e.status.canRemove)
        try write(wt.appending(path: "d.txt"), "d")
        try git(wt, "add", "d.txt")
        try git(wt, "commit", "-q", "-m", "detached work")
        e = try #require(try await scanWorktrees(base: base, runner: runner).first)
        #expect(e.status.unpushed == 1)
        #expect(!e.status.canRemove)
        _ = repo
    }

    @Test func repoWithoutRemoteNeverOffersRemoval() async throws {
        let base = try makeBase()
        defer { try? FileManager.default.removeItem(at: base) }
        let repo = base.appending(path: "solo")
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
        try git(repo, "init", "-q", "-b", "main")
        try write(repo.appending(path: "a.txt"), "a")
        try git(repo, "add", ".")
        try git(repo, "commit", "-q", "-m", "init")
        try git(repo, "worktree", "add", "-q", "-b", "x", base.appending(path: "solo-wt").path)
        let e = try #require(try await scanWorktrees(base: base, runner: runner).first)
        #expect(e.status.unpushed == 1)
        #expect(!e.status.canRemove)
    }

    @Test func pathWithSpacesAndUnicode() async throws {
        let (base, repo, _) = try makeRepoWithWorktree()
        defer { try? FileManager.default.removeItem(at: base) }
        let odd = base.appending(path: "dossier été/wt 2")
        try FileManager.default.createDirectory(at: odd.deletingLastPathComponent(), withIntermediateDirectories: true)
        try git(repo, "worktree", "add", "-q", "-b", "odd", odd.path)
        let entries = try await scanWorktrees(base: base, runner: runner)
        let e = try #require(entries.first { $0.branch == "odd" })
        #expect(e.name == "dossier été/wt 2")
        try await removeWorktree(e, runner: runner)
        #expect(!FileManager.default.fileExists(atPath: odd.path))
    }

    @Test func gitMissingIsAnErrorNotAnEmptyList() async throws {
        let base = try makeBase()
        defer { try? FileManager.default.removeItem(at: base) }
        let noGit = ProcessRunner(searchPath: [base.path])
        await #expect(throws: CommandError.notFound("git")) {
            _ = try await scanWorktrees(base: base, runner: noGit)
        }
    }

    @Test func failingStatusKeepsRowAsUnknown() async throws {
        let (base, _, wt) = try makeRepoWithWorktree()
        defer { try? FileManager.default.removeItem(at: base) }
        let failing = FailStatusRunner(inner: runner)
        let e = try #require(try await scanWorktrees(base: base, runner: failing).first)
        #expect(e.url.path == wt.path)
        #expect(e.status.error == "Timed out after 15 s")
        #expect(!e.status.canRemove)
    }

    @Test func bigIgnoredFolderIsOneLineAndFast() async throws {
        let (base, _, wt) = try makeRepoWithWorktree()
        defer { try? FileManager.default.removeItem(at: base) }
        for i in 0..<3000 {
            try write(wt.appending(path: "node_modules/p\(i % 50)/f\(i).js"), "x")
        }
        try write(wt.appending(path: "café notes.md"), "n")
        let started = Date()
        let e = try #require(try await scanWorktrees(base: base, runner: runner).first)
        #expect(Date().timeIntervalSince(started) < 10)
        #expect(e.status.error == nil)
        #expect(e.status.changes == 1)  // the untracked note, named as text
        #expect(e.status.ignoredKept.isEmpty)
    }

    @Test func removeRefusesWhenIgnoredFilesDiffer() async throws {
        let (base, _, wt) = try makeWorktreeWithIgnoredFiles()
        defer { try? FileManager.default.removeItem(at: base) }
        try FileManager.default.removeItem(at: wt.appending(path: "db.sqlite"))
        let e = try #require(try await scanWorktrees(base: base, runner: runner).first)
        #expect(e.status.ignoredKept == [".env"])
        await #expect(throws: WorktreeError.notRemovable("ignored files changed: .env")) {
            try await removeWorktree(e, runner: runner, expectedIgnored: [])
        }
        #expect(FileManager.default.fileExists(atPath: wt.appending(path: ".env").path))
        // A file that appeared after the agent read the list is refused too.
        try write(wt.appending(path: "db.sqlite"), "data")
        await #expect(throws: WorktreeError.notRemovable("ignored files changed: .env, db.sqlite")) {
            try await removeWorktree(e, runner: runner, expectedIgnored: [".env"])
        }
        // And one that is gone, with "none" when nothing is left.
        try FileManager.default.removeItem(at: wt.appending(path: ".env"))
        try FileManager.default.removeItem(at: wt.appending(path: "db.sqlite"))
        await #expect(throws: WorktreeError.notRemovable("ignored files changed: none")) {
            try await removeWorktree(e, runner: runner, expectedIgnored: [".env"])
        }
        #expect(FileManager.default.fileExists(atPath: wt.path))
    }

    @Test func removeAcceptsIgnoredInAnyOrder() async throws {
        let (base, repo, wt) = try makeWorktreeWithIgnoredFiles()
        defer { try? FileManager.default.removeItem(at: base) }
        let e = try #require(try await scanWorktrees(base: base, runner: runner).first)
        #expect(Set(e.status.ignoredKept) == [".env", "db.sqlite"])
        try await removeWorktree(e, runner: runner, expectedIgnored: ["db.sqlite", ".env", ".env"])
        #expect(!FileManager.default.fileExists(atPath: wt.path))
        #expect(try git(repo, "branch", "--list", "feat").contains("feat"))
    }

    @Test func findWorktreeThroughSymlinkAndDots() async throws {
        let (base, repo, wt) = try makeRepoWithWorktree()
        defer { try? FileManager.default.removeItem(at: base) }
        let link = base.appending(path: "link-to-wt")
        try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: wt.path)
        let real = realPathOrSelf(wt.path)
        for path in [link.path, wt.path + "/../app-wt/", wt.path + "/"] {
            let e = try await findWorktree(path: path, base: base, runner: runner)
            #expect(realPathOrSelf(e.url.path) == real)
            #expect(realPathOrSelf(e.mainRepo.path) == realPathOrSelf(repo.path))
            #expect(e.branch == "feat")
            #expect(e.name == "app-wt")
            #expect(e.status == WorktreeStatus(changes: 0, unpushed: 0, merge: .noNewCommits, pr: nil, locked: false))
        }
        // The entry found can be removed.
        let e = try await findWorktree(path: link.path, base: base, runner: runner)
        try await removeWorktree(e, runner: runner, expectedIgnored: [])
        #expect(!FileManager.default.fileExists(atPath: wt.path))
    }

    @Test func findWorktreeOutsideBaseAllowedWhenRepoInside() async throws {
        let (base, repo, _) = try makeRepoWithWorktree()
        let outside = try makeBase()
        defer {
            try? FileManager.default.removeItem(at: base)
            try? FileManager.default.removeItem(at: outside)
        }
        let far = outside.appending(path: "far-wt")
        try git(repo, "worktree", "add", "-q", "-b", "far", far.path)
        try write(far.appending(path: "node_modules/p/i.js"), String(repeating: "x", count: 4000))
        let e = try await findWorktree(path: far.path, base: base, runner: runner)
        #expect(realPathOrSelf(e.url.path) == realPathOrSelf(far.path))
        #expect(e.branch == "far")
        #expect(e.size.freeable >= 4000)
    }

    @Test func findWorktreeRefusesRepoOutsideBase() async throws {
        let (base, _, wt) = try makeRepoWithWorktree()
        let other = try makeBase()
        defer {
            try? FileManager.default.removeItem(at: base)
            try? FileManager.default.removeItem(at: other)
        }
        await #expect(throws: WorktreeError.notRemovable("repository is outside the base folder")) {
            _ = try await findWorktree(path: wt.path, base: other, runner: runner)
        }
        // A sibling folder whose name is a prefix of the repository's does not contain it.
        let prefix = base.appending(path: "ap")
        try FileManager.default.createDirectory(at: prefix, withIntermediateDirectories: true)
        await #expect(throws: WorktreeError.notRemovable("repository is outside the base folder")) {
            _ = try await findWorktree(path: wt.path, base: prefix, runner: runner)
        }
        // The repository folder itself as base is allowed.
        let e = try await findWorktree(path: wt.path, base: base.appending(path: "app"), runner: runner)
        #expect(e.branch == "feat")
    }

    @Test func findWorktreeRefusesMainWorktree() async throws {
        let (base, repo, _) = try makeRepoWithWorktree()
        defer { try? FileManager.default.removeItem(at: base) }
        await #expect(throws: WorktreeError.notAWorktree) {
            _ = try await findWorktree(path: repo.path, base: base, runner: runner)
        }
        await #expect(throws: WorktreeError.notAWorktree) {
            _ = try await findWorktree(path: base.appending(path: "nowhere").path, base: base, runner: runner)
        }
        await #expect(throws: ScanError.self) {
            _ = try await findWorktree(path: repo.path, base: base.appending(path: "missing"), runner: runner)
        }
    }

    @Test func findWorktreeReportsRunnerErrorsNotNotAWorktree() async throws {
        let (base, _, wt) = try makeRepoWithWorktree()
        defer { try? FileManager.default.removeItem(at: base) }
        let noGit = ProcessRunner(searchPath: [base.appending(path: "empty").path])
        await #expect(throws: CommandError.notFound("git")) {
            _ = try await findWorktree(path: wt.path, base: base, runner: noGit)
        }
    }
}

/// Real git, except that `git status` times out.
private struct FailStatusRunner: CommandRunning {
    let inner: ProcessRunner
    func run(_ tool: String, _ args: [String], timeout: TimeInterval) async throws -> CommandResult {
        if tool == "git", args.contains("status") { throw CommandError.timedOut(seconds: 15) }
        return try await inner.run(tool, args, timeout: timeout)
    }
}
