import Foundation

enum SettingsKey {
    static let baseFolder = "baseFolder"
    static let warningGB = "warningGB"
    static let criticalGB = "criticalGB"
    static let refreshSeconds = "refreshSeconds"
    static let openAtLogin = "openAtLogin"
    static let minNodeModulesMB = "minNodeModulesMB"
    static let staleValue = "staleValue"
    static let staleUnit = "staleUnit"
    static let showImagesInUse = "showImagesInUse"
    static let showBlockedWorktrees = "showBlockedWorktrees"

    static let defaultBaseFolder = (NSHomeDirectory() as NSString).appendingPathComponent("Documents")
    static let defaultWarningGB = 10
    static let defaultCriticalGB = 5
    static let defaultRefreshSeconds = 30
    /// node_modules smaller than this are hidden from the panel list (0 shows all).
    static let defaultMinNodeModulesMB = 50
    /// Default "not touched for" age of the node_modules filter: 1 month.
    static let defaultStaleValue = 1
    static let defaultStaleUnit = "months"
    static let bytesPerMB: Int64 = 1_000_000

    /// Decimal gigabytes, matching the file-style sizes shown by `formatBytes`.
    static let bytesPerGB: Int64 = 1_000_000_000

    static func int(_ key: String, default value: Int) -> Int {
        let defaults = UserDefaults.standard
        return defaults.object(forKey: key) == nil ? value : defaults.integer(forKey: key)
    }

    static func bool(_ key: String, default value: Bool) -> Bool {
        let defaults = UserDefaults.standard
        return defaults.object(forKey: key) == nil ? value : defaults.bool(forKey: key)
    }
}
