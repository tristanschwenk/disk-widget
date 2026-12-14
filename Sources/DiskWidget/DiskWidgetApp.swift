import AppKit
import DiskWidgetCore
import SwiftUI

@main
struct DiskWidgetApp: App {
    // A plain let, not @State: the SwiftUI macro plugin is missing from the Command Line Tools.
    private let model = AppModel()

    var body: some Scene {
        MenuBarExtra {
            PanelPlaceholder(model: model)
        } label: {
            MenuBarLabel(disk: model.disk, level: model.level)
        }
        .menuBarExtraStyle(.window)
    }
}

/// The menu bar draws labels as template images, which ignores colour. For warning and critical
/// levels the label is rendered to a coloured image instead.
struct MenuBarLabel: View {
    let disk: DiskSpace?
    let level: SpaceLevel

    private var text: String { disk.map { formatBytes($0.free) } ?? "--" }

    var body: some View {
        if level == .normal {
            Label(text, systemImage: "internaldrive")
        } else {
            Image(nsImage: coloredImage())
        }
    }

    @MainActor private func coloredImage() -> NSImage {
        let color: Color = level == .critical ? .red : .orange
        let content = HStack(spacing: 4) {
            Image(systemName: "internaldrive")
            Text(text)
        }
        .font(.system(size: 13))
        .foregroundStyle(color)
        let renderer = ImageRenderer(content: content)
        renderer.scale = NSScreen.main?.backingScaleFactor ?? 2
        let image = renderer.nsImage ?? NSImage()
        image.isTemplate = false
        return image
    }
}

/// Minimal panel until the real one is built.
struct PanelPlaceholder: View {
    let model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let disk = model.disk {
                Text("\(formatBytes(disk.free)) free of \(formatBytes(disk.total))")
            }
            Button("Quit") { NSApplication.shared.terminate(nil) }
        }
        .padding(12)
    }
}
