import AppKit
import SwiftUI

private enum BrandImage {
    /// Se leen del disco una sola vez; antes se releían en cada render del panel.
    static let positive = load("mark-positive")
    static let negative = load("mark-negative")

    private static func load(_ name: String) -> NSImage? {
        guard let url = Bundle.module.url(forResource: name, withExtension: "png") else {
            return nil
        }
        return NSImage(contentsOf: url)
    }
}

struct BrandMark: View {
    @Environment(\.colorScheme) private var colorScheme

    var size: CGFloat = 22
    /// Si se pasa, la marca se pinta de este color (por ejemplo, el acento cuando hay rutas activas).
    var tint: Color?

    var body: some View {
        Group {
            if let tint, let image = BrandImage.negative {
                Image(nsImage: image)
                    .renderingMode(.template)
                    .resizable()
                    .scaledToFit()
                    .foregroundStyle(tint)
            } else if let image = colorScheme == .dark ? BrandImage.positive : BrandImage.negative {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFit()
            } else {
                Image(systemName: "waveform")
                    .resizable()
                    .scaledToFit()
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

enum MenuBarBrand {
    /// Plantilla: macOS la pinta como el resto de los íconos de la barra (negra en modo claro, blanca en oscuro).
    static let image: NSImage = {
        let image =
            BrandImage.negative?.copy() as? NSImage ?? NSImage(
                systemSymbolName: "waveform", accessibilityDescription: "AlSound")!
        image.isTemplate = true
        image.size = NSSize(width: 18, height: 16)
        image.accessibilityDescription = "AlSound"
        return image
    }()
}
