import AudioRouterCore
import SwiftUI

@main
struct AlSound: App {
    @StateObject private var manager = RouterManager()

    var body: some Scene {
        MenuBarExtra {
            RouterPanel()
                .environmentObject(manager)
        } label: {
            Image(nsImage: MenuBarBrand.image)
        }
        .menuBarExtraStyle(.window)
    }
}
