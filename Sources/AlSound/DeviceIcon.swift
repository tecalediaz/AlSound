import AudioRouterCore
import SwiftUI

/// Ícono de un dispositivo de audio.
///
/// Se decide por el tipo de transporte, no por el nombre: el usuario puede cambiar el nombre y además deja de coincidir una vez traducido.
enum DeviceIcon {
    static func symbol(for device: AudioDevice) -> String {
        switch device.transportKind {
        case .builtIn:
            // Los dispositivos integrados tienen parlante y micrófono a la vez; se usa un ícono de sonido en lugar de «laptop» para distinguir la dirección.
            return device.canOutput ? "laptopcomputer" : "mic"
        case .usb:
            return "hifispeaker"
        case .hdmi, .displayPort:
            return "display"
        case .bluetooth:
            return "dot.radiowaves.right"
        case .airPlay:
            return "airplayaudio"
        case .virtual:
            return "waveform"
        case .aggregate:
            return "rectangle.3.group"
        case .thunderbolt, .pci, .fireWire:
            return "cable.connector"
        case .other:
            return "speaker.wave.2"
        }
    }
}
