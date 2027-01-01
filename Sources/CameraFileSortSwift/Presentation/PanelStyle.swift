import SwiftUI

protocol ImportPanel: View {}

extension ImportPanel {
    var accentTint: Color { Color(red: 0.16, green: 0.36, blue: 0.60) }
    var panelRadius: CGFloat { 8 }

    var panelFill: Color {
        Color(nsColor: .windowBackgroundColor)
    }

    var panelStroke: some View {
        RoundedRectangle(cornerRadius: panelRadius, style: .continuous)
            .stroke(Color.black.opacity(0.08), lineWidth: 1)
    }
}
