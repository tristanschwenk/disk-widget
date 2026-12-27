import AppKit
import DiskWidgetCore
import SwiftUI

struct PanelView: View {
    let model: AppModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header.padding(12)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if let update = model.availableUpdate {
                        HStack {
                            Image(systemName: "arrow.down.circle")
                            Text("Disk Widget \(update.version) is available")
                            Spacer()
                            Button("Download") { model.openUpdate() }
                        }
                    }
                    CacheSectionView(model: model)
                    if model.docker == .running { ImagesSectionView(model: model) }
                    WorktreesSectionView(model: model)
                    NodeModulesSectionView(model: model)
                }
                .padding(12)
                .background(GeometryReader { proxy in
                    Color.clear.preference(key: ContentHeightKey.self, value: proxy.size.height)
                })
            }
            // A MenuBarExtra window sizes itself to the ideal height of its content, and a
            // ScrollView's ideal height is zero: give it the measured content height, capped.
            .frame(height: min(max(model.panelContentHeight, 60), 480))
            .onPreferenceChange(ContentHeightKey.self) { model.panelContentHeight = $0 }
            Divider()
            HStack {
                Button {
                    openWindow(id: "settings")
                    NSApp.activate(ignoringOtherApps: true)
                } label: {
                    Image(systemName: "gearshape")
                }
                .help("Settings")
                .accessibilityLabel("Settings")
                Button {
                    model.rescanAll()
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .disabled(model.refreshing)
                .help("Rescan everything")
                .accessibilityLabel("Rescan everything")
                if model.refreshing { ProgressView().controlSize(.small) }
                Spacer()
                Button("Quit") { NSApplication.shared.terminate(nil) }
            }
            .padding(12)
        }
        .frame(width: 380)
        .background(WindowAccessor { model.panelWindow = $0 })
        .onAppear {
            model.clearConfirmations()
            model.panelOpened()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { note in
            // .onAppear may fire only once in .window style: a stale Delete/Clean must not survive a close.
            if let window = note.object as? NSWindow, window === model.panelWindow { model.clearConfirmations() }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { note in
            // .onAppear may fire only once in .window style; the throttle makes a double call harmless.
            if let window = note.object as? NSWindow, window === model.panelWindow { model.panelOpened() }
        }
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

/// Reports the window that hosts the view.
struct WindowAccessor: NSViewRepresentable {
    let onWindow: (NSWindow?) -> Void

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async { [weak view] in onWindow(view?.window) }
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        DispatchQueue.main.async { [weak view] in onWindow(view?.window) }
    }
}

private struct ContentHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}
