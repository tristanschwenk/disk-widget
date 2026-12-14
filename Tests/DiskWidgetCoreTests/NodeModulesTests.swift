import Testing
import Foundation
@testable import DiskWidgetCore

private func makeBase() throws -> URL {
    let base = FileManager.default.temporaryDirectory.appending(path: "dw-nm-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
    return base
}

private func mkdir(_ url: URL) throws {
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
}

private func write(_ url: URL, bytes: Int) throws {
    try mkdir(url.deletingLastPathComponent())
    try Data(repeating: 1, count: bytes).write(to: url)
}

@Suite struct NodeModulesTests {
    @Test func findsTopLevelOnly() throws {
        let base = try makeBase()
        defer { try? FileManager.default.removeItem(at: base) }
        try mkdir(base.appending(path: "a/node_modules/x/node_modules"))
        try mkdir(base.appending(path: "b/c/node_modules"))
        let found = try findNodeModules(base: base)
        #expect(Set(found.map(\.lastPathComponent)) == ["node_modules"])
        #expect(found.count == 2)
    }

    @Test func skipsHiddenAndSymlinks() throws {
        let base = try makeBase()
        defer { try? FileManager.default.removeItem(at: base) }
        try mkdir(base.appending(path: ".trash/p/node_modules"))
        try mkdir(base.appending(path: "a/node_modules"))
        try FileManager.default.createSymbolicLink(at: base.appending(path: "link"), withDestinationURL: base.appending(path: "a"))
        #expect(try findNodeModules(base: base).count == 1)
    }

    @Test func respectsMaxDepth() throws {
        let base = try makeBase()
        defer { try? FileManager.default.removeItem(at: base) }
        try mkdir(base.appending(path: "1/2/3/node_modules"))
        #expect(try findNodeModules(base: base, maxDepth: 2).isEmpty)
        #expect(try findNodeModules(base: base, maxDepth: 4).count == 1)
    }

    @Test func hardLinkedFilesNotFreeable() throws {
        let base = try makeBase()
        defer { try? FileManager.default.removeItem(at: base) }
        try write(base.appending(path: "store/f"), bytes: 100_000)
        try mkdir(base.appending(path: "p/node_modules"))
        try FileManager.default.linkItem(at: base.appending(path: "store/f"), to: base.appending(path: "p/node_modules/f"))
        try write(base.appending(path: "p/node_modules/g"), bytes: 100_000)
        let s = measureFolder(base.appending(path: "p/node_modules"))
        #expect(s.linked >= 100_000)
        #expect(s.freeable >= 100_000 && s.freeable < 200_000)
    }

    @Test func symlinksNotCounted() throws {
        let base = try makeBase()
        defer { try? FileManager.default.removeItem(at: base) }
        try write(base.appending(path: "big/f"), bytes: 500_000)
        try mkdir(base.appending(path: "p/node_modules"))
        try FileManager.default.createSymbolicLink(at: base.appending(path: "p/node_modules/l"), withDestinationURL: base.appending(path: "big"))
        let s = measureFolder(base.appending(path: "p/node_modules"))
        #expect(s.freeable < 100_000 && s.linked == 0)
    }

    @Test func sortedBySizeDesc() throws {
        let base = try makeBase()
        defer { try? FileManager.default.removeItem(at: base) }
        try write(base.appending(path: "small/node_modules/f"), bytes: 10_000)
        try write(base.appending(path: "big/node_modules/f"), bytes: 1_000_000)
        let entries = try scanNodeModules(base: base)
        #expect(entries.map(\.projectPath) == ["big", "small"])
        #expect(entries[0].mostlyLinked == false)
    }

    @Test func nestedProjectPath() throws {
        let base = try makeBase()
        defer { try? FileManager.default.removeItem(at: base) }
        try write(base.appending(path: "shop/api/node_modules/f"), bytes: 1000)
        try write(base.appending(path: "shop/api/package.json"), bytes: 10)
        let e = try scanNodeModules(base: base)
        #expect(e.map(\.projectPath) == ["shop/api"])
        #expect(e[0].lastModified > Date(timeIntervalSinceNow: -3600))
    }

    @Test func missingBaseThrows() {
        #expect(throws: ScanError.self) { try scanNodeModules(base: URL(fileURLWithPath: "/nope-\(UUID())")) }
    }

    @Test func cancelledScanThrows() throws {
        let base = try makeBase()
        defer { try? FileManager.default.removeItem(at: base) }
        try write(base.appending(path: "a/node_modules/f"), bytes: 1000)
        #expect(throws: CancellationError.self) { try scanNodeModules(base: base, shouldContinue: { false }) }
        #expect(throws: CancellationError.self) { try findNodeModules(base: base, shouldContinue: { false }) }
    }

    @Test func missingBaseCase() throws {
        let missing = URL(fileURLWithPath: "/nope-\(UUID())")
        do { _ = try scanNodeModules(base: missing); Issue.record("no throw") }
        catch ScanError.baseMissing(let u) { #expect(u == missing) }
    }

    @Test func fileAsBaseIsMissing() throws {
        let base = try makeBase()
        defer { try? FileManager.default.removeItem(at: base) }
        let file = base.appending(path: "f")
        try write(file, bytes: 10)
        do { _ = try scanNodeModules(base: file); Issue.record("no throw") }
        catch ScanError.baseMissing(let u) { #expect(u == file) }
    }

    @Test func unreadableBase() throws {
        let base = try makeBase()
        let locked = base.appending(path: "locked")
        try mkdir(locked)
        chmod(locked.path, 0o000)
        defer { chmod(locked.path, 0o755); try? FileManager.default.removeItem(at: base) }
        do { _ = try scanNodeModules(base: locked); Issue.record("no throw") }
        catch ScanError.baseUnreadable(let u) { #expect(u == locked) }
        #expect(ScanError.baseUnreadable(locked).errorDescription == "No permission to read \(locked.path)")
        #expect(ScanError.baseMissing(locked).errorDescription == "Folder not found: \(locked.path)")
    }
}

@Test func hidesNodeModulesBelowFiftyMB() {
    func entry(_ name: String, _ bytes: Int64) -> NodeModulesEntry {
        NodeModulesEntry(url: URL(fileURLWithPath: "/b/\(name)/node_modules"), projectPath: name,
                         size: FolderSize(freeable: bytes, linked: 0), lastModified: Date())
    }
    let list = [entry("big", 300_000_000), entry("edge", 50_000_000), entry("small", 49_999_999), entry("tiny", 10)]
    let result = largeNodeModules(list)
    #expect(result.shown.map(\.projectPath) == ["big", "edge"])
    #expect(result.hiddenCount == 2)
    #expect(minNodeModulesBytes == 50_000_000)
}
