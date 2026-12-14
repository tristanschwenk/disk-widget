import Foundation
import ServiceManagement

/// Open at login: SMAppService first, a LaunchAgent plist as the fallback.
enum LoginItem {
    static let label = "dev.local.disk-widget"

    static var plistURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents/\(label).plist")
    }

    /// The real state, not the stored setting.
    static var isEnabled: Bool {
        SMAppService.mainApp.status == .enabled || FileManager.default.fileExists(atPath: plistURL.path)
    }

    static func set(_ on: Bool) throws {
        if on {
            do {
                try SMAppService.mainApp.register()
                if SMAppService.mainApp.status != .notRegistered {
                    try? removePlist() // never keep both mechanisms
                    return
                }
                // .requiresApproval and the like do not start the app at login: use the plist.
                try? SMAppService.mainApp.unregister()
            } catch {}
            try writePlist()
        } else {
            var failure: Error?
            if SMAppService.mainApp.status != .notRegistered {
                do { try SMAppService.mainApp.unregister() } catch { failure = error }
            }
            do { try removePlist() } catch { failure = error }
            if let failure { throw failure }
        }
    }

    private static func writePlist() throws {
        guard let executable = Bundle.main.executablePath else {
            throw CocoaError(.fileNoSuchFile)
        }
        let plist: [String: Any] = [
            "Label": label,
            "ProgramArguments": [executable],
            "RunAtLoad": true,
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        let url = plistURL
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
    }

    private static func removePlist() throws {
        let url = plistURL
        if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
    }
}
