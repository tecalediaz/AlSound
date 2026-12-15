import SwiftUI

/// Slider de volumen dividido en 20 pasos (5% cada uno).
///
/// Usa `Slider(value:in:step:)` en vez de calcular los pasos a mano: un slider con `step` se ajusta solo a cada marca
/// y las dibuja, y el arrastre y las flechas del teclado se comportan de forma nativa.
struct VolumeControl: View {
    let value: Float
    /// Pasar nil indica que este control no tiene función de silencio.
    var isMuted: Bool?
    /// Con el acento cuando la app tiene una ruta propia; gris cuando sigue al sistema sin cambios.
    var tinted = false
    let onChange: (Float) -> Void
    var onToggleMute: (() -> Void)?

    /// 0…1 dividido en 20 pasos.
    private static let step: Float = 0.05

    private var percent: Int { Int((value * 100).rounded()) }

    var body: some View {
        HStack(spacing: 8) {
            if let isMuted, let onToggleMute {
                Button(action: onToggleMute) {
                    Image(systemName: isMuted ? "speaker.slash.fill" : "speaker.fill")
                        .frame(width: 14)
                }
                .buttonStyle(.borderless)
                .foregroundStyle(isMuted ? Palette.warm : Color.secondary)
                .help(L(isMuted ? "volume.unmute" : "volume.mute"))
                .accessibilityLabel(L(isMuted ? "volume.unmute" : "volume.mute"))
            }

            Slider(
                value: Binding(get: { value }, set: { onChange($0) }),
                in: 0...1,
                step: Self.step
            )
            .controlSize(.small)
            .tint(tinted ? Palette.accent : Color.secondary)
            .accessibilityLabel(L("volume.label"))

            Text("\(percent)%")
                .font(.system(size: 12).monospacedDigit())
                .foregroundStyle(isMuted == true ? Color.secondary : (tinted ? Palette.accentText : Color.primary))
                .frame(width: 44, alignment: .trailing)
        }
    }
}
