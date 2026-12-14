// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "DiskWidget",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "DiskWidgetCore"),
        .executableTarget(name: "DiskWidget", dependencies: ["DiskWidgetCore"]),
        .testTarget(name: "DiskWidgetCoreTests", dependencies: ["DiskWidgetCore"]),
    ],
    swiftLanguageModes: [.v5]
)
