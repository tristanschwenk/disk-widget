import Foundation

/// What the MCP tools need from the machine. Settings are read on every call, so changes made in
/// the app apply without restarting the server.
public struct MCPContext: Sendable {
    public let runner: CommandRunning
    public let home: URL
    public let settings: @Sendable () -> DiskWidgetSettings
    public let readDisk: @Sendable () throws -> DiskSpace
    public let locks: ToolLocks

    public init(runner: CommandRunning, home: URL,
                settings: @escaping @Sendable () -> DiskWidgetSettings,
                readDisk: @escaping @Sendable () throws -> DiskSpace = { try readDiskSpace() },
                locks: ToolLocks = ToolLocks()) {
        self.runner = runner
        self.home = home
        self.settings = settings
        self.readDisk = readDisk
        self.locks = locks
    }
}
