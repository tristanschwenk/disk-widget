import Foundation
import DiskWidgetCore

/// Version of the enclosing app: the binary sits at `Disk Widget.app/Contents/MacOS/`, so the
/// Info.plist is `../Info.plist` from the resolved executable. Outside a bundle: "dev".
func bundleVersion() -> String {
    guard let exe = Bundle.main.executableURL?.resolvingSymlinksInPath() else { return "dev" }
    let plist = exe.deletingLastPathComponent().appendingPathComponent("../Info.plist").standardized
    guard let info = NSDictionary(contentsOf: plist),
          let v = info["CFBundleShortVersionString"] as? String else { return "dev" }
    return v
}

let home = FileManager.default.homeDirectoryForCurrentUser
// Inside the app bundle the standard defaults already are the app's domain; a suite of the same name is nil.
let settingsDefaults: UserDefaults = Bundle.main.bundleIdentifier == SettingsKey.domain
    ? .standard : (UserDefaults(suiteName: SettingsKey.domain) ?? .standard)
let context = MCPContext(
    runner: ProcessRunner(searchPath: toolSearchPath(home: home)),
    home: home,
    settings: { DiskWidgetSettings.read(from: settingsDefaults) },
    readDisk: { try readDiskSpace() },
    locks: ToolLocks()
)
let server = MCPServer(name: "disk-widget", version: bundleVersion(), tools: readTools(context) + cleanTools(context))

// Top-level code is the main thread: bridge to async and handle one line at a time, in order.
let done = DispatchSemaphore(value: 0)
Task {
    while let line = readLine(strippingNewline: true) {
        if line.isEmpty { continue }
        if let reply = await server.handle(line) {
            FileHandle.standardOutput.write(Data((reply + "\n").utf8))
        }
    }
    done.signal()
}
done.wait()
