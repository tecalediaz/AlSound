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
    private static let size = NSSize(width: 18, height: 16)

    /// Sin rutas activas: plantilla, que macOS pinta como el resto de la barra.
    private static let idle: NSImage = {
        let image =
            BrandImage.negative?.copy() as? NSImage ?? NSImage(
                systemSymbolName: "waveform", accessibilityDescription: "AlSound")!
        image.isTemplate = true
        image.size = size
        image.accessibilityDescription = "AlSound"
        return image
    }()

    /// Con rutas activas: la marca en violeta, como el aro de AlOnDisplay se enciende en cian.
    private static let lit: NSImage = {
        let mark = idle
        let image = NSImage(size: size, flipped: false) { rect in
            mark.draw(in: rect)
            // Violeta fijo de contraste intermedio: la barra puede ser clara u oscura sin importar la apariencia de la app.
            NSColor(srgbRed: 0.60, green: 0.45, blue: 1.00, alpha: 1).set()
            rect.fill(using: .sourceAtop)
            return true
        }
        image.isTemplate = false
        image.accessibilityDescription = L("menuBar.active")
        return image
    }()

    static func image(active: Bool) -> NSImage { active ? lit : idle }
}
