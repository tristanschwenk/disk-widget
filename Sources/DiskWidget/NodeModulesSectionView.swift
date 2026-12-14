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
                    Text(error.localizedDescription).font(.callout).foregroundStyle(.red)
                    Button("Open Privacy settings") { NSWorkspace.shared.open(Self.privacyURL) }
                }
            case .success(let entries)?:
                let list = largeNodeModules(entries, minBytes: model.minNodeModulesBytes)
                if list.shown.isEmpty && !model.scanning {
                    Text(model.minNodeModulesMB == 0 ? "No node_modules found" : "No node_modules of \(formatBytes(model.minNodeModulesBytes)) or more").foregroundStyle(.secondary)
                }
                ForEach(list.shown) { row($0) }
                if list.hiddenCount > 0 {
                    Text("\(list.hiddenCount) smaller than \(formatBytes(model.minNodeModulesBytes)) hidden")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var total: Int64 {
        if case .success(let entries)? = model.nodeModules { return largeNodeModules(entries, minBytes: model.minNodeModulesBytes).shown.reduce(0) { $0 + $1.size.freeable } }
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
                    Text(error).font(.caption).foregroundStyle(.red).lineLimit(3)
                }
            }
        }
    }
}
