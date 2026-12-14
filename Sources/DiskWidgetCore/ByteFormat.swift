import Foundation

/// Formats a byte count the way Finder does (ByteCountFormatter, .file style, e.g. "2.0 GB").
/// The output follows the system locale, so the decimal separator may be "," on a French Mac.
public func formatBytes(_ bytes: Int64) -> String {
    ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
}
