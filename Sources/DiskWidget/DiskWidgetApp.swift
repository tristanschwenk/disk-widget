import AppKit
import DiskWidgetCore
import SwiftUI

@main
struct DiskWidgetApp: App {
    // A plain let, not @State: the SwiftUI macro plugin is missing from the Command Line Tools.
    private let model: AppModel
    private let settings: SettingsModel

    init() {
        let model = AppModel()
        self.model = model
        settings = SettingsModel(app: model)
    }

    var body: some Scene {
        MenuBarExtra {
            PanelView(model: model)
        } label: {
            MenuBarLabel(disk: model.disk, level: model.level)
        }
        .menuBarExtraStyle(.window)

        Window("Disk Widget Settings", id: "settings") {
            SettingsView(settings: settings)
        }
        .windowResizability(.contentSize)
    }
}

/// The menu bar shows only the icon of a `Label`, so the label is always rendered to an image:
/// a template image at normal level (adapts to light and dark menu bars), a coloured one below
/// the warning and critical thresholds.
struct MenuBarLabel: View {
    let disk: DiskSpace?
    let level: SpaceLevel

    private var text: String { disk.map { formatBytes($0.free) } ?? "--" }

    var body: some View {
        Image(nsImage: renderedImage())
            .accessibilityLabel("\(text) free")
    }

    @MainActor private func renderedImage() -> NSImage {
        let color: Color = switch level {
        case .normal: .black
        case .warning: .orange
        case .critical: .red
        }
        let content = HStack(spacing: 4) {
            Image(systemName: "internaldrive")
            Text(text)
        }
        .font(.system(size: 13))
        .foregroundStyle(color)
        let renderer = ImageRenderer(content: content)
        renderer.scale = NSScreen.main?.backingScaleFactor ?? 2
        let image = renderer.nsImage ?? NSImage()
        image.isTemplate = level == .normal
        return image
    }
}
