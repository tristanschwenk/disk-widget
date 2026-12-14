import Foundation

public struct NodeModulesEntry: Identifiable, Equatable {
    public var id: URL { url }
    public let url: URL
    /// Parent folder of `node_modules`, relative to the scan base (for example `shop/api`).
    public let projectPath: String
    public let size: FolderSize
    public let lastModified: Date

    public init(url: URL, projectPath: String, size: FolderSize, lastModified: Date) {
        self.url = url
        self.projectPath = projectPath
        self.size = size
        self.lastModified = lastModified
    }

    /// True when most of the size is hard-linked (pnpm): deleting frees little.
    public var mostlyLinked: Bool { size.linked > size.freeable }
}

public enum ScanError: Error {
    case baseMissing(URL)
    case baseUnreadable(URL)
}

private func isDirectory(_ url: URL, followLinks: Bool) -> Bool {
    var st = stat()
    let rc = followLinks ? stat(url.path, &st) : lstat(url.path, &st)
    return rc == 0 && (st.st_mode & S_IFMT) == S_IFDIR
}

/// Finds top-level `node_modules` folders under `base`, at most `maxDepth` levels below it.
/// Does not descend into a match, skips hidden folders, does not follow symbolic links.
public func findNodeModules(base: URL, maxDepth: Int = 8) throws -> [URL] {
    // The base itself may be a link (for example a folder alias); children are never followed.
    guard isDirectory(base, followLinks: true) else { throw ScanError.baseMissing(base) }
    let fm = FileManager.default
    guard (try? fm.contentsOfDirectory(atPath: base.path)) != nil else {
        throw ScanError.baseUnreadable(base)
    }
    var found: [URL] = []
    func walk(_ dir: URL, depth: Int) {
        guard depth <= maxDepth,
              let names = try? fm.contentsOfDirectory(atPath: dir.path) else { return }
        for name in names {
            if name.hasPrefix(".") { continue }
            let child = dir.appending(path: name)
            guard isDirectory(child, followLinks: false) else { continue }
            if name == "node_modules" {
                found.append(child)
            } else {
                walk(child, depth: depth + 1)
            }
        }
    }
    walk(base, depth: 1)
    return found
}

/// Finds and measures every top-level `node_modules` under `base`, largest freeable size first.
public func scanNodeModules(base: URL, maxDepth: Int = 8) throws -> [NodeModulesEntry] {
    let basePath = base.standardizedFileURL.path
    let urls = try findNodeModules(base: base, maxDepth: maxDepth)
    let entries = urls.map { url -> NodeModulesEntry in
        let project = url.deletingLastPathComponent()
        var relative = project.standardizedFileURL.path
        if relative.hasPrefix(basePath) { relative.removeFirst(basePath.count) }
        while relative.hasPrefix("/") { relative.removeFirst() }
        return NodeModulesEntry(url: url, projectPath: relative, size: measureFolder(url),
                                lastModified: projectModified(project))
    }
    return entries.sorted { $0.size.freeable > $1.size.freeable }
}

private func projectModified(_ project: URL) -> Date {
    let candidates = [project, project.appending(path: "package.json"), project.appending(path: ".git")]
    let dates = candidates.compactMap {
        try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
    }
    return dates.max() ?? .distantPast
}
