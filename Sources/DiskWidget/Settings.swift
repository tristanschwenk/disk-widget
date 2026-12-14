import Foundation

enum SettingsKey {
    static let baseFolder = "baseFolder"
    static let warningGB = "warningGB"
    static let criticalGB = "criticalGB"
    static let refreshSeconds = "refreshSeconds"
    static let openAtLogin = "openAtLogin"
    static let minNodeModulesMB = "minNodeModulesMB"

    static let defaultBaseFolder = (NSHomeDirectory() as NSString).appendingPathComponent("Documents")
    static let defaultWarningGB = 10
    static let defaultCriticalGB = 5
    static let defaultRefreshSeconds = 30
    /// node_modules smaller than this are hidden from the panel list (0 shows all).
    static let defaultMinNodeModulesMB = 50
    static let bytesPerMB: Int64 = 1_000_000

    /// Decimal gigabytes, matching the file-style sizes shown by `formatBytes`.
    static let bytesPerGB: Int64 = 1_000_000_000

    static func int(_ key: String, default value: Int) -> Int {
        let defaults = UserDefaults.standard
        return defaults.object(forKey: key) == nil ? value : defaults.integer(forKey: key)
    }
}
