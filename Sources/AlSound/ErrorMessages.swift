import AudioRouterCore

/// Textos de error localizados. El núcleo solo entrega datos estructurados;
/// el detalle técnico (sin traducir) queda en el archivo de diagnóstico.
enum ErrorMessages {
    static func text(for error: ManagerError) -> String {
        switch error {
        case .routeFailed(let appName, let routeError):
            return withCode(String(format: L("error.routeFailed"), appName), routeError)
        case .defaultDeviceFailed(let deviceName, let routeError):
            return withCode(String(format: L("error.defaultDeviceFailed"), deviceName), routeError)
        }
    }

    static func text(for error: RouteError) -> String {
        withCode(L("error.routeStart"), error)
    }

    private static func withCode(_ message: String, _ error: RouteError) -> String {
        guard let code = error.code else { return message }
        return "\(message) (\(code))"
    }
}
