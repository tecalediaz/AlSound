import AudioRouterCore
import SwiftUI

/// A compact route selector with a distinct capsule treatment for AlSound.
struct RouteSelector: View {
    let devices: [AudioDevice]
    let selectedUID: String?
    let includesAutomatic: Bool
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
                .foregroundStyle(selected ? Color.primary : Color.secondary)
                .frame(height: 25)
                .padding(.horizontal, 4)
                .background {
                    if selected {
                        Capsule()
                            .fill(Color.primary.opacity(0.14))
                    }
                }
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help(title)
        .accessibilityLabel(title)
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }
}
