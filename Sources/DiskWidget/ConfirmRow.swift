import SwiftUI

/// Inline confirmation: the text wraps above the buttons so it fits the panel width.
struct ConfirmRow: View {
    let text: String
    let confirmTitle: String
    let onCancel: () -> Void
    let onConfirm: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(text).font(.callout).fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Cancel", action: onCancel)
                Button(confirmTitle, role: .destructive, action: onConfirm).tint(.red)
            }
        }
    }
}
