import AppKit
import SwiftUI

private enum BrandImage {
    static func load(_ name: String) -> NSImage? {
        guard let url = Bundle.module.url(forResource: name, withExtension: "png") else {
            return nil
        }
        return NSImage(contentsOf: url)
    }
}

struct BrandMark: View {
    @Environment(\.colorScheme) private var colorScheme

    var size: CGFloat = 22

    var body: some View {
        Group {
            if let image = BrandImage.load(colorScheme == .dark ? "mark-positive" : "mark-negative") {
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
    static let image: NSImage = {
        let image = BrandImage.load("mark-negative") ?? NSImage(systemSymbolName: "waveform", accessibilityDescription: "AlSound")!
        image.isTemplate = true
        image.size = NSSize(width: 18, height: 16)
        return image
    }()
}
