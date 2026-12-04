import AppKit
import AudioRouterCore

/// Íconos de las apps de la lista. Sin caché, cada render del panel consultaba
/// `NSRunningApplication` por cada fila.
@MainActor
enum AppIconCache {
    private static var icons: [String: NSImage] = [:]

    static func icon(for group: AudioProcessGroup) -> NSImage? {
        if let cached = icons[group.key] { return cached }
        // Si la app todavía no tiene ícono disponible no se guarda nada, para volver a intentar.
        guard let icon = group.icon else { return nil }
        icons[group.key] = icon
        return icon
    }
}
