import SwiftUI

@main
struct MyApp: App {
    @StateObject private var model = DeckAppModel()

    var body: some Scene {
        WindowGroup {
            ContentView(model: model)
        }
#if os(macOS)
        WindowGroup("XMage Network") {
            XMageConnectionView()
        }
#endif

        Window("Deck Builder", id: "deck-builder") {
            DeckBuilderWindowHost(model: model)
        }
        .defaultSize(width: 1200, height: 850)
        .windowResizability(.contentMinSize)
    }
}
