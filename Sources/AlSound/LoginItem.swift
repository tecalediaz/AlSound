import Foundation
import ServiceManagement

/// Interruptor de inicio automático al iniciar sesión; envuelve `SMAppService`.
///
/// Dos trampas que aparecen en la práctica:
///
///  - Lo que se registra es «la ruta actual de este .app». Si después se mueve la App a otra carpeta,
///    el ítem de inicio apunta a una ubicación que no existe y hay que volver a registrarlo.
///  - El usuario puede desactivarlo en «Configuración del Sistema → General → Ítems de inicio», y el estado pasa a
///    `.requiresApproval`. No es un error, pero tampoco está activo de verdad, así que la UI lo muestra aparte.
@MainActor
final class LoginItem: ObservableObject {
    enum State {
        case enabled
        case disabled
        /// Registrado, pero el usuario todavía no lo permitió en Configuración del Sistema.
        case requiresApproval

        var isOn: Bool { self == .enabled }
    }

    @Published private(set) var state: State = .disabled
    @Published var lastError: String?

    init() {
        refresh()
    }

    func refresh() {
        switch SMAppService.mainApp.status {
        case .enabled: state = .enabled
        case .requiresApproval: state = .requiresApproval
        default: state = .disabled
        }
    }

    func toggle() {
        do {
            if state.isOn || state == .requiresApproval {
                try SMAppService.mainApp.unregister()
            } else {
                try SMAppService.mainApp.register()
            }
            lastError = nil
        } catch {
            // Puede fallar con firma ad-hoc o si la App no está en una ubicación donde el usuario pueda escribir.
            lastError = String(format: L("loginItem.failed"), error.localizedDescription)
        }
        refresh()
    }

    /// Lleva al usuario a la página de ítems de inicio de Configuración del Sistema, para el caso requiresApproval.
    func openLoginItemsSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }
}
