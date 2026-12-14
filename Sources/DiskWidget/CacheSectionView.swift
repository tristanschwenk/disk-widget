import DiskWidgetCore
import SwiftUI

struct CacheSectionView: View {
    let model: AppModel

    private func size(of action: CacheAction) -> Int64 { model.lastSize[action] ?? 0 }

    private func isHidden(_ action: CacheAction) -> Bool {
        if case .ready(nil)? = model.cacheRows[action] { return true }
        return false
    }

    private func isDocker(_ action: CacheAction) -> Bool { action.tool == "docker" }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Caches").font(.subheadline).foregroundStyle(.secondary)
            ForEach(CacheAction.allCases.filter { !isDocker($0) && !isHidden($0) }) { row($0) }
            dockerRows
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private var dockerRows: some View {
        switch model.docker {
        case .running:
            ForEach(CacheAction.allCases.filter { isDocker($0) && !isHidden($0) }) { row($0) }
        case .notRunning:
            Text("Docker not running").foregroundStyle(.secondary)
        case .notInstalled:
            Text("Docker not installed").foregroundStyle(.secondary)
        }
    }

    private func row(_ action: CacheAction) -> some View {
        HStack {
            if model.confirming == action {
                Text("Clean \(action.title)? This removes about \(formatBytes(size(of: action)))."
                ).font(.callout)
                Spacer()
                Button("Cancel") { model.confirming = nil }
                Button("Clean", role: .destructive) { model.runClean(action) }
                    .tint(.red)
            } else {
                Text(action.title)
                Spacer()
                trailing(action)
            }
        }
    }

    @ViewBuilder private func trailing(_ action: CacheAction) -> some View {
        switch model.cacheRows[action] ?? .measuring {
        case .measuring:
            ProgressView().controlSize(.small)
        case .ready(let size):
            Text(formatBytes(size ?? 0)).foregroundStyle(.secondary)
            Button("Clean") { model.confirming = action }
                .disabled((size ?? 0) == 0)
        case .running:
            ProgressView().controlSize(.small)
            Text("cleaning...").foregroundStyle(.secondary)
        case .done(let freed):
            Text("freed ≈ \(formatBytes(freed))").foregroundStyle(.green)
        case .failed(let message):
            Text(message).foregroundStyle(.red).lineLimit(2).font(.caption)
            Button("Retry") { model.confirming = action }
        }
    }
}
