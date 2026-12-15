import AppKit
import SwiftUI

/// Colores de la familia de apps (los mismos que AlOnDisplay), con el violeta como acento propio de AlSound
/// en el lugar del cian. Siguen la apariencia clara u oscura del panel.
enum Palette {
    /// Violeta: más saturado en claro, más luminoso en oscuro.
    static let accentNS = dynamic(
        light: NSColor(srgbRed: 0.45, green: 0.28, blue: 0.90, alpha: 1),
        dark: NSColor(srgbRed: 0.72, green: 0.60, blue: 1.00, alpha: 1)
    )
    static let accent = Color(nsColor: accentNS)
    /// Acento para texto y marcas chicas sobre un tinte de acento: más oscuro en claro para mantener 4.5:1.
    static let accentText = Color(
        nsColor: dynamic(
            light: NSColor(srgbRed: 0.38, green: 0.20, blue: 0.78, alpha: 1),
            dark: NSColor(srgbRed: 0.72, green: 0.60, blue: 1.00, alpha: 1)
        ))
    /// Texto sobre un relleno de acento.
    static let onAccent = Color(
        nsColor: dynamic(
            light: .white,
            dark: NSColor(srgbRed: 0.10, green: 0.05, blue: 0.20, alpha: 1)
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

/// Fila ancha con ícono y texto: sin fondo hasta que se pasa el mouse.
struct RowButtonStyle: ButtonStyle {
    var selected = false

    func makeBody(configuration: Configuration) -> some View {
        Hovering { hovering in
            configuration.label
                .font(.system(size: 13))
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 7).fill(
                        selected
                            ? Palette.accent.opacity(0.14)
                            : Color.primary.opacity(configuration.isPressed ? 0.12 : (hovering ? 0.07 : 0))
                    )
                )
                .contentShape(RoundedRectangle(cornerRadius: 7))
        }
    }
}

/// Ajuste con ícono, título, detalle opcional e interruptor, como en AlOnDisplay.
struct SwitchRow: View {
    let symbol: String
    let title: String
    var detail: String?
    /// Si se pasa, el detalle es un enlace que ejecuta esta acción.
    var onDetailTap: (() -> Void)?
    @Binding var isOn: Bool

    var body: some View {
        Toggle(isOn: $isOn) {
            HStack(spacing: 10) {
                Image(systemName: symbol)
                    .frame(width: 18)
                    .foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(.system(size: 13))
                    if let detail {
                        if let onDetailTap {
                            Button(detail, action: onDetailTap)
                                .buttonStyle(.link)
                                .font(.system(size: 11))
                        } else {
                            Text(detail)
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                Spacer(minLength: 0)
            }
        }
        .toggleStyle(.switch)
        .controlSize(.mini)
        .tint(Palette.accent)
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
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
