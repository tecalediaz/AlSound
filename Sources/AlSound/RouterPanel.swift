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

    private var brandHeader: some View {
        HStack(spacing: 10) {
            BrandMark(size: 24)
            Text("AlSound")
                .font(.system(size: 16, weight: .semibold, design: .rounded))
            Spacer()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(Color.primary.opacity(0.035))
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
        VStack(alignment: .leading, spacing: 6) {
            // Registrado, pero el usuario todavía no lo permitió en Configuración del Sistema: no es un error, pero tampoco está activo.
            if loginItem.state == .requiresApproval {
                Button(L("loginItem.needsApproval")) { loginItem.openLoginItemsSettings() }
                    .buttonStyle(.link)
                    .font(.caption)
            }

            // Solo ocupa una línea cuando realmente hay un mensaje; normalmente el footer es una única fila.
            if let error = manager.lastError.map(ErrorMessages.text(for:)) ?? loginItem.lastError {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(manager.lastError != nil ? .red : .orange)
                    .lineLimit(2)
                    .help(error)
            }

            controlRow
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .onAppear { loginItem.refresh() }
    }

    private var controlRow: some View {
        // Espaciado explícito en lugar del valor por defecto del sistema, que puede cambiar entre versiones de macOS.
        HStack(spacing: 10) {
            BrandMark(size: 14)
            Toggle(
                isOn: Binding(
                    get: { loginItem.state.isOn },
                    set: { _ in loginItem.toggle() }
                )
            ) {
                Text(L("loginItem.launchAtLogin"))
                    .font(.caption)
            }
            .toggleStyle(.checkbox)

            Spacer()
            Button {
                manager.showsSystemProcesses.toggle()
            } label: {
                Image(systemName: manager.showsSystemProcesses ? "rectangle.compress.vertical" : "ellipsis")
                    .font(.system(size: 12, weight: .semibold))
                    .frame(width: 25, height: 21)
                    .background(Color.primary.opacity(manager.showsSystemProcesses ? 0.14 : 0.06), in: Capsule())
            }
            .buttonStyle(.plain)
            .foregroundStyle(manager.showsSystemProcesses ? Color.primary : Color.secondary)
            .help(L("systemProcesses.toggleHelp"))

            Button {
                NSApplication.shared.terminate(nil)
            } label: {
                Image(systemName: "power")
                    .frame(width: 25, height: 21)
                    .background(Color.primary.opacity(0.06), in: Capsule())
            }
            .buttonStyle(.plain)
            .help(L("app.quit"))
        }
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
                includesAutomatic: false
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
                        Circle().fill(.green).frame(width: 6, height: 6)
                            .help(L("row.playing"))
                    }
                    if app.processCount > 1 {
                        Text("\(app.processCount)")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1)
                            .background(.quaternary, in: Capsule())
                            .help(String(format: L("row.helperProcesses"), app.processCount))
                    }
                    if !app.isRunning {
                        Text(L("row.notRunning"))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(.quaternary, in: Capsule())
                    }
                    Spacer()
                    if let error = app.error {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.red)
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
