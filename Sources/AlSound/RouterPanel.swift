import AudioRouterCore
import SwiftUI

struct RouterPanel: View {
    @EnvironmentObject private var manager: RouterManager
    @StateObject private var loginItem = LoginItem()

    var body: some View {
        VStack(spacing: 0) {
            brandHeader
            Divider()
            SystemOutputSection()
            Divider()
            appList
            Divider()
            footer
        }
        // El ancho sigue al contenido, pero acotado entre un mínimo y un máximo: el largo de los nombres de App varía mucho;
        // dejarlo libre haría el panel absurdamente ancho, y fijarlo del todo aplastaría el control segmentado cuando hay muchos dispositivos.
        .frame(minWidth: 380, idealWidth: 420, maxWidth: 560)
        // Abrir el panel es una buena señal para reintentar rutas que fallaron (por ejemplo,
        // después de dar el permiso de captura en Configuración del Sistema).
        .onAppear { manager.retryFailedRoutes() }
    }

    private var activeRoutes: Int { manager.apps.filter(\.isActive).count }

    /// Como el encabezado de AlOnDisplay: la marca se enciende con el acento cuando hay algo funcionando
    /// y el subtítulo dice el estado en una línea.
    private var brandHeader: some View {
        HStack(spacing: 12) {
            BrandMark(size: 30, tint: activeRoutes > 0 ? Palette.accent : nil)
            VStack(alignment: .leading, spacing: 1) {
                Text("AlSound")
                    .font(.system(size: 17, weight: .semibold))
                Text(headerSubtitle)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .padding(.top, 14)
        .padding(.bottom, 12)
        .accessibilityElement(children: .combine)
    }

    private var headerSubtitle: String {
        let output = manager.defaultOutput?.name
        switch activeRoutes {
        case 0:
            return output.map { String(format: L("header.idle"), $0) } ?? L("header.idleNoDevice")
        case 1:
            return String(format: L("header.routedOne"), output ?? "—")
        default:
            return String(format: L("header.routed"), activeRoutes, output ?? "—")
        }
    }

    private var appList: some View {
        Group {
            if manager.apps.isEmpty {
                VStack(spacing: 6) {
                    Image(systemName: "speaker.slash")
                        .font(.title2)
                        .foregroundStyle(.tertiary)
                    Text(L("list.empty"))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 28)
            } else {
                FittingList(resetToken: manager.showsSystemProcesses) {
                    // VStack en lugar de LazyVStack: la lista tiene a lo sumo unas decenas de filas y no necesita carga diferida,
                    // y las subvistas creadas en diferido impiden que la ventana calcule su altura correcta.
                    VStack(spacing: 0) {
                        ForEach(manager.apps) { app in
                            AppRow(app: app)
                            if app.id != manager.apps.last?.id {
                                Divider().padding(.leading, 44)
                            }
                        }
                    }
                }
            }
        }
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 2) {
            // Solo aparece cuando realmente hay un mensaje.
            if let error = manager.lastError.map(ErrorMessages.text(for:)) ?? loginItem.lastError {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(Palette.warm)
                    Text(error)
                        .font(.system(size: 12))
                        .lineLimit(3)
                        .fixedSize(horizontal: false, vertical: true)
                        .help(error)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Palette.warm.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
                .padding(.horizontal, 6)
                .padding(.bottom, 6)
            }

            SwitchRow(
                symbol: "power",
                title: L("loginItem.launchAtLogin"),
                // Registrado, pero el usuario todavía no lo permitió en Configuración del Sistema: no es un error,
                // pero tampoco está activo; el detalle lleva a esa página.
                detail: loginItem.state == .requiresApproval ? L("loginItem.needsApproval") : nil,
                onDetailTap: { loginItem.openLoginItemsSettings() },
                isOn: Binding(
                    get: { loginItem.state.isOn },
                    // Pendiente de aprobación: tocar el switch lleva a Configuración del Sistema en vez de
                    // desregistrarlo y perder el registro pendiente.
                    set: { _ in
                        if loginItem.state == .requiresApproval {
                            loginItem.openLoginItemsSettings()
                        } else {
                            loginItem.toggle()
                        }
                    }
                )
            )
            SwitchRow(
                symbol: "gearshape.2",
                title: L("systemProcesses.title"),
                isOn: $manager.showsSystemProcesses
            )
            .help(L("systemProcesses.toggleHelp"))

            HStack {
                Spacer(minLength: 0)
                Button(L("app.quit")) { NSApplication.shared.terminate(nil) }
                    .buttonStyle(QuietButtonStyle(compact: true))
                    .keyboardShortcut("q")
                    .help(L("app.quit") + " (⌘Q)")
            }
            .padding(.horizontal, 8)
            .padding(.top, 6)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 8)
        .onAppear { loginItem.refresh() }
    }
}

// MARK: - Salida del sistema

private struct SystemOutputSection: View {
    @EnvironmentObject private var manager: RouterManager

