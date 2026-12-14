import SwiftUI

/// A warning or error line: the colour is on the icon only, the text stays in the normal
/// text colour so it reads on any panel background.
struct NoticeText: View {
    enum Kind { case warning, error }

    let text: String
    var kind: Kind = .error
    var font: Font = .caption
    var lineLimit: Int? = 3

    var body: some View {
        Label {
            Text(text).foregroundStyle(.primary).lineLimit(lineLimit)
        } icon: {
            Image(systemName: kind == .error ? "xmark.octagon.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(kind == .error ? Color.red : Color.orange)
        }
        .font(font)
    }
}
