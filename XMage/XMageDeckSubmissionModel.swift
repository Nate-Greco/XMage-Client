#if os(macOS)
import Combine
import Foundation

/// Compact deck snapshot shared with the Network window. This keeps the
/// native bridge build independent of the app's full card-editor implementation.
@MainActor
public final class XMageDeckSubmissionModel: ObservableObject {
    @Published public private(set) var deckName = "Untitled"
    @Published public private(set) var mainDeck: [XMageDeckCardEntry] = []
    @Published public private(set) var sideboard: [XMageDeckCardEntry] = []

    public init() {}

    public func update(
        deckName: String,
        mainDeck: [XMageDeckCardEntry],
        sideboard: [XMageDeckCardEntry]
    ) {
        self.deckName = deckName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "Untitled"
            : deckName
        self.mainDeck = mainDeck
        self.sideboard = sideboard
    }
}
#endif
