import Foundation

/// Formats a byte count with decimal units (1 GB = 1_000_000_000 bytes), the units Finder uses.
/// Whole values have no decimals ("2 GB"), others one ("2.5 GB"). The decimal point is always "."
/// so the output does not depend on the system locale.
public func formatBytes(_ bytes: Int64) -> String {
    let units = ["B", "KB", "MB", "GB", "TB"]
    var value = Double(bytes)
    var unit = 0
    while abs(value) >= 1000 && unit < units.count - 1 {
        value /= 1000
        unit += 1
    }
    let number = value.rounded() == value ? String(Int64(value)) : String(format: "%.1f", value)
    return "\(number) \(units[unit])"
}
