import Testing
import Foundation
@testable import DiskWidgetCore

/// Each test gets its own folder under the temp dir: `root/base` is the base the user picked,
/// `root/other` stands for everything outside it. The whole root is removed after the test.
private struct Sandbox {
    let root: URL
    var base: URL { root.appending(path: "base") }
    var other: URL { root.appending(path: "other") }

    init() throws {
        root = FileManager.default.temporaryDirectory.appending(path: "dw-sd-\(UUID().uuidString)")
        try mkdir(root.appending(path: "base"))
        try mkdir(root.appending(path: "other"))
    }

    func cleanUp() { try? FileManager.default.removeItem(at: root) }
}

private func mkdir(_ url: URL) throws {
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
}

private func exists(_ url: URL) -> Bool {
    var st = stat()
    return lstat(url.path, &st) == 0
}

private func symlink(_ link: URL, to target: URL) throws {
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
}

@Suite struct SafeDeleteTests {
    @Test func deletesValidFolder() throws {
        let s = try Sandbox(); defer { s.cleanUp() }
        let nm = s.base.appending(path: "p/node_modules")
        try mkdir(nm.appending(path: "dep"))
        try Data([1, 2, 3]).write(to: nm.appending(path: "dep/index.js"))
        try deleteNodeModules(nm, base: s.base)
        #expect(!exists(nm))
        #expect(exists(s.base.appending(path: "p")))
    }

    @Test func refusesWrongName() throws {
        let s = try Sandbox(); defer { s.cleanUp() }
        try mkdir(s.base.appending(path: "p/src"))
        #expect(throws: DeleteError.notNodeModules) { try deleteNodeModules(s.base.appending(path: "p/src"), base: s.base) }
        #expect(exists(s.base.appending(path: "p/src")))
    }

    @Test func refusesNameThatOnlyContainsNodeModules() throws {
        let s = try Sandbox(); defer { s.cleanUp() }
        try mkdir(s.base.appending(path: "p/node_modules_old"))
        #expect(throws: DeleteError.notNodeModules) { try deleteNodeModules(s.base.appending(path: "p/node_modules_old"), base: s.base) }
        #expect(exists(s.base.appending(path: "p/node_modules_old")))
    }

    @Test func refusesOutsideBase() throws {
        let s = try Sandbox(); defer { s.cleanUp() }
        let target = s.other.appending(path: "q/node_modules")
        try mkdir(target)
        #expect(throws: DeleteError.outsideBase) { try deleteNodeModules(target, base: s.base) }
        #expect(exists(target))
    }

    @Test func refusesDotDotEscape() throws {
        let s = try Sandbox(); defer { s.cleanUp() }
        // Real folder at root/q/node_modules, reached as base/../q/node_modules.
        let real = s.root.appending(path: "q/node_modules")
        try mkdir(real)
        #expect(throws: DeleteError.outsideBase) { try deleteNodeModules(s.base.appending(path: "../q/node_modules"), base: s.base) }
        #expect(exists(real))
        // Same escape when nothing exists there: still outsideBase, not alreadyGone.
        #expect(throws: DeleteError.outsideBase) { try deleteNodeModules(s.base.appending(path: "../nope/node_modules"), base: s.base) }
    }

    @Test func refusesSiblingPrefix() throws {
        let s = try Sandbox(); defer { s.cleanUp() }
        let base = s.root.appending(path: "x/Doc")
        let target = s.root.appending(path: "x/Documents2/p/node_modules")
        try mkdir(base)
        try mkdir(target)
        #expect(throws: DeleteError.outsideBase) { try deleteNodeModules(target, base: base) }
        #expect(exists(target))
    }

    @Test func refusesBaseItself() throws {
        let s = try Sandbox(); defer { s.cleanUp() }
        let base = s.root.appending(path: "node_modules")
        try mkdir(base)
        #expect(throws: DeleteError.outsideBase) { try deleteNodeModules(base, base: base) }
        #expect(exists(base))
    }

