import SwiftUI

@main
struct MyApp: App {
    @StateObject private var model: DeckAppModel
    @StateObject private var deckJoinSource: XMageDeckJoinSource
    @StateObject private var sessionController: XMageSessionController

    init() {
        let model = DeckAppModel()
        _model = StateObject(wrappedValue: model)
        _deckJoinSource = StateObject(
            wrappedValue: XMageDeckJoinSource(changes: model.objectWillChange) {
                let selected = model.selectedCards
                let mainDeck = selected.filter {
                    !$0.isSideboard && $0.quantity > 0
                }.map {
                    XMageDeckCardEntry(
                        amount: $0.quantity,
                        cardName: $0.card.name,
                        setCode: $0.selectedSet,
                        cardNumber: $0.selectedCardNumber
                    )
                }
                let sideboard = selected.filter {
                    $0.isSideboard && $0.quantity > 0
                }.map {
                    XMageDeckCardEntry(
                        amount: $0.quantity,
                        cardName: $0.card.name,
                        setCode: $0.selectedSet,
                        cardNumber: $0.selectedCardNumber
                    )
                }
                return XMageDeckJoinSnapshot(
                    deckName: model.deckName,
                    cards: mainDeck,
                    sideboard: sideboard
                )
            }
        )
        _sessionController = StateObject(wrappedValue: XMageSessionController())
    }

    var body: some Scene {
        WindowGroup {
            ContentView(model: model, sessionController: sessionController)
        }
#if os(macOS)
        Window("XMage Network", id: "xmage-network") {
            XMageConnectionView(controller: sessionController, deckSource: deckJoinSource)
        }
#endif

        Window("Deck Builder", id: "deck-builder") {
            DeckBuilderWindowHost(model: model, sessionController: sessionController)
        }
        .defaultSize(width: 1200, height: 850)
        .windowResizability(.contentMinSize)
    }
}
