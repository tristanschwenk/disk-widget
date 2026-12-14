import DiskWidgetCore
import SwiftUI

struct ImagesSectionView: View {
    let model: AppModel

    private func name(_ image: DockerImage) -> String {
        if image.repository == "<none>" || image.repository.isEmpty {
            let bare = image.id.hasPrefix("sha256:") ? String(image.id.dropFirst(7)) : image.id
            return "<none> \(bare.prefix(12))"
        }
        return image.tag.isEmpty || image.tag == "<none>" ? image.repository : "\(image.repository):\(image.tag)"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Docker images").font(.subheadline).foregroundStyle(.secondary)
            let list = listedImages(model.images, showInUse: model.showImagesInUse)
            if list.shown.isEmpty {
                Text(model.images.isEmpty ? "No images" : "No images that can be deleted").foregroundStyle(.secondary)
            }
            ForEach(list.shown, id: \.rowID) { row($0) }
            if list.hiddenCount > 0 {
                Text("Hidden: \(list.hiddenCount) in use").font(.caption).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private func row(_ image: DockerImage) -> some View {
        if model.confirmingImage == image.rowID {
            ConfirmRow(text: "Delete image \(name(image)) (\(formatBytes(image.uniqueSize)))?",
                       confirmTitle: "Delete",
                       onCancel: { model.confirmingImage = nil },
                       onConfirm: { model.deleteImage(image) })
        } else {
            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    Text(name(image)).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Text(formatBytes(image.uniqueSize)).foregroundStyle(.secondary)
                    trailing(image)
                }
                if let error = model.imageErrors[image.rowID] {
                    NoticeText(text: error)
                }
            }
        }
    }

    @ViewBuilder private func trailing(_ image: DockerImage) -> some View {
        if model.deletingImages.contains(image.rowID) {
            ProgressView().controlSize(.small)
        } else if !image.inUseBy.isEmpty {
            Text("in use by \(image.inUseBy.joined(separator: ", "))")
                .font(.caption).foregroundStyle(.secondary).lineLimit(1)
        } else {
            Button { model.confirmingImage = image.rowID } label: { Image(systemName: "trash") }
                .buttonStyle(.borderless)
                .help("Delete image")
        }
    }
}