    var body: some View {
        // Tamaño y tipografía alineados con cada fila de App de abajo: también es «un destino de reproducción más un selector de salida»,
        // así que visualmente tiene que verse igual, no como una fila de título con otro estilo.
        HStack(spacing: 10) {
            // Una computadora en lugar de un parlante: esta fila representa «la salida de toda la máquina».
            Image(systemName: "hifispeaker.fill")
                .frame(width: 24, height: 24)
                .foregroundStyle(.secondary)

            Text(L("systemOutput.title"))
                .fontWeight(.medium)
                .lineLimit(1)

            Spacer()

            // Usa el mismo control que cada fila de App. La salida del sistema siempre tiene un dispositivo asignado,
            // así que no tiene el segmento «Auto».
            RouteSelector(
                devices: manager.outputDevices,
                selectedUID: manager.defaultOutput?.uid,
                includesAutomatic: false,
                // La salida del sistema no es una ruta propia: su selección queda en gris.
                accentsSelection: false
            ) { uid in
                guard let uid,
                    let device = manager.outputDevices.first(where: { $0.uid == uid })
                else { return }
                manager.setSystemDefaultOutput(device)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }
}

// MARK: - Fuente de reproducción individual

private struct AppRow: View {
    let app: RoutedApp
    @EnvironmentObject private var manager: RouterManager

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            icon

            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Text(app.name)
                        .fontWeight(.medium)
                        .lineLimit(1)
                    if app.isPlaying {
                        Circle().fill(Palette.accent).frame(width: 6, height: 6)
                            .help(L("row.playing"))
                    }
                    if app.processCount > 1 {
                        Badge(text: "\(app.processCount)")
                            .help(String(format: L("row.helperProcesses"), app.processCount))
                    }
                    if !app.isRunning {
                        Badge(text: L("row.notRunning"))
                    }
                    Spacer()
                    if let error = app.error {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(Palette.warm)
                            .font(.caption)
                            .help(ErrorMessages.text(for: error))
                    } else if app.isOutputDeviceOffline {
                        // El dispositivo elegido no está por ahora: la configuración se conserva y se restaura cuando vuelve, así que no es un error.
                        Image(systemName: "info.circle")
                            .foregroundStyle(.secondary)
                            .font(.caption)
                            .help(L("device.offline"))
                    } else if app.isStarting {
                        // Crear el motor requiere hablar con coreaudiod y puede tardar un poco.
                        ProgressView()
                            .controlSize(.small)
                            .scaleEffect(0.6)
                            .frame(width: 12, height: 12)
                    }
                    // Control segmentado: el primer segmento es «Auto» (sigue al sistema) y hay uno más por cada dispositivo de salida.
                    // Solo íconos porque los nombres de dispositivo suelen ser largos y cuatro o cinco no entran en este ancho.
                    RouteSelector(
                        devices: manager.outputDevices,
                        selectedUID: app.settings.outputDeviceUID,
                        includesAutomatic: true
                    ) { uid in
                        manager.setOutputDevice(uid, forKey: app.key)
                    }
                }

                VolumeControl(
                    value: app.settings.volume,
                    isMuted: app.settings.muted,
                    tinted: !app.settings.isPassthrough,
                    onChange: { manager.setVolume($0, forKey: app.key) },
                    onToggleMute: { manager.setMuted(!app.settings.muted, forKey: app.key) }
                )
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .opacity(app.isRunning ? (app.isPlaying ? 1 : 0.75) : 0.5)
        // El control segmentado no tiene lugar para estas dos acciones, así que van en el menú contextual.
        .contextMenu {
            if !app.settings.isPassthrough {
                Button(L("route.reset")) { manager.reset(key: app.key) }
            }
            if !app.isRunning {
                Button(L("route.forget")) { manager.forget(key: app.key) }
            }
        }
    }

    @ViewBuilder
    private var icon: some View {
        if let group = app.group, let image = AppIconCache.icon(for: group) {
            Image(nsImage: image)
                .resizable()
                .frame(width: 24, height: 24)
        } else {
            Image(systemName: "app.dashed")
                .frame(width: 24, height: 24)
                .foregroundStyle(.tertiary)
        }
    }
}
