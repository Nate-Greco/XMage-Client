import SwiftUI

@main
struct MyApp: App {
    @StateObject private var model = DeckAppModel()
    @StateObject private var sessionController = XMageSessionController()
    @StateObject private var deckSubmission = XMageDeckSubmissionModel()

    var body: some Scene {
        WindowGroup("XMage") {
            ContentView(model: model, sessionController: sessionController)
        }
#if os(macOS)
        Window("XMage Server", id: "xmage-network") {
            XMageConnectionView(controller: sessionController, deckSubmission: deckSubmission)
        }
        .defaultSize(width: 1040, height: 920)
        .windowResizability(.contentMinSize)

        Window("Scryfall Search Filters", id: "scryfall-search-filters") {
            ScryfallSearchFiltersWindow(model: model)
        }
        .defaultSize(width: 820, height: 820)
        .windowResizability(.contentMinSize)

        Window("Collections", id: "collections") {
            CollectionsWindow(model: model)
        }
        .defaultSize(width: 1040, height: 760)
        .windowResizability(.contentMinSize)

        Window("Card Pack Opener", id: "pack-opener") {
            CardPackOpenerWindow(model: model)
        }
        .defaultSize(width: 1240, height: 920)
        .windowResizability(.contentMinSize)

        Window("Battlefield Preview", id: "battlefield-preview") {
            XMageBattlefieldWindow(controller: sessionController)
        }
        .defaultSize(width: 1500, height: 960)
        .windowResizability(.contentMinSize)
#endif

        Window("Deck Builder", id: "deck-builder") {
            DeckBuilderWindowHost(
                model: model,
                sessionController: sessionController,
                deckSubmission: deckSubmission
            )
        }
        .defaultSize(width: 1200, height: 850)
        .windowResizability(.contentMinSize)
    }
}
