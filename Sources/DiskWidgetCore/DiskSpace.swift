import Foundation

public struct DiskSpace: Equatable {
    public let free: Int64
    public let total: Int64

    public init(free: Int64, total: Int64) {
        self.free = free
        self.total = total
    }
}

public enum DiskSpaceError: Error {
    case unavailable
}

/// Reads the space available to the user on the volume that holds `url`. It uses the same
/// "important usage" figure that Finder shows as Available.
public func readDiskSpace(at url: URL = URL(fileURLWithPath: "/")) throws -> DiskSpace {
    let values = try url.resourceValues(forKeys: [
        .volumeAvailableCapacityForImportantUsageKey,
        .volumeTotalCapacityKey,
    ])
    guard let free = values.volumeAvailableCapacityForImportantUsage,
          let total = values.volumeTotalCapacity else {
        throw DiskSpaceError.unavailable
    }
    return DiskSpace(free: free, total: Int64(total))
}

public enum SpaceLevel {
    case normal, warning, critical
}

/// Critical when free space is below `criticalBelow`, warning when below `warningBelow`, else normal.
public func spaceLevel(free: Int64, warningBelow: Int64, criticalBelow: Int64) -> SpaceLevel {
    if free < criticalBelow { return .critical }
    if free < warningBelow { return .warning }
    return .normal
}

/// Asks for one notification each time free space drops below the critical threshold.
/// It re-arms once free space is back at or above the threshold.
public struct LowSpaceAlert {
    private var notified = false

    public init() {}

    public mutating func shouldNotify(free: Int64, criticalBelow: Int64) -> Bool {
        if free >= criticalBelow {
            notified = false
            return false
        }
        if notified { return false }
        notified = true
        return true
    }
}
