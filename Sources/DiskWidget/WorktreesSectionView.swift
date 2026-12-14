import DiskWidgetCore
import SwiftUI

struct WorktreesSectionView: View {
    let model: AppModel

    private static let relative: RelativeDateTimeFormatter = {
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .full
        return f
    }()

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            header
            switch model.worktrees {
            case nil:
                EmptyView()
            case .failure(let error)?:
                NoticeText(text: error.localizedDescription, font: .callout, lineLimit: nil)
            case .success(let entries)?:
                let list = listedWorktrees(entries, showBlocked: model.showBlockedWorktrees)
                if list.shown.isEmpty && !model.scanningWorktrees {
                    Text(entries.isEmpty ? "No worktrees" : "No worktrees that can be removed").foregroundStyle(.secondary)
                }
                ForEach(list.shown) { row($0) }
                if list.hiddenCount > 0 {
                    Text("Hidden: \(list.hiddenCount) that cannot be removed").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var total: Int64 {
        if case .success(let entries)? = model.worktrees {
            return listedWorktrees(entries, showBlocked: model.showBlockedWorktrees).shown.reduce(0) { $0 + $1.size.freeable }
        }
        return 0
    }

    private var header: some View {
        HStack {
            Text("Worktrees in \(model.baseFolderURL.lastPathComponent)")
                .font(.subheadline).foregroundStyle(.secondary)
            if model.worktrees != nil { Text(formatBytes(total)).font(.subheadline) }
            Spacer()
            if model.scanningWorktrees {
                ProgressView().controlSize(.small)
            }
        }
        .help("Merge and push status use your last git fetch; the app never fetches.")
    }

    private func confirmText(_ entry: WorktreeEntry) -> String {
        var text = "Remove worktree \(entry.name) (\(formatBytes(entry.size.freeable)))? Runs git worktree remove; "
        text += entry.branch.map { "branch \($0) is kept." } ?? "its commit is in a remote-tracking branch."
        let kept = entry.status.ignoredKept
        if !kept.isEmpty {
            let shown = kept.prefix(4).joined(separator: ", ")
            text += " Also deletes ignored files: \(shown)\(kept.count > 4 ? " and \(kept.count - 4) more" : "")."
        }
        return text
    }

    @ViewBuilder private func row(_ entry: WorktreeEntry) -> some View {
        if model.confirmingWorktree == entry.id {
            ConfirmRow(text: confirmText(entry),
                       confirmTitle: "Remove",
                       onCancel: { model.confirmingWorktree = nil },
                       onConfirm: { model.removeWorktree(entry) })
        } else {
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(entry.name).lineLimit(1).truncationMode(.middle)
                        Text(details(entry)).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                        if entry.status.canRemove {
                            Text(entry.status.summary.joined(separator: " · "))
                                .font(.caption).foregroundStyle(.secondary)
                        } else {
                            NoticeText(text: entry.status.summary.joined(separator: " · "), kind: .warning, lineLimit: 2)
                        }
                        if !entry.status.ignoredKept.isEmpty {
                            Text("ignored files: \(entry.status.ignoredKept.prefix(3).joined(separator: ", "))\(entry.status.ignoredKept.count > 3 ? "…" : "")")
                                .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
                        }
                    }
                    Spacer()
                    Text(formatBytes(entry.size.freeable)).foregroundStyle(.secondary)
                    if model.removingWorktrees.contains(entry.id) {
                        ProgressView().controlSize(.small)
                    } else if entry.status.canRemove {
                        Button { model.confirmingWorktree = entry.id } label: { Image(systemName: "trash") }
                            .buttonStyle(.borderless)
                            .help("Remove worktree (git worktree remove)")
                    } else {
                        Image(systemName: "lock").foregroundStyle(.secondary)
                            .help("Not removable: \(entry.status.blockReason ?? "")")
                    }
                }
                if let error = model.worktreeErrors[entry.id] {
                    NoticeText(text: error)
                }
            }
        }
    }

    private func details(_ entry: WorktreeEntry) -> String {
        var parts = [entry.branch ?? "detached"]
        if let last = entry.lastCommit {
            parts.append("last commit \(Self.relative.localizedString(for: last, relativeTo: Date()))")
        }
        return parts.joined(separator: " · ")
    }
}
