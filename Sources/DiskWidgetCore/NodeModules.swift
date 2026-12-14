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

public enum ScanError: Error, LocalizedError {
    case baseMissing(URL)
    case baseUnreadable(URL)

    public var errorDescription: String? {
        switch self {
        case .baseMissing(let url): return "Folder not found: \(url.path)"
        case .baseUnreadable(let url): return "No permission to read \(url.path)"
        }
    }
}

private func isDirectory(_ url: URL, followLinks: Bool) -> Bool {
    var st = stat()
    let rc = followLinks ? stat(url.path, &st) : lstat(url.path, &st)
    return rc == 0 && (st.st_mode & S_IFMT) == S_IFDIR
}

/// Finds top-level `node_modules` folders under `base`, at most `maxDepth` levels below it.
/// Does not descend into a match, skips hidden folders, does not follow symbolic links.
public func findNodeModules(base: URL, maxDepth: Int = 8,
                            shouldContinue: @escaping @Sendable () -> Bool = { true }) throws -> [URL] {
    // The base itself may be a link (for example a folder alias); children are never followed.
    guard isDirectory(base, followLinks: true) else { throw ScanError.baseMissing(base) }
    let fm = FileManager.default
    guard (try? fm.contentsOfDirectory(atPath: base.path)) != nil else {
        throw ScanError.baseUnreadable(base)
    }
    var found: [URL] = []
    var cancelled = false
    func walk(_ dir: URL, depth: Int) {
        guard !cancelled, depth <= maxDepth else { return }
        if !shouldContinue() { cancelled = true; return }
        guard let names = try? fm.contentsOfDirectory(atPath: dir.path) else { return }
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
    if cancelled { throw CancellationError() }
    return found
}

/// Finds and measures every top-level `node_modules` under `base` (in parallel), largest freeable size first.
/// Throws `CancellationError` when `shouldContinue` returns false.
public func scanNodeModules(base: URL, maxDepth: Int = 8,
                            shouldContinue: @escaping @Sendable () -> Bool = { true }) throws -> [NodeModulesEntry] {
    let basePath = base.standardizedFileURL.path
    let urls = try findNodeModules(base: base, maxDepth: maxDepth, shouldContinue: shouldContinue)
    let lock = NSLock()
    var results = [NodeModulesEntry?](repeating: nil, count: urls.count)
    DispatchQueue.concurrentPerform(iterations: urls.count) { i in
        let url = urls[i]
        let project = url.deletingLastPathComponent()
        var relative = project.standardizedFileURL.path
        if relative.hasPrefix(basePath) { relative.removeFirst(basePath.count) }
        while relative.hasPrefix("/") { relative.removeFirst() }
        let entry = NodeModulesEntry(url: url, projectPath: relative,
                                     size: measureFolder(url, shouldContinue: shouldContinue),
                                     lastModified: projectModified(project))
        lock.lock(); results[i] = entry; lock.unlock()
    }
    if !shouldContinue() { throw CancellationError() }
    return results.compactMap { $0 }.sorted { $0.size.freeable > $1.size.freeable }
}

private func projectModified(_ project: URL) -> Date {
    let candidates = [project, project.appending(path: "package.json"), project.appending(path: ".git")]
    let dates = candidates.compactMap {
        try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
    }
    return dates.max() ?? .distantPast
}

/// Default for the "hide node_modules under" setting (freeable bytes, decimal: 50 MB).
public let minNodeModulesBytes: Int64 = 50_000_000

/// Keeps the entries worth deleting (at least `minBytes` freeable) and counts the others.
public func largeNodeModules(_ entries: [NodeModulesEntry], minBytes: Int64 = minNodeModulesBytes)
    -> (shown: [NodeModulesEntry], hiddenCount: Int) {
    let shown = entries.filter { $0.size.freeable >= minBytes }
    return (shown, entries.count - shown.count)
}

public enum AgeUnit: String, CaseIterable, Sendable {
    case days, weeks, months
}

/// "Not touched for" age, for example 1 month.
public struct StaleAge: Equatable, Sendable {
    public let value: Int
    public let unit: AgeUnit

    public init(value: Int, unit: AgeUnit) {
        self.value = value
        self.unit = unit
    }

    /// The date `value` units before `now`, in calendar terms (1 month before Dec 14 is Nov 14).
    public func cutoff(now: Date = Date(), calendar: Calendar = .current) -> Date {
        let component: Calendar.Component = switch unit {
        case .days: .day
        case .weeks: .weekOfYear
        case .months: .month
        }
        return calendar.date(byAdding: component, value: -value, to: now) ?? now
    }

    /// "1 month", "3 weeks".
    public var label: String {
        let singular = String(unit.rawValue.dropLast())
        return "\(value) \(value == 1 ? singular : unit.rawValue)"
    }
}

/// Entries whose project was last modified before `cutoff`, in their original order.
public func untouchedNodeModules(_ entries: [NodeModulesEntry], before cutoff: Date) -> [NodeModulesEntry] {
    entries.filter { $0.lastModified < cutoff }
}
