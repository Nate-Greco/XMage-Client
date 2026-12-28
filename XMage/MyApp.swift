import SwiftUI

@main
struct MyApp: App {
    @StateObject private var model = DeckAppModel()

    var body: some Scene {
        WindowGroup {
            ContentView(model: model)
        }

        Window("Deck Builder", id: "deck-builder") {
            DeckBuilderWindowHost(model: model)
        }
        .defaultSize(width: 1200, height: 850)
        .windowResizability(.contentMinSize)

        Window("Card Search", id: "card-search") {
            CardSearchWindowHost(model: model)
        }
        .defaultSize(width: 760, height: 620)
        .windowResizability(.contentMinSize)
    }
}
