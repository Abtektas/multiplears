import SwiftUI

@main
struct MultiplearsApp: App {
    @StateObject private var model = AppModel()

    var body: some Scene {
        MenuBarExtra {
            MenuView(model: model)
        } label: {
            Image(nsImage: model.state.isSharing ? Logo.sharingIcon : Logo.idleIcon)
                .accessibilityLabel(model.state.isSharing ? "Multiplears, sharing audio" : "Multiplears")
        }
        .menuBarExtraStyle(.window)
    }
}
