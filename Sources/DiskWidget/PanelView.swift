import AppKit
import DiskWidgetCore
import SwiftUI

struct PanelView: View {
    let model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header.padding(12)
            Divider()
            ScrollView {
                CacheSectionView(model: model).padding(12)
            }
            Divider()
            // The gear button for settings arrives with Task 10.
            HStack {
                Spacer()
                Button("Quit") { NSApplication.shared.terminate(nil) }
            }
            .padding(12)
        }
        .frame(width: 380)
        .frame(maxHeight: 600)
        .onAppear { model.panelOpened() }
    }

    private var barColor: Color {
        switch model.level {
        case .critical: return .red
        case .warning: return .orange
        default: return .accentColor
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let disk = model.disk {
                Text("\(formatBytes(disk.free)) free of \(formatBytes(disk.total))")
                    .font(.headline)
                ProgressView(value: Double(disk.total - disk.free), total: Double(max(disk.total, 1)))
                    .tint(barColor)
            } else {
                Text("Disk space unavailable").font(.headline)
            }
        }
    }
}
