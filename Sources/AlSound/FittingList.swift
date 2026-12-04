import AppKit
import SwiftUI

/// Keep the viewport height stable when toggling system processes. MenuBarExtra
/// does not reliably shrink its window after the scroll content gets shorter.
struct FittingList<Content: View>: View {
    private let resetToken: Bool
    private let content: Content

    init(resetToken: Bool, @ViewBuilder content: () -> Content) {
        self.resetToken = resetToken
        self.content = content()
    }

    /// Valor aproximado de la altura útil de la pantalla menos el resto del panel (sección de salida del sistema, barra de pestañas, footer).
    private var capHeight: CGFloat {
        let screenHeight = NSScreen.main?.visibleFrame.height ?? 900
        return max(240, screenHeight - 280)
    }

    var body: some View {
        ScrollView {
            content
        }
        .id(resetToken)
        .frame(height: min(7 * 68, capHeight))
    }
}
