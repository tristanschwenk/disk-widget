import AppKit
import DiskWidgetCore
import SwiftUI

struct NodeModulesSectionView: View {
    let model: AppModel

    private static let relative: RelativeDateTimeFormatter = {
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .full
        return f
    }()

    private static let privacyURL = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_FilesAndFolders")!

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            header
            switch model.nodeModules {
            case nil:
                if !model.scanning { Text("Not scanned yet").foregroundStyle(.secondary) }
            case .failure(let error)?:
                VStack(alignment: .leading, spacing: 6) {
                    NoticeText(text: error.localizedDescription, font: .callout, lineLimit: nil)
                    Button("Open Privacy settings") { NSWorkspace.shared.open(Self.privacyURL) }
                }
            case .success(let entries)?:
                Toggle("Only untouched for \(model.staleAge.label) or more", isOn: Binding(
                    get: { model.onlyUntouched }, set: { model.onlyUntouched = $0 }))
                    .toggleStyle(.checkbox)
                    .font(.callout)
                let list = visible(entries)
                if list.shown.isEmpty && !model.scanning {
                    Text(emptyText).foregroundStyle(.secondary)
                }
                ForEach(list.shown) { row($0) }
                if let hidden = hiddenText(list) {
                    Text(hidden).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// The listed entries (size threshold, then the untouched filter when on), still sorted by
    /// size, with the counts each filter hid.
    private func visible(_ entries: [NodeModulesEntry]) -> (shown: [NodeModulesEntry], small: Int, recent: Int) {
        let large = largeNodeModules(entries, minBytes: model.minNodeModulesBytes)
        guard model.onlyUntouched else { return (large.shown, large.hiddenCount, 0) }
        let old = untouchedNodeModules(large.shown, before: model.staleAge.cutoff())
        return (old, large.hiddenCount, large.shown.count - old.count)
    }

    private var emptyText: String {
        if model.onlyUntouched { return "Nothing untouched for \(model.staleAge.label) or more" }
        return model.minNodeModulesMB == 0 ? "No node_modules found" : "No node_modules of \(formatBytes(model.minNodeModulesBytes)) or more"
    }

    private func hiddenText(_ list: (shown: [NodeModulesEntry], small: Int, recent: Int)) -> String? {
        var parts: [String] = []
        if list.recent > 0 { parts.append("\(list.recent) touched in the last \(model.staleAge.label)") }
        if list.small > 0 { parts.append("\(list.small) smaller than \(formatBytes(model.minNodeModulesBytes))") }
        return parts.isEmpty ? nil : "Hidden: " + parts.joined(separator: ", ")
    }

    private var total: Int64 {
        if case .success(let entries)? = model.nodeModules { return visible(entries).shown.reduce(0) { $0 + $1.size.freeable } }
        return 0
    }

    private var header: some View {
        HStack {
            Text("node_modules in \(model.baseFolderURL.lastPathComponent)")
                .font(.subheadline).foregroundStyle(.secondary)
            if model.nodeModules != nil { Text(formatBytes(total)).font(.subheadline) }
            Spacer()
            if model.scanning {
                ProgressView().controlSize(.small)
                Text("Scanning…").font(.caption).foregroundStyle(.secondary)
            }
            Button("Rescan") { model.rescan() }
        }
    }

    @ViewBuilder private func row(_ entry: NodeModulesEntry) -> some View {
        if model.confirmingNodeModules == entry.url {
            ConfirmRow(text: "Delete \(entry.projectPath)/node_modules (\(formatBytes(entry.size.freeable)))? This cannot be undone; run install again to restore it.",
                       confirmTitle: "Delete",
                       onCancel: { model.confirmingNodeModules = nil },
                       onConfirm: { model.deleteNodeModules(entry) })
        } else {
            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(entry.projectPath).lineLimit(1).truncationMode(.middle)
                        Text("modified \(Self.relative.localizedString(for: entry.lastModified, relativeTo: Date()))")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    VStack(alignment: .trailing, spacing: 1) {
                        Text(formatBytes(entry.size.freeable)).foregroundStyle(.secondary)
                        if entry.mostlyLinked { Text("pnpm, mostly linked").font(.caption).foregroundStyle(.secondary) }
                    }
                    if model.deletingNodeModules.contains(entry.url) {
                        ProgressView().controlSize(.small)
                    } else {
                        Button { model.confirmingNodeModules = entry.url } label: { Image(systemName: "trash") }
                            .buttonStyle(.borderless)
                            .help("Delete node_modules")
                    }
                }
                if let error = model.nodeModulesErrors[entry.url] {
                    NoticeText(text: error)
                }
            }
        }
    }
}