    @Test func refusesSymlink() throws {
        let s = try Sandbox(); defer { s.cleanUp() }
        let real = s.other.appending(path: "real")
        try mkdir(real.appending(path: "keep"))
        try mkdir(s.base.appending(path: "p"))
        let link = s.base.appending(path: "p/node_modules")
        try symlink(link, to: real)
        #expect(throws: DeleteError.isSymlink) { try deleteNodeModules(link, base: s.base) }
        #expect(exists(real.appending(path: "keep")))
        #expect(exists(link))
    }

    @Test func danglingSymlinkIsSymlinkNotGone() throws {
        let s = try Sandbox(); defer { s.cleanUp() }
        try mkdir(s.base.appending(path: "p"))
        let link = s.base.appending(path: "p/node_modules")
        try symlink(link, to: s.other.appending(path: "missing"))
        #expect(throws: DeleteError.isSymlink) { try deleteNodeModules(link, base: s.base) }
    }

    @Test func refusesSymlinkedParentEscape() throws {
        let s = try Sandbox(); defer { s.cleanUp() }
        let outside = s.other.appending(path: "node_modules")
        try mkdir(outside.appending(path: "keep"))
        try symlink(s.base.appending(path: "p"), to: s.other)
        #expect(throws: DeleteError.outsideBase) { try deleteNodeModules(s.base.appending(path: "p/node_modules"), base: s.base) }
        #expect(exists(outside.appending(path: "keep")))
    }

    @Test func refusesDeepSymlinkedAncestorEscape() throws {
        let s = try Sandbox(); defer { s.cleanUp() }
        let outside = s.other.appending(path: "deep/node_modules")
        try mkdir(outside.appending(path: "keep"))
        try symlink(s.base.appending(path: "p"), to: s.other)
        #expect(throws: DeleteError.outsideBase) { try deleteNodeModules(s.base.appending(path: "p/deep/node_modules"), base: s.base) }
        #expect(exists(outside.appending(path: "keep")))
    }

    @Test func refusesFile() throws {
        let s = try Sandbox(); defer { s.cleanUp() }
        try mkdir(s.base.appending(path: "p"))
        let file = s.base.appending(path: "p/node_modules")
        try Data([1]).write(to: file)
        #expect(throws: DeleteError.notDirectory) { try deleteNodeModules(file, base: s.base) }
        #expect(exists(file))
    }

    @Test func missingIsAlreadyGone() throws {
        let s = try Sandbox(); defer { s.cleanUp() }
        #expect(throws: DeleteError.alreadyGone) { try deleteNodeModules(s.base.appending(path: "gone/node_modules"), base: s.base) }
        try mkdir(s.base.appending(path: "p"))
        #expect(throws: DeleteError.alreadyGone) { try deleteNodeModules(s.base.appending(path: "p/node_modules"), base: s.base) }
    }

    @Test func acceptsBaseReachedThroughSymlink() throws {
        let s = try Sandbox(); defer { s.cleanUp() }
        // The user picked a path that is itself a symlink to the real base (like /tmp -> /private/tmp).
        let linkedBase = s.root.appending(path: "linked")
        try symlink(linkedBase, to: s.base)
        let nm = s.base.appending(path: "p/node_modules")
        try mkdir(nm)
        try deleteNodeModules(linkedBase.appending(path: "p/node_modules"), base: linkedBase)
        #expect(!exists(nm))
        #expect(exists(s.base.appending(path: "p")))
        // And the target given through the real path with the linked base.
        try mkdir(nm)
        try deleteNodeModules(nm, base: linkedBase)
        #expect(!exists(nm))
    }

    @Test func validateDoesNotDelete() throws {
        let s = try Sandbox(); defer { s.cleanUp() }
        let nm = s.base.appending(path: "p/node_modules")
        try mkdir(nm)
        try validateNodeModulesPath(nm, base: s.base)
        #expect(exists(nm))
    }

    @Test func errorsHaveReadableMessages() {
        #expect(DeleteError.notNodeModules.localizedDescription == "Not a node_modules folder")
        #expect(DeleteError.outsideBase.localizedDescription == "Outside the base folder")
        #expect(DeleteError.isSymlink.localizedDescription == "Is a symbolic link")
        #expect(DeleteError.notDirectory.localizedDescription == "Not a folder")
        #expect(DeleteError.alreadyGone.localizedDescription == "Already deleted")
    }
}
