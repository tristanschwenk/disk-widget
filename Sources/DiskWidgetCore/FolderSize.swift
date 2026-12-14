import Foundation

/// Allocated size of a folder, split by whether deleting it frees the space.
public struct FolderSize: Equatable {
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
public func measureFolder(_ url: URL) -> FolderSize {
    var freeable: Int64 = 0
    var linked: Int64 = 0
    guard let walker = FileManager.default.enumerator(atPath: url.path) else {
        return FolderSize(freeable: 0, linked: 0)
    }
    for case let relative as String in walker {
        var st = stat()
        guard lstat(url.appending(path: relative).path, &st) == 0 else { continue }
        let mode = st.st_mode & S_IFMT
        if mode == S_IFLNK {
            walker.skipDescendants()
            continue
        }
        guard mode == S_IFREG else { continue }
        let bytes = Int64(st.st_blocks) * 512
        if st.st_nlink > 1 { linked += bytes } else { freeable += bytes }
    }
    return FolderSize(freeable: freeable, linked: linked)
}
