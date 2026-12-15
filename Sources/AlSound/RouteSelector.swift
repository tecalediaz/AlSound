import AudioRouterCore
import SwiftUI

/// Selector de salida compacto en cápsula. El segmento elegido toma el acento cuando es un dispositivo propio;
/// «Auto» elegido queda en gris porque significa «como el sistema».
struct RouteSelector: View {
    let devices: [AudioDevice]
    let selectedUID: String?
    let includesAutomatic: Bool
    /// Si el segmento de un dispositivo elegido toma el acento (ruta propia de una app).
    var accentsSelection = true
    let onSelect: (String?) -> Void

    var body: some View {
        HStack(spacing: 2) {
            if includesAutomatic {
                routeButton(uid: nil, title: L("route.followSystem"), selected: selectedUID == nil) {
                    Text(L("route.auto"))
                        .font(.caption2.weight(.semibold))
                        .lineLimit(1)
                        .frame(minWidth: 30)
                }
            }
            ForEach(devices) { device in
                routeButton(uid: device.uid, title: device.name, selected: selectedUID == device.uid) {
                    Image(systemName: DeviceIcon.symbol(for: device))
                        .font(.system(size: 13, weight: .medium))
                        .frame(width: 25)
                }
            }
        }
        .padding(3)
        .background(Color.primary.opacity(0.055), in: Capsule())
        .overlay(Capsule().strokeBorder(Color.primary.opacity(0.08)))
        .fixedSize(horizontal: true, vertical: false)
    }

    private func routeButton<Content: View>(
        uid: String?,
        title: String,
        selected: Bool,
        @ViewBuilder label: () -> Content
    ) -> some View {
        Button {
            onSelect(uid)
        } label: {
            label()
                .foregroundStyle(
                    selected ? (uid == nil || !accentsSelection ? Color.primary : Palette.accentText) : Color.secondary
                )
                .frame(height: 25)
                .padding(.horizontal, 4)
                .background {
                    if selected {
                        Capsule()
                            .fill(
                                uid == nil || !accentsSelection
                                    ? Color.primary.opacity(0.14) : Palette.accent.opacity(0.2))
                    }
                }
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .modifier(HoverHighlight(enabled: !selected))
        .help(title)
        .accessibilityLabel(title)
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }
}

/// Leve resaltado al pasar el mouse sobre un segmento no elegido.
private struct HoverHighlight: ViewModifier {
    let enabled: Bool
    @State private var hovering = false

    func body(content: Content) -> some View {
        content
            .background {
                if enabled && hovering {
                    Capsule().fill(Color.primary.opacity(0.07))
                }
            }
            .onHover { hovering = $0 }
    }
}
