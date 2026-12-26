import Foundation

public enum SettingsKey {
    /// Defaults domain of the app, also read by the MCP server.
    public static let domain = "dev.local.disk-widget"

    public static let baseFolder = "baseFolder"
    public static let warningGB = "warningGB"
    public static let criticalGB = "criticalGB"
    public static let refreshSeconds = "refreshSeconds"
    public static let openAtLogin = "openAtLogin"
    public static let minNodeModulesMB = "minNodeModulesMB"
    public static let staleValue = "staleValue"
    public static let staleUnit = "staleUnit"
    public static let showImagesInUse = "showImagesInUse"
    public static let showBlockedWorktrees = "showBlockedWorktrees"
    public static let checkUpdates = "checkUpdates"
    public static let lastUpdateCheck = "lastUpdateCheck"
    public static let lastUpdateFailure = "lastUpdateFailure"
    public static let notifiedUpdateVersion = "notifiedUpdateVersion"

    public static let defaultBaseFolder = (NSHomeDirectory() as NSString).appendingPathComponent("Documents")
    public static let defaultWarningGB = 10
    public static let defaultCriticalGB = 5
    public static let defaultRefreshSeconds = 30
    /// node_modules smaller than this are hidden from the panel list (0 shows all).
    public static let defaultMinNodeModulesMB = 50
    /// Default "not touched for" age of the node_modules filter: 1 month.
    public static let defaultStaleValue = 1
    public static let defaultStaleUnit = "months"
    public static let bytesPerMB: Int64 = 1_000_000

    /// Decimal gigabytes, matching the file-style sizes shown by `formatBytes`.
    public static let bytesPerGB: Int64 = 1_000_000_000

    public static func int(_ key: String, default value: Int, defaults: UserDefaults = .standard) -> Int {
        return defaults.object(forKey: key) == nil ? value : defaults.integer(forKey: key)
    }

    public static func bool(_ key: String, default value: Bool, defaults: UserDefaults = .standard) -> Bool {
        return defaults.object(forKey: key) == nil ? value : defaults.bool(forKey: key)
    }
}

/// The user settings the app and the MCP server both need, read from any `UserDefaults`.
public struct DiskWidgetSettings: Sendable, Equatable {
    public var baseFolder: URL
    public var warningBytes: Int64
    public var criticalBytes: Int64
    public var minNodeModulesBytes: Int64
    public var staleAge: StaleAge
    public var showImagesInUse: Bool
    public var showBlockedWorktrees: Bool

    public static func read(from defaults: UserDefaults) -> DiskWidgetSettings {
        let stored = defaults.string(forKey: SettingsKey.baseFolder) ?? SettingsKey.defaultBaseFolder
        let expanded = (stored as NSString).expandingTildeInPath
        let folder = expanded.isEmpty ? SettingsKey.defaultBaseFolder : expanded
        let unitName = defaults.string(forKey: SettingsKey.staleUnit) ?? SettingsKey.defaultStaleUnit
        let unit = AgeUnit(rawValue: unitName) ?? AgeUnit(rawValue: SettingsKey.defaultStaleUnit) ?? .months
        let value = min(365, max(1, SettingsKey.int(SettingsKey.staleValue, default: SettingsKey.defaultStaleValue, defaults: defaults)))
        return DiskWidgetSettings(
            baseFolder: URL(fileURLWithPath: folder, isDirectory: true),
            warningBytes: Int64(SettingsKey.int(SettingsKey.warningGB, default: SettingsKey.defaultWarningGB, defaults: defaults)) * SettingsKey.bytesPerGB,
            criticalBytes: Int64(SettingsKey.int(SettingsKey.criticalGB, default: SettingsKey.defaultCriticalGB, defaults: defaults)) * SettingsKey.bytesPerGB,
            minNodeModulesBytes: Int64(min(10_000, max(0, SettingsKey.int(SettingsKey.minNodeModulesMB, default: SettingsKey.defaultMinNodeModulesMB, defaults: defaults)))) * SettingsKey.bytesPerMB,
            staleAge: StaleAge(value: value, unit: unit),
            showImagesInUse: SettingsKey.bool(SettingsKey.showImagesInUse, default: true, defaults: defaults),
            showBlockedWorktrees: SettingsKey.bool(SettingsKey.showBlockedWorktrees, default: true, defaults: defaults)
        )
    }
}
