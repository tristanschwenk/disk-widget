// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "DiskWidget",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "DiskWidget", targets: ["DiskWidget"]),
        .executable(name: "disk-widget-mcp", targets: ["DiskWidgetMCP"]),
    ],
    targets: [
        .target(name: "DiskWidgetCore"),
        .executableTarget(name: "DiskWidget", dependencies: ["DiskWidgetCore"]),
        .executableTarget(name: "DiskWidgetMCP", dependencies: ["DiskWidgetCore"]),
        .testTarget(name: "DiskWidgetCoreTests", dependencies: ["DiskWidgetCore"]),
    ],
    swiftLanguageModes: [.v5]
)
