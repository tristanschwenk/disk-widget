import Foundation

/// Allocated size of a folder, split by whether deleting it frees the space.
public struct FolderSize: Equatable, Sendable {
    /// Allocated size of regular files with `st_nlink == 1`.
    public let freeable: Int64
    /// Allocated size of regular files with `st_nlink > 1` (hard links, for example a pnpm store).
    public let linked: Int64

    public init(freeable: Int64, linked: Int64) {
        self.freeable = freeable
        self.linked = linked
    }
}

/// Sums allocated sizes (`st_blocks * 512`) of regular files under `url`. Symbolic links are neither followed nor counted.
/// `shouldContinue` is checked once per directory; when it returns false the sizes measured so far are returned.
public func measureFolder(_ url: URL, shouldContinue: @escaping @Sendable () -> Bool = { true }) -> FolderSize {
    var freeable: Int64 = 0
    var linked: Int64 = 0
    var stack = [url.path]
    while let dir = stack.popLast() {
        if !shouldContinue() { break }
        guard let handle = opendir(dir) else { continue }
        defer { closedir(handle) }
        while let entry = readdir(handle) {
            let name = withUnsafePointer(to: &entry.pointee.d_name) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(entry.pointee.d_namlen) + 1) { String(cString: $0) }
            }
            if name == "." || name == ".." { continue }
            let path = dir + "/" + name
            var st = stat()
            guard lstat(path, &st) == 0 else { continue }
            switch st.st_mode & S_IFMT {
            case S_IFDIR:
                stack.append(path)
            case S_IFREG:
                let bytes = Int64(st.st_blocks) * 512
                if st.st_nlink > 1 { linked += bytes } else { freeable += bytes }
            default:
                break
            }
        }
    }
    return FolderSize(freeable: freeable, linked: linked)
}
