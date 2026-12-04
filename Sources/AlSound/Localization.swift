import Foundation

// swift-format-ignore: AlwaysUseLowerCamelCase
/// Obtiene un string localizado. El nombre es corto a propósito: se usa en cada texto de la UI.
///
/// SwiftPM pone los recursos en `Bundle.module`, pero `Text("…")` de SwiftUI busca por defecto en el main bundle;
/// son distintos, y escribir `Text("some.key")` directamente muestra la key tal cual. Todos los strings pasan
/// por esta función, así nadie se olvida del bundle por accidente.
///
/// Los strings con parámetros se usan junto con `String(format:)`, por ejemplo:
/// `String(format: L("row.helperProcesses"), count)`
func L(_ key: String) -> String {
    Bundle.module.localizedString(forKey: key, value: nil, table: nil)
}
