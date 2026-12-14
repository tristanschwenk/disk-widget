import Foundation

/// Why a node_modules deletion was refused.
public enum DeleteError: Error, Equatable, LocalizedError {
    case notNodeModules, outsideBase, isSymlink, notDirectory, alreadyGone

    public var errorDescription: String? {
        switch self {
        case .notNodeModules: return "Not a node_modules folder"
        case .outsideBase: return "Outside the base folder"
        case .isSymlink: return "Is a symbolic link"
        case .notDirectory: return "Not a folder"
        case .alreadyGone: return "Already deleted"
        }
    }
}

/// Throws unless `url` is a real `node_modules` folder strictly inside `base`.
///
/// Checks, in this order (the first that fails decides the error):
/// 1. `notNodeModules`: the last component, after removing `.` and `..`, is not exactly `node_modules`.
///    Pure string check, touches nothing.
/// 2. `outsideBase`: the parent folder, with every symbolic link resolved, is not `base` (resolved) or
///    below it. Checked before anything is looked up at the target itself, so a path outside base
///    is refused whether or not it exists, and nothing about it is revealed. A target equal to base
///    is refused here too.
/// 3. `alreadyGone`: nothing exists at the target (lstat, so a dangling symlink is not "gone").
/// 4. `isSymlink`: the target itself is a symbolic link (never followed).
/// 5. `notDirectory`: the target is a file or something else that is not a folder.
public func validateNodeModulesPath(_ url: URL, base: URL) throws {
    _ = try checkedNodeModulesPath(url, base: base)
}

/// Validates `url` with `validateNodeModulesPath`, then removes the folder permanently.
/// The path removed is the resolved one that was checked, not the path as given.
public func deleteNodeModules(_ url: URL, base: URL) throws {
    let target = try checkedNodeModulesPath(url, base: base)
    do {
        try FileManager.default.removeItem(at: target)
    } catch let error as CocoaError where error.code == .fileNoSuchFile {
        throw DeleteError.alreadyGone
    } catch let error as POSIXError where error.code == .ENOENT {
        throw DeleteError.alreadyGone
    } catch let error as NSError where error.domain == NSPOSIXErrorDomain && error.code == Int(ENOENT) {
        throw DeleteError.alreadyGone
    }
}

/// Returns the resolved target path once every check passed.
///
/// Paths are resolved with realpath(3) rather than `URL.resolvingSymlinksInPath()`: the latter strips
/// `/private` from existing paths only and leaves missing paths untouched, so a missing target and an
/// existing base could be compared in two different spellings.
private func checkedNodeModulesPath(_ url: URL, base: URL) throws -> URL {
    let target = url.standardizedFileURL
    guard target.lastPathComponent == "node_modules" else { throw DeleteError.notNodeModules }

    guard url.isFileURL, base.isFileURL,
          let realBase = realPath(base.standardizedFileURL.path)
    else { throw DeleteError.outsideBase }

    let parentPath = target.deletingLastPathComponent().path
    let realParent = try resolvedPath(parentPath)
    let targetPath = (realParent == "/" ? "" : realParent) + "/node_modules"
    guard targetPath.hasPrefix(realBase + "/") else { throw DeleteError.outsideBase }

    var st = stat()
    if lstat(targetPath, &st) != 0 {
        let err = errno
        if err == ENOENT || err == ENOTDIR { throw DeleteError.alreadyGone }
        throw POSIXError(POSIXErrorCode(rawValue: err) ?? .EIO)
    }
    switch st.st_mode & S_IFMT {
    case S_IFLNK: throw DeleteError.isSymlink
    case S_IFDIR: return URL(fileURLWithPath: targetPath, isDirectory: true)
    default: throw DeleteError.notDirectory
    }
}

/// realpath(3) of an existing path, nil when it cannot be resolved.
private func realPath(_ path: String) -> String? {
    guard path.hasPrefix("/"), let r = realpath(path, nil) else { return nil }
    defer { free(r) }
    return String(cString: r)
}

/// Resolves `path` like realpath(3), but also accepts a path whose last components do not exist:
/// the deepest existing ancestor is resolved and the missing components are appended as they are.
/// Refuses (as `outsideBase`) any component that exists but cannot be resolved, such as a dangling
/// symlink or a loop, so a missing component can never hide a link.
private func resolvedPath(_ path: String) throws -> String {
    guard path.hasPrefix("/") else { throw DeleteError.outsideBase }
    var existing = path
    var missing: [String] = []
    while true {
        if let real = realPath(existing) {
            if missing.isEmpty { return real }
            return (real == "/" ? "" : real) + "/" + missing.reversed().joined(separator: "/")
        }
        var st = stat()
        guard lstat(existing, &st) != 0, errno == ENOENT, existing != "/" else { throw DeleteError.outsideBase }
        let name = (existing as NSString).lastPathComponent
        guard !name.isEmpty, name != ".", name != ".." else { throw DeleteError.outsideBase }
        missing.append(name)
        existing = (existing as NSString).deletingLastPathComponent
    }
}
