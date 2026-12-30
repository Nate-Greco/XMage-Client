import SwiftUI

@main
struct MyApp: App {
    @StateObject private var model = DeckAppModel()
    @StateObject private var sessionController = XMageSessionController()

    var body: some Scene {
        WindowGroup {
            ContentView(model: model, sessionController: sessionController)
        }
#if os(macOS)
        Window("XMage Network", id: "xmage-network") {
            XMageConnectionView(controller: sessionController, deckModel: model)
        }
#endif

        Window("Deck Builder", id: "deck-builder") {
            DeckBuilderWindowHost(model: model, sessionController: sessionController)
        }
        .defaultSize(width: 1200, height: 850)
        .windowResizability(.contentMinSize)
    }
}
