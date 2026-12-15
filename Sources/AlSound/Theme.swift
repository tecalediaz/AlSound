import AppKit
import SwiftUI

/// Colores de la familia de apps (los mismos que AlOnDisplay), con el azul de marca de tecalediaz como acento
/// (#0066cc en claro, #4d94ff en oscuro). Siguen la apariencia clara u oscura del panel.
enum Palette {
    /// Azul de marca: #0066cc en claro, #4d94ff en oscuro.
    static let accentNS = dynamic(
        light: NSColor(srgbRed: 0.000, green: 0.400, blue: 0.800, alpha: 1),
        dark: NSColor(srgbRed: 0.302, green: 0.580, blue: 1.000, alpha: 1)
    )
    static let accent = Color(nsColor: accentNS)
    /// Acento para texto y marcas chicas sobre un tinte de acento: más oscuro en claro para mantener 4.5:1.
    static let accentText = Color(
        nsColor: dynamic(
            light: NSColor(srgbRed: 0.000, green: 0.322, blue: 0.639, alpha: 1),
            dark: NSColor(srgbRed: 0.302, green: 0.580, blue: 1.000, alpha: 1)
        ))
    /// Texto sobre un relleno de acento.
    static let onAccent = Color(
        nsColor: dynamic(
            light: .white,
            dark: NSColor(srgbRed: 0.024, green: 0.063, blue: 0.118, alpha: 1)
        ))
    /// Ámbar de la familia, para avisos y errores.
    static let warm = Color(
        nsColor: dynamic(
            light: NSColor(srgbRed: 0.76, green: 0.34, blue: 0.04, alpha: 1),
            dark: NSColor(srgbRed: 1.00, green: 0.74, blue: 0.38, alpha: 1)
        ))

    private static func dynamic(light: NSColor, dark: NSColor) -> NSColor {
        NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
        }
    }
}

/// Respuesta al pasar el mouse para los estilos propios, que AppKit le daría gratis a un botón nativo.
struct Hovering<Content: View>: View {
    let content: (Bool) -> Content
    @State private var hovering = false

    var body: some View {
        content(hovering).onHover { hovering = $0 }
    }
}

/// Botón discreto: relleno gris suave que se oscurece al pasar el mouse y al presionar.
struct QuietButtonStyle: ButtonStyle {
    var compact = false

    func makeBody(configuration: Configuration) -> some View {
        Hovering { hovering in
            configuration.label
                .font(.system(size: compact ? 12 : 13, weight: .medium))
                .padding(.vertical, compact ? 3 : 7)
                .padding(.horizontal, compact ? 9 : 4)
                .background(
                    Color.primary.opacity(configuration.isPressed ? 0.16 : (hovering ? 0.11 : 0.07)),
                    in: RoundedRectangle(cornerRadius: compact ? 6 : 8)
                )
                .contentShape(RoundedRectangle(cornerRadius: 8))
        }
    }
}

/// Etiqueta chica dentro de una fila (cantidad de procesos, «No está abierta»).
struct Badge: View {
    let text: String
    var tinted = false

    var body: some View {
        Text(text)
            .font(.system(size: 10, weight: .medium).monospacedDigit())
            .foregroundStyle(tinted ? Palette.accentText : .secondary)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(
                (tinted ? Palette.accent.opacity(0.16) : Color.primary.opacity(0.07)),
                in: RoundedRectangle(cornerRadius: 6)
            )
    }
}
