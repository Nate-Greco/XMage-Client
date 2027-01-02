import SwiftUI
import AppKit
import UniformTypeIdentifiers
import Combine

// MARK: - Raw JSON Model (Matches cards.json)

struct XMageRawCard: Codable {
  let name: String
  let setCode: String
  let cardNumber: String
  let cardNumberAsInt: Int?
  let manaCosts: String?
  let manaValue: Int?
  let types: String?
  let subtypes: String?
  let supertypes: String?
  let power: String?
  let toughness: String?
  let startingLoyalty: String?
  let startingDefense: String?
  let rarity: String?
  let rules: String?
  let black: Bool?
  let blue: Bool?
  let green: Bool?
  let red: Bool?
  let white: Bool?
  let splitCard: Bool?
  let splitCardHalf: Bool?
  let flipCard: Bool?
  let flipCardName: String?
  let doubleFaced: Bool?
  let doubleFacedCard: Bool?
  let nightCard: Bool?
  let secondSideName: String?
  let doubleFacedSecondSideName: String?
  let meldCard: Bool?
  let meldsToCardName: String?
  let cardWithSpellOption: Bool?
  let spellOptionCardName: String?
  let isExtraDeckCard: Bool?

  enum CodingKeys: String, CodingKey {
    case name = "NAME"
    case setCode = "SETCODE"
    case cardNumber = "CARDNUMBER"
    case cardNumberAsInt = "CARDNUMBERASINT"
    case manaCosts = "MANACOSTS"
    case manaValue = "MANAVALUE"
    case types = "TYPES"
    case subtypes = "SUBTYPES"
    case supertypes = "SUPERTYPES"
    case power = "POWER"
    case toughness = "TOUGHNESS"
    case startingLoyalty = "STARTINGLOYALTY"
    case startingDefense = "STARTINGDEFENSE"
    case rarity = "RARITY"
    case rules = "RULES"
    case black = "BLACK"
    case blue = "BLUE"
    case green = "GREEN"
    case red = "RED"
    case white = "WHITE"
    case splitCard = "SPLITCARD"
    case splitCardHalf = "SPLITCARDHALF"
    case flipCard = "FLIPCARD"
    case flipCardName = "FLIPCARDNAME"
    case doubleFaced = "DOUBLEFACED"
    case doubleFacedCard = "DOUBLEFACEDCARD"
    case nightCard = "NIGHTCARD"
    case secondSideName = "SECONDSIDENAME"
    case doubleFacedSecondSideName = "DOUBLEFACEDSECONDSIDENAME"
    case meldCard = "MELDCARD"
    case meldsToCardName = "MELDSTOCARDNAME"
    case cardWithSpellOption = "CARDWITHSPELOPTION"
    case spellOptionCardName = "SPELLOPTIONCARDNAME"
    case isExtraDeckCard = "ISEXTRADECKCARD"
  }
}

// MARK: - App Data Models

struct CardPrinting: Identifiable, Hashable, Sendable {
  var id: String { "\(setCode):\(cardNumber)" }

  let setCode: String
  let cardNumber: String
  let rarity: String
  let isNightCard: Bool
  let imageURLOverride: URL?
  let scryfallID: String?
  let finishes: [String]
  let usdPrice: String?
  let usdFoilPrice: String?
  let usdEtchedPrice: String?
  let isBoosterFun: Bool

  init(
    setCode: String,
    cardNumber: String,
    rarity: String,
    isNightCard: Bool,
    imageURLOverride: URL? = nil,
    scryfallID: String? = nil,
    finishes: [String] = ["nonfoil", "foil"],
    usdPrice: String? = nil,
    usdFoilPrice: String? = nil,
    usdEtchedPrice: String? = nil,
    isBoosterFun: Bool = false
  ) {
    self.setCode = setCode
    self.cardNumber = cardNumber
    self.rarity = rarity
    self.isNightCard = isNightCard
    self.imageURLOverride = imageURLOverride
    self.scryfallID = scryfallID
    self.finishes = finishes
    self.usdPrice = usdPrice
    self.usdFoilPrice = usdFoilPrice
    self.usdEtchedPrice = usdEtchedPrice
    self.isBoosterFun = isBoosterFun
  }

  var scryfallImageURL: URL? {
    imageURLOverride ?? ScryfallCardImageURLBuilder.imageURL(
      setCode: setCode,
      collectorNumber: cardNumber,
      isBackFace: isNightCard
    )
  }
}


private enum ScryfallPrintingVerifier {

  private struct PrintingReference: Hashable {
    let setCode: String
    let cardNumber: String

    var key: String {
      "\(setCode.lowercased())|\(cardNumber.lowercased())"
    }
  }

  private struct CollectionIdentifier: Encodable {
    let set: String
    let collectorNumber: String

    enum CodingKeys: String, CodingKey {
      case set
      case collectorNumber = "collector_number"
    }
  }

  private struct CollectionRequest: Encodable {
    let identifiers: [CollectionIdentifier]
  }

  private struct CardsResponse: Decodable {
    let data: [PrintingRecord]
  }

  private struct ImageURIs: Decodable {
    let normal: URL?
  }

  private struct CardFace: Decodable {
    let name: String?
    let imageURIs: ImageURIs?

    enum CodingKeys: String, CodingKey {
      case name
      case imageURIs = "image_uris"
    }
  }

  private struct PrintingRecord: Decodable {
    let name: String
    let set: String
    let collectorNumber: String
    let rarity: String
    let imageURIs: ImageURIs?
    let cardFaces: [CardFace]?

    enum CodingKeys: String, CodingKey {
      case name
      case set
      case collectorNumber = "collector_number"
      case rarity
      case imageURIs = "image_uris"
      case cardFaces = "card_faces"
    }

    var normalImageURL: URL? {
      imageURIs?.normal ?? cardFaces?.first?.imageURIs?.normal
    }
  }

  struct VerifiedPrinting {
    let printing: CardPrinting
    let imageURL: URL?
    let correctedReference: Bool
  }

  static func verifiedPrintings(
    for selectedCards: [SelectedCard]
  ) async -> [UUID: VerifiedPrinting] {

    let references = Array(
      Set(
        selectedCards.map {
          PrintingReference(
            setCode: $0.selectedSet,
            cardNumber: $0.selectedCardNumber
          )
        }
      )
    )
    .sorted {
      $0.key.localizedStandardCompare($1.key) == .orderedAscending
    }

    guard !references.isEmpty else {
      return [:]
    }

    var verified: [UUID: VerifiedPrinting] = [:]
    var resolvedByPrintingReference: [String: PrintingRecord] = [:]

    for start in stride(from: 0, to: references.count, by: 75) {
      let end = min(start + 75, references.count)
      let batch = Array(references[start..<end])

      // If the batch endpoint fails, leave the exact-printing image fallback
      // to the importer rather than issuing one or two sequential searches for
      // every card in a large deck.
      let records: [PrintingRecord]
      do {
        records = try await fetchCollection(batch)
      } catch {
        continue
      }

      for reference in batch {
        let referencedCards = selectedCards.filter {
          $0.selectedSet.caseInsensitiveCompare(reference.setCode) == .orderedSame
            && $0.selectedCardNumber.caseInsensitiveCompare(reference.cardNumber) == .orderedSame
        }

        guard !referencedCards.isEmpty else {
          continue
        }

        for selectedCard in referencedCards {
          let actual = records.first {
            $0.set.caseInsensitiveCompare(reference.setCode) == .orderedSame
              && ScryfallPrintingMatcher.collectorNumbersMatch(
                $0.collectorNumber,
                requested: reference.cardNumber
              )
              && ScryfallPrintingMatcher.cardNameMatches(
                selectedCard.card.name,
                combinedName: $0.name,
                faceNames: $0.cardFaces?.compactMap(\.name) ?? []
              )
          }
          let resolvedRecord: PrintingRecord

          if let actual {
            resolvedRecord = actual
          } else {
            let cacheKey = "\(selectedCard.card.name.lowercased())|\(reference.setCode.lowercased())|\(reference.cardNumber.lowercased())"

            if let cached = resolvedByPrintingReference[cacheKey] {
              resolvedRecord = cached
            } else {
              guard let found = await findPrinting(
                cardName: selectedCard.card.name,
                preferredSet: reference.setCode,
                preferredCollectorNumber: reference.cardNumber
              ) else {
                continue
              }

              resolvedByPrintingReference[cacheKey] = found
              resolvedRecord = found
            }
          }

          let existingPrinting = selectedCard.card.printings.first {
            $0.setCode.caseInsensitiveCompare(resolvedRecord.set) == .orderedSame
              && $0.cardNumber.caseInsensitiveCompare(resolvedRecord.collectorNumber) == .orderedSame
          }

          let resolvedPrinting = CardPrinting(
            setCode: resolvedRecord.set.uppercased(),
            cardNumber: resolvedRecord.collectorNumber,
            rarity: resolvedRecord.rarity,
            isNightCard: existingPrinting?.isNightCard ?? false
          )

          let changedReference =
            resolvedPrinting.setCode.caseInsensitiveCompare(reference.setCode) != .orderedSame
            || resolvedPrinting.cardNumber.caseInsensitiveCompare(reference.cardNumber) != .orderedSame

          let resolvedImageURL = CardPrintingVisibility.imageURL(
            cardName: selectedCard.card.name,
            setCode: resolvedPrinting.setCode,
            cardNumber: resolvedPrinting.cardNumber
          ) ?? resolvedRecord.normalImageURL ?? resolvedPrinting.scryfallImageURL

          verified[selectedCard.id] = VerifiedPrinting(
            printing: resolvedPrinting,
            imageURL: resolvedImageURL,
            correctedReference: changedReference
          )
        }
      }
    }

    return verified
  }

  private static func fetchCollection(
    _ references: [PrintingReference]
  ) async throws -> [PrintingRecord] {

    let identifiers = references.map {
      CollectionIdentifier(
        set: $0.setCode.lowercased(),
        collectorNumber: $0.cardNumber
      )
    }

    var request = URLRequest(
      url: URL(string: "https://api.scryfall.com/cards/collection")!
    )
    request.httpMethod = "POST"
    request.setValue("application/json", forHTTPHeaderField: "Accept")
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.setValue("XMage-Client/1.0", forHTTPHeaderField: "User-Agent")
    request.timeoutInterval = 15
    request.httpBody = try JSONEncoder().encode(
      CollectionRequest(identifiers: identifiers)
    )

    let (data, response) = try await URLSession.shared.data(for: request)
    guard let httpResponse = response as? HTTPURLResponse,
          (200..<300).contains(httpResponse.statusCode) else {
      throw URLError(.badServerResponse)
    }

    return try JSONDecoder().decode(CardsResponse.self, from: data).data
  }

  private static func findPrinting(
    cardName: String,
    preferredSet: String,
    preferredCollectorNumber: String
  ) async -> PrintingRecord? {
    func matchingRecord(in records: [PrintingRecord]) -> PrintingRecord? {
      records.first {
        ScryfallPrintingMatcher.cardNameMatches(
          cardName,
          combinedName: $0.name,
          faceNames: $0.cardFaces?.compactMap(\.name) ?? []
        )
          && $0.set.caseInsensitiveCompare(preferredSet) == .orderedSame
          && ScryfallPrintingMatcher.collectorNumbersMatch(
            $0.collectorNumber,
            requested: preferredCollectorNumber
          )
      }
    }

    // Try Scryfall's exact-name query first. A non-empty result is not enough:
    // it must contain this exact set/collector-number/face combination.
    if let exactRecords = try? await search(
      cardName: cardName,
      setCode: preferredSet,
      exactName: true
    ), let exactMatch = matchingRecord(in: exactRecords) {
      return exactMatch
    }

    // DFC and Adventure searches can omit the face from exact-name results.
    // Widen to Scryfall's face-aware name query only when the exact query did
    // not resolve the requested printing.
    guard let broaderRecords = try? await search(
      cardName: cardName,
      setCode: preferredSet,
      exactName: false
    ) else {
      return nil
    }
    return matchingRecord(in: broaderRecords)
  }

  private static func search(
    cardName: String,
    setCode: String?,
    exactName: Bool
  ) async throws -> [PrintingRecord] {
    let nameQuery = exactName
      ? "!" + "\"\(cardName)\""
      : "name:\"\(cardName)\""
    let setClause = setCode.map { " set:\($0.lowercased())" } ?? ""
    var components = URLComponents(
      string: "https://api.scryfall.com/cards/search"
    )!
    components.queryItems = [
      URLQueryItem(name: "q", value: nameQuery + setClause),
      URLQueryItem(name: "unique", value: "prints"),
      URLQueryItem(name: "order", value: "released"),
      URLQueryItem(name: "dir", value: "desc")
    ]

    var request = URLRequest(url: components.url!)
    request.setValue("application/json", forHTTPHeaderField: "Accept")
    request.setValue("XMage-Client/1.0", forHTTPHeaderField: "User-Agent")
    request.timeoutInterval = 15

    let (data, response) = try await URLSession.shared.data(for: request)
    guard let httpResponse = response as? HTTPURLResponse,
          (200..<300).contains(httpResponse.statusCode) else {
      throw URLError(.badServerResponse)
    }

    return try JSONDecoder().decode(CardsResponse.self, from: data).data
  }

}

struct Card: Identifiable {
  let id: String
  let name: String
  let manaCost: String
  let manaValue: Int?
  let requiresFaceManaValueCheck: Bool
  let typeLine: String
  let rulesText: String
  let statsLine: String?
  let types: [String]
  let colors: [String]
  var printings: [CardPrinting]

  var selectablePrintings: [CardPrinting] {
    printings.filter {
      CardPrintingVisibility.isSelectable(cardName: name, setCode: $0.setCode, cardNumber: $0.cardNumber)
    }
  }

  var sets: [String] {
    var seen = Set<String>()

    return selectablePrintings.compactMap { printing in
      guard !seen.contains(printing.setCode) else {
        return nil
      }

      seen.insert(printing.setCode)
      return printing.setCode
    }
  }
}

struct SelectedCard: Identifiable {
  let id: UUID
  var card: Card
  var quantity: Int
  var selectedSet: String
  var selectedCardNumber: String
  var fileReference: String
  var verifiedArtworkURL: URL?
  var requiresVerifiedArtwork: Bool
  var isSideboard: Bool
  var isCommander: Bool

  init(
    card: Card,
    quantity: Int,
    selectedSet: String,
    selectedCardNumber: String? = nil,
    fileReference: String? = nil,
    verifiedArtworkURL: URL? = nil,
    requiresVerifiedArtwork: Bool = false,
    isSideboard: Bool = false,
    isCommander: Bool = false
  ) {
    self.id = UUID()
    self.card = card
    self.quantity = CommanderZoneRules.normalizedQuantity(quantity, isCommander: !isSideboard && isCommander)
    self.selectedSet = selectedSet
    self.isSideboard = isSideboard
    self.isCommander = isSideboard ? false : isCommander

    let resolvedNumber =
      selectedCardNumber
      ?? card.printings.first(where: { $0.setCode == selectedSet })?.cardNumber
      ?? card.printings.first?.cardNumber
      ?? "1"
    let canonicalPrinting = CardPrintingVisibility.canonicalReference(
      cardName: card.name,
      setCode: selectedSet,
      cardNumber: resolvedNumber
    )
    let finalSet = canonicalPrinting?.setCode ?? selectedSet
    let finalNumber = canonicalPrinting?.cardNumber ?? resolvedNumber

    self.selectedSet = finalSet
    self.selectedCardNumber = finalNumber
    self.fileReference = canonicalPrinting != nil
      ? "\(finalSet):\(finalNumber)"
      : (fileReference ?? "\(finalSet):\(finalNumber)")
    self.verifiedArtworkURL = CardPrintingVisibility.preferredImageURL(
      cardName: card.name,
      setCode: finalSet,
      cardNumber: finalNumber,
      verifiedURL: verifiedArtworkURL,
      fallbackURL: nil
    )
    self.requiresVerifiedArtwork = CardPrintingVisibility.imageURL(
      cardName: card.name,
      setCode: finalSet,
      cardNumber: finalNumber
    ) == nil && requiresVerifiedArtwork
  }
}

// MARK: - Format Legality

enum MTGFormatOption: String, CaseIterable, Identifiable, Equatable {
  case standard
  case pioneer
  case modern
  case legacy
  case vintage
  case pauper
  case commander
  case oathbreaker
  case historic
  case timeless
  case gladiator
  case explorer
  case brawl
  case standardBrawl
  case alchemy
  case penny
  case duel
  case pauperCommander
  case predh
  case premodern
  case oldschool
  case future
  case tinyLeaders
  case freeform
  case richman

  var id: String { rawValue }

  var title: String {
    switch self {
    case .standard: return "Standard"
    case .pioneer: return "Pioneer"
    case .modern: return "Modern"
    case .legacy: return "Legacy"
    case .vintage: return "Vintage"
    case .pauper: return "Pauper"
    case .commander: return "Commander"
    case .oathbreaker: return "Oathbreaker"
    case .historic: return "Historic"
    case .timeless: return "Timeless"
    case .gladiator: return "Gladiator"
    case .explorer: return "Explorer"
    case .brawl: return "Brawl"
    case .standardBrawl: return "Standard Brawl"
    case .alchemy: return "Alchemy"
    case .penny: return "Penny Dreadful"
    case .duel: return "Duel Commander"
    case .pauperCommander: return "Pauper Commander"
    case .predh: return "PreDH"
    case .premodern: return "Premodern"
    case .oldschool: return "Old School"
    case .future: return "Future"
    case .tinyLeaders: return "Tiny Leaders"
    case .freeform: return "Freeform"
    case .richman: return "Richman Draft"
    }
  }

  var scryfallKey: String? {
    switch self {
    case .standardBrawl:
      return "standardbrawl"
    case .pauperCommander:
      return "paupercommander"
    case .tinyLeaders, .freeform, .richman:
      return nil
    default:
      return rawValue
    }
  }

  // Sideboard limits are asserted only for formats with implemented
  // constructed-deck rules in this client.
  var supportsCompatibilityFilter: Bool {
    scryfallKey != nil || self == .tinyLeaders || self == .freeform
  }

  var sideboardLimit: Int? {
    switch self {
    case .tinyLeaders:
      return 10
    case .standard, .pioneer, .modern, .legacy, .vintage, .pauper,
         .historic, .timeless, .explorer, .alchemy, .penny,
         .premodern, .oldschool:
      return 15
    default:
      return nil
    }
  }

  // These are the construction rules currently implemented.
  // Other formats remain unverified until their actual rules are added.

  var constructionRule: DeckConstructionRule? {
    switch self {
    case .standard,
         .pioneer,
         .modern,
         .legacy,
         .vintage,
         .pauper,
         .historic,
         .timeless,
         .explorer,
         .alchemy,
         .penny,
         .premodern,
         .oldschool:

      return DeckConstructionRule(
        minimumCards: 60,
        maximumCopies: 4
      )

    default:
      return nil
    }
  }
}

struct DeckConstructionRule {
  let minimumCards: Int
  let maximumCopies: Int
}

enum CardLegalityStatus: Equatable {
  case legal
  case restricted
  case illegal
  case unknown
}

struct CardLegalityResult: Identifiable {
  var id: String { name }

  let name: String
  let quantity: Int
  let status: CardLegalityStatus
  let exceedsCopyLimit: Bool
}

struct DeckLegalityReport {
  let cardResults: [CardLegalityResult]
  let constructionIssues: [String]
  let totalCards: Int
  let mainDeckCards: Int
  let commanderCards: Int
  let sideboardCards: Int
  let formatSupportsCardLegality: Bool
  let constructionRulesImplemented: Bool

  var illegalCards: [CardLegalityResult] {
    cardResults.filter { $0.status == .illegal }
  }

  var unknownCards: [CardLegalityResult] {
    cardResults.filter { $0.status == .unknown }
  }

  var restrictedCards: [CardLegalityResult] {
    cardResults.filter { $0.status == .restricted }
  }

  var copyLimitViolations: [CardLegalityResult] {
    cardResults.filter { $0.exceedsCopyLimit }
  }

  var isFullyVerified: Bool {
    formatSupportsCardLegality
      && constructionRulesImplemented
      && unknownCards.isEmpty
      && illegalCards.isEmpty
      && constructionIssues.isEmpty
  }
}

// MARK: - Scryfall API Models

private struct ScryfallCollectionRequest: Encodable {
  struct Identifier: Encodable {
    let name: String
  }

  let identifiers: [Identifier]
}

struct ScryfallCardData: Sendable {
  let legalities: [String: String]
  let colorIdentity: [String]?
}

private struct ScryfallCollectionResponse: Decodable {
  struct Card: Decodable {
    let name: String
    let legalities: [String: String]
    let colorIdentity: [String]?

    enum CodingKeys: String, CodingKey {
      case name
      case legalities
      case colorIdentity = "color_identity"
    }
  }

  struct NotFoundCard: Decodable {
    let name: String?
  }

  let data: [Card]
  let not_found: [NotFoundCard]?
}

// MARK: - Scryfall Legality Service

actor ScryfallLegalityService {
  static let shared = ScryfallLegalityService()

  private var cache: [String: ScryfallCardData] = [:]

  private func normalizedName(_ name: String) -> String {
    name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
  }

  func legalities(
    for cardNames: [String]
  ) async throws -> [String: [String: String]] {
    let data = try await cardData(for: cardNames)
    return data.mapValues { $0.legalities }
  }

  func cardData(
    for cardNames: [String]
  ) async throws -> [String: ScryfallCardData] {

    let uniqueNames = Array(
      Set(cardNames.map { normalizedName($0) })
    )

    var results: [String: ScryfallCardData] = [:]

    let missingNames = uniqueNames.filter { name in
      if let cached = cache[name] {
        results[name] = cached
        return false
      }

      return true
    }

    for startIndex in stride(
      from: 0,
      to: missingNames.count,
      by: 75
    ) {
      let endIndex = min(startIndex + 75, missingNames.count)
      let batch = Array(missingNames[startIndex..<endIndex])

      let body = ScryfallCollectionRequest(
        identifiers: batch.map {
          .init(name: $0)
        }
      )

      guard let url = URL(
        string: "https://api.scryfall.com/cards/collection"
      ) else {
        throw NSError(
          domain: "ScryfallLegality",
          code: 1,
          userInfo: [
            NSLocalizedDescriptionKey: "Invalid Scryfall URL."
          ]
        )
      }

      var request = URLRequest(url: url)
      request.httpMethod = "POST"
      request.setValue(
        "application/json",
        forHTTPHeaderField: "Content-Type"
      )
      request.setValue(
        "MTGDeckBuilder/1.0",
        forHTTPHeaderField: "User-Agent"
      )
      request.httpBody = try JSONEncoder().encode(body)

      let (data, response) = try await URLSession.shared.data(
        for: request
      )

      guard let httpResponse = response as? HTTPURLResponse,
            (200..<300).contains(httpResponse.statusCode)
      else {
        throw NSError(
          domain: "ScryfallLegality",
          code: 2,
          userInfo: [
            NSLocalizedDescriptionKey:
              "Scryfall could not return card legality and colour-identity data."
          ]
        )
      }

      let decoded = try JSONDecoder().decode(
        ScryfallCollectionResponse.self,
        from: data
      )

      for card in decoded.data {
        let key = normalizedName(card.name)
        let cardData = ScryfallCardData(
          legalities: card.legalities,
          colorIdentity: card.colorIdentity
        )
        cache[key] = cardData
        results[key] = cardData
      }

      // Cache cards that Scryfall did not find as unknown.
      let returnedNames = Set(
        decoded.data.map { normalizedName($0.name) }
      )

      for name in batch where !returnedNames.contains(name) {
        let unknown = ScryfallCardData(
          legalities: [:],
          colorIdentity: nil
        )
        cache[name] = unknown
        results[name] = unknown
      }
    }

    return results
  }
}

// MARK: - Deck Legality Checker

enum DeckLegalityChecker {

  static func check(
    cards: [SelectedCard],
    format: MTGFormatOption
  ) async throws -> DeckLegalityReport {
    let names = Array(Set(cards.map { $0.card.name }))
    let cardData = try await ScryfallLegalityService.shared.cardData(
      for: names
    )

    return makeReport(
      cards: cards,
      format: format,
      cardData: cardData
    )
  }

  // Fetch Scryfall card data once, then build a report for every format.
  static func checkAllFormats(
    cards: [SelectedCard]
  ) async throws -> [MTGFormatOption: DeckLegalityReport] {
    let names = Array(Set(cards.map { $0.card.name }))
    let cardData = try await ScryfallLegalityService.shared.cardData(
      for: names
    )

    return Dictionary(
      uniqueKeysWithValues: MTGFormatOption.allCases.map { format in
        (
          format,
          makeReport(
            cards: cards,
            format: format,
            cardData: cardData
          )
        )
      }
    )
  }

  private static func makeReport(
    cards: [SelectedCard],
    format: MTGFormatOption,
    cardData: [String: ScryfallCardData]
  ) -> DeckLegalityReport {

    // Group printings by card name so different printings
    // contribute to the same copy count.

    let groupedCards = Dictionary(
      grouping: cards,
      by: { $0.card.name.lowercased() }
    )

    let quantities = groupedCards.mapValues { entries in
      entries.reduce(0) { $0 + $1.quantity }
    }

    let mainDeckTotal = cards.filter {
      CommanderZoneRules.belongsInMainDeck(isSideboard: $0.isSideboard, isCommander: $0.isCommander)
    }.reduce(0) { $0 + $1.quantity }

    let commanderTotal = cards.filter { $0.isCommander && !$0.isSideboard }
      .reduce(0) { $0 + $1.quantity }
    let mainDeckAndCommanderTotal = mainDeckTotal + commanderTotal

    let sideboardTotal = cards.filter(\.isSideboard).reduce(0) { $0 + $1.quantity }
    let totalCards = mainDeckAndCommanderTotal + sideboardTotal
    var issues: [String] = []

    var commanderValidation: CommanderDeckValidationResult?
    if format == .commander {
      let commanderCards = cards.map { selectedCard in
        let normalizedName = selectedCard.card.name
          .trimmingCharacters(in: .whitespacesAndNewlines)
          .lowercased()
        let identity = cardData[normalizedName]?.colorIdentity.map {
          Set($0)
        }

        return CommanderDeckCard(
          name: selectedCard.card.name,
          quantity: selectedCard.quantity,
          typeLine: selectedCard.card.typeLine,
          rulesText: selectedCard.card.rulesText,
          colorIdentity: identity,
          hasPowerToughness: selectedCard.card.statsLine?.contains("/") == true,
          isCommander: selectedCard.isCommander,
          isSideboard: selectedCard.isSideboard
        )
      }

      let validation = CommanderDeckValidator.validate(commanderCards)
      issues.append(contentsOf: validation.issues)
      commanderValidation = validation
    }

    var tinyLeadersValidation: TinyLeadersDeckValidationResult?
    if format == .tinyLeaders {
      let tinyLeaderCards = cards.map { selectedCard in
        let normalizedName = selectedCard.card.name
          .trimmingCharacters(in: .whitespacesAndNewlines)
          .lowercased()
        let identity = cardData[normalizedName]?.colorIdentity.map {
          Set($0)
        }

        return TinyLeadersDeckCard(
          name: selectedCard.card.name,
          quantity: selectedCard.quantity,
          typeLine: selectedCard.card.typeLine,
          rulesText: selectedCard.card.rulesText,
          manaValue: selectedCard.card.manaValue,
          colorIdentity: identity,
          isLeader: selectedCard.isCommander,
          isSideboard: selectedCard.isSideboard,
          requiresFaceManaValueCheck: selectedCard.card.requiresFaceManaValueCheck
        )
      }

      let validation = TinyLeadersDeckValidator.validate(tinyLeaderCards)
      issues.append(contentsOf: validation.issues)
      tinyLeadersValidation = validation
    }

    let openDeckMainCount = cards
      .filter { !$0.isSideboard && !$0.isCommander }
      .reduce(0) { $0 + $1.quantity }

    if format == .freeform {
      issues.append(contentsOf: OpenDeckFormatValidator.validate(
        mainDeckCount: openDeckMainCount,
        minimumCards: 40,
        formatName: "Freeform"
      ))
    } else if format == .richman {
      issues.append(contentsOf: OpenDeckFormatValidator.validate(
        mainDeckCount: openDeckMainCount,
        minimumCards: 40,
        formatName: "Richman Draft"
      ))
    }

    if format != .tinyLeaders,
       let sideboardLimit = format.sideboardLimit,
       sideboardTotal > sideboardLimit {
      issues.append(
        "Sideboard has \(sideboardTotal) cards, maximum \(sideboardLimit)."
      )
    }

    let constructionRulesImplemented: Bool
    if format == .commander {
      constructionRulesImplemented =
        commanderValidation?.constructionRulesVerified ?? false
    } else if format == .tinyLeaders {
      constructionRulesImplemented =
        tinyLeadersValidation?.constructionRulesVerified ?? false
    } else if format == .freeform || format == .richman {
      constructionRulesImplemented = true
    } else {
      let sideboardRulesImplemented =
        sideboardTotal == 0 || format.sideboardLimit != nil
      constructionRulesImplemented =
        format.constructionRule != nil && sideboardRulesImplemented
    }

    if format == .freeform {
      let unrestrictedResults = groupedCards.values.compactMap { entries -> CardLegalityResult? in
        guard let first = entries.first else { return nil }
        return CardLegalityResult(
          name: first.card.name,
          quantity: entries.reduce(0) { $0 + $1.quantity },
          status: .legal,
          exceedsCopyLimit: false
        )
      }
      return DeckLegalityReport(
        cardResults: unrestrictedResults,
        constructionIssues: issues,
        totalCards: totalCards,
        mainDeckCards: mainDeckTotal,
        commanderCards: commanderTotal,
        sideboardCards: sideboardTotal,
        formatSupportsCardLegality: true,
        constructionRulesImplemented: constructionRulesImplemented
      )
    }

    if format == .richman {
      let unverifiedResults = groupedCards.values.compactMap { entries -> CardLegalityResult? in
        guard let first = entries.first else { return nil }
        return CardLegalityResult(
          name: first.card.name,
          quantity: entries.reduce(0) { $0 + $1.quantity },
          status: .unknown,
          exceedsCopyLimit: false
        )
      }
      return DeckLegalityReport(
        cardResults: unverifiedResults,
        constructionIssues: issues,
        totalCards: totalCards,
        mainDeckCards: mainDeckTotal,
        commanderCards: commanderTotal,
        sideboardCards: sideboardTotal,
        formatSupportsCardLegality: false,
        constructionRulesImplemented: constructionRulesImplemented
      )
    }

    if format == .tinyLeaders, let validation = tinyLeadersValidation {
      let tinyLeaderResults = groupedCards.compactMap { normalizedName, entries -> CardLegalityResult? in
        guard let first = entries.first else { return nil }
        let status: CardLegalityStatus
        if validation.illegalCardNames.contains(normalizedName) {
          status = .illegal
        } else if validation.unverifiedCardNames.contains(normalizedName) {
          status = .unknown
        } else {
          status = .legal
        }
        return CardLegalityResult(
          name: first.card.name,
          quantity: entries.reduce(0) { $0 + $1.quantity },
          status: status,
          exceedsCopyLimit: validation.copyLimitViolationNames.contains(normalizedName)
        )
      }
      return DeckLegalityReport(
        cardResults: tinyLeaderResults.sorted {
          $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        },
        constructionIssues: issues,
        totalCards: totalCards,
        mainDeckCards: mainDeckTotal,
        commanderCards: commanderTotal,
        sideboardCards: sideboardTotal,
        formatSupportsCardLegality: true,
        constructionRulesImplemented: constructionRulesImplemented
      )
    }

    // Formats without a Scryfall legality key cannot be checked.

    guard let formatKey = format.scryfallKey else {
      let unknownResults: [CardLegalityResult] =
        groupedCards.values.compactMap { entries in
          guard let first = entries.first else {
            return nil
          }

          return CardLegalityResult(
            name: first.card.name,
            quantity: entries.reduce(0) { $0 + $1.quantity },
            status: .unknown,
            exceedsCopyLimit: false
          )
        }

      return DeckLegalityReport(
        cardResults: unknownResults,
        constructionIssues: issues,
        totalCards: totalCards,
        mainDeckCards: mainDeckTotal,
        commanderCards: commanderTotal,
        sideboardCards: sideboardTotal,
        formatSupportsCardLegality: false,
        constructionRulesImplemented: constructionRulesImplemented
      )
    }

    var cardResults: [CardLegalityResult] = []

    for (normalizedName, entries) in groupedCards {
      guard let first = entries.first else {
        continue
      }

      let quantity = quantities[normalizedName] ?? 0
      let legality = cardData[normalizedName]?.legalities[formatKey]

      let status: CardLegalityStatus

      switch legality ?? "unknown" {
      case "legal":
        status = .legal
      case "restricted":
        status = .restricted
      case "not_legal", "banned":
        status = .illegal
      default:
        status = .unknown
      }

      // Basic lands are exempt from normal copy limits.

      let isBasicLand = first.card.typeLine
        .localizedCaseInsensitiveContains("Basic Land")

      var exceedsCopyLimit = false

      if let rule = format.constructionRule,
         (status == .legal || status == .restricted),
         !isBasicLand {
        let copyLimit = status == .restricted
          ? 1
          : rule.maximumCopies

        exceedsCopyLimit = quantity > copyLimit

        if exceedsCopyLimit {
          issues.append(
            "\(first.card.name): \(quantity) copies, maximum \(copyLimit)."
          )
        }
      }

      cardResults.append(
        CardLegalityResult(
          name: first.card.name,
          quantity: quantity,
          status: status,
          exceedsCopyLimit: exceedsCopyLimit
        )
      )
    }

    // Check minimum deck size for formats with a minimum-size rule.

    if let rule = format.constructionRule,
       mainDeckAndCommanderTotal < rule.minimumCards {
      issues.append(
        "Main deck and Commander zone need at least \(rule.minimumCards) cards combined. Currently: \(mainDeckAndCommanderTotal)."
      )
    }

    return DeckLegalityReport(
      cardResults: cardResults.sorted {
        $0.name.localizedCaseInsensitiveCompare($1.name)
          == .orderedAscending
      },
      constructionIssues: issues,
      totalCards: totalCards,
      mainDeckCards: mainDeckTotal,
      commanderCards: commanderTotal,
      sideboardCards: sideboardTotal,
      formatSupportsCardLegality: true,
      constructionRulesImplemented: constructionRulesImplemented
    )
  }
}

// Eager wrapping layout. All type piles remain instantiated while scrolling,
// rather than being recycled by LazyVGrid/LazyVStack.
private struct BalancedStackColumnsLayout: Layout {
  var columnWidth: CGFloat
  var horizontalSpacing: CGFloat = 14
  var verticalSpacing: CGFloat = 18

  private struct Placement {
    let column: Int
    let y: CGFloat
    let size: CGSize
  }

  private func plan(
    for subviews: Subviews,
    availableWidth: CGFloat
  ) -> (placements: [Placement], height: CGFloat, columnCount: Int) {
    guard !subviews.isEmpty else {
      return ([], 0, 1)
    }

    let safeWidth = max(columnWidth, availableWidth.isFinite ? availableWidth : columnWidth)
    let fittingColumns = Int(
      floor((safeWidth + horizontalSpacing) / (columnWidth + horizontalSpacing))
    )
    let columnCount = max(1, min(subviews.count, fittingColumns))

    let measured = subviews.indices.map { index in
      (index: index, size: subviews[index].sizeThatFits(.unspecified))
    }
    // Longest piles anchor separate columns first. Short stacks naturally
    // accumulate beneath the longest available column.
    let ordered = measured.sorted {
      if abs($0.size.height - $1.size.height) > 0.5 {
        return $0.size.height > $1.size.height
      }
      return $0.index < $1.index
    }

    var columnHeights = Array(repeating: CGFloat.zero, count: columnCount)
    var columnHasItems = Array(repeating: false, count: columnCount)
    var placements = Array(
      repeating: Placement(column: 0, y: 0, size: .zero),
      count: subviews.count
    )

    for item in ordered {
      let column = columnHeights.indices.min {
        columnHeights[$0] < columnHeights[$1]
      } ?? 0

      let y = columnHasItems[column]
        ? columnHeights[column] + verticalSpacing
        : 0

      placements[item.index] = Placement(
        column: column,
        y: y,
        size: item.size
      )
      columnHeights[column] = y + item.size.height
      columnHasItems[column] = true
    }

    return (placements, columnHeights.max() ?? 0, columnCount)
  }

  func sizeThatFits(
    proposal: ProposedViewSize,
    subviews: Subviews,
    cache: inout ()
  ) -> CGSize {
    let naturalWidth = max(
      columnWidth,
      CGFloat(subviews.count) * (columnWidth + horizontalSpacing) - horizontalSpacing
    )
    let availableWidth = proposal.width?.isFinite == true
      ? proposal.width!
      : naturalWidth
    let result = plan(for: subviews, availableWidth: availableWidth)

    return CGSize(
      width: proposal.width?.isFinite == true
        ? proposal.width!
        : CGFloat(result.columnCount) * (columnWidth + horizontalSpacing) - horizontalSpacing,
      height: result.height
    )
  }

  func placeSubviews(
    in bounds: CGRect,
    proposal: ProposedViewSize,
    subviews: Subviews,
    cache: inout ()
  ) {
    let result = plan(for: subviews, availableWidth: bounds.width)

    for (index, placement) in result.placements.enumerated() {
      let x = bounds.minX + CGFloat(placement.column) * (columnWidth + horizontalSpacing)
      subviews[index].place(
        at: CGPoint(x: x, y: bounds.minY + placement.y),
        anchor: .topLeading,
        proposal: ProposedViewSize(
          width: placement.size.width,
          height: placement.size.height
        )
      )
    }
  }
}

// MARK: - Managed Card Artwork

private enum AppCardImageStorage {
  private static let decodedImages = AppleDecodedImageCache(
    totalCostLimit: 192 * 1_024 * 1_024
  )
  private static let visibleImages: NSCache<NSString, NSImage> = {
    let cache = NSCache<NSString, NSImage>()
    cache.totalCostLimit = 192 * 1_024 * 1_024
    return cache
  }()

  static let shared: CardImageStorage? = {
    guard let applicationSupport = FileManager.default.urls(
      for: .applicationSupportDirectory,
      in: .userDomainMask
    ).first else {
      return nil
    }

    let rootURL = applicationSupport
      .appendingPathComponent("XMage", isDirectory: true)
      .appendingPathComponent("CardImages", isDirectory: true)
    guard let processor = try? ImageIODownsampler(rootURL: rootURL) else {
      return nil
    }
    return try? CardImageStorage(rootURL: rootURL, processor: processor)
  }()

  private static func cacheKey(
    for printingID: PrintingID,
    url: URL,
    targetWidth: Int,
    targetHeight: Int
  ) -> NSString {
    "\(printingID.rawValue)|\(url.absoluteString)|\(targetWidth)x\(targetHeight)" as NSString
  }

  static func cachedImage(
    for printingID: PrintingID,
    url: URL,
    targetWidth: Int,
    targetHeight: Int
  ) -> NSImage? {
    visibleImages.object(forKey: cacheKey(
      for: printingID,
      url: url,
      targetWidth: targetWidth,
      targetHeight: targetHeight
    ))
  }

  static func image(
    for printingID: PrintingID,
    url: URL,
    targetWidth: Int,
    targetHeight: Int,
    priority: ImagePriority
  ) async -> NSImage? {
    let key = cacheKey(
      for: printingID,
      url: url,
      targetWidth: targetWidth,
      targetHeight: targetHeight
    )
    if let cached = visibleImages.object(forKey: key) {
      return cached
    }
    guard let shared else { return nil }

    do {
      let stored = try await shared.image(
        for: printingID,
        imageURL: url,
        targetWidth: targetWidth,
        targetHeight: targetHeight,
        priority: priority
      )
      let cgImage = try decodedImages.image(for: stored)
      let image = NSImage(
        cgImage: cgImage,
        size: NSSize(width: cgImage.width, height: cgImage.height)
      )
      visibleImages.setObject(image, forKey: key, cost: cgImage.bytesPerRow * cgImage.height)
      return image
    } catch {
      return nil
    }
  }

  static func preload(for cards: [SelectedCard]) async {
    var seen = Set<String>()
    let requests: [(PrintingID, URL)] = cards.compactMap { selectedCard in
      let selectedPrinting = selectedCard.card.printings.first {
        $0.setCode.caseInsensitiveCompare(selectedCard.selectedSet) == .orderedSame
          && $0.cardNumber.caseInsensitiveCompare(selectedCard.selectedCardNumber) == .orderedSame
      }
      let printing = CardPrinting(
        setCode: selectedCard.selectedSet,
        cardNumber: selectedCard.selectedCardNumber,
        rarity: selectedPrinting?.rarity ?? "unknown",
        isNightCard: selectedPrinting?.isNightCard ?? false
      )
      guard let url = CardPrintingVisibility.preferredImageURL(
        cardName: selectedCard.card.name,
        setCode: selectedCard.selectedSet,
        cardNumber: selectedCard.selectedCardNumber,
        verifiedURL: selectedCard.verifiedArtworkURL,
        fallbackURL: printing.scryfallImageURL
      ) ?? printing.scryfallImageURL else {
        return nil
      }
      let printingID = CardImageIdentity.printingID(
        cardName: selectedCard.card.name,
        setCode: selectedCard.selectedSet,
        collectorNumber: selectedCard.selectedCardNumber
      )
      let identity = "\(printingID.rawValue)|\(url.absoluteString)"
      guard seen.insert(identity).inserted else {
        return nil
      }
      return (printingID, url)
    }

    // Keep preloading bounded so large decks do not create hundreds of
    // simultaneous tasks or compete with images currently on screen.
    for start in stride(from: 0, to: requests.count, by: 4) {
      guard !Task.isCancelled else { return }
      let end = min(start + 4, requests.count)
      let batch = Array(requests[start..<end])
      await withTaskGroup(of: Void.self) { group in
        for (printingID, url) in batch {
          group.addTask {
            _ = await image(
              for: printingID,
              url: url,
              targetWidth: 300,
              targetHeight: 420,
              priority: .prefetch
            )
          }
        }
      }
    }
  }
}

private struct ManaCostPart: Identifiable {
  let id: Int
  let value: String
  let isSymbol: Bool
}

private struct ManaSymbolBadge: View {
  let symbol: String

  private var baseSymbol: String {
    String(symbol.uppercased().split(separator: "/").first ?? Substring(symbol.uppercased()))
  }

  private var backgroundColor: Color {
    switch baseSymbol {
    case "W": return Color(red: 0.94, green: 0.91, blue: 0.76)
    case "U": return Color(red: 0.30, green: 0.55, blue: 0.82)
    case "B": return Color(red: 0.25, green: 0.23, blue: 0.28)
    case "R": return Color(red: 0.80, green: 0.30, blue: 0.25)
    case "G": return Color(red: 0.25, green: 0.55, blue: 0.36)
    case "C": return Color(red: 0.67, green: 0.69, blue: 0.70)
    default: return Color(red: 0.82, green: 0.82, blue: 0.80)
    }
  }

  private var foregroundColor: Color {
    baseSymbol == "B" || baseSymbol == "U" || baseSymbol == "R" || baseSymbol == "G"
      ? .white
      : .black
  }

  var body: some View {
    Text(symbol.uppercased())
      .font(.system(size: 8, weight: .bold, design: .rounded))
      .minimumScaleFactor(0.55)
      .lineLimit(1)
      .foregroundStyle(foregroundColor)
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .background(backgroundColor, in: Circle())
      .overlay(Circle().stroke(Color.black.opacity(0.24), lineWidth: 0.6))
  }
}

struct ManaCostView: View {

  let manaCost: String
  var symbolSize: CGFloat = 19

  private var parts: [ManaCostPart] {

    let pattern = #"\{([^}]+)\}"#

    guard let regex = try? NSRegularExpression(pattern: pattern) else {
      return [
        ManaCostPart(
          id: 0,
          value: manaCost,
          isSymbol: false
        )
      ]
    }

    let nsRange = NSRange(manaCost.startIndex..., in: manaCost)

    let matches = regex.matches(
      in: manaCost,
      range: nsRange
    )

    var result: [ManaCostPart] = []
    var cursor = manaCost.startIndex

    for match in matches {

      guard let fullRange = Range(match.range, in: manaCost),
            let tokenRange = Range(match.range(at: 1), in: manaCost)
      else {
        continue
      }

      if cursor < fullRange.lowerBound {
        result.append(
          ManaCostPart(
            id: result.count,
            value: String(manaCost[cursor..<fullRange.lowerBound]),
            isSymbol: false
          )
        )
      }

      result.append(
        ManaCostPart(
          id: result.count,
          value: String(manaCost[tokenRange]),
          isSymbol: true
        )
      )

      cursor = fullRange.upperBound
    }

    if cursor < manaCost.endIndex {
      result.append(
        ManaCostPart(
          id: result.count,
          value: String(manaCost[cursor...]),
          isSymbol: false
        )
      )
    }

    return result.isEmpty
      ? [ManaCostPart(id: 0, value: manaCost, isSymbol: false)]
      : result
  }

  var body: some View {

    HStack(spacing: 2) {

      ForEach(parts) { part in

        if part.isSymbol {
          ManaSymbolBadge(symbol: part.value)
            .frame(width: symbolSize, height: symbolSize)
        } else {
          Text(part.value)
        }
      }
    }
    .fixedSize()
  }
}

private struct RemoteCardArtwork: View {
  let url: URL
  let printingID: PrintingID
  var width: CGFloat? = nil
  var height: CGFloat? = nil
  var priority: ImagePriority = .browserVisible

  @State private var image: NSImage?
  @State private var didLoad = false

  private var targetWidth: Int {
    max(1, Int(((width ?? 150) * 2).rounded()))
  }

  private var targetHeight: Int {
    max(1, Int(((height ?? 210) * 2).rounded()))
  }

  var body: some View {
    Group {
      if let image = image ?? AppCardImageStorage.cachedImage(
        for: printingID,
        url: url,
        targetWidth: targetWidth,
        targetHeight: targetHeight
      ) {
        Image(nsImage: image)
          .resizable()
          .interpolation(.high)
          .aspectRatio(contentMode: .fit)
      } else if didLoad {
        unavailableView
      } else {
        ZStack {
          RoundedRectangle(cornerRadius: 7)
            .fill(Color.gray.opacity(0.12))
          ProgressView()
        }
        .aspectRatio(5.0 / 7.0, contentMode: .fit)
      }
    }
    // Reserve a stable card footprint in loading, success, and failure states.
    .aspectRatio(5.0 / 7.0, contentMode: .fit)
    .frame(width: width, height: height)
    .task(id: "\(printingID.rawValue)|\(url.absoluteString)|\(targetWidth)x\(targetHeight)") {
      image = nil
      didLoad = false
      let loadedImage = await AppCardImageStorage.image(
        for: printingID,
        url: url,
        targetWidth: targetWidth,
        targetHeight: targetHeight,
        priority: priority
      )
      guard !Task.isCancelled else { return }
      image = loadedImage
      didLoad = true
    }
  }

  private var unavailableView: some View {
    ZStack {
      RoundedRectangle(cornerRadius: 7)
        .fill(Color.gray.opacity(0.12))
      Text("Artwork unavailable")
        .font(.caption2)
        .foregroundStyle(.secondary)
    }
    .aspectRatio(5.0 / 7.0, contentMode: .fit)
  }
}

struct CardArtworkHoverModifier: ViewModifier {

  let card: Card
  let printing: CardPrinting?

  @State private var isHovering = false

  private var artworkURL: URL? {
    guard let printing else {
      return nil
    }

    return CardPrintingVisibility.imageURL(
      cardName: card.name,
      setCode: printing.setCode,
      cardNumber: printing.cardNumber
    ) ?? printing.scryfallImageURL
  }

  func body(content: Content) -> some View {

    content
      .onHover { hovering in
        isHovering = hovering
      }
      .popover(
        isPresented: $isHovering,
        arrowEdge: .trailing
      ) {
        CardArtworkPreview(
          card: card,
          setCode: printing?.setCode,
          cardNumber: printing?.cardNumber,
          imageURL: artworkURL,
          remoteImageURL: nil
        )
      }
  }
}

struct CardArtworkPreview: View {

  let card: Card
  let setCode: String?
  let cardNumber: String?
  let imageURL: URL?
  let remoteImageURL: URL?

  private var printingID: PrintingID? {
    guard let setCode, let cardNumber else { return nil }
    return CardImageIdentity.printingID(
      cardName: card.name,
      setCode: setCode,
      collectorNumber: cardNumber
    )
  }

  private var preferredArtworkURL: URL? {
    guard let setCode, let cardNumber else {
      return remoteImageURL ?? imageURL
    }

    return CardPrintingVisibility.preferredImageURL(
      cardName: card.name,
      setCode: setCode,
      cardNumber: cardNumber,
      verifiedURL: remoteImageURL,
      fallbackURL: imageURL
    )
  }

  var body: some View {
    ScrollView {
      VStack(spacing: 10) {
        if let printingID, let preferredArtworkURL {
          RemoteCardArtwork(
            url: preferredArtworkURL,
            printingID: printingID,
            width: 260,
            height: 365
          )
          .clipShape(RoundedRectangle(cornerRadius: 10))
        } else {
          artworkUnavailablePreview
        }

        cardDetailsPreview

        if let setCode, let cardNumber {
          Text("\(setCode) • #\(cardNumber)")
            .font(.caption)
            .foregroundStyle(.secondary)
        }
      }
      .padding(12)
    }
    .frame(width: 286, height: 590)
  }

  private var artworkUnavailablePreview: some View {
    ZStack {
      RoundedRectangle(cornerRadius: 10)
        .fill(Color.gray.opacity(0.12))
      VStack(spacing: 8) {
        Image(systemName: "rectangle.portrait")
          .font(.largeTitle)
          .foregroundStyle(.tertiary)
        Text("Artwork unavailable")
          .font(.caption)
          .foregroundStyle(.secondary)
      }
    }
    .frame(width: 260, height: 365)
  }

  private var cardDetailsPreview: some View {
    VStack(alignment: .leading, spacing: 9) {
      HStack(alignment: .top, spacing: 8) {
        Text(card.name)
          .font(.headline)
          .fixedSize(horizontal: false, vertical: true)

        Spacer(minLength: 4)

        if !card.manaCost.isEmpty {
          ManaCostView(
            manaCost: card.manaCost,
            symbolSize: 20
          )
        }
      }

      Divider()

      if !card.typeLine.isEmpty {
        Text(card.typeLine)
          .font(.subheadline.weight(.semibold))
          .fixedSize(horizontal: false, vertical: true)
      }

      Text(
        card.rulesText.isEmpty
          ? "No rules text available."
          : card.rulesText
      )
      .font(.system(size: 12))
      .frame(maxWidth: .infinity, alignment: .leading)
      .fixedSize(horizontal: false, vertical: true)
      .textSelection(.enabled)

      if let statsLine = card.statsLine {
        Divider()
        Text(statsLine)
          .font(.headline)
          .frame(maxWidth: .infinity, alignment: .trailing)
      }
    }
    .padding(12)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(
      RoundedRectangle(cornerRadius: 12)
        .fill(Color(nsColor: .windowBackgroundColor))
    )
    .overlay {
      RoundedRectangle(cornerRadius: 12)
        .stroke(
          Color.secondary.opacity(0.35),
          lineWidth: 1
        )
    }
  }
}

// MARK: - DCK File Document

struct DeckDocument: FileDocument {

  static var readableContentTypes: [UTType] {
    [
      UTType(filenameExtension: "dck") ?? .plainText,
      .plainText
    ]
  }

  static var writableContentTypes: [UTType] {
    [
      UTType(filenameExtension: "dck") ?? .plainText
    ]
  }

  var text: String

  init(text: String = "") {
    self.text = text
  }

  init(configuration: ReadConfiguration) throws {

    guard let data = configuration.file.regularFileContents else {
      throw CocoaError(.fileReadCorruptFile)
    }

    text = String(decoding: data, as: UTF8.self)
  }

  func fileWrapper(
    configuration: WriteConfiguration
  ) throws -> FileWrapper {
    FileWrapper(
      regularFileWithContents: Data(text.utf8)
    )
  }
}
// MARK: - Shared App Data

private struct ScryfallSearchPage: Decodable, Sendable {
    let data: [ScryfallSearchCard]
    let totalCards: Int
    let hasMore: Bool
    let nextPage: URL?

    enum CodingKeys: String, CodingKey {
        case data
        case totalCards = "total_cards"
        case hasMore = "has_more"
        case nextPage = "next_page"
    }
}

private struct ScryfallSearchCard: Decodable, Sendable {
    let id: String
    let name: String
    let manaCost: String?
    let manaValue: Double?
    let typeLine: String?
    let oracleText: String?
    let cardFaces: [ScryfallSearchCardFace]?
    let imageURIs: ScryfallSearchImageURIs?
    let colors: [String]?
    let set: String
    let collectorNumber: String
    let rarity: String
    let layout: String?
    let power: String?
    let toughness: String?
    let loyalty: String?
    let defense: String?
    let booster: Bool?
    let oversized: Bool?
    let finishes: [String]?
    let prices: ScryfallSearchCardPrices?
    let frameEffects: [String]?
    let promoTypes: [String]?

    var isBoosterFun: Bool {
        let explicit = (promoTypes ?? []).contains { $0.caseInsensitiveCompare("boosterfun") == .orderedSame }
        let effects: Set<String> = ["showcase", "extendedart", "borderless", "textured", "inverted", "etched"]
        return explicit || (frameEffects ?? []).contains { effects.contains($0.lowercased()) }
    }

    enum CodingKeys: String, CodingKey {
        case id
        case name
        case manaCost = "mana_cost"
        case manaValue = "cmc"
        case typeLine = "type_line"
        case oracleText = "oracle_text"
        case cardFaces = "card_faces"
        case imageURIs = "image_uris"
        case colors
        case set
        case collectorNumber = "collector_number"
        case rarity
        case layout
        case power
        case toughness
        case loyalty
        case defense
        case booster
        case oversized
        case finishes
        case prices
        case frameEffects = "frame_effects"
        case promoTypes = "promo_types"
    }

    func makeCard() -> Card {
        let resolvedTypeLine = typeLine ?? ""
        let typeHeader = resolvedTypeLine.components(separatedBy: "—").first ?? resolvedTypeLine
        let typeNames = [
            "Artifact", "Battle", "Creature", "Enchantment", "Instant",
            "Land", "Planeswalker", "Sorcery", "Kindred", "Tribal"
        ]
        let resolvedTypes = typeNames.filter {
            typeHeader.localizedCaseInsensitiveContains($0)
        }

        let rulesFromFaces = cardFaces?
            .compactMap(\.oracleText)
            .filter { !$0.isEmpty }
            .joined(separator: "\n//\n") ?? ""
        let resolvedRules = oracleText ?? rulesFromFaces
        let resolvedManaCost = manaCost ?? cardFaces?.first?.manaCost ?? ""
        let normalizedLayout = (layout ?? "").lowercased()
        let requiresFaceValueCheck = [
            "split", "adventure", "transform", "modal_dfc", "meld", "flip"
        ].contains(normalizedLayout)

        let integerManaValue: Int?
        if let manaValue,
           manaValue.isFinite,
           manaValue.rounded(.towardZero) == manaValue,
           manaValue >= 0,
           manaValue <= Double(Int.max) {
            integerManaValue = Int(manaValue)
        } else {
            integerManaValue = nil
        }

        let normalizedTypeLine = resolvedTypeLine.lowercased()
        let statsLine: String?
        if normalizedTypeLine.contains("creature"),
           let power,
           let toughness {
            statsLine = "\(power)/\(toughness)"
        } else if let loyalty {
            statsLine = "Loyalty \(loyalty)"
        } else if let defense {
            statsLine = "Defense \(defense)"
        } else {
            statsLine = nil
        }

        let colorNames: [String: String] = [
            "W": "White", "U": "Blue", "B": "Black", "R": "Red", "G": "Green"
        ]
        let resolvedColors = (colors ?? []).compactMap { colorNames[$0] }
        let printing = CardPrinting(
            setCode: set.uppercased(),
            cardNumber: collectorNumber,
            rarity: rarity,
            isNightCard: false,
            imageURLOverride: imageURIs?.normal ?? cardFaces?.first?.imageURIs?.normal,
            scryfallID: id,
            finishes: finishes ?? ["nonfoil"],
            usdPrice: prices?.usd,
            usdFoilPrice: prices?.usdFoil,
            usdEtchedPrice: prices?.usdEtched,
            isBoosterFun: isBoosterFun
        )

        return Card(
            id: name,
            name: name,
            manaCost: resolvedManaCost,
            manaValue: integerManaValue,
            requiresFaceManaValueCheck: requiresFaceValueCheck,
            typeLine: resolvedTypeLine,
            rulesText: resolvedRules,
            statsLine: statsLine,
            types: resolvedTypes,
            colors: resolvedColors,
            printings: [printing]
        )
    }
}

private struct ScryfallSearchCardFace: Decodable, Sendable {
    let oracleText: String?
    let manaCost: String?
    let imageURIs: ScryfallSearchImageURIs?

    enum CodingKeys: String, CodingKey {
        case oracleText = "oracle_text"
        case manaCost = "mana_cost"
        case imageURIs = "image_uris"
    }
}

private struct ScryfallSearchImageURIs: Decodable, Sendable {
    let normal: URL?
}

private struct ScryfallSearchCardPrices: Decodable, Sendable {
    let usd: String?
    let usdFoil: String?
    let usdEtched: String?

    enum CodingKeys: String, CodingKey {
        case usd
        case usdFoil = "usd_foil"
        case usdEtched = "usd_etched"
    }
}

private extension MTGJSONCardRecord {
    var normalizedFinishes: Set<String> {
        Set((finishes ?? []).map { $0.lowercased() })
    }

    var boosterCandidate: MTGJSONBoosterCard {
        let printing = CardPrinting(
            setCode: setCode.uppercased(),
            cardNumber: number,
            rarity: rarity,
            isNightCard: false,
            scryfallID: identifiers?.scryfallId,
            finishes: Array(normalizedFinishes),
            isBoosterFun: (promoTypes ?? []).contains { $0.caseInsensitiveCompare("boosterfun") == .orderedSame }
                || (frameEffects ?? []).contains {
                    ["showcase", "extendedart", "borderless", "textured", "inverted", "etched"].contains($0.lowercased())
                }
        )
        let candidate = BoosterPackCandidate(
            id: uuid,
            rarity: rarity,
            typeLine: type ?? "",
            setCode: setCode,
            availableFinishes: normalizedFinishes,
            isBoosterFun: printing.isBoosterFun
        )
        return MTGJSONBoosterCard(
            uuid: uuid,
            name: name,
            candidate: candidate,
            colors: Set((colors ?? []).map { $0.uppercased() })
        )
    }

    func makeCard() -> Card {
        let resolvedTypeLine = type ?? ""
        let typeHeader = resolvedTypeLine.components(separatedBy: "—").first ?? resolvedTypeLine
        let resolvedTypes = types ?? [
            "Artifact", "Battle", "Creature", "Enchantment", "Instant",
            "Land", "Planeswalker", "Sorcery", "Kindred", "Tribal"
        ].filter { typeHeader.localizedCaseInsensitiveContains($0) }
        let integerManaValue: Int?
        let rawManaValue = manaValue ?? convertedManaCost
        if let rawManaValue,
           rawManaValue.isFinite,
           rawManaValue.rounded(.towardZero) == rawManaValue,
           rawManaValue >= 0,
           rawManaValue <= Double(Int.max) {
            integerManaValue = Int(rawManaValue)
        } else {
            integerManaValue = nil
        }

        let normalizedLayout = (layout ?? "").lowercased()
        let requiresFaceValueCheck = [
            "split", "adventure", "transform", "modal_dfc", "meld", "flip"
        ].contains(normalizedLayout)
        let statsLine: String?
        if resolvedTypeLine.localizedCaseInsensitiveContains("creature"),
           let power,
           let toughness {
            statsLine = "\(power)/\(toughness)"
        } else if let loyalty {
            statsLine = "Loyalty \(loyalty)"
        } else if let defense {
            statsLine = "Defense \(defense)"
        } else {
            statsLine = nil
        }

        let colorNames: [String: String] = [
            "W": "White", "U": "Blue", "B": "Black", "R": "Red", "G": "Green"
        ]
        let printing = CardPrinting(
            setCode: setCode.uppercased(),
            cardNumber: number,
            rarity: rarity,
            isNightCard: false,
            scryfallID: identifiers?.scryfallId,
            finishes: Array(normalizedFinishes),
            isBoosterFun: (promoTypes ?? []).contains { $0.caseInsensitiveCompare("boosterfun") == .orderedSame }
                || (frameEffects ?? []).contains {
                    ["showcase", "extendedart", "borderless", "textured", "inverted", "etched"].contains($0.lowercased())
                }
        )

        return Card(
            id: name,
            name: name,
            manaCost: manaCost ?? "",
            manaValue: integerManaValue,
            requiresFaceManaValueCheck: requiresFaceValueCheck,
            typeLine: resolvedTypeLine,
            rulesText: text ?? "",
            statsLine: statsLine,
            types: resolvedTypes,
            colors: (colors ?? []).compactMap { colorNames[$0] },
            printings: [printing]
        )
    }
}

private struct ScryfallAPIError: Decodable, Sendable {
    let details: String?
}

private enum ScryfallCardSearchAPI {
    static func firstPage(query: String) async throws -> ScryfallSearchPage {
        guard var components = URLComponents(string: "https://api.scryfall.com/cards/search") else {
            throw searchError("Could not construct the Scryfall search URL.")
        }
        components.queryItems = [
            URLQueryItem(name: "q", value: query),
            URLQueryItem(name: "unique", value: "cards")
        ]
        guard let url = components.url else {
            throw searchError("Could not construct the Scryfall search URL.")
        }
        return try await fetch(url)
    }

    static func nextPage(_ url: URL) async throws -> ScryfallSearchPage {
        try await fetch(url)
    }

    static func allPrintings(from searchURL: URL) async throws -> [ScryfallSearchCard] {
        var page = try await fetch(searchURL)
        var cards = page.data
        while page.hasMore, let nextPageURL = page.nextPage {
            try Task.checkCancellation()
            page = try await fetch(nextPageURL)
            cards.append(contentsOf: page.data)
        }
        return cards
    }

    static func allPrintings(query: String) async throws -> [ScryfallSearchCard] {
        guard var components = URLComponents(string: "https://api.scryfall.com/cards/search") else {
            throw searchError("Could not construct the Scryfall set query.")
        }
        components.queryItems = [
            URLQueryItem(name: "q", value: query),
            URLQueryItem(name: "unique", value: "prints")
        ]
        guard let url = components.url else {
            throw searchError("Could not construct the Scryfall set query.")
        }
        return try await allPrintings(from: url)
    }

    private static func fetch(_ url: URL) async throws -> ScryfallSearchPage {
        var request = URLRequest(url: url)
        request.timeoutInterval = 25
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("XMage-Client/1.0", forHTTPHeaderField: "User-Agent")

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse else {
            throw searchError("Scryfall returned an invalid response.")
        }
        guard (200..<300).contains(httpResponse.statusCode) else {
            let apiError = try? JSONDecoder().decode(ScryfallAPIError.self, from: data)
            throw searchError(
                apiError?.details ?? "Scryfall search failed with HTTP \(httpResponse.statusCode)."
            )
        }
        return try JSONDecoder().decode(ScryfallSearchPage.self, from: data)
    }

    private static func searchError(_ message: String) -> NSError {
        NSError(
            domain: "XMageScryfallSearch",
            code: 1,
            userInfo: [NSLocalizedDescriptionKey: message]
        )
    }
}

private enum MTGJSONBoosterAPI {
    static func fetchSetList() async throws -> [MTGJSONSetListEntry] {
        guard let url = URL(string: "https://mtgjson.com/api/v5/SetList.json") else {
            throw packDataError("Could not construct the MTGJSON set catalog URL.")
        }

        var request = URLRequest(url: url)
        request.timeoutInterval = 45
        request.cachePolicy = .returnCacheDataElseLoad
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("XMage-Client/1.0", forHTTPHeaderField: "User-Agent")

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse else {
            throw packDataError("MTGJSON returned an invalid set catalog response.")
        }
        guard (200..<300).contains(httpResponse.statusCode) else {
            throw packDataError("MTGJSON could not load its set catalog (HTTP \(httpResponse.statusCode)).")
        }
        return try JSONDecoder().decode(MTGJSONSetListFile.self, from: data).data
    }

    static func fetchSetFile(for setCode: String) async throws -> MTGJSONSetFile {
        let normalizedCode = setCode.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard !normalizedCode.isEmpty,
              let url = URL(string: "https://mtgjson.com/api/v5/\(normalizedCode).json") else {
            throw packDataError("MTGJSON set code is invalid.")
        }

        var request = URLRequest(url: url)
        request.timeoutInterval = 45
        request.cachePolicy = .returnCacheDataElseLoad
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("XMage-Client/1.0", forHTTPHeaderField: "User-Agent")

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse else {
            throw packDataError("MTGJSON returned an invalid response for \(normalizedCode).")
        }
        guard (200..<300).contains(httpResponse.statusCode) else {
            throw packDataError("MTGJSON does not have a usable set file for \(normalizedCode) (HTTP \(httpResponse.statusCode)).")
        }
        return try JSONDecoder().decode(MTGJSONSetFile.self, from: data)
    }

    private static func packDataError(_ message: String) -> NSError {
        NSError(
            domain: "XMageMTGJSONBooster",
            code: 1,
            userInfo: [NSLocalizedDescriptionKey: message]
        )
    }
}


struct PackPull: Identifiable {
    let id: UUID
    let card: Card
    let printing: CardPrinting
    let packNumber: Int
    let packSetCode: String
    let packSetName: String
    let productName: String
    let isFoil: Bool
    let isEtched: Bool
    let pullProbability: Double?
    let probabilityIsApproximate: Bool
    let probabilityContext: String

    init(
        card: Card,
        printing: CardPrinting,
        packNumber: Int,
        packSetCode: String = "",
        packSetName: String = "",
        productName: String = "Booster",
        isFoil: Bool = false,
        isEtched: Bool = false,
        pullProbability: Double? = nil,
        probabilityIsApproximate: Bool = false,
        probabilityContext: String = "chance in this pack"
    ) {
        self.id = UUID()
        self.card = card
        self.printing = printing
        self.packNumber = packNumber
        self.packSetCode = packSetCode.isEmpty ? printing.setCode : packSetCode
        self.packSetName = packSetName.isEmpty ? printing.setCode : packSetName
        self.productName = productName
        self.isFoil = isFoil
        self.isEtched = isEtched
        self.pullProbability = pullProbability
        self.probabilityIsApproximate = probabilityIsApproximate
        self.probabilityContext = probabilityContext
    }

    var rarity: String { printing.rarity }
}

private struct MTGJSONProductCardPull {
    let uuid: String
    let isFoil: Bool
    let isEtched: Bool
    let pullProbability: Double?
    let probabilityIsApproximate: Bool
    let probabilityContext: String
}

@MainActor
final class DeckAppModel: ObservableObject {
    @Published var selectedCards: [SelectedCard] = []
    @Published var cardCount = 0
    @Published var isLoadingCards = true
    @Published var loadError: String?
    @Published var deckName = "Untitled"
    @Published var quantityDrafts: [UUID: String] = [:]
    @Published var searchText = ""
    @Published private(set) var submittedSearchText = ""
    @Published var selectedFormat: MTGFormatOption = .standard
    @Published var isFullSearchMode = false
    @Published var quickSearchResults: [Card] = []
    @Published var fullSearchResults: [Card] = []
    @Published var fullSearchResultCount = 0
    @Published var fullSearchScannedCount = 0
    @Published var isSearching = false
    @Published var isLoadingMoreSearchResults = false
    @Published var searchError: String?
    @Published private(set) var collections: [CardCollection] = []
    @Published var selectedCollectionFilterID: UUID?
    @Published var collectionSearchQuery = ""
    @Published var collectionSearchResults: [Card] = []
    @Published var isSearchingCollectionCards = false
    @Published var collectionPersistenceError: String?
    @Published var collectionSaveNotification: String?
    @Published var collectionSearchError: String?
    @Published private(set) var packSets: [MTGJSONSetListEntry] = []
    @Published private(set) var packProductOptionsBySet: [String: [MTGJSONBoosterProductOption]] = [:]
    @Published var isLoadingPackSets = false
    @Published var packSetLoadError: String?
    @Published private(set) var packSetLoadProgress = ""
    @Published private(set) var packSetCatalogFailures: [String: String] = [:]
    @Published private(set) var packPoolNotices: [String: String] = [:]

    var packSetCatalogFailureSummary: String? {
        guard !packSetCatalogFailures.isEmpty else { return nil }
        let failedCodes = packSetCatalogFailures.keys.sorted()
        let examples = failedCodes.prefix(6).joined(separator: ", ")
        let remaining = failedCodes.count - min(6, failedCodes.count)
        return "MTGJSON could not load \(failedCodes.count) set file(s): \(examples)"
            + (remaining > 0 ? " and \(remaining) more." : ".")
    }

    private var mtgjsonSetDataByCode: [String: MTGJSONSetData] = [:]
    private var packBoosterConfigurationsBySet: [String: [String: MTGJSONBoosterConfiguration]] = [:]
    private var sealedProductsBySet: [String: [String: MTGJSONSealedProduct]] = [:]
    private var sealedProductsByUUID: [String: (setCode: String, product: MTGJSONSealedProduct)] = [:]
    private var resolvedBoosterCardsByProduct: [String: [String: (Card, CardPrinting)]] = [:]
    private var packSetCatalogLoaded = false
    private var packSetCatalogTask: Task<Void, Never>?
    private var collectionSaveNotificationID = UUID()

    var selectedCollectionFilter: CardCollection? {
        guard let selectedCollectionFilterID else { return nil }
        return collections.first { $0.id == selectedCollectionFilterID }
    }

    var filteredQuickSearchResults: [Card] {
        filterSearchResults(quickSearchResults)
    }

    var filteredFullSearchResults: [Card] {
        filterSearchResults(fullSearchResults)
    }

    private func filterSearchResults(_ cards: [Card]) -> [Card] {
        guard let collection = selectedCollectionFilter else { return cards }
        return cards.filter { collection.contains(cardNamed: $0.name) }
    }

    var hasMoreFullSearchResults: Bool {
        nextFullSearchPageURL != nil || nextFullSearchDatabaseOffset != nil
    }

    private var database: CardDatabase?
    private var searchTask: Task<Void, Never>?
    private var searchGeneration = 0
    private var nextFullSearchPageURL: URL?
    private var nextFullSearchDatabaseOffset: Int?
    private var fullSearchDatabaseFilter: CardDatabaseSearch?
    private var collectionSearchTask: Task<Void, Never>?

    init() {
        loadCollections()
    }

    func submitSearch() {
        let normalizedQuery = ScryfallSearchQueryParser.normalizedQuery(searchText)
        searchText = normalizedQuery
        submittedSearchText = normalizedQuery
        if isFullSearchMode {
            refreshSearchResults()
        } else {
            isFullSearchMode = true
        }
    }

    func resetSearchText() {
        searchText = ""
        submittedSearchText = ""
    }

    private var collectionsFileURL: URL {
        let applicationSupport = FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first ?? FileManager.default.temporaryDirectory
        return applicationSupport
            .appendingPathComponent("XMage", isDirectory: true)
            .appendingPathComponent("collections.json", isDirectory: false)
    }

    private func loadCollections() {
        let url = collectionsFileURL
        guard FileManager.default.fileExists(atPath: url.path) else { return }

        do {
            let data = try Data(contentsOf: url)
            collections = try JSONDecoder().decode([CardCollection].self, from: data)
        } catch {
            collectionPersistenceError = "Could not load saved collections: \(error.localizedDescription)"
        }
    }

    private func saveCollections() {
        do {
            let directory = collectionsFileURL.deletingLastPathComponent()
            try FileManager.default.createDirectory(
                at: directory,
                withIntermediateDirectories: true
            )
            let data = try JSONEncoder().encode(collections)
            try data.write(to: collectionsFileURL, options: .atomic)
            collectionPersistenceError = nil
            let notificationID = UUID()
            collectionSaveNotificationID = notificationID
            withAnimation(.easeInOut(duration: 0.2)) {
                collectionSaveNotification = "Saved"
            }
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(1.8))
                guard let self, self.collectionSaveNotificationID == notificationID else { return }
                withAnimation(.easeInOut(duration: 0.2)) {
                    self.collectionSaveNotification = nil
                }
            }
        } catch {
            collectionPersistenceError = "Could not save collections: \(error.localizedDescription)"
        }
    }

    func collection(id: UUID?) -> CardCollection? {
        guard let id else { return nil }
        return collections.first { $0.id == id }
    }

    @discardableResult
    func createCollection() -> UUID {
        let id = UUID()
        let baseName = "New Collection"
        let existingNames = Set(collections.map { $0.name.localizedLowercase })
        var name = baseName
        var suffix = 2
        while existingNames.contains(name.localizedLowercase) {
            name = "\(baseName) \(suffix)"
            suffix += 1
        }
        collections.append(CardCollection(id: id, name: name))
        saveCollections()
        return id
    }

    @discardableResult
    func renameCollection(id: UUID, to name: String) -> Bool {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let index = collections.firstIndex(where: { $0.id == id }) else {
            collectionPersistenceError = "Collection names cannot be empty."
            return false
        }

        let normalizedName = trimmed.folding(
            options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
            locale: Locale(identifier: "en_US_POSIX")
        )
        let duplicateExists = collections.enumerated().contains { otherIndex, collection in
            guard otherIndex != index else { return false }
            let otherName = collection.name.folding(
                options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
                locale: Locale(identifier: "en_US_POSIX")
            )
            return otherName == normalizedName
        }
        guard !duplicateExists else {
            collectionPersistenceError = "A collection with that name already exists."
            return false
        }

        collections[index].name = trimmed
        saveCollections()
        return collectionPersistenceError == nil
    }

    @discardableResult
    func saveCollection(
        id: UUID,
        name: String,
        selectedCards: [SelectedCard],
        preservingCardNames: [String]
    ) -> Bool {
        guard renameCollection(id: id, to: name) else { return false }
        updateCollectionCards(
            id: id,
            selectedCards: selectedCards,
            preservingCardNames: preservingCardNames
        )
        saveCollections()
        return collectionPersistenceError == nil
    }

    func deleteCollection(id: UUID) {
        collections.removeAll { $0.id == id }
        if selectedCollectionFilterID == id {
            selectedCollectionFilterID = nil
        }
        saveCollections()
    }

    @discardableResult
    func createCollection(named name: String) -> UUID? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            collectionPersistenceError = "Collection names cannot be empty."
            return nil
        }

        let normalizedName = normalizedCollectionName(trimmed)
        guard !collections.contains(where: { normalizedCollectionName($0.name) == normalizedName }) else {
            collectionPersistenceError = "A collection with that name already exists."
            return nil
        }

        let id = UUID()
        collections.append(CardCollection(id: id, name: trimmed))
        saveCollections()
        return collectionPersistenceError == nil ? id : nil
    }

    func addPackPulls(_ pulls: [PackPull], toCollectionID id: UUID) {
        guard !pulls.isEmpty,
              let index = collections.firstIndex(where: { $0.id == id }) else { return }

        let existing = collections[index]
        var selections = existing.cardSelections
        let selectedNames = Set(selections.map {
            CardCollection.normalizedCardName($0.cardName)
        })
        let unresolvedLegacyNames = existing.cardNames.filter {
            !selectedNames.contains(CardCollection.normalizedCardName($0))
        }

        for pull in pulls {
            let newSelection = CollectionCardSelection(
                cardName: pull.card.name,
                quantity: 1,
                setCode: pull.printing.setCode,
                cardNumber: pull.printing.cardNumber
            )
            if let selectionIndex = selections.firstIndex(where: { $0.id == newSelection.id }) {
                selections[selectionIndex].quantity += 1
            } else {
                selections.append(newSelection)
            }
        }

        collections[index].setCardSelections(
            selections,
            preservingCardNames: unresolvedLegacyNames
        )
        saveCollections()
    }

    private func normalizedCollectionName(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(
                options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
                locale: Locale(identifier: "en_US_POSIX")
            )
    }

    func packProductOptions(for setCode: String) -> [MTGJSONBoosterProductOption] {
        packProductOptionsBySet[setCode.uppercased()] ?? []
    }

    func loadPackSets() async {
        guard !packSetCatalogLoaded else { return }

        // Keep the catalog request alive independently of the opener window's
        // view task. Closing and reopening the window joins the same load.
        if let packSetCatalogTask {
            await packSetCatalogTask.value
            return
        }

        let task = Task { [self] in
            await performPackSetCatalogLoad()
        }
        packSetCatalogTask = task
        await task.value
    }

    private func performPackSetCatalogLoad() async {
        isLoadingPackSets = true
        packSetLoadError = nil
        packSetCatalogFailures = [:]
        packSetLoadProgress = "Fetching MTGJSON set catalog…"
        defer {
            isLoadingPackSets = false
            packSetLoadProgress = ""
            packSetCatalogTask = nil
        }

        do {
            // MTGJSON's SetList is the canonical index of its set files. It
            // includes supplemental and product-focused sets that do not belong
            // to a narrow card-set catalogue. Each set is validated from its file.
            let catalogSets = try await MTGJSONBoosterAPI.fetchSetList()
                .sorted { $0.releaseDate > $1.releaseDate }

            let batchSize = 16
            var setData: [String: MTGJSONSetData] = [:]
            var completedSetFiles = 0
            packSetLoadProgress = "Checking MTGJSON set products (0/\(catalogSets.count))…"
            for start in stride(from: 0, to: catalogSets.count, by: batchSize) {
                let batch = Array(catalogSets[start..<min(start + batchSize, catalogSets.count)])
                let results = await withTaskGroup(of: (String, MTGJSONSetData?, String?).self) { group in
                    for set in batch {
                        group.addTask {
                            do {
                                let file = try await MTGJSONBoosterAPI.fetchSetFile(for: set.code)
                                return (set.code.uppercased(), file.data, nil)
                            } catch {
                                return (set.code.uppercased(), nil, error.localizedDescription)
                            }
                        }
                    }
                    var values: [(String, MTGJSONSetData?, String?)] = []
                    for await value in group { values.append(value) }
                    return values
                }
                for (code, data, failure) in results {
                    if let data {
                        setData[code] = data
                    } else if let failure {
                        packSetCatalogFailures[code] = failure
                    }
                }
                completedSetFiles += batch.count
                packSetLoadProgress = "Checking MTGJSON set products (\(completedSetFiles)/\(catalogSets.count))…"
            }

            // MTGJSON publishes products and deck lists in SetList and set files.
            // Merge both feeds before following any of their cross-set references.
            for entry in catalogSets {
                let code = entry.code.uppercased()
                guard let setFile = setData[code] else { continue }
                setData[code] = setFile.merged(with: entry)
            }

            var sourceCodes = Set(setData.values.flatMap(\.referencedSetCodes))
            for entry in catalogSets {
                for deck in entry.decks ?? [] {
                    sourceCodes.formUnion(deck.referencedSetCodes)
                }
                for product in entry.sealedProduct ?? [] {
                    sourceCodes.formUnion(product.contents?.referencedSetCodes ?? [])
                }
            }
            var requestedSourceCodes = Set(setData.keys)
            var completedSourceFiles = 0
            while true {
                let missingSourceCodes = sourceCodes
                    .subtracting(requestedSourceCodes)
                    .sorted()
                guard !missingSourceCodes.isEmpty else { break }

                packSetLoadProgress = "Checking referenced card data (\(completedSourceFiles + missingSourceCodes.count))…"
                for start in stride(from: 0, to: missingSourceCodes.count, by: batchSize) {
                    let batch = Array(missingSourceCodes[start..<min(start + batchSize, missingSourceCodes.count)])
                    requestedSourceCodes.formUnion(batch)
                    let results = await withTaskGroup(of: (String, MTGJSONSetData?, String?).self) { group in
                        for code in batch {
                            group.addTask {
                                do {
                                    let file = try await MTGJSONBoosterAPI.fetchSetFile(for: code)
                                    return (code, file.data, nil)
                                } catch {
                                    return (code, nil, error.localizedDescription)
                                }
                            }
                        }
                        var values: [(String, MTGJSONSetData?, String?)] = []
                        for await value in group { values.append(value) }
                        return values
                    }
                    for (code, data, failure) in results {
                        if let data {
                            if let catalogEntry = catalogSets.first(where: {
                                $0.code.caseInsensitiveCompare(code) == .orderedSame
                            }) {
                                setData[code] = data.merged(with: catalogEntry)
                            } else {
                                setData[code] = data
                            }
                            // Follow the source-set references of newly loaded
                            // deck/booster/product files until the reference graph is complete.
                            sourceCodes.formUnion(setData[code]?.referencedSetCodes ?? [])
                        } else if let failure {
                            packSetCatalogFailures[code] = failure
                        }
                    }
                    completedSourceFiles += batch.count
                    packSetLoadProgress = "Checking referenced card data (\(completedSourceFiles))…"
                }
            }

            var cardRecords: [String: MTGJSONCardRecord] = [:]
            for data in setData.values {
                for card in data.cards + (data.tokens ?? []) {
                    cardRecords[card.uuid] = card
                }
            }
            let allBoosterCards = cardRecords.mapValues { $0.boosterCandidate }

            let listedProducts = catalogSets.flatMap { entry in
                (entry.sealedProduct ?? []).map { (entry.code.uppercased(), $0) }
            }
            let fileProducts = setData.values.flatMap { sourceSet in
                (sourceSet.sealedProduct ?? []).map { (sourceSet.code.uppercased(), $0) }
            }
            let allProductsByUUID: [String: (setCode: String, product: MTGJSONSealedProduct)] =
                Dictionary(
                    (fileProducts + listedProducts).map { code, product in
                        (product.uuid, (code, product))
                    },
                    uniquingKeysWith: { existing, incoming in
                        existing.product.contents == nil && incoming.product.contents != nil
                            ? incoming
                            : existing
                    }
                )

            var availableSets: [MTGJSONSetListEntry] = []
            var optionsBySet: [String: [MTGJSONBoosterProductOption]] = [:]
            var configurationsBySet: [String: [String: MTGJSONBoosterConfiguration]] = [:]
            var sealedProductsBySet: [String: [String: MTGJSONSealedProduct]] = [:]

            for set in catalogSets {
                let setCode = set.code.uppercased()
                let setFile = setData[setCode]
                var usableOptions: [MTGJSONBoosterProductOption] = []
                var usableConfigurations: [String: MTGJSONBoosterConfiguration] = [:]
                var usableSealedProducts: [String: MTGJSONSealedProduct] = [:]

                if let catalog = setFile?.booster {
                    for option in catalog.productOptions(defaultProductName: set.playProductName) {
                        guard let configuration = catalog.configurations[option.key] else { continue }
                        // MTGJSON UUIDs are globally unique. Validate against all
                        // loaded source cards so incomplete sourceSetCodes cannot
                        // suppress a valid insert or supplemental-set recipe.
                        if configuration.isStructurallyOpenable(cardsByUUID: allBoosterCards) {
                            usableOptions.append(option)
                            usableConfigurations[option.key] = configuration
                        }
                    }
                }

                // The merged record combines the SetList and per-set product data.
                let products = setFile?.sealedProduct ?? set.sealedProduct ?? []
                for product in products {
                    guard let contents = product.contents,
                          isMTGJSONContentsOpenable(
                            contents,
                            sourceSetCode: setCode,
                            setData: setData,
                            cardRecords: cardRecords,
                            boosterCards: allBoosterCards,
                            productsByUUID: allProductsByUUID,
                            visitedProducts: []
                          ) else {
                        continue
                    }
                    let key = "sealed:\(product.uuid)"
                    let cardCountLabel = product.cardCount.map { "\($0) cards" } ?? "Sealed product"
                    usableOptions.append(
                        MTGJSONBoosterProductOption(
                            key: key,
                            displayName: product.name,
                            cardCountLabel: cardCountLabel,
                            sealedProductUUID: product.uuid
                        )
                    )
                    usableSealedProducts[product.uuid] = product
                }

                usableOptions.sort {
                    $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending
                }
                // Preserve every canonical set even if this particular set has no
                // complete opening recipe. Only verified recipes become options.
                availableSets.append(set)
                optionsBySet[setCode] = usableOptions
                configurationsBySet[setCode] = usableConfigurations
                if !usableSealedProducts.isEmpty {
                    sealedProductsBySet[setCode] = usableSealedProducts
                }
            }

            guard !availableSets.isEmpty else {
                throw NSError(
                    domain: "XMagePackOpener",
                    code: 11,
                    userInfo: [NSLocalizedDescriptionKey: "MTGJSON returned an empty set catalog."]
                )
            }

            let retainedSetData = setData
            let retainedProductsByUUID = allProductsByUUID

            mtgjsonSetDataByCode = retainedSetData
            packProductOptionsBySet = optionsBySet
            packBoosterConfigurationsBySet = configurationsBySet
            self.sealedProductsBySet = sealedProductsBySet
            sealedProductsByUUID = retainedProductsByUUID
            packSets = availableSets
            packSetCatalogLoaded = true
        } catch {
            packSetLoadError = error.localizedDescription
        }
    }

    private func resolveMTGJSONCardUUID(
        _ reference: MTGJSONSealedProductCard,
        in setData: [String: MTGJSONSetData]
    ) -> String? {
        guard let sourceSet = setData[reference.set.uppercased()] else { return nil }
        let cards = sourceSet.cards + (sourceSet.tokens ?? [])

        if let uuid = reference.uuid,
           cards.contains(where: { $0.uuid == uuid }) {
            return uuid
        }

        let normalizedName = reference.name.trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(
                options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
                locale: Locale(identifier: "en_US_POSIX")
            )
        return cards.first { card in
            card.number == reference.number
                && card.name.trimmingCharacters(in: .whitespacesAndNewlines)
                    .folding(
                        options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
                        locale: Locale(identifier: "en_US_POSIX")
                    ) == normalizedName
        }?.uuid
    }

    private func resolveMTGJSONSealedProduct(
        _ reference: MTGJSONSealedProductSealed,
        in productsByUUID: [String: (setCode: String, product: MTGJSONSealedProduct)]
    ) -> (uuid: String, setCode: String, product: MTGJSONSealedProduct)? {
        if let uuid = reference.uuid,
           let match = productsByUUID[uuid],
           match.setCode.caseInsensitiveCompare(reference.set) == .orderedSame,
           match.product.name.localizedCaseInsensitiveCompare(reference.name) == .orderedSame {
            return (uuid, match.setCode, match.product)
        }

        for (uuid, match) in productsByUUID where
            match.setCode.caseInsensitiveCompare(reference.set) == .orderedSame
                && match.product.name.localizedCaseInsensitiveCompare(reference.name) == .orderedSame {
            return (uuid, match.setCode, match.product)
        }
        return nil
    }

    private func isMTGJSONContentsOpenable(
        _ contents: MTGJSONSealedProductContents,
        sourceSetCode: String,
        setData: [String: MTGJSONSetData],
        cardRecords: [String: MTGJSONCardRecord],
        boosterCards: [String: MTGJSONBoosterCard],
        productsByUUID: [String: (setCode: String, product: MTGJSONSealedProduct)],
        visitedProducts: Set<String>
    ) -> Bool {
        guard contents.hasOpenableEntries else { return false }
        var hasCards = false

        for card in contents.card ?? [] {
            guard let cardUUID = resolveMTGJSONCardUUID(card, in: setData),
                  cardRecords[cardUUID] != nil else { return false }
            hasCards = true
        }

        for deckReference in contents.deck ?? [] {
            guard let sourceSet = setData[deckReference.set.uppercased()],
                  let deck = sourceSet.decks?.first(where: {
                      $0.name.localizedCaseInsensitiveCompare(deckReference.name) == .orderedSame
                  }),
                  !deck.allCards.isEmpty,
                  deck.allCards.allSatisfy({
                      $0.count > 0
                          && $0.uuid.map { cardRecords[$0] != nil } == true
                  }) else {
                return false
            }
            hasCards = true
        }

        for pack in contents.pack ?? [] {
            guard let configuration = setData[pack.set.uppercased()]?
                .booster?.configurations[pack.code],
                  configuration.isStructurallyOpenable(cardsByUUID: boosterCards) else {
                return false
            }
            hasCards = true
        }

        for sealed in contents.sealed ?? [] {
            guard sealed.count > 0,
                  let nested = resolveMTGJSONSealedProduct(sealed, in: productsByUUID),
                  !visitedProducts.contains(nested.uuid),
                  let nestedContents = nested.product.contents,
                  isMTGJSONContentsOpenable(
                      nestedContents,
                      sourceSetCode: nested.setCode,
                      setData: setData,
                      cardRecords: cardRecords,
                      boosterCards: boosterCards,
                      productsByUUID: productsByUUID,
                      visitedProducts: visitedProducts.union([nested.uuid])
                  ) else {
                return false
            }
            hasCards = true
        }

        for group in contents.variable ?? [] {
            guard !group.configs.isEmpty else { return false }
            for config in group.configs {
                guard isMTGJSONContentsOpenable(
                    config,
                    sourceSetCode: sourceSetCode,
                    setData: setData,
                    cardRecords: cardRecords,
                    boosterCards: boosterCards,
                    productsByUUID: productsByUUID,
                    visitedProducts: visitedProducts
                ) else {
                    return false
                }
            }
            hasCards = true
        }

        return hasCards
    }

    func openBoosterPack(
        for setCode: String,
        productKey: String,
        packNumber: Int
    ) async throws -> [PackPull] {
        let normalizedCode = setCode.uppercased()
        guard let set = packSets.first(where: { $0.code.uppercased() == normalizedCode }),
              let option = packProductOptions(for: normalizedCode).first(where: { $0.key == productKey }) else {
            throw NSError(
                domain: "XMagePackOpener",
                code: 12,
                userInfo: [NSLocalizedDescriptionKey: "The selected set and product do not have a validated MTGJSON contents definition."]
            )
        }

        if let sealedProductUUID = option.sealedProductUUID {
            return try await openMTGJSONSealedProduct(
                uuid: sealedProductUUID,
                setCode: normalizedCode,
                setName: set.name,
                productName: option.displayName,
                packNumber: packNumber
            )
        }

        guard let configuration = packBoosterConfigurationsBySet[normalizedCode]?[productKey] else {
            throw NSError(
                domain: "XMagePackOpener",
                code: 12,
                userInfo: [NSLocalizedDescriptionKey: "The selected booster product does not have a validated MTGJSON recipe."]
            )
        }

        let requiredCardUUIDs = Set(configuration.sheets.values.flatMap { sheet in
            sheet.cards.compactMap { uuid, weight in weight > 0 ? uuid : nil }
        })
        var sourceRecords: [String: MTGJSONCardRecord] = [:]
        for sourceSet in mtgjsonSetDataByCode.values {
            for record in sourceSet.cards + (sourceSet.tokens ?? [])
                where requiredCardUUIDs.contains(record.uuid) {
                sourceRecords[record.uuid] = record
            }
        }
        let missingCardUUIDs = requiredCardUUIDs.subtracting(sourceRecords.keys)
        guard missingCardUUIDs.isEmpty else {
            throw NSError(
                domain: "XMagePackOpener",
                code: 13,
                userInfo: [NSLocalizedDescriptionKey: "MTGJSON card records are missing for \(missingCardUUIDs.count) exact booster-sheet UUIDs. The recipe cannot be opened safely."]
            )
        }
        let sourceCodes = Array(Set(sourceRecords.values.map { $0.setCode.uppercased() })).sorted()

        var boosterCards: [String: MTGJSONBoosterCard] = [:]
        var resolvedCards: [String: (Card, CardPrinting)] = [:]
        let productCacheKey = "\(normalizedCode)|\(productKey)"

        for (uuid, record) in sourceRecords {
            boosterCards[uuid] = record.boosterCandidate
        }

        if let cachedCards = resolvedBoosterCardsByProduct[productCacheKey] {
            resolvedCards = cachedCards
        } else {
            var scryfallByID: [String: ScryfallSearchCard] = [:]

            // MTGJSON controls sheet membership and weights. Scryfall only enriches
            // matching printings with current artwork and market-price metadata.
            let searchQuery = sourceCodes.map { "set:\($0.lowercased())" }.joined(separator: " or ")
            if !searchQuery.isEmpty {
                do {
                    for result in try await ScryfallCardSearchAPI.allPrintings(query: searchQuery) {
                        scryfallByID[result.id] = result
                    }
                } catch {
                    // Keep exact MTGJSON printings usable when Scryfall is unavailable.
                }
            }

            for (uuid, record) in sourceRecords {
                let card: Card
                if let scryfallID = record.identifiers?.scryfallId,
                   let scryfallCard = scryfallByID[scryfallID] {
                    card = scryfallCard.makeCard()
                } else {
                    card = record.makeCard()
                }

                let expectedScryfallID = record.identifiers?.scryfallId
                let printing = card.printings.first(where: {
                    if let expectedScryfallID {
                        return $0.scryfallID == expectedScryfallID
                    }
                    return $0.setCode.caseInsensitiveCompare(record.setCode) == .orderedSame
                        && ScryfallPrintingMatcher.collectorNumbersMatch($0.cardNumber, requested: record.number)
                }) ?? record.makeCard().printings[0]

                resolvedCards[uuid] = (card, printing)
            }
            resolvedBoosterCardsByProduct[productCacheKey] = resolvedCards
        }

        guard configuration.isStructurallyOpenable(cardsByUUID: boosterCards) else {
            throw NSError(
                domain: "XMagePackOpener",
                code: 14,
                userInfo: [NSLocalizedDescriptionKey: "The MTGJSON recipe references printings or finishes that are missing from its source sets."]
            )
        }

        var generator = SystemRandomNumberGenerator()
        let collated = MTGJSONBoosterCollator.makePack(
            from: configuration,
            cardsByUUID: boosterCards,
            using: &generator
        )
        guard !collated.isEmpty else {
            throw NSError(
                domain: "XMagePackOpener",
                code: 15,
                userInfo: [NSLocalizedDescriptionKey: "The selected MTGJSON booster recipe could not produce a complete pack."]
            )
        }

        let expectedCount = collated.count
        let productName = option.displayName
        let packKey = "\(normalizedCode)|\(productKey)"
        let approximateSheets = configuration.sheets.values.contains { $0.balanceColors == true }
        let balancingNotice = approximateSheets
            ? "Color balancing uses a bounded redraw approximation, not actual print collation; affected card-level chances are marked approximate."
            : "The probability model uses the published sheet weights and duplicate rules."
        packPoolNotices[packKey] = "MTGJSON weighted recipe · \(configuration.sheets.count) sheets · \(configuration.boosters.count) weighted pack variants · \(expectedCount) cards. Card pull chances combine pack-variant weights and individual sheet-card weights. \(balancingNotice)"

        let pulls = collated.compactMap { candidate -> PackPull? in
            guard let (card, printing) = resolvedCards[candidate.id] else { return nil }
            return PackPull(
                card: card,
                printing: printing,
                packNumber: packNumber,
                packSetCode: set.code,
                packSetName: set.name,
                productName: productName,
                isFoil: candidate.isFoil,
                pullProbability: candidate.pullProbability,
                probabilityIsApproximate: candidate.probabilityIsApproximate
            )
        }

        guard pulls.count == expectedCount else {
            throw NSError(
                domain: "XMagePackOpener",
                code: 16,
                userInfo: [NSLocalizedDescriptionKey: "The MTGJSON pack referenced a printing that could not be resolved. No substitute card was inserted."]
            )
        }
        return pulls
    }

    private func openMTGJSONSealedProduct(
        uuid: String,
        setCode: String,
        setName: String,
        productName: String,
        packNumber: Int
    ) async throws -> [PackPull] {
        guard let product = sealedProductsBySet[setCode]?[uuid],
              let contents = product.contents else {
            throw packError("The selected MTGJSON sealed product has no validated contents.")
        }

        let requiredCardUUIDs = mtgjsonCardUUIDs(
            in: contents,
            sourceSetCode: setCode,
            setData: mtgjsonSetDataByCode,
            productsByUUID: sealedProductsByUUID,
            visitedProducts: [uuid]
        )
        var sourceRecords: [String: MTGJSONCardRecord] = [:]
        for sourceSet in mtgjsonSetDataByCode.values {
            for record in sourceSet.cards + (sourceSet.tokens ?? [])
                where requiredCardUUIDs.contains(record.uuid) {
                sourceRecords[record.uuid] = record
            }
        }
        let missingCardUUIDs = requiredCardUUIDs.subtracting(sourceRecords.keys)
        guard missingCardUUIDs.isEmpty, !sourceRecords.isEmpty else {
            throw packError("MTGJSON did not provide exact card records for \(missingCardUUIDs.count) UUIDs referenced by this sealed product.")
        }
        let sourceCodes = Set(sourceRecords.values.map { $0.setCode.uppercased() })

        var boosterCards: [String: MTGJSONBoosterCard] = [:]
        for (cardUUID, record) in sourceRecords {
            boosterCards[cardUUID] = record.boosterCandidate
        }

        let cacheKey = "sealed:\(setCode)|\(uuid)"
        var resolvedCards: [String: (Card, CardPrinting)]
        if let cached = resolvedBoosterCardsByProduct[cacheKey] {
            resolvedCards = cached
        } else {
            var scryfallByID: [String: ScryfallSearchCard] = [:]
            let searchQuery = sourceCodes.sorted()
                .map { "set:\($0.lowercased())" }
                .joined(separator: " or ")
            do {
                for result in try await ScryfallCardSearchAPI.allPrintings(query: searchQuery) {
                    scryfallByID[result.id] = result
                }
            } catch {
                // A local MTGJSON record still resolves the exact card and rarity.
            }

            resolvedCards = [:]
            for (cardUUID, record) in sourceRecords {
                let fallbackCard = record.makeCard()
                let card = record.identifiers?.scryfallId
                    .flatMap { scryfallByID[$0] }?.makeCard() ?? fallbackCard
                let expectedScryfallID = record.identifiers?.scryfallId
                let printing = card.printings.first(where: { printing in
                    if let expectedScryfallID {
                        return printing.scryfallID == expectedScryfallID
                    }
                    return printing.setCode.caseInsensitiveCompare(record.setCode) == .orderedSame
                        && ScryfallPrintingMatcher.collectorNumbersMatch(
                            printing.cardNumber,
                            requested: record.number
                        )
                }) ?? fallbackCard.printings[0]
                resolvedCards[cardUUID] = (card, printing)
            }
            resolvedBoosterCardsByProduct[cacheKey] = resolvedCards
        }

        let productPulls = try expandMTGJSONContents(
            contents,
            sourceSetCode: setCode,
            boosterCards: boosterCards,
            setData: mtgjsonSetDataByCode,
            productsByUUID: sealedProductsByUUID,
            visitedProducts: [uuid]
        )

        guard !productPulls.isEmpty else {
            throw packError("The selected MTGJSON sealed product did not produce any card pulls.")
        }

        let pulls = productPulls.compactMap { productPull -> PackPull? in
            guard let (card, printing) = resolvedCards[productPull.uuid] else { return nil }
            return PackPull(
                card: card,
                printing: printing,
                packNumber: packNumber,
                packSetCode: setCode,
                packSetName: setName,
                productName: productName,
                isFoil: productPull.isFoil,
                isEtched: productPull.isEtched,
                pullProbability: productPull.pullProbability,
                probabilityIsApproximate: productPull.probabilityIsApproximate,
                probabilityContext: productPull.probabilityContext
            )
        }

        guard pulls.count == productPulls.count else {
            throw packError("A card in this sealed product could not be resolved to its exact MTGJSON printing. No substitute card was inserted.")
        }

        let boosterCount = productPulls.filter { $0.probabilityContext == "chance in its booster" }.count
        let variableCardCount = productPulls.filter { $0.probabilityContext == "chance in this product" }.count
        packPoolNotices["\(setCode)|sealed:\(uuid)"] =
            "MTGJSON sealed product · \(pulls.count) cards · exact card rarities and finishes. "
            + (boosterCount > 0 ? "\(boosterCount) cards came from included booster recipes. " : "")
            + (variableCardCount > 0 ? "Variable deck contents use the published MTGJSON configuration alternatives to calculate inclusion chances." : "Fixed deck and card contents are shown at their listed quantities.")
        return pulls
    }

    private func mtgjsonProductSourceSetCodes(
        for contents: MTGJSONSealedProductContents,
        visitedProducts: Set<String>
    ) -> Set<String> {
        var sourceCodes = contents.referencedSetCodes

        for deckReference in contents.deck ?? [] {
            let code = deckReference.set.uppercased()
            if let deck = mtgjsonSetDataByCode[code]?.decks?.first(where: {
                $0.name.localizedCaseInsensitiveCompare(deckReference.name) == .orderedSame
            }) {
                sourceCodes.formUnion(deck.referencedSetCodes)
            }
        }

        for pack in contents.pack ?? [] {
            let code = pack.set.uppercased()
            if let configuration = mtgjsonSetDataByCode[code]?.booster?.configurations[pack.code] {
                sourceCodes.formUnion(configuration.referencedSetCodes)
            }
        }

        for sealed in contents.sealed ?? [] {
            guard let nested = resolveMTGJSONSealedProduct(sealed, in: sealedProductsByUUID),
                  !visitedProducts.contains(nested.uuid),
                  let nestedContents = nested.product.contents else { continue }
            sourceCodes.formUnion(
                mtgjsonProductSourceSetCodes(
                    for: nestedContents,
                    visitedProducts: visitedProducts.union([nested.uuid])
                )
            )
        }

        return sourceCodes
    }

    private func expandMTGJSONContents(
        _ contents: MTGJSONSealedProductContents,
        sourceSetCode: String,
        boosterCards: [String: MTGJSONBoosterCard],
        setData: [String: MTGJSONSetData],
        productsByUUID: [String: (setCode: String, product: MTGJSONSealedProduct)],
        visitedProducts: Set<String>,
        probabilityOverrides: [String: Double] = [:]
    ) throws -> [MTGJSONProductCardPull] {
        var result: [MTGJSONProductCardPull] = []

        func appendCard(
            uuid: String,
            isFoil: Bool,
            isEtched: Bool = false,
            probability: Double,
            context: String
        ) {
            result.append(
                MTGJSONProductCardPull(
                    uuid: uuid,
                    isFoil: isFoil,
                    isEtched: isEtched,
                    pullProbability: probabilityOverrides[uuid] ?? probability,
                    probabilityIsApproximate: false,
                    probabilityContext: context
                )
            )
        }

        for card in contents.card ?? [] {
            guard let cardUUID = resolveMTGJSONCardUUID(card, in: setData) else {
                throw packError("An explicit card in this product could not be matched by MTGJSON UUID or exact set/name/collector number.")
            }
            appendCard(
                uuid: cardUUID,
                isFoil: card.foil == true,
                isEtched: card.etched == true,
                probability: 1,
                context: "chance in this product"
            )
        }

        for deckReference in contents.deck ?? [] {
            let deckSetCode = deckReference.set.uppercased()
            guard let deckSet = setData[deckSetCode],
                  let deck = deckSet.decks?.first(where: {
                      $0.name.localizedCaseInsensitiveCompare(deckReference.name) == .orderedSame
                  }) else {
                throw packError("MTGJSON deck \(deckReference.name) from \(deckSetCode) is unavailable.")
            }
            for entry in deck.allCards {
                guard entry.count > 0 else { continue }
                guard let entryUUID = entry.uuid else {
                    throw packError("A card in the included deck has no MTGJSON card UUID.")
                }
                for _ in 0..<entry.count {
                    appendCard(
                        uuid: entryUUID,
                        isFoil: entry.isFoil == true,
                        isEtched: entry.isEtched == true,
                        probability: 1,
                        context: "chance in this product"
                    )
                }
            }
        }

        for pack in contents.pack ?? [] {
            let packSetCode = pack.set.uppercased()
            guard let configuration = setData[packSetCode]?.booster?.configurations[pack.code],
                  configuration.isStructurallyOpenable(cardsByUUID: boosterCards) else {
                throw packError("The included \(pack.code) booster from \(packSetCode) has no complete MTGJSON recipe.")
            }
            var generator = SystemRandomNumberGenerator()
            let candidates = MTGJSONBoosterCollator.makePack(
                from: configuration,
                cardsByUUID: boosterCards,
                using: &generator
            )
            guard !candidates.isEmpty else {
                throw packError("The included \(pack.code) booster from \(packSetCode) could not be collated.")
            }
            for candidate in candidates {
                let productInclusionChance = probabilityOverrides[candidate.id]
                let combinedProbability: Double?
                if let productInclusionChance, let boosterChance = candidate.pullProbability {
                    combinedProbability = min(1, max(0, productInclusionChance * boosterChance))
                } else {
                    combinedProbability = candidate.pullProbability
                }

                result.append(
                    MTGJSONProductCardPull(
                        uuid: candidate.id,
                        isFoil: candidate.isFoil,
                        isEtched: false,
                        pullProbability: combinedProbability,
                        probabilityIsApproximate: candidate.probabilityIsApproximate,
                        probabilityContext: productInclusionChance == nil
                            ? "chance in its booster"
                            : "chance in this product"
                    )
                )
            }
        }

        for sealed in contents.sealed ?? [] {
            guard sealed.count > 0,
                  let nested = resolveMTGJSONSealedProduct(sealed, in: productsByUUID),
                  !visitedProducts.contains(nested.uuid),
                  let nestedContents = nested.product.contents else {
                throw packError("An included sealed product could not be resolved by MTGJSON UUID or exact set/name, or it creates a recursive product reference.")
            }
            for _ in 0..<sealed.count {
                result.append(contentsOf: try expandMTGJSONContents(
                    nestedContents,
                    sourceSetCode: nested.setCode,
                    boosterCards: boosterCards,
                    setData: setData,
                    productsByUUID: productsByUUID,
                    visitedProducts: visitedProducts.union([nested.uuid]),
                    probabilityOverrides: probabilityOverrides
                ))
            }
        }

        for variableGroup in contents.variable ?? [] {
            guard !variableGroup.configs.isEmpty else {
                throw packError("An MTGJSON variable contents group has no configurations.")
            }

            let configWeights = variableGroup.configs.map(\.variableSelectionWeight).map {
                $0.isFinite && $0 > 0 ? $0 : 0
            }
            let totalWeight = configWeights.reduce(0, +)
            guard totalWeight.isFinite, totalWeight > 0 else {
                throw packError("An MTGJSON variable contents group has invalid chance/weight metadata.")
            }

            var generator = SystemRandomNumberGenerator()
            let roll = Double.random(in: 0..<totalWeight, using: &generator)
            var cumulativeWeight = 0.0
            var selectedIndex = variableGroup.configs.count - 1
            for (index, weight) in configWeights.enumerated() {
                cumulativeWeight += weight
                if roll < cumulativeWeight {
                    selectedIndex = index
                    break
                }
            }
            let selectedConfiguration = variableGroup.configs[selectedIndex]

            var inclusionWeights: [String: Double] = [:]
            for (index, configuration) in variableGroup.configs.enumerated() {
                let ids = mtgjsonCardUUIDs(
                    in: configuration,
                    sourceSetCode: sourceSetCode,
                    setData: setData,
                    productsByUUID: productsByUUID,
                    visitedProducts: visitedProducts
                )
                for cardUUID in ids {
                    inclusionWeights[cardUUID, default: 0] += configWeights[index]
                }
            }

            var nestedOverrides = probabilityOverrides
            for (cardUUID, inclusionWeight) in inclusionWeights {
                let chance = min(1, max(0, inclusionWeight / totalWeight))
                let existing = nestedOverrides[cardUUID] ?? 0
                nestedOverrides[cardUUID] = 1 - (1 - existing) * (1 - chance)
            }

            result.append(contentsOf: try expandMTGJSONContents(
                selectedConfiguration,
                sourceSetCode: sourceSetCode,
                boosterCards: boosterCards,
                setData: setData,
                productsByUUID: productsByUUID,
                visitedProducts: visitedProducts,
                probabilityOverrides: nestedOverrides
            ))
        }

        return result
    }

    private func mtgjsonCardUUIDs(
        in contents: MTGJSONSealedProductContents,
        sourceSetCode: String,
        setData: [String: MTGJSONSetData],
        productsByUUID: [String: (setCode: String, product: MTGJSONSealedProduct)],
        visitedProducts: Set<String>
    ) -> Set<String> {
        var ids = Set((contents.card ?? []).compactMap {
            resolveMTGJSONCardUUID($0, in: setData)
        })
        for deckReference in contents.deck ?? [] {
            let code = deckReference.set.uppercased()
            if let deck = setData[code]?.decks?.first(where: {
                $0.name.localizedCaseInsensitiveCompare(deckReference.name) == .orderedSame
            }) {
                ids.formUnion(deck.allCards.compactMap(\.uuid))
            }
        }
        for pack in contents.pack ?? [] {
            let code = pack.set.uppercased()
            if let configuration = setData[code]?.booster?.configurations[pack.code] {
                for sheet in configuration.sheets.values {
                    ids.formUnion(sheet.cards.compactMap { uuid, weight in
                        weight > 0 ? uuid : nil
                    })
                }
            }
        }
        for sealed in contents.sealed ?? [] {
            guard let nested = resolveMTGJSONSealedProduct(sealed, in: productsByUUID),
                  !visitedProducts.contains(nested.uuid),
                  let nestedContents = nested.product.contents else { continue }
            ids.formUnion(mtgjsonCardUUIDs(
                in: nestedContents,
                sourceSetCode: nested.setCode,
                setData: setData,
                productsByUUID: productsByUUID,
                visitedProducts: visitedProducts.union([nested.uuid])
            ))
        }
        for group in contents.variable ?? [] {
            for configuration in group.configs {
                ids.formUnion(mtgjsonCardUUIDs(
                    in: configuration,
                    sourceSetCode: sourceSetCode,
                    setData: setData,
                    productsByUUID: productsByUUID,
                    visitedProducts: visitedProducts
                ))
            }
        }
        return ids
    }

    private func packError(_ message: String) -> NSError {
        NSError(
            domain: "XMagePackOpener",
            code: 30,
            userInfo: [NSLocalizedDescriptionKey: message]
        )
    }

    func packPoolNotice(for setCode: String, productKey: String) -> String? {
        packPoolNotices["\(setCode.uppercased())|\(productKey)"]
    }

    func addCard(named cardName: String, toCollectionID id: UUID) {
        guard let index = collections.firstIndex(where: { $0.id == id }) else { return }
        let before = collections[index].cardNames
        collections[index].add(cardNamed: cardName)
        guard collections[index].cardNames != before else { return }
        saveCollections()
    }

    func removeCard(named cardName: String, fromCollectionID id: UUID) {
        guard let index = collections.firstIndex(where: { $0.id == id }) else { return }
        let before = collections[index].cardNames
        collections[index].remove(cardNamed: cardName)
        guard collections[index].cardNames != before else { return }
        saveCollections()
    }

    func updateCollectionCards(
        id: UUID,
        selectedCards: [SelectedCard],
        preservingCardNames: [String] = []
    ) {
        guard let index = collections.firstIndex(where: { $0.id == id }) else { return }
        let selections = selectedCards
            .filter { $0.quantity > 0 && !$0.isSideboard && !$0.isCommander }
            .map {
                CollectionCardSelection(
                    cardName: $0.card.name,
                    quantity: $0.quantity,
                    setCode: $0.selectedSet,
                    cardNumber: $0.selectedCardNumber
                )
            }
        collections[index].setCardSelections(
            selections,
            preservingCardNames: preservingCardNames
        )
        saveCollections()
    }

    func searchCollectionCards() {
        let query = collectionSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        collectionSearchTask?.cancel()
        collectionSearchResults = []
        collectionSearchError = nil

        guard !query.isEmpty else {
            isSearchingCollectionCards = false
            return
        }
        guard let database else {
            isSearchingCollectionCards = false
            collectionSearchError = "The card database is not ready yet."
            return
        }

        isSearchingCollectionCards = true
        let filter = CardDatabaseSearch(filter: CardSearchFilter(query: query))
        collectionSearchTask = Task { [weak self] in
            do {
                let records = try await database.search(filter, limit: 30)
                let cards = try records.map {
                    try CardDatabaseLoader.makeCard(from: $0)
                }
                guard let self,
                      !Task.isCancelled,
                      self.collectionSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines) == query else {
                    return
                }
                self.collectionSearchResults = cards
                self.isSearchingCollectionCards = false
            } catch {
                guard let self, !Task.isCancelled else { return }
                self.isSearchingCollectionCards = false
                self.collectionSearchError = error.localizedDescription
            }
        }
    }

    func loadDatabase() async throws {
        guard database == nil else { return }

        let loadedDatabase = try CardDatabaseLoader.openFromBundle()
        database = loadedDatabase

        cardCount = try await loadedDatabase.cardCount()
        isLoadingCards = false
        refreshSearchResults()
    }

    func refreshSearchResults() {
        guard let database else { return }

        searchGeneration += 1
        let generation = searchGeneration
        let query = submittedSearchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let shouldLoadFullResults = isFullSearchMode
        let collectionNames = selectedCollectionFilter?.cardNames
        let isCollectionSearch = collectionNames != nil

        searchTask?.cancel()
        isSearching = !query.isEmpty || isCollectionSearch
        isLoadingMoreSearchResults = false
        searchError = nil
        quickSearchResults = []

        if shouldLoadFullResults {
            fullSearchResults = []
            fullSearchResultCount = 0
            fullSearchScannedCount = 0
            nextFullSearchPageURL = nil
            nextFullSearchDatabaseOffset = nil
            fullSearchDatabaseFilter = nil

            if let collectionNames {
                let databaseFilter = CardDatabaseSearch(
                    filter: CardSearchFilter(query: query),
                    restrictedToCardNames: collectionNames
                )
                fullSearchDatabaseFilter = databaseFilter

                searchTask = Task { [weak self] in
                    do {
                        let totalMatches = try await database.countMatches(databaseFilter)
                        let records = try await database.search(
                            databaseFilter,
                            limit: 100
                        )
                        let cards = try records.map {
                            try CardDatabaseLoader.makeCard(from: $0)
                        }

                        guard let self,
                              generation == self.searchGeneration,
                              !Task.isCancelled else { return }

                        self.fullSearchResults = cards
                        self.fullSearchResultCount = totalMatches
                        self.fullSearchScannedCount = records.count
                        self.nextFullSearchDatabaseOffset = records.count < totalMatches
                            ? records.count
                            : nil
                        self.isSearching = false
                    } catch {
                        guard let self,
                              generation == self.searchGeneration,
                              !Task.isCancelled else { return }

                        self.isSearching = false
                        self.searchError = error.localizedDescription
                    }
                }
                return
            }

            guard !query.isEmpty else {
                isSearching = false
                return
            }

            searchTask = Task { [weak self] in
                do {
                    let page = try await ScryfallCardSearchAPI.firstPage(query: query)
                    let cards = page.data.map { $0.makeCard() }

                    guard let self,
                          generation == self.searchGeneration,
                          !Task.isCancelled else { return }

                    self.fullSearchResults = cards
                    self.fullSearchResultCount = page.totalCards
                    self.fullSearchScannedCount = cards.count
                    self.nextFullSearchPageURL = page.hasMore ? page.nextPage : nil
                    self.isSearching = false
                } catch {
                    guard let self,
                          generation == self.searchGeneration,
                          !Task.isCancelled else { return }

                    self.isSearching = false
                    self.searchError = error.localizedDescription
                }
            }
            return
        }

        if let collectionNames {
            // Restrict the database query to the selected collection first. The
            // search expression is then evaluated against those collection cards,
            // so unrelated early database rows can never hide later collection hits.
            let databaseFilter = CardDatabaseSearch(
                filter: CardSearchFilter(query: query),
                restrictedToCardNames: collectionNames
            )
            searchTask = Task { [weak self] in
                do {
                    let records = try await database.search(
                        databaseFilter,
                        limit: 30
                    )
                    let cards = try records.map {
                        try CardDatabaseLoader.makeCard(from: $0)
                    }

                    guard let self,
                          generation == self.searchGeneration,
                          !Task.isCancelled else { return }

                    self.quickSearchResults = cards
                    self.isSearching = false
                } catch {
                    guard let self,
                          generation == self.searchGeneration,
                          !Task.isCancelled else { return }

                    self.isSearching = false
                    self.searchError = error.localizedDescription
                }
            }
            return
        }

        guard !query.isEmpty else {
            isSearching = false
            return
        }

        let queryTerms = ScryfallSearchQueryParser.terms(in: query)
        let requiresScryfallSearch = queryTerms.contains {
            $0.field != "name" || $0.comparison != ":"
        } || ScryfallSearchQueryParser.containsDisjunction(in: query)
            || query.contains("(")
            || query.contains(")")

        guard !requiresScryfallSearch else {
            isSearching = false
            return
        }

        let databaseFilter = CardDatabaseSearch(filter: CardSearchFilter(query: query))
        searchTask = Task { [weak self] in
            do {
                let records = try await database.search(databaseFilter, limit: 8)
                let cards = try records.map {
                    try CardDatabaseLoader.makeCard(from: $0)
                }

                guard let self,
                      generation == self.searchGeneration,
                      !Task.isCancelled else { return }

                self.quickSearchResults = cards
                self.isSearching = false
            } catch {
                guard let self,
                      generation == self.searchGeneration,
                      !Task.isCancelled else { return }

                self.isSearching = false
                self.searchError = error.localizedDescription
            }
        }
    }

    func card(named name: String) async throws -> Card? {
        guard let database else {
            return nil
        }
        guard let record = try await database.card(named: name) else {
            return nil
        }
        return try CardDatabaseLoader.makeCard(from: record)
    }

    func loadMoreFullSearchResults() {
        if let nextOffset = nextFullSearchDatabaseOffset,
           let databaseFilter = fullSearchDatabaseFilter,
           let database,
           !isLoadingMoreSearchResults {
            let generation = searchGeneration
            isLoadingMoreSearchResults = true
            Task { [weak self] in
                do {
                    let records = try await database.search(
                        databaseFilter,
                        limit: 100,
                        offset: nextOffset
                    )
                    let cards = try records.map {
                        try CardDatabaseLoader.makeCard(from: $0)
                    }

                    guard let self, generation == self.searchGeneration else { return }
                    self.fullSearchResults.append(contentsOf: cards)
                    self.fullSearchScannedCount += records.count
                    let followingOffset = nextOffset + records.count
                    self.nextFullSearchDatabaseOffset = followingOffset < self.fullSearchResultCount
                        ? followingOffset
                        : nil
                    self.isLoadingMoreSearchResults = false
                } catch {
                    guard let self, generation == self.searchGeneration else { return }
                    self.isLoadingMoreSearchResults = false
                    self.searchError = error.localizedDescription
                }
            }
            return
        }

        guard let nextPageURL = nextFullSearchPageURL,
              !isLoadingMoreSearchResults else { return }

        let generation = searchGeneration
        isLoadingMoreSearchResults = true
        Task { [weak self] in
            do {
                let page = try await ScryfallCardSearchAPI.nextPage(nextPageURL)
                let cards = page.data.map { $0.makeCard() }

                guard let self, generation == self.searchGeneration else { return }
                self.fullSearchResults.append(contentsOf: cards)
                self.fullSearchScannedCount += cards.count
                self.nextFullSearchPageURL = page.hasMore ? page.nextPage : nil
                self.isLoadingMoreSearchResults = false
            } catch {
                guard let self, generation == self.searchGeneration else { return }
                self.isLoadingMoreSearchResults = false
                self.searchError = error.localizedDescription
            }
        }
    }
}

// MARK: - Card Pack Opener

struct CardPackOpenerWindow: View {
    @ObservedObject var model: DeckAppModel

    @State private var selectedSetCode = ""
    @State private var setSearchText = ""
    @State private var selectedProductKey = ""
    @State private var revealedPullIDs: Set<UUID> = []
    @State private var pulls: [PackPull] = []
    @State private var packCount = 0
    @State private var isOpeningPack = false
    @State private var showingSaveSheet = false
    @State private var openingError: String?
    @State private var expandedOlderPacks: Set<Int> = []

    private var visibleSets: [MTGJSONSetListEntry] {
        let query = setSearchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return model.packSets }
        return model.packSets.filter {
            $0.name.localizedCaseInsensitiveContains(query)
                || $0.code.localizedCaseInsensitiveContains(query)
                || $0.setType.localizedCaseInsensitiveContains(query)
                || String($0.releaseYear ?? 0).contains(query)
        }
    }

    private var selectedSet: MTGJSONSetListEntry? {
        model.packSets.first { $0.code.caseInsensitiveCompare(selectedSetCode) == .orderedSame }
    }

    private var selectedProductOption: MTGJSONBoosterProductOption? {
        model.packProductOptions(for: selectedSetCode).first { $0.key == selectedProductKey }
    }

    private func defaultProductKey(for setCode: String) -> String {
        let options = model.packProductOptions(for: setCode)
        return options.first(where: { $0.key == "default" })?.key
            ?? options.first(where: { $0.sealedProductUUID == nil })?.key
            ?? options.first?.key
            ?? ""
    }

    private var packNumbers: [Int] {
        Set(pulls.map(\.packNumber)).sorted(by: >)
    }

    var body: some View {
        VStack(spacing: 0) {
            header
                .padding(.horizontal, 24)
                .padding(.top, 20)
                .padding(.bottom, 16)

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    openerStage
                    if !pulls.isEmpty {
                        resultsSection
                    }
                }
                .padding(24)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .frame(minWidth: 980, minHeight: 760)
        .onChange(of: selectedSetCode) { _, newValue in
            selectedProductKey = defaultProductKey(for: newValue)
        }
        .onChange(of: model.packSets) { _, sets in
            guard selectedSetCode.isEmpty,
                  let firstSet = sets.first(where: { !model.packProductOptions(for: $0.code).isEmpty }) ?? sets.first else {
                return
            }
            selectedSetCode = firstSet.code
            selectedProductKey = defaultProductKey(for: firstSet.code)
        }
        .overlay(alignment: .top) {
            if model.collectionSaveNotification != nil {
                CollectionSaveToast(message: model.collectionSaveNotification ?? "Saved")
                    .padding(.top, 8)
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .zIndex(10)
            }
        }
        .task {
            await model.loadPackSets()
            if selectedSetCode.isEmpty,
               let firstSet = model.packSets.first(where: { !model.packProductOptions(for: $0.code).isEmpty }) ?? model.packSets.first {
                selectedSetCode = firstSet.code
                selectedProductKey = defaultProductKey(for: firstSet.code)
            } else if selectedProductKey.isEmpty {
                selectedProductKey = defaultProductKey(for: selectedSetCode)
            }
        }
        .sheet(isPresented: $showingSaveSheet) {
            PackCollectionSaveSheet(model: model, pulls: pulls)
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            Image(systemName: "gift.fill")
                .font(.system(size: 25, weight: .semibold))
                .frame(width: 46, height: 46)
                .background(Color.accentColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
            VStack(alignment: .leading, spacing: 3) {
                Text("Card Pack Opener")
                    .font(.title2.weight(.semibold))
                Text("MTGJSON products · exact printings and rarities")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if packCount > 0 {
                Text("\(packCount) openings")
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var openerStage: some View {
        HStack(alignment: .center, spacing: 28) {
            VStack(alignment: .leading, spacing: 14) {
                Text("Choose a set")
                    .font(.headline)

                TextField("Search by set, code, product type, or year", text: $setSearchText)
                    .textFieldStyle(.roundedBorder)

                if model.isLoadingPackSets {
                    ProgressView(
                        model.packSetLoadProgress.isEmpty
                            ? "Checking MTGJSON booster recipes and card sheets…"
                            : model.packSetLoadProgress
                    )
                    .frame(maxWidth: .infinity, alignment: .leading)
                } else if let error = model.packSetLoadError {
                    Label(error, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange)
                    Button("Retry") { Task { await model.loadPackSets() } }
                } else {
                    Picker("Set", selection: $selectedSetCode) {
                        ForEach(visibleSets) { set in
                            Text("\(set.releaseYear.map(String.init) ?? "Year unknown") · \(set.name) (\(set.code.uppercased()))")
                                .tag(set.code)
                        }
                    }
                    .pickerStyle(.menu)
                    .labelsHidden()
                    .frame(maxWidth: .infinity, alignment: .leading)

                    if let selectedSet {
                        let productOptions = model.packProductOptions(for: selectedSet.code)
                        if productOptions.isEmpty {
                            Text("No verified opening recipe")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.secondary)
                        } else if productOptions.count > 1 {
                            Picker("Product", selection: $selectedProductKey) {
                                ForEach(productOptions) { option in
                                    Text(option.displayName).tag(option.key)
                                }
                            }
                            .pickerStyle(.menu)
                            .labelsHidden()
                        } else if let onlyProduct = productOptions.first {
                            Text("Product: \(onlyProduct.displayName)")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.secondary)
                        }

                        HStack(spacing: 8) {
                            Text(selectedSet.name)
                                .font(.subheadline.weight(.semibold))
                            Text(selectedSet.code.uppercased())
                                .font(.caption.monospaced())
                                .foregroundStyle(.secondary)
                            Spacer()
                            Text(selectedSet.releaseYear.map(String.init) ?? "Year unknown")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                Button(action: openPack) {
                    HStack {
                        if isOpeningPack {
                            ProgressView().controlSize(.small)
                        } else {
                            Image(systemName: "sparkles")
                                .symbolEffect(.pulse, options: .repeating, value: isOpeningPack)
                        }
                        Text(
                            isOpeningPack
                                ? "Opening…"
                                : (selectedProductOption?.sealedProductUUID == nil ? "Open Booster" : "Open Product")
                        )
                        Spacer()
                        Image(systemName: "arrow.right")
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 11)
                }
                .buttonStyle(.borderedProminent)
                .disabled(selectedSet == nil || selectedProductOption == nil || model.isLoadingPackSets || isOpeningPack)

                if let openingError {
                    Text(openingError)
                        .font(.caption)
                        .foregroundStyle(.red)
                }

                if let selectedSet,
                   let notice = model.packPoolNotice(for: selectedSet.code, productKey: selectedProductKey) {
                    Text(notice)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else if selectedSet != nil {
                    Text("This set is in the MTGJSON catalog, but no complete, verifiable card-opening recipe is currently available.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if let failureSummary = model.packSetCatalogFailureSummary {
                    Text(failureSummary)
                        .font(.caption2)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: 560)

            Spacer(minLength: 10)

            VStack(spacing: 12) {
                Image(systemName: "rectangle.stack.fill")
                    .font(.system(size: 64, weight: .light))
                    .symbolEffect(.pulse, options: .repeating, value: isOpeningPack)
                    .foregroundStyle(.secondary)
                Text(selectedProductOption.map { "\($0.displayName) · \($0.cardCountLabel)" } ?? "Choose a set")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                Text("Every card starts face down.")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
            .frame(maxWidth: .infinity)
        }
        .padding(20)
        .background(Color.secondary.opacity(0.07), in: RoundedRectangle(cornerRadius: 14))
    }

    private var resultsSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Opening history")
                        .font(.title2.weight(.semibold))
                    Text("\(packCount) openings · \(pulls.count) cards")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button {
                    withAnimation(.spring(response: 0.48, dampingFraction: 0.78)) {
                        revealedPullIDs.formUnion(pulls.map(\.id))
                    }
                } label: {
                    Label("Reveal All", systemImage: "rectangle.stack")
                }
                .buttonStyle(.bordered)
                .disabled(pulls.allSatisfy { revealedPullIDs.contains($0.id) })

                Button {
                    showingSaveSheet = true
                } label: {
                    Label("Add to Collection", systemImage: "rectangle.stack.badge.plus")
                }
                .buttonStyle(.borderedProminent)
                .disabled(pulls.isEmpty)
            }

            ForEach(packNumbers, id: \.self) { packNumber in
                packSection(packNumber, isLatest: packNumber == packNumbers.first)
            }
        }
    }

    @ViewBuilder
    private func packSection(_ packNumber: Int, isLatest: Bool) -> some View {
        let packPulls = pulls.filter { $0.packNumber == packNumber }
        let firstPull = packPulls.first
        let setAndProduct = "\(firstPull?.packSetName ?? "Unknown set") · \(firstPull?.productName ?? "Booster")"

        if isLatest {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {
                    Text("Pull #\(packNumber)").font(.headline)
                    Spacer()
                    Text("\(packPulls.count) cards").font(.caption).foregroundStyle(.secondary)
                }
                Text(setAndProduct)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                packGrid(packPulls)
            }
            .padding(16)
            .background(Color.accentColor.opacity(0.07), in: RoundedRectangle(cornerRadius: 13))
        } else {
            DisclosureGroup(isExpanded: Binding(
                get: { expandedOlderPacks.contains(packNumber) },
                set: { expanded in
                    if expanded { expandedOlderPacks.insert(packNumber) }
                    else { expandedOlderPacks.remove(packNumber) }
                }
            )) {
                packGrid(packPulls)
                    .padding(.top, 12)
            } label: {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        Text("Pull #\(packNumber)").font(.subheadline.weight(.semibold))
                        Spacer()
                        Text("\(packPulls.count) cards")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Text(setAndProduct)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(14)
            .background(Color.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 11))
        }
    }

    private func makePullStacks(_ packPulls: [PackPull]) -> [PackPullStack] {
        var orderedKeys: [String] = []
        var grouped: [String: [PackPull]] = [:]

        for pull in packPulls {
            let printingIdentity = pull.printing.scryfallID
                ?? "\(pull.printing.setCode):\(pull.printing.cardNumber):\(pull.card.name)"
            let finish = pull.isEtched ? "etched" : (pull.isFoil ? "foil" : "nonfoil")
            let key = "\(printingIdentity)|\(finish)"
            if grouped[key] == nil {
                orderedKeys.append(key)
                grouped[key] = []
            }
            grouped[key, default: []].append(pull)
        }

        return orderedKeys.compactMap { key in
            guard let groupedPulls = grouped[key], let first = groupedPulls.first else { return nil }
            return PackPullStack(
                id: key,
                representative: first,
                pullIDs: groupedPulls.map(\.id)
            )
        }
    }

    private func packGrid(_ packPulls: [PackPull]) -> some View {
        let stacks = makePullStacks(packPulls)
        let grid = LazyVGrid(
            columns: Array(repeating: GridItem(.flexible(), spacing: 14), count: 5),
            alignment: .leading,
            spacing: 16
        ) {
            ForEach(stacks) { stack in
                PackPullCard(
                    pull: stack.representative,
                    copyCount: stack.copyCount,
                    isRevealed: Binding(
                        get: { stack.pullIDs.allSatisfy { revealedPullIDs.contains($0) } },
                        set: { revealed in
                            if revealed { revealedPullIDs.formUnion(stack.pullIDs) }
                            else { revealedPullIDs.subtract(stack.pullIDs) }
                        }
                    )
                )
            }
        }

        return Group {
            if stacks.count > 15 {
                ScrollView(.vertical) {
                    grid
                        .padding(.trailing, 4)
                }
                .frame(height: 1180)
                .overlay(alignment: .bottom) {
                    LinearGradient(
                        colors: [.clear, Color(NSColor.windowBackgroundColor).opacity(0.72)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .frame(height: 18)
                    .allowsHitTesting(false)
                }
            } else {
                grid
            }
        }
    }

    private func openPack() {
        guard let selectedSet, !isOpeningPack else { return }
        isOpeningPack = true
        openingError = nil
        Task {
            do {
                let nextPackNumber = packCount + 1
                let newPulls = try await model.openBoosterPack(
                    for: selectedSet.code,
                    productKey: selectedProductKey,
                    packNumber: nextPackNumber
                )
                withAnimation(.spring(response: 0.5, dampingFraction: 0.78)) {
                    pulls.append(contentsOf: newPulls)
                    packCount = nextPackNumber
                    isOpeningPack = false
                    expandedOlderPacks.remove(nextPackNumber)
                }
            } catch {
                openingError = error.localizedDescription
                isOpeningPack = false
            }
        }
    }
}

private struct FoilShineOverlay: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isTwinkling = false

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                LinearGradient(
                    colors: [
                        Color.pink.opacity(0.16),
                        Color.purple.opacity(0.12),
                        Color.pink.opacity(0.10),
                        Color.white.opacity(0.06)
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )

                // Stationary, diffuse highlights brighten and dim in place.
                // They change only in color intensity, never shape or position.
                glint(size: 34, delay: 0.00, duration: 1.05)
                    .position(x: geometry.size.width * 0.17, y: geometry.size.height * 0.16)
                glint(size: 29, delay: 0.32, duration: 0.82)
                    .position(x: geometry.size.width * 0.78, y: geometry.size.height * 0.21)
                glint(size: 42, delay: 0.58, duration: 1.18)
                    .position(x: geometry.size.width * 0.55, y: geometry.size.height * 0.49)
                glint(size: 34, delay: 0.18, duration: 0.92)
                    .position(x: geometry.size.width * 0.22, y: geometry.size.height * 0.72)
                glint(size: 39, delay: 0.46, duration: 1.12)
                    .position(x: geometry.size.width * 0.84, y: geometry.size.height * 0.82)
                glint(size: 27, delay: 0.22, duration: 0.88)
                    .position(x: geometry.size.width * 0.40, y: geometry.size.height * 0.27)
                glint(size: 24, delay: 0.67, duration: 1.02)
                    .position(x: geometry.size.width * 0.69, y: geometry.size.height * 0.66)
                glint(size: 29, delay: 0.43, duration: 0.96)
                    .position(x: geometry.size.width * 0.11, y: geometry.size.height * 0.48)
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
            .clipped()
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onAppear {
            guard !reduceMotion else { return }
            isTwinkling = true
        }
    }

    private func glint(
        size: CGFloat,
        delay: Double,
        duration: Double
    ) -> some View {
        Circle()
            .fill(
                RadialGradient(
                    colors: [
                        Color.white.opacity(isTwinkling ? 0.76 : 0.16),
                        Color.pink.opacity(isTwinkling ? 0.52 : 0.10),
                        Color.purple.opacity(isTwinkling ? 0.24 : 0.06),
                        .clear
                    ],
                    center: .center,
                    startRadius: 0,
                    endRadius: size * 0.5
                )
            )
            .frame(width: size, height: size)
            .blur(radius: size * 0.12)
            .opacity(reduceMotion ? 0.45 : 1)
            .blendMode(.screen)
            .animation(
                .easeInOut(duration: duration)
                    .repeatForever(autoreverses: true)
                    .delay(delay),
                value: isTwinkling
            )
    }
}
private struct PackPullStack: Identifiable {
    let id: String
    let representative: PackPull
    let pullIDs: [UUID]

    var copyCount: Int { pullIDs.count }
}

private struct PackPullCard: View {
    let pull: PackPull
    let copyCount: Int
    @Binding var isRevealed: Bool

    private var printingID: PrintingID {
        CardImageIdentity.printingID(
            cardName: pull.card.name,
            setCode: pull.printing.setCode,
            collectorNumber: pull.printing.cardNumber,
            artworkID: pull.printing.scryfallID ?? pull.printing.imageURLOverride?.absoluteString
        )
    }

    private var frontFace: some View {
        Group {
            if let url = pull.printing.scryfallImageURL {
                RemoteCardArtwork(
                    url: url,
                    printingID: printingID,
                    width: 155,
                    height: 217,
                    priority: .browserVisible
                )
            } else {
                RoundedRectangle(cornerRadius: 9)
                    .fill(Color.secondary.opacity(0.12))
                    .overlay(Text("Artwork unavailable").font(.caption2))
                    .frame(width: 155, height: 217)
            }
        }
        .overlay {
            if pull.isFoil && !pull.isEtched {
                FoilShineOverlay()
            }
        }
        // Counter-rotate the card face so its artwork reads correctly after
        // the card stack performs its 180-degree reveal animation.
        .rotation3DEffect(.degrees(180), axis: (x: 0, y: 1, z: 0))
    }

    private var cardFaces: some View {
        ZStack {
            if copyCount >= 3 {
                MTGCardBack()
                    .frame(width: 155, height: 217)
                    .offset(x: 8, y: -8)
                    .opacity(0.72)
            }
            if copyCount >= 2 {
                MTGCardBack()
                    .frame(width: 155, height: 217)
                    .offset(x: 4, y: -4)
                    .opacity(0.88)
            }

            Group {
                if isRevealed {
                    frontFace
                } else {
                    MTGCardBack()
                        .frame(width: 155, height: 217)
                        .overlay {
                            Button {
                                withAnimation(.spring(response: 0.5, dampingFraction: 0.78)) {
                                    isRevealed = true
                                }
                            } label: {
                                Text("Reveal")
                                    .font(.headline.weight(.semibold))
                                    .padding(.horizontal, 17)
                                    .padding(.vertical, 8)
                                    .background(.black.opacity(0.72), in: Capsule())
                                    .foregroundStyle(.white)
                            }
                            .buttonStyle(.plain)
                        }
                }
            }
            .zIndex(1)
        }
        .frame(width: 175, height: 235)
        .clipShape(RoundedRectangle(cornerRadius: 9))
        .rotation3DEffect(.degrees(isRevealed ? 180 : 0), axis: (x: 0, y: 1, z: 0))
        .animation(.easeInOut(duration: 0.42), value: isRevealed)
    }

    private var copyCountBadge: some View {
        Text("×\(copyCount)")
            .font(.caption.weight(.bold).monospacedDigit())
            .foregroundStyle(.white)
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(.black.opacity(0.82), in: Capsule())
            .overlay(Capsule().stroke(.white.opacity(0.5), lineWidth: 0.8))
    }

    var body: some View {
        VStack(alignment: .center, spacing: 8) {
            // Keep the multiplicity badge outside the rotating face layer.
            // It remains upright and readable throughout the flip animation.
            cardFaces
                .overlay(alignment: .topTrailing) {
                    if copyCount > 1 {
                        copyCountBadge
                            .offset(x: -1, y: 1)
                            .zIndex(2)
                    }
                }

            if isRevealed {
                Text(pull.card.name)
                    .font(.system(size: 12, weight: .semibold))
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity, alignment: .center)

                if pull.isEtched {
                    Label("ETCHED", systemImage: "sparkles")
                        .font(.system(size: 8, weight: .bold))
                        .tracking(0.6)
                        .foregroundStyle(.white)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(
                            LinearGradient(
                                colors: [
                                    Color.purple.opacity(0.96),
                                    Color.indigo.opacity(0.84)
                                ],
                                startPoint: .leading,
                                endPoint: .trailing
                            ),
                            in: Capsule()
                        )
                        .frame(maxWidth: .infinity, alignment: .center)
                } else if pull.isFoil {
                    Label("FOIL", systemImage: "sparkles")
                        .font(.system(size: 8, weight: .bold))
                        .tracking(0.6)
                        .foregroundStyle(.white)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(
                            LinearGradient(
                                colors: [
                                    Color.pink.opacity(0.98),
                                    Color.pink.opacity(0.78),
                                    Color.purple.opacity(0.9)
                                ],
                                startPoint: .leading,
                                endPoint: .trailing
                            ),
                            in: Capsule()
                        )
                        .frame(maxWidth: .infinity, alignment: .center)
                }

                Text(pull.rarity.capitalized)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .center)

                HStack(spacing: 5) {
                    Text(pull.printing.setCode.uppercased())
                    Text("·")
                    Text("#\(pull.printing.cardNumber)")
                }
                .font(.system(size: 9, weight: .medium, design: .monospaced))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .center)

                if let pullProbability = pull.pullProbability {
                    Text("\(pull.probabilityIsApproximate ? "Approx. " : "")\(String(format: "%.3g%%", pullProbability * 100)) \(pull.probabilityContext)")
                        .font(.caption2.weight(.medium).monospacedDigit())
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: .infinity, alignment: .center)
                }
            } else {
                Text("Face down")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .center)

                Text("Reveal to see the exact printing and rarity.")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity, alignment: .center)
            }
        }
        .frame(width: 175)
        .padding(.vertical, 10)
        .background(Color.secondary.opacity(0.055), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.secondary.opacity(0.14), lineWidth: 1))
    }
}

private struct MTGCardBack: View {
    private let cardBackURL = URL(string: "https://cards.scryfall.io/back.png")!
    private var printingID: PrintingID {
        CardImageIdentity.printingID(
            cardName: "Magic: The Gathering Standard Card Back",
            setCode: "MTG",
            collectorNumber: "BACK",
            artworkID: "scryfall-standard-card-back"
        )
    }

    var body: some View {
        RemoteCardArtwork(
            url: cardBackURL,
            printingID: printingID,
            width: 155,
            height: 217,
            priority: .browserVisible
        )
        .clipShape(RoundedRectangle(cornerRadius: 9))
    }
}

private struct PackCollectionSaveSheet: View {
    @ObservedObject var model: DeckAppModel
    let pulls: [PackPull]

    @Environment(\.dismiss) private var dismiss
    @State private var destination = "existing"
    @State private var selectedCollectionID: UUID?
    @State private var newCollectionName = "Booster Pulls"
    @State private var saveError: String?
    @State private var selectedPackNumbers: Set<Int>

    private var packNumbers: [Int] {
        Set(pulls.map(\.packNumber)).sorted()
    }

    init(model: DeckAppModel, pulls: [PackPull]) {
        self.model = model
        self.pulls = pulls
        _selectedPackNumbers = State(initialValue: Set(pulls.map(\.packNumber)))
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Save to", selection: $destination) {
                        Text("Existing collection").tag("existing")
                        Text("New collection").tag("new")
                    }
                    .pickerStyle(.segmented)

                    if destination == "existing" {
                        if model.collections.isEmpty {
                            ContentUnavailableView(
                                "No collections yet",
                                systemImage: "rectangle.stack",
                                description: Text("Switch to New Collection to create one for these pulls.")
                            )
                            .frame(minHeight: 110)
                        } else {
                            Picker("Collection", selection: $selectedCollectionID) {
                                ForEach(model.collections) { collection in
                                    Text(collection.name).tag(collection.id as UUID?)
                                }
                            }
                        }
                    } else {
                        TextField("Collection name", text: $newCollectionName)
                    }
                } header: {
                    Text("Destination")
                        .padding(.top, 12)
                }

                Section("Select complete pulls · \(selectedPackNumbers.count) of \(packNumbers.count)") {
                    HStack {
                        Button("Select All") { selectedPackNumbers = Set(packNumbers) }
                            .buttonStyle(.borderless)
                        Spacer()
                        Button("Clear") { selectedPackNumbers.removeAll() }
                            .buttonStyle(.borderless)
                    }

                    ScrollView(.vertical) {
                        LazyVStack(alignment: .leading, spacing: 8) {
                            ForEach(packNumbers, id: \.self) { packNumber in
                                let packPulls = pulls.filter { $0.packNumber == packNumber }
                                let first = packPulls.first
                                Toggle(isOn: Binding(
                                    get: { selectedPackNumbers.contains(packNumber) },
                                    set: { selected in
                                        if selected { selectedPackNumbers.insert(packNumber) }
                                        else { selectedPackNumbers.remove(packNumber) }
                                    }
                                )) {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text("Pull #\(packNumber) · \(first?.packSetName ?? "Unknown set")")
                                            .font(.subheadline.weight(.semibold))
                                        Text("\(first?.productName ?? "Booster") · \(packPulls.count) cards · all cards in this pull")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                .padding(.vertical, 3)
                            }
                        }
                    }
                    .frame(minHeight: 170, maxHeight: 380)
                }

                if let saveError {
                    Text(saveError).font(.caption).foregroundStyle(.red)
                }
            }
            .navigationTitle("Add Pulls to Collection")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Add Selected Pulls", action: save)
                        .disabled(selectedPackNumbers.isEmpty || (destination == "existing" && selectedCollectionID == nil))
                }
            }
        }
        .frame(width: 740, height: 680)
        .onAppear {
            selectedCollectionID = model.collections.first?.id
            if model.collections.isEmpty { destination = "new" }
        }
    }

    private func save() {
        let selectedPulls = pulls.filter { selectedPackNumbers.contains($0.packNumber) }
        guard !selectedPulls.isEmpty else { return }
        let collectionID: UUID
        if destination == "existing" {
            guard let selectedCollectionID else { return }
            collectionID = selectedCollectionID
        } else {
            guard let createdID = model.createCollection(named: newCollectionName) else {
                saveError = model.collectionPersistenceError ?? "Could not create the collection."
                return
            }
            collectionID = createdID
        }

        model.addPackPulls(selectedPulls, toCollectionID: collectionID)
        if let error = model.collectionPersistenceError {
            saveError = error
            return
        }
        dismiss()
    }
}

private struct CollectionSaveToast: View {
    let message: String

    var body: some View {
        Label(message, systemImage: "checkmark.circle.fill")
            .font(.caption.weight(.medium))
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(.regularMaterial, in: Capsule())
            .overlay(Capsule().stroke(Color.secondary.opacity(0.18), lineWidth: 1))
            .shadow(color: .black.opacity(0.10), radius: 5, y: 2)
    }
}

// MARK: - Home Screen

struct ContentView: View {
    @ObservedObject var model: DeckAppModel
    let sessionController: XMageSessionController

    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(spacing: 38) {
            Text("XMage")
                .font(.system(size: 44, weight: .bold, design: .rounded))
                .accessibilityAddTraits(.isHeader)

            HStack(spacing: 14) {
                Button {
                    openWindow(id: "deck-builder")
                } label: {
                    Label("Open Deck Builder", systemImage: "square.grid.2x2")
                        .frame(maxWidth: .infinity)
                        .frame(height: 46)
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
                .disabled(model.isLoadingCards || model.cardCount == 0)
                .help(model.loadError ?? (model.isLoadingCards
                    ? "Loading the card database"
                    : "Open the deck builder"))

                Button {
                    openWindow(id: "collections")
                } label: {
                    Label("Collections", systemImage: "rectangle.stack")
                        .frame(maxWidth: .infinity)
                        .frame(height: 46)
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
                .help("Create and manage card collections")

                Button {
                    openWindow(id: "pack-opener")
                } label: {
                    Label("Card Pack Opener", systemImage: "gift.fill")
                        .frame(maxWidth: .infinity)
                        .frame(height: 46)
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
                .help("Open booster packs and save the pulls to a collection")

                XMageConnectionStatusButton(status: sessionController.status) {
                    openWindow(id: "xmage-network")
                }
                .controlSize(.large)
                .frame(maxWidth: .infinity)
            }
            .frame(maxWidth: 940)
        }
        .padding(48)
        .frame(minWidth: 820, minHeight: 420)
        .task {
            guard model.cardCount == 0,
                  model.isLoadingCards else {
                return
            }

            do {
                try await model.loadDatabase()
                model.isLoadingCards = false
            } catch {
                model.loadError = error.localizedDescription
                model.isLoadingCards = false
            }
        }
    }
}

struct CollectionsWindow: View {
    @ObservedObject var model: DeckAppModel
    @State private var selectedCollectionID: UUID?
    @State private var showingDeleteConfirmation = false

    private var selectedCollection: CardCollection? {
        model.collection(id: selectedCollectionID)
    }

    var body: some View {
        NavigationSplitView {
            VStack(spacing: 0) {
                HStack {
                    Text("My Collections")
                        .font(.headline)
                    Spacer()
                    Button {
                        selectedCollectionID = model.createCollection()
                    } label: {
                        Image(systemName: "plus")
                    }
                    .buttonStyle(.borderless)
                    .help("Create a collection")
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)

                List(selection: $selectedCollectionID) {
                    ForEach(model.collections) { collection in
                        HStack(spacing: 8) {
                            Image(systemName: "rectangle.stack")
                                .foregroundStyle(.secondary)
                            Text(collection.name)
                                .lineLimit(1)
                            Spacer(minLength: 4)
                            Text("\(collection.cardCount)")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        .tag(collection.id as UUID?)
                        .contextMenu {
                            Button(role: .destructive) {
                                selectedCollectionID = collection.id
                                showingDeleteConfirmation = true
                            } label: {
                                Label("Delete Collection", systemImage: "trash")
                            }
                        }
                    }
                }
                .listStyle(.sidebar)
            }
            .navigationSplitViewColumnWidth(min: 190, ideal: 230)
        } detail: {
            Group {
                if let collection = selectedCollection {
                    CollectionDeckBuilderEditor(
                        model: model,
                        collectionID: collection.id,
                        onDelete: { showingDeleteConfirmation = true }
                    )
                } else {
                    ContentUnavailableView(
                        "No Collection Selected",
                        systemImage: "rectangle.stack",
                        description: Text("Create a collection to organize cards and filter your card searches.")
                    )
                }
            }
        }
        .frame(minWidth: 1120, minHeight: 760)
        .overlay(alignment: .top) {
            if model.collectionSaveNotification != nil {
                CollectionSaveToast(message: model.collectionSaveNotification ?? "Saved")
                    .padding(.top, 8)
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .zIndex(10)
            }
        }
        .onAppear {
            if selectedCollectionID == nil {
                selectedCollectionID = model.collections.first?.id
            }
            // Collections is a dedicated workspace. Enter macOS full-screen when
            // the window is first opened, without repeatedly toggling on selection.
            DispatchQueue.main.async {
                guard let window = NSApp.windows.first(where: { $0.title == "Collections" }),
                      !window.styleMask.contains(.fullScreen) else { return }
                window.toggleFullScreen(nil)
            }
        }
        .onChange(of: selectedCollectionID) { _, _ in
            model.collectionSearchQuery = ""
            model.collectionSearchResults = []
            model.collectionSearchError = nil
            model.resetSearchText()
            model.isFullSearchMode = false
            model.selectedCollectionFilterID = nil
            model.refreshSearchResults()
        }
        .confirmationDialog(
            "Delete this collection?",
            isPresented: $showingDeleteConfirmation,
            titleVisibility: .visible
        ) {
            Button("Delete Collection", role: .destructive) {
                guard let id = selectedCollectionID else { return }
                model.deleteCollection(id: id)
                selectedCollectionID = model.collections.first?.id
            }
        } message: {
            Text("Cards in the collection will not be deleted from the card database or from any deck.")
        }
    }
}

private struct CollectionDeckBuilderEditor: View {
    @ObservedObject var model: DeckAppModel
    let collectionID: UUID
    let onDelete: () -> Void

    @State private var selectedCards: [SelectedCard] = []
    @State private var quantityDrafts: [UUID: String] = [:]
    @State private var collectionName = ""
    @State private var hasLoadedCollection = false
    @State private var loadError: String?
    @State private var loadWarning: String?
    @State private var preservedCardNames: [String] = []
    @State private var collectionSaveMessage: String?

    private var selectedCardsBinding: Binding<[SelectedCard]> {
        Binding(
            get: { selectedCards },
            set: { newCards in
                selectedCards = newCards
                guard hasLoadedCollection else { return }
                model.updateCollectionCards(
                    id: collectionID,
                    selectedCards: newCards,
                    preservingCardNames: preservedCardNames
                )
            }
        )
    }

    private var collectionNameBinding: Binding<String> {
        Binding(
            get: { collectionName },
            set: { collectionName = $0 }
        )
    }

    private func saveCollection() {
        let saved = model.saveCollection(
            id: collectionID,
            name: collectionName,
            selectedCards: selectedCards,
            preservingCardNames: preservedCardNames
        )
        if saved {
            collectionName = model.collection(id: collectionID)?.name ?? collectionName
            collectionSaveMessage = "Saved"
        } else {
            collectionName = model.collection(id: collectionID)?.name ?? collectionName
            collectionSaveMessage = model.collectionPersistenceError ?? "Could not save collection."
        }
    }

    var body: some View {
        Group {
            if let loadError {
                ContentUnavailableView(
                    "Could Not Open Collection",
                    systemImage: "exclamationmark.triangle",
                    description: Text(loadError)
                )
            } else if !hasLoadedCollection {
                ProgressView("Loading collection...")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                VStack(spacing: 0) {
                    if let loadWarning {
                        Label(loadWarning, systemImage: "exclamationmark.triangle")
                            .font(.caption)
                            .foregroundStyle(.orange)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 18)
                            .padding(.top, 10)
                    }

                    DeckBuilderView(
                        model: model,
                        selectedCards: selectedCardsBinding,
                        deckName: collectionNameBinding,
                        quantityDrafts: $quantityDrafts,
                        searchText: $model.searchText,
                        isFullSearchMode: $model.isFullSearchMode,
                        quickSearchResults: model.quickSearchResults,
                        isSearching: model.isSearching,
                        lookupCard: { name in try await model.card(named: name) },
                        isCollectionMode: true
                    )
                }
            }
        }
        .frame(minWidth: 1120, minHeight: 760)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button(action: saveCollection) {
                    Label("Save", systemImage: "square.and.arrow.down")
                }
                .disabled(!hasLoadedCollection)
                .help("Save this collection and its current name")
            }
            ToolbarItem(placement: .automatic) {
                if let collectionSaveMessage {
                    Text(collectionSaveMessage)
                        .font(.caption)
                        .foregroundStyle(collectionSaveMessage == "Saved" ? Color.secondary : Color.red)
                }
            }
            ToolbarItem(placement: .automatic) {
                Button(role: .destructive, action: onDelete) {
                    Label("Delete Collection", systemImage: "trash")
                }
                .help("Delete this collection")
            }
        }
        .task(id: collectionID) {
            await loadCollection()
        }
        .task(id: collectionName) {
            guard hasLoadedCollection else { return }
            let requestedName = collectionName
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled, hasLoadedCollection, collectionName == requestedName else { return }
            guard model.collection(id: collectionID)?.name != requestedName else { return }
            if model.renameCollection(id: collectionID, to: requestedName) {
                collectionSaveMessage = "Saved"
            } else {
                collectionSaveMessage = model.collectionPersistenceError ?? "Could not save collection."
            }
        }
    }

    @MainActor
    private func loadCollection() async {
        hasLoadedCollection = false
        loadError = nil
        loadWarning = nil
        model.selectedCollectionFilterID = nil
        model.resetSearchText()
        model.isFullSearchMode = false

        do {
            try await model.loadDatabase()
        } catch {
            loadError = error.localizedDescription
            return
        }

        guard let collection = model.collection(id: collectionID) else {
            loadError = "This collection no longer exists."
            return
        }

        collectionName = collection.name
        let selectedNameKeys = Set(
            collection.cardSelections.map { CardCollection.normalizedCardName($0.cardName) }
        )
        let legacySelections = collection.cardNames
            .filter { !selectedNameKeys.contains(CardCollection.normalizedCardName($0)) }
            .map { CollectionCardSelection(cardName: $0) }
        let storedSelections = collection.cardSelections + legacySelections

        var resolvedCards: [SelectedCard] = []
        var unresolvedNames: [String] = []

        for stored in storedSelections {
            guard !Task.isCancelled else { return }
            do {
                guard let card = try await model.card(named: stored.cardName) else {
                    unresolvedNames.append(stored.cardName)
                    continue
                }
                let printings = card.selectablePrintings
                let selectedPrinting = printings.first {
                    $0.setCode.caseInsensitiveCompare(stored.setCode) == .orderedSame
                        && $0.cardNumber.caseInsensitiveCompare(stored.cardNumber) == .orderedSame
                } ?? printings.first {
                    $0.setCode.caseInsensitiveCompare(stored.setCode) == .orderedSame
                } ?? printings.first

                resolvedCards.append(
                    SelectedCard(
                        card: card,
                        quantity: stored.quantity,
                        selectedSet: selectedPrinting?.setCode ?? stored.setCode,
                        selectedCardNumber: selectedPrinting?.cardNumber ?? stored.cardNumber
                    )
                )
            } catch {
                unresolvedNames.append(stored.cardName)
            }
        }

        guard !Task.isCancelled else { return }
        selectedCards = resolvedCards
        quantityDrafts = Dictionary(
            uniqueKeysWithValues: resolvedCards.map { ($0.id, String($0.quantity)) }
        )
        preservedCardNames = unresolvedNames
        hasLoadedCollection = true

        if !unresolvedNames.isEmpty {
            loadWarning = "Could not load card data for: \(unresolvedNames.joined(separator: ", ")). Those entries remain saved and can still match the collection filter."
        }
        if !resolvedCards.isEmpty && collection.cardSelections.isEmpty {
            model.updateCollectionCards(
                id: collectionID,
                selectedCards: resolvedCards,
                preservingCardNames: unresolvedNames
            )
        } else if !resolvedCards.isEmpty && !legacySelections.isEmpty {
            model.updateCollectionCards(
                id: collectionID,
                selectedCards: resolvedCards,
                preservingCardNames: unresolvedNames
            )
        }

        model.refreshSearchResults()
    }
}

enum DeckCardDisplayMode: String, CaseIterable, Identifiable {
  case text
  case imageGrid
  case imageStacks
  case imageStacksSplit

  var id: String { rawValue }

  var title: String {
    switch self {
    case .text: return "Text"
    case .imageGrid: return "Grid"
    case .imageStacks: return "Stacks"
    case .imageStacksSplit: return "Split"
    }
  }
}

private struct DeckCardDisplayItem: Identifiable {
  let selectedCard: SelectedCard
  let quantity: Int

  var id: String {
    "\(selectedCard.card.id.lowercased())|\(selectedCard.selectedSet.lowercased())|\(selectedCard.selectedCardNumber.lowercased())"
  }
}

// MARK: - Deck Builder Window

struct DeckBuilderWindowHost: View {
    @ObservedObject var model: DeckAppModel
    let sessionController: XMageSessionController
    let deckSubmission: XMageDeckSubmissionModel
    @Environment(\.openWindow) private var openWindow
    @State private var showingLobby = false

    private var deckSubmissionSignature: String {
        var rows = [model.deckName]
        rows.append(contentsOf: model.selectedCards.map { selectedCard in
            [
                selectedCard.id.uuidString,
                selectedCard.card.name,
                String(selectedCard.quantity),
                selectedCard.selectedSet,
                selectedCard.selectedCardNumber,
                selectedCard.isSideboard ? "sideboard" : "main",
                selectedCard.isCommander ? "commander" : "regular"
            ].joined(separator: "|")
        })
        return rows.joined(separator: "\n")
    }

    @MainActor
    private func updateDeckSubmission() {
        let mainDeck = model.selectedCards
            .filter { !$0.isSideboard }
            .map { selectedCard in
                XMageDeckCardEntry(
                    amount: selectedCard.quantity,
                    cardName: selectedCard.card.name,
                    setCode: selectedCard.selectedSet,
                    cardNumber: selectedCard.selectedCardNumber
                )
            }
        let sideboard = model.selectedCards
            .filter(\.isSideboard)
            .map { selectedCard in
                XMageDeckCardEntry(
                    amount: selectedCard.quantity,
                    cardName: selectedCard.card.name,
                    setCode: selectedCard.selectedSet,
                    cardNumber: selectedCard.selectedCardNumber
                )
            }
        deckSubmission.update(
            deckName: model.deckName,
            mainDeck: mainDeck,
            sideboard: sideboard
        )
    }

    var body: some View {
        DeckBuilderView(
            model: model,
            selectedCards: $model.selectedCards,
            deckName: $model.deckName,
            quantityDrafts: $model.quantityDrafts,
            searchText: $model.searchText,
            isFullSearchMode: $model.isFullSearchMode,
            quickSearchResults: model.quickSearchResults,
            isSearching: model.isSearching,
            lookupCard: { name in try await model.card(named: name) },
            isCollectionMode: false
        )
        .background(InitialWindowSizer())
        .onAppear {
            updateDeckSubmission()
        }
        .onChange(of: deckSubmissionSignature) { _, _ in
            updateDeckSubmission()
        }
        .toolbar {
            ToolbarItem(placement: .automatic) {
                Button {
                    openWindow(id: "battlefield-preview")
                } label: {
                    Label("Battlefield Preview", systemImage: "rectangle.on.rectangle")
                }
                .help("Open the read-only battlefield view preview")
            }
            ToolbarItem(placement: .automatic) {
                Button {
                    showingLobby = true
                } label: {
                    Label("XMage Lobby", systemImage: "person.3")
                }
                .help("Browse, create, join, or watch XMage tables")
            }
            ToolbarItem(placement: .primaryAction) {
                XMageConnectionStatusButton(status: sessionController.status) {
                    openWindow(id: "xmage-network")
                }
            }
        }
        .sheet(isPresented: $showingLobby) {
            NavigationStack {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        XMageGamePromptResponseView(controller: sessionController)
                        XMageLobbyTablesView(
                            controller: sessionController,
                            status: sessionController.status,
                            deckSubmission: deckSubmission
                        )
                    }
                    .padding()
                }
                .navigationTitle("XMage Lobby")
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") {
                            showingLobby = false
                        }
                    }
                }
            }
            .frame(minWidth: 560, minHeight: 620)
        }
    }
}

private struct XMageConnectionStatusButton: View {
    @ObservedObject var status: XMageSessionStatus
    let action: () -> Void

    private var title: String {
        if status.isConnected {
            return "XMage Connected"
        }
        return status.isConnecting ? "Connecting..." : "Connect to XMage"
    }

    private var symbol: String {
        if status.isConnected {
            return "checkmark.circle.fill"
        }
        return status.isConnecting ? "arrow.triangle.2.circlepath" : "network"
    }

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .foregroundStyle(status.isConnected ? Color.green : Color.primary)
                .frame(maxWidth: .infinity)
                .frame(height: 46)
        }
        .buttonStyle(.borderedProminent)
        .tint(.blue)
        .help(status.lastError ?? (status.isConnected
            ? "XMage session is connected"
            : "Open the XMage connection window"))
    }
}

struct CardSearchWindowView: View {
    @ObservedObject var model: DeckAppModel
    @Binding var selectedCards: [SelectedCard]
    @Binding var quantityDrafts: [UUID: String]
    let isCollectionMode: Bool
    let onDone: () -> Void

    @Environment(\.openWindow) private var openWindow
    @State private var searchQuantityDrafts: [String: String] = [:]

    private let columns = [GridItem(.adaptive(minimum: 175, maximum: 220), spacing: 16)]

    private var searchFilter: CardSearchFilter {
        CardSearchFilter(query: model.submittedSearchText)
    }

    private func printings(_ card: Card) -> [CardPrinting] {
        let availablePrintings = card.selectablePrintings.isEmpty ? card.printings : card.selectablePrintings
        let matchedIDs = Set(searchFilter.matchingPrintings(availablePrintings.map {
            CardSearchPrinting(
                setCode: $0.setCode,
                cardNumber: $0.cardNumber,
                rarity: $0.rarity
            )
        }).map { "\($0.setCode):\($0.cardNumber)" })
        return availablePrintings.filter {
            matchedIDs.contains("\($0.setCode):\($0.cardNumber)")
        }
    }

    private var queryFilterCount: Int {
        ScryfallSearchQueryParser.terms(in: model.searchText)
            .filter { $0.field != "name" }
            .count
    }

    private var quickSearchRequiresFullSearch: Bool {
        let query = model.submittedSearchText
        let terms = ScryfallSearchQueryParser.terms(in: query)
        return model.selectedCollectionFilter == nil
            && (terms.contains { $0.field != "name" || $0.comparison != ":" }
                || ScryfallSearchQueryParser.containsDisjunction(in: query)
                || query.contains("(")
                || query.contains(")"))
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                TextField("Search \(model.cardCount) cards using Scryfall syntax...", text: $model.searchText)
                    .textFieldStyle(.roundedBorder)
                    .font(.title3)
                    .onSubmit {
                        model.submitSearch()
                    }

                Button {
                    openWindow(id: "scryfall-search-filters")
                } label: {
                    Label(
                        queryFilterCount == 0 ? "Filters" : "Filters (\(queryFilterCount))",
                        systemImage: "slider.horizontal.3"
                    )
                }
                .buttonStyle(.bordered)
                .help("Open the Scryfall filter builder")

                if !isCollectionMode {
                    Menu {
                        Button {
                            model.selectedCollectionFilterID = nil
                        } label: {
                            Label(
                                "All Cards",
                                systemImage: model.selectedCollectionFilterID == nil ? "checkmark.circle.fill" : "circle"
                            )
                        }
                        if !model.collections.isEmpty {
                            Divider()
                            ForEach(model.collections) { collection in
                                Button {
                                    model.selectedCollectionFilterID = collection.id
                                } label: {
                                    Label(
                                        collection.name,
                                        systemImage: model.selectedCollectionFilterID == collection.id
                                            ? "checkmark.circle.fill"
                                            : "circle"
                                    )
                                }
                            }
                        }
                    } label: {
                        Label(
                            model.selectedCollectionFilter?.name ?? "Collection Filter",
                            systemImage: "line.3.horizontal.decrease.circle"
                        )
                    }
                    .menuStyle(.borderlessButton)
                    .help("Show only cards that belong to a collection")
    
                    }

                Button(isCollectionMode ? "Back to Collection" : "Back to Deck", action: onDone)
                    .keyboardShortcut(.cancelAction)
            }
            .padding(16)

            if model.searchText != model.submittedSearchText {
                HStack(spacing: 6) {
                    Image(systemName: "return")
                    Text("Press Return to apply the edited search.")
                    Spacer()
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 16)
                .padding(.bottom, 8)
            }

            Divider()

            if model.isFullSearchMode {
                fullResults
            } else {
                quickResults
            }
        }
        .frame(
            minWidth: isCollectionMode
                ? (model.isFullSearchMode ? 1120 : 1020)
                : (model.isFullSearchMode ? 1000 : 620),
            minHeight: model.isFullSearchMode ? 680 : 450
        )
        .background(Color(nsColor: .windowBackgroundColor))
        .onAppear {
            model.refreshSearchResults()
        }
        .onChange(of: model.isFullSearchMode) { _, _ in
            model.refreshSearchResults()
        }
        .onChange(of: model.selectedCollectionFilterID) { _, _ in
            model.refreshSearchResults()
        }
    }

    private var quickResults: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Quick Add").font(.title2.weight(.semibold))
                Spacer()
                Text("\(selectedCards.reduce(0) { $0 + $1.quantity }) cards in \(isCollectionMode ? "collection" : "deck")")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 16)
            .padding(.top, 12)

            if model.submittedSearchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                && model.selectedCollectionFilter == nil {
                ContentUnavailableView(
                    "Search for a card",
                    systemImage: "magnifyingglass",
                    description: Text("Type a card name or add Scryfall filters. Press Return for full search results.")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if model.isSearching && model.quickSearchResults.isEmpty {
                ProgressView(model.selectedCollectionFilter == nil
                    ? "Searching card database..."
                    : "Searching collection...")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let searchError = model.searchError {
                ContentUnavailableView(
                    "Search failed",
                    systemImage: "exclamationmark.triangle",
                    description: Text(searchError)
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if quickSearchRequiresFullSearch {
                ContentUnavailableView(
                    "Ready for Scryfall search",
                    systemImage: "arrow.turn.down.left",
                    description: Text("Press Return to run this query using Scryfall's full search syntax.")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if model.filteredQuickSearchResults.isEmpty {
                ContentUnavailableView(
                    model.selectedCollectionFilter == nil ? "No matching cards" : "No cards in this collection",
                    systemImage: "magnifyingglass",
                    description: Text(model.selectedCollectionFilter == nil
                        ? "Try another card name."
                        : "Try another search, or choose a different collection.")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 6) {
                        ForEach(Array(model.filteredQuickSearchResults.prefix(12))) { card in
                            quickRow(card)
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.bottom, 12)
                }
            }

            HStack {
                Text(isCollectionMode ? "Click a result to add it to this collection." : "Click a result to add one copy to the Main Deck.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Text("Press Return for full artwork")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 12)
        }
    }

    private func artworkReference(for card: Card) -> (url: URL, printingID: PrintingID)? {
        guard let printing = printings(card).first,
              let imageURL = printing.imageURLOverride
                ?? CardPrintingVisibility.imageURL(
                    cardName: card.name,
                    setCode: printing.setCode,
                    cardNumber: printing.cardNumber
                )
                ?? printing.scryfallImageURL else {
            return nil
        }

        return (
            url: imageURL,
            printingID: CardImageIdentity.printingID(
                cardName: card.name,
                setCode: printing.setCode,
                collectorNumber: printing.cardNumber
            )
        )
    }

    private func searchArtwork(
        for card: Card,
        width: CGFloat,
        height: CGFloat
    ) -> some View {
        Group {
            if let artwork = artworkReference(for: card) {
                RemoteCardArtwork(
                    url: artwork.url,
                    printingID: artwork.printingID,
                    width: width,
                    height: height
                )
            } else {
                ZStack {
                    RoundedRectangle(cornerRadius: 6)
                        .fill(Color.gray.opacity(0.12))
                    Image(systemName: "rectangle.portrait")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
                .frame(width: width, height: height)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 6))
    }

    private func quickRow(_ card: Card) -> some View {
        HStack(spacing: 12) {
            searchArtwork(for: card, width: 46, height: 64)

            Button {
                add(card)
            } label: {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Text(card.name)
                            .font(.headline)
                            .foregroundStyle(.primary)
                        if !card.manaCost.isEmpty {
                            ManaCostView(manaCost: card.manaCost, symbolSize: 15)
                        }
                    }

                    Text(card.typeLine)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)

                    if let printing = printings(card).first {
                        Text("\(printing.setCode) • \(CardSearchFilter.normalizedRarity(printing.rarity))")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            searchQuantityControl(for: card)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.gray.opacity(0.09))
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }

    private func searchQuantityKey(for card: Card) -> String {
        "main:\(card.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())"
    }

    private func selectedQuantity(for card: Card) -> Int {
        selectedCards
            .filter {
                $0.card.name.caseInsensitiveCompare(card.name) == .orderedSame
                    && !$0.isSideboard
                    && !$0.isCommander
            }
            .reduce(0) { $0 + $1.quantity }
    }

    private func searchQuantityBinding(for card: Card) -> Binding<String> {
        let key = searchQuantityKey(for: card)
        return Binding(
            get: {
                searchQuantityDrafts[key] ?? String(selectedQuantity(for: card))
            },
            set: { searchQuantityDrafts[key] = $0 }
        )
    }

    private func commitSearchQuantity(for card: Card) {
        let key = searchQuantityKey(for: card)
        guard let quantity = Int(searchQuantityDrafts[key] ?? ""), quantity >= 0 else {
            searchQuantityDrafts[key] = String(selectedQuantity(for: card))
            return
        }
        setSearchQuantity(quantity, for: card)
        searchQuantityDrafts[key] = String(selectedQuantity(for: card))
    }

    private func setSearchQuantity(_ quantity: Int, for card: Card) {
        guard quantity >= 0 else { return }

        let matchingIDs = selectedCards
            .filter {
                $0.card.name.caseInsensitiveCompare(card.name) == .orderedSame
                    && !$0.isSideboard
                    && !$0.isCommander
            }
            .map(\.id)

        let currentQuantity = matchingIDs.reduce(0) { total, id in
            total + (selectedCards.first(where: { $0.id == id })?.quantity ?? 0)
        }

        if quantity == 0 {
            let ids = Set(matchingIDs)
            selectedCards.removeAll { ids.contains($0.id) }
            for id in matchingIDs {
                quantityDrafts.removeValue(forKey: id)
            }
        } else if quantity > currentQuantity {
            let difference = quantity - currentQuantity
            if let firstID = matchingIDs.first,
               let firstIndex = selectedCards.firstIndex(where: { $0.id == firstID }) {
                selectedCards[firstIndex].quantity += difference
                quantityDrafts[firstID] = String(selectedCards[firstIndex].quantity)
            } else if let printing = printings(card).first {
                let item = SelectedCard(
                    card: card,
                    quantity: quantity,
                    selectedSet: printing.setCode,
                    selectedCardNumber: printing.cardNumber,
                    isSideboard: false
                )
                selectedCards.append(item)
                quantityDrafts[item.id] = String(quantity)
            }
        } else if quantity < currentQuantity {
            var remainingToRemove = currentQuantity - quantity
            for id in matchingIDs.reversed() where remainingToRemove > 0 {
                guard let index = selectedCards.firstIndex(where: { $0.id == id }) else {
                    continue
                }
                let removed = min(selectedCards[index].quantity, remainingToRemove)
                let updatedQuantity = selectedCards[index].quantity - removed
                remainingToRemove -= removed
                if updatedQuantity == 0 {
                    selectedCards.remove(at: index)
                    quantityDrafts.removeValue(forKey: id)
                } else {
                    selectedCards[index].quantity = updatedQuantity
                    quantityDrafts[id] = String(updatedQuantity)
                }
            }
        }

        searchQuantityDrafts[searchQuantityKey(for: card)] = String(selectedQuantity(for: card))
    }

    private func searchQuantityEditor(for card: Card) -> some View {
        let quantity = selectedQuantity(for: card)
        return HStack(spacing: 3) {
            Button {
                setSearchQuantity(quantity - 1, for: card)
            } label: {
                Image(systemName: "minus")
                    .font(.system(size: 9, weight: .bold))
                    .frame(width: 15, height: 17)
                    .padding(7)
                    .contentShape(Rectangle())
                    .padding(-7)
            }
            .buttonStyle(.plain)
            .disabled(quantity == 0)
            .opacity(quantity == 0 ? 0.35 : 1)

            TextField("0", text: searchQuantityBinding(for: card))
                .textFieldStyle(.plain)
                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                .multilineTextAlignment(.center)
                .frame(width: 28)
                .padding(.vertical, 2)
                .background(Color.primary.opacity(0.08))
                .clipShape(RoundedRectangle(cornerRadius: 3))
                .onSubmit {
                    commitSearchQuantity(for: card)
                }

            Button {
                setSearchQuantity(quantity + 1, for: card)
            } label: {
                Image(systemName: "plus")
                    .font(.system(size: 9, weight: .bold))
                    .frame(width: 15, height: 17)
                    .padding(7)
                    .contentShape(Rectangle())
                    .padding(-7)
            }
            .buttonStyle(.plain)
        }
        .foregroundStyle(.primary)
        .padding(.horizontal, 5)
        .padding(.vertical, 4)
        .background(.regularMaterial)
        .clipShape(RoundedRectangle(cornerRadius: 5))
    }

    private func searchQuantityControl(for card: Card) -> some View {
        let quantity = selectedQuantity(for: card)
        return Group {
            if quantity == 0 {
                Button {
                    add(card)
                } label: {
                    Image(systemName: "plus.circle.fill")
                        .font(.title2)
                        .foregroundStyle(.green)
                        .padding(3)
                        .background(.regularMaterial, in: Circle())
                }
                .buttonStyle(.plain)
                .help(isCollectionMode ? "Add one copy to this collection" : "Add one copy to the Main Deck")
            } else {
                searchQuantityEditor(for: card)
            }
        }
    }

    private var fullResults: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Search Results")
                    .font(.title2.weight(.semibold))
                Spacer()
                Text(model.selectedCollectionFilter == nil
                    ? "\(model.fullSearchResultCount) Scryfall matches"
                    : "\(model.fullSearchResultCount) cards in collection • \(model.fullSearchScannedCount) loaded")
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 16)
            .padding(.top, 12)

            if model.isSearching && model.fullSearchResults.isEmpty {
                ProgressView("Searching Scryfall...")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let searchError = model.searchError {
                ContentUnavailableView(
                    "Search failed",
                    systemImage: "exclamationmark.triangle",
                    description: Text(searchError)
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if model.submittedSearchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                && model.selectedCollectionFilter == nil {
                ContentUnavailableView(
                    "Enter a Scryfall query",
                    systemImage: "magnifyingglass",
                    description: Text("Use a card name or build a query with the Filters window.")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if model.fullSearchResults.isEmpty && !model.hasMoreFullSearchResults {
                ContentUnavailableView(
                    "No matching cards",
                    systemImage: "magnifyingglass",
                    description: Text("Try another name or adjust the Scryfall query.")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    if model.filteredFullSearchResults.isEmpty {
                        ContentUnavailableView(
                            model.selectedCollectionFilter == nil ? "No matches in this batch" : "No cards from this collection in this batch",
                            systemImage: "magnifyingglass",
                            description: Text(model.hasMoreFullSearchResults
                                ? "Load more results to continue checking Scryfall matches."
                                : "Try another Scryfall query or choose a different collection.")
                        )
                        .frame(maxWidth: .infinity, minHeight: 220)
                    } else {
                        LazyVGrid(columns: columns, alignment: .leading, spacing: 16) {
                            ForEach(model.filteredFullSearchResults) { card in
                                artworkCard(card)
                            }
                        }
                        .padding(16)
                    }

                    if model.hasMoreFullSearchResults {
                        Button {
                            model.loadMoreFullSearchResults()
                        } label: {
                            if model.isLoadingMoreSearchResults {
                                ProgressView()
                            } else {
                                Text("Load More Results")
                            }
                        }
                        .disabled(model.isLoadingMoreSearchResults)
                        .padding(.bottom, 16)
                    }
                }
            }
        }
    }

    private func artworkCard(_ card: Card) -> some View {
        let printing = printings(card).first
        return VStack(alignment: .leading, spacing: 7) {
            ZStack(alignment: .topTrailing) {
                Button {
                    add(card)
                } label: {
                    searchArtwork(for: card, width: 176, height: 246)
                        .frame(maxWidth: .infinity)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                searchQuantityControl(for: card)
                    .padding(6)
            }

            Text(card.name)
                .font(.headline)
                .lineLimit(2)
                .foregroundStyle(.primary)

            HStack {
                if !card.manaCost.isEmpty {
                    ManaCostView(manaCost: card.manaCost, symbolSize: 13)
                }
                Spacer()
                if let printing {
                    Text(CardSearchFilter.normalizedRarity(printing.rarity))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }

            Text(card.typeLine)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(2)
        }
        .padding(9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.gray.opacity(0.08))
        .clipShape(RoundedRectangle(cornerRadius: 10))
    }

    private func add(_ card: Card) {
        guard let printing = printings(card).first else { return }

        if let index = selectedCards.firstIndex(where: {
            $0.card.name.caseInsensitiveCompare(card.name) == .orderedSame
                && $0.selectedSet.caseInsensitiveCompare(printing.setCode) == .orderedSame
                && $0.selectedCardNumber.caseInsensitiveCompare(printing.cardNumber) == .orderedSame
                && !$0.isSideboard
                && !$0.isCommander
        }) {
            selectedCards[index].quantity += 1
            quantityDrafts[selectedCards[index].id] =
                String(selectedCards[index].quantity)
        } else {
            let item = SelectedCard(
                card: card,
                quantity: 1,
                selectedSet: printing.setCode,
                selectedCardNumber: printing.cardNumber,
                isSideboard: false
            )
            selectedCards.append(item)
            quantityDrafts[item.id] = "1"
        }

        searchQuantityDrafts[searchQuantityKey(for: card)] =
            String(selectedQuantity(for: card))
    }
}

private struct ScryfallSearchFilterField: Identifiable {
    let label: String
    let token: String
    let placeholder: String
    let detail: String
    var id: String { token }
}

private struct ScryfallSearchFilterGroup: Identifiable {
    let title: String
    let fields: [ScryfallSearchFilterField]
    var id: String { title }
}

private enum ScryfallSearchFilterCatalog {
    static let groups: [ScryfallSearchFilterGroup] = [
        ScryfallSearchFilterGroup(title: "Card identity and text", fields: [
            .init(label: "Card name", token: "name", placeholder: "sol ring", detail: "Search the card name."),
            .init(label: "Type line", token: "type", placeholder: "creature", detail: "Type, supertype, or subtype. Multiword phrases are quoted."),
            .init(label: "Oracle text", token: "oracle", placeholder: "draw a card", detail: "Search current rules text."),
            .init(label: "Flavor text", token: "ft", placeholder: "ancient dragon", detail: "Search flavor text."),
            .init(label: "Keyword", token: "kw", placeholder: "flying", detail: "Search keyword abilities."),
            .init(label: "Artist", token: "a", placeholder: "nielsen", detail: "Search artist metadata when present in the XMage data.")
        ]),
        ScryfallSearchFilterGroup(title: "Colour", fields: [
            .init(label: "Card colour", token: "color", placeholder: "WU", detail: "Use W U B R G, c for colourless, m for multicolour."),
            .init(label: "Colour identity", token: "id", placeholder: "<=WU", detail: "Commander colour identity, independent of card colour."),
            .init(label: "Mana produced", token: "produces", placeholder: "W", detail: "Filter by colours a card can produce.")
        ]),
        ScryfallSearchFilterGroup(title: "Mana and stats", fields: [
            .init(label: "Mana cost", token: "m", placeholder: "{2}{W}{U}", detail: "Search mana-cost symbols."),
            .init(label: "Mana value", token: "mv", placeholder: "3, <=2, 1..3", detail: "Enter a value, comparison, or range. Examples: mv=3, mv<=2, mv>=5."),
            .init(label: "Power", token: "pow", placeholder: ">=4", detail: "Numeric comparison."),
            .init(label: "Toughness", token: "tou", placeholder: "<=3", detail: "Numeric comparison."),
            .init(label: "Loyalty", token: "loy", placeholder: ">=4", detail: "Numeric comparison.")
        ]),
        ScryfallSearchFilterGroup(title: "Printing and release", fields: [
            .init(label: "Set code", token: "set", placeholder: "mh3", detail: "Match a printing by set code."),
            .init(label: "Set type", token: "settype", placeholder: "commander", detail: "Filter by set category."),
            .init(label: "Rarity", token: "rarity", placeholder: "mythic", detail: "Common, uncommon, rare, mythic, or special."),
            .init(label: "Collector number", token: "number", placeholder: "123", detail: "Match the printing's collector number."),
            .init(label: "Release year", token: "year", placeholder: ">=2020", detail: "Compare the printing's release year."),
            .init(label: "Release date", token: "date", placeholder: ">=2020-06-01", detail: "Compare the exact release date."),
            .init(label: "Language", token: "lang", placeholder: "en", detail: "Filter by card language."),
            .init(label: "Game", token: "game", placeholder: "paper", detail: "For example, paper or arena."),
            .init(label: "Layout", token: "layout", placeholder: "transform", detail: "Filter by card layout.")
        ]),
        ScryfallSearchFilterGroup(title: "Format legality", fields: [
            .init(label: "Legal in", token: "legal", placeholder: "commander or edh", detail: "Uses live Scryfall legality data."),
            .init(label: "Banned in", token: "banned", placeholder: "modern", detail: "Uses live Scryfall legality data."),
            .init(label: "Restricted in", token: "restricted", placeholder: "vintage", detail: "Uses live Scryfall legality data.")
        ]),
        ScryfallSearchFilterGroup(title: "Availability and tags", fields: [
            .init(label: "Available in", token: "in", placeholder: "paper", detail: "Filter cards available in paper, MTGO, or Arena."),
            .init(label: "Oracle tag", token: "otag", placeholder: "ramp", detail: "Search Scryfall Tagger functional tags."),
            .init(label: "Art tag", token: "atag", placeholder: "dragon", detail: "Search Scryfall Tagger art tags.")
        ]),
        ScryfallSearchFilterGroup(title: "Card properties", fields: [
            .init(label: "Is", token: "is", placeholder: "commander, legendary, dfc", detail: "Special characteristics such as split, adventure, token, and DFC."),
            .init(label: "Has", token: "has", placeholder: "image, flavor, watermark", detail: "Search for image, flavor text, watermark, and other properties."),
            .init(label: "Border", token: "border", placeholder: "black", detail: "Filter by card border colour."),
            .init(label: "Frame", token: "frame", placeholder: "2015", detail: "Filter by card frame."),
            .init(label: "Watermark", token: "watermark", placeholder: "azorius", detail: "Filter by card watermark.")
        ]),
        ScryfallSearchFilterGroup(title: "Prices and rankings", fields: [
            .init(label: "USD price", token: "usd", placeholder: "<=5", detail: "Compare the paper USD price."),
            .init(label: "EUR price", token: "eur", placeholder: "<=5", detail: "Compare the paper EUR price."),
            .init(label: "MTGO price", token: "tix", placeholder: "<1", detail: "Compare MTGO ticket prices."),
            .init(label: "EDHREC rank", token: "edhrec", placeholder: "<=5000", detail: "Lower rank numbers are more popular."),
            .init(label: "Salt score", token: "salt", placeholder: ">=2", detail: "Filter by Commander salt score.")
        ]),
        ScryfallSearchFilterGroup(title: "Sorting", fields: [
            .init(label: "Order by", token: "order", placeholder: "edhrec", detail: "For example: name, cmc, released, usd, or edhrec."),
            .init(label: "Direction", token: "dir", placeholder: "desc", detail: "Use asc or desc.")
        ])
    ]
}

struct ScryfallSearchFiltersWindow: View {
    @ObservedObject var model: DeckAppModel

    @Environment(\.dismiss) private var dismiss
    @State private var values: [String: String] = [:]
    @State private var advancedQuery = ""

    private let columns = [
        GridItem(.flexible(minimum: 250), spacing: 12),
        GridItem(.flexible(minimum: 250), spacing: 12)
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Scryfall Search Filters")
                        .font(.title2.weight(.semibold))
                    Text("Add operators to the search bar, then press Return to run the Scryfall search.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Current query")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Clear") { model.searchText = "" }
                        .buttonStyle(.link)
                        .disabled(model.searchText.isEmpty)
                }
                Text(model.searchText.isEmpty ? "No search terms yet" : model.searchText)
                    .font(.system(.body, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
                    .background(Color.primary.opacity(0.06))
                    .clipShape(RoundedRectangle(cornerRadius: 8))
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    ForEach(ScryfallSearchFilterCatalog.groups) { group in
                        VStack(alignment: .leading, spacing: 10) {
                            Text(group.title)
                                .font(.headline)
                            LazyVGrid(columns: columns, alignment: .leading, spacing: 10) {
                                ForEach(group.fields) { field in
                                    filterInput(field)
                                }
                            }
                        }
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        Text("Advanced Scryfall query")
                            .font(.headline)
                        HStack {
                            TextField("is:commander (type:instant or type:sorcery)", text: $advancedQuery)
                                .textFieldStyle(.roundedBorder)
                                .onSubmit { appendAdvancedQuery() }
                            Button("Add query") { appendAdvancedQuery() }
                                .buttonStyle(.bordered)
                                .disabled(advancedQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }
                        Text("Use this for grouped expressions and any official Scryfall operator not shown above.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Link(
                            "Full Scryfall syntax reference",
                            destination: URL(string: "https://scryfall.com/docs/syntax")!
                        )
                        .font(.caption)
                    }
                    .padding(12)
                    .background(Color.primary.opacity(0.045))
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                }
                .padding(.vertical, 4)
            }
        }
        .padding(18)
        .frame(minWidth: 760, minHeight: 700)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private func valueBinding(for field: ScryfallSearchFilterField) -> Binding<String> {
        Binding(
            get: { values[field.token, default: ""] },
            set: { values[field.token] = $0 }
        )
    }

    private func filterInput(_ field: ScryfallSearchFilterField) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(field.label)
                .font(.subheadline.weight(.semibold))
            HStack(spacing: 6) {
                TextField(field.placeholder, text: valueBinding(for: field))
                    .textFieldStyle(.roundedBorder)
                    .onSubmit { append(field) }
                Button("Add") { append(field) }
                    .buttonStyle(.bordered)
                    .disabled(values[field.token, default: ""].trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            Text(field.detail)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.045))
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }

    private func append(_ field: ScryfallSearchFilterField) {
        let rawValue = values[field.token, default: ""]
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !rawValue.isEmpty else { return }

        let comparisons = ["<=", ">=", "!=", "<", ">", "="]
        let expression: String
        if let comparison = comparisons.first(where: { rawValue.hasPrefix($0) }) {
            let value = String(rawValue.dropFirst(comparison.count))
            expression = "\(field.token)\(comparison)\(Self.quoteIfNeeded(value))"
        } else {
            expression = "\(field.token):\(Self.quoteIfNeeded(rawValue))"
        }
        appendExpression(expression)
        values[field.token] = ""
    }

    private func appendAdvancedQuery() {
        let expression = advancedQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !expression.isEmpty else { return }
        appendExpression(expression)
        advancedQuery = ""
    }

    private func appendExpression(_ expression: String) {
        let current = model.searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        model.searchText = current.isEmpty ? expression : "\(current) \(expression)"
    }

    private static func quoteIfNeeded(_ value: String) -> String {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return trimmed }
        if trimmed.count >= 2, trimmed.first == "\"", trimmed.last == "\"" {
            return trimmed
        }
        if trimmed.hasPrefix("/") && trimmed.hasSuffix("/") {
            return trimmed
        }
        guard trimmed.contains(where: \.isWhitespace) else { return trimmed }
        return "\"\(trimmed.replacingOccurrences(of: "\"", with: "\\\""))\""
    }
}

// MARK: - Initial Window Sizing

private struct InitialWindowSizer: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        WindowSizeView()
    }

    func updateNSView(_ nsView: NSView, context: Context) {
    }
}

private final class WindowSizeView: NSView {
    private var hasResized = false

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()

        guard !hasResized,
              let window else {
            return
        }

        hasResized = true

        DispatchQueue.main.async {
            guard let screen = window.screen ?? NSScreen.main else {
                return
            }

            window.setFrame(
                screen.visibleFrame,
                display: true,
                animate: false
            )
        }
    }
}

// MARK: - Deck Builder

struct DeckBuilderView: View {

    @ObservedObject var model: DeckAppModel
    @Binding var selectedCards: [SelectedCard]
    @Binding var deckName: String
    @Binding var quantityDrafts: [UUID: String]
    @Binding var searchText: String
    @Binding var isFullSearchMode: Bool

    let quickSearchResults: [Card]
    let isSearching: Bool
    let lookupCard: (String) async throws -> Card?
    let isCollectionMode: Bool

  @State private var showingCardSearch = false
  @State private var showingImporter = false
  @State private var showingExporter = false
  @State private var artworkPreloadTask: Task<Void, Never>?

  @State private var fileError: String?
  @State private var importErrorReport: String?
  @State private var deckDisplayMode: DeckCardDisplayMode = .text
  @State private var hoveredPreviewCardID: UUID?
  @State private var cardOptionsPopoverID: UUID?
  @State private var comparisonCollectionID: UUID?

  // MARK: Legality State

  @State private var legalityReportsByFormat: [MTGFormatOption: DeckLegalityReport] = [:]
  @State private var isCheckingLegality = false
  @State private var legalityError: String?

  private var legalityReport: DeckLegalityReport? {
    legalityReportsByFormat[model.selectedFormat]
  }

  private let selectedCardTypeOrder = [
    "Lands",
    "Creatures",
    "Planeswalkers",
    "Battles",
    "Artifacts",
    "Enchantments",
    "Instants",
    "Sorceries",
    "Other"
  ]

  // MARK: Computed Properties

  private var totalCards: Int {
    selectedCards.reduce(0) {
      $0 + $1.quantity
    }
  }

  private var mainDeckTotal: Int {
    selectedCards.filter {
      CommanderZoneRules.belongsInMainDeck(isSideboard: $0.isSideboard, isCommander: $0.isCommander)
    }.reduce(0) { $0 + $1.quantity }
  }

  private var commanderCards: [SelectedCard] {
    selectedCards.filter {
      CommanderZoneRules.belongsInCommanderZone(
        isSideboard: $0.isSideboard,
        isCommander: $0.isCommander
      )
    }.sorted {
      $0.card.name.localizedCaseInsensitiveCompare($1.card.name) == .orderedAscending
    }
  }

  private var commanderTotal: Int {
    commanderCards.reduce(0) { $0 + $1.quantity }
  }

  private var sideboardTotal: Int {
    selectedCards.filter(\.isSideboard).reduce(0) { $0 + $1.quantity }
  }

  private func selectedCardGroups(
    isSideboard: Bool
  ) -> [(type: String, cards: [SelectedCard])] {
    let visibleCards = selectedCards.filter {
      $0.isSideboard == isSideboard && !$0.isCommander
    }

    let grouped = Dictionary(
      grouping: visibleCards
    ) {
      cardTypeGroup(for: $0.card)
    }

    return selectedCardTypeOrder.compactMap { type in
      guard let cards = grouped[type], !cards.isEmpty else {
        return nil
      }

      return (
        type: type,
        cards: cards.sorted {
          $0.card.name.localizedCaseInsensitiveCompare($1.card.name)
            == .orderedAscending
        }
      )
    }
  }

  private func cardTypeGroup(for card: Card) -> String {

    let typeLine = card.typeLine.lowercased()

    if typeLine.contains("land") { return "Lands" }
    if typeLine.contains("creature") { return "Creatures" }
    if typeLine.contains("planeswalker") { return "Planeswalkers" }
    if typeLine.contains("battle") { return "Battles" }
    if typeLine.contains("artifact") { return "Artifacts" }
    if typeLine.contains("enchantment") { return "Enchantments" }
    if typeLine.contains("instant") { return "Instants" }
    if typeLine.contains("sorcery") { return "Sorceries" }

    return "Other"
  }

  // MARK: Automatic Legality Updates

  private var legalityTaskKey: String {

    let deck = selectedCards
      .map {
        "\($0.isSideboard ? "SB" : "MAIN"):\($0.isCommander ? "CMDR" : "CARD"):\($0.card.name.lowercased())=\($0.quantity)"
      }
      .sorted()
      .joined(separator: "|")

    return deck
  }

  private func refreshLegality() async {

    guard !selectedCards.isEmpty else {
      legalityReportsByFormat = [:]
      legalityError = nil
      isCheckingLegality = false
      return
    }

    isCheckingLegality = true
    legalityReportsByFormat = [:]
    legalityError = nil

    defer {
      isCheckingLegality = false
    }

    do {
      let reports = try await DeckLegalityChecker.checkAllFormats(
        cards: selectedCards
      )

      guard !Task.isCancelled else {
        return
      }

      legalityReportsByFormat = reports

    } catch {
      guard !Task.isCancelled else {
        return
      }

      legalityReportsByFormat = [:]
      legalityError = error.localizedDescription
    }
  }

  // MARK: Main Layout


    var body: some View {
      NavigationStack {
        Group {
          if showingCardSearch {
            CardSearchWindowView(
              model: model,
              selectedCards: $selectedCards,
              quantityDrafts: $quantityDrafts,
              isCollectionMode: isCollectionMode,
              onDone: {
                showingCardSearch = false
                isFullSearchMode = false
              }
            )
          } else {
            Group {
              if isCollectionMode {
                collectionMainContent
              } else {
                mainContent
              }
            }
              .searchable(
                text: $searchText,
                placement: .toolbar,
                prompt: "Search cards..."
              )
              .searchSuggestions {
                if searchText != model.submittedSearchText {
                  Text(searchText.isEmpty
                    ? "Press Return to clear the search."
                    : "Press Return to apply the search.")
                    .foregroundStyle(.secondary)
                } else if !model.submittedSearchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                  if quickSearchResults.isEmpty && isSearching {
                    ProgressView()
                  } else if quickSearchResults.isEmpty {
                    Text("No matching cards")
                      .foregroundStyle(.secondary)
                  } else {
                    ForEach(quickSearchResults) { card in
                      Button {
                        addQuickSearchCard(card)
                      } label: {
                        Text(card.name)
                      }
                      .buttonStyle(.plain)
                      .submitScope()
                    }
                  }
                }
              }
              .onSubmit(of: .search) {
                openFullCardSearch()
              }
          }
        }
        .frame(
          minWidth: isCollectionMode ? 1120 : 1000,
          maxWidth: .infinity,
          minHeight: 750,
          maxHeight: .infinity
        )
        .background(Color.white)
        .navigationTitle(showingCardSearch ? "Card Search" : deckName)
          .fileImporter(
            isPresented: $showingImporter,
            allowedContentTypes: DeckDocument.readableContentTypes,
            allowsMultipleSelection: false
          ) { result in
            handleImport(result)
          }
          .fileExporter(
            isPresented: $showingExporter,
            document: DeckDocument(text: exportDeckText),
            contentTypes: DeckDocument.writableContentTypes,
            defaultFilename: exportFilename
          ) { result in
            handleExport(result)
          }
          .alert(
            "File Error",
            isPresented: Binding(
              get: { fileError != nil },
              set: {
                if !$0 {
                  fileError = nil
                }
              }
            )
          ) {
            Button("OK") {
              fileError = nil
            }
          } message: {
            Text(fileError ?? "An unknown error occurred.")
          }
          .sheet(
            isPresented: Binding(
              get: { importErrorReport != nil },
              set: {
                if !$0 {
                  importErrorReport = nil
                }
              }
            )
          ) {
            NavigationStack {
              ScrollView {
                Text(importErrorReport ?? "")
                  .font(.system(.body, design: .monospaced))
                  .frame(maxWidth: .infinity, alignment: .leading)
                  .textSelection(.enabled)
                  .padding()
              }
              .navigationTitle("Import Report")
              .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                  Button("Done") {
                    importErrorReport = nil
                  }
                }
              }
            }
            .frame(minWidth: 520, minHeight: 420)
          }
      }
      .task(id: legalityTaskKey) {
        if !isCollectionMode {
          await refreshLegality()
        } else {
          legalityReportsByFormat = [:]
          legalityError = nil
          isCheckingLegality = false
        }
      }
      .onDisappear {
        artworkPreloadTask?.cancel()
      }
    }

  // MARK: Main Content Layout

  private var collectionMainContent: some View {
    VStack(alignment: .leading, spacing: 16) {
      titleView
      fileControls
      selectedSection
        .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
    }
    .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
    .padding(20)
  }

  private var mainContent: some View {
    HStack(alignment: .top, spacing: 16) {
      VStack(alignment: .leading, spacing: 16) {
        titleView
        fileControls
        selectedSection
          .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
      }
      .frame(minWidth: 0, idealWidth: 650, maxWidth: .infinity, maxHeight: .infinity)

      formatPanel
        .frame(width: 285)
        .frame(minHeight: 0, maxHeight: .infinity)
    }
    .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
    .padding(20)
  }

    // MARK: Header

    private var titleView: some View {
        HStack {
            TextField("Untitled", text: $deckName)
                .font(.largeTitle)
                .fontWeight(.bold)
                .textFieldStyle(.plain)
                .frame(maxWidth: 450)

            Spacer()

            Text(isCollectionMode
                ? "\(totalCards) cards"
                : "\(commanderTotal) commander • \(mainDeckTotal) main • \(sideboardTotal) sideboard")
                .font(.title3)
                .foregroundStyle(.secondary)
        }
    }

  // MARK: File Controls

  private var fileControls: some View {
    HStack(spacing: 12) {
      if !isCollectionMode {
        Button {
          showingImporter = true
        } label: {
          Label("Import .dck", systemImage: "folder")
        }
        .buttonStyle(.bordered)
      }

      Button {
        openFullCardSearch()
      } label: {
        Label("Search Cards", systemImage: "magnifyingglass")
      }
      .buttonStyle(.bordered)

      if !isCollectionMode {
        Button {
          showingExporter = true
        } label: {
          Label("Export .dck", systemImage: "square.and.arrow.up")
        }
        .buttonStyle(.bordered)
      }

      Spacer(minLength: 12)
    }
  }

  private func openFullCardSearch() {
    model.submitSearch()
    showingCardSearch = true
  }

  private func addQuickSearchCard(_ card: Card) {
    let filter = CardSearchFilter(query: model.submittedSearchText)

    let matchingPrintings = filter.matchingPrintings(
      card.selectablePrintings.map {
        CardSearchPrinting(
          setCode: $0.setCode,
          cardNumber: $0.cardNumber,
          rarity: $0.rarity
        )
      }
    )

    guard let printing = matchingPrintings.first else {
      return
    }

    if let index = selectedCards.firstIndex(where: {
      $0.card.id == card.id
        && $0.selectedSet == printing.setCode
        && $0.selectedCardNumber == printing.cardNumber
        && !$0.isSideboard
    }) {
      selectedCards[index].quantity += 1
      quantityDrafts[selectedCards[index].id] = String(selectedCards[index].quantity)
    } else {
      let selectedCard = SelectedCard(
        card: card,
        quantity: 1,
        selectedSet: printing.setCode,
        selectedCardNumber: printing.cardNumber,
        isSideboard: false
      )
      selectedCards.append(selectedCard)
      quantityDrafts[selectedCard.id] = "1"
    }

  }

  // MARK: Collection Comparison

  private var comparedCollection: CardCollection? {
    model.collection(id: comparisonCollectionID)
  }

  private var collectionComparisonIssues: [String] {
    guard let collection = comparedCollection else { return [] }
    let groupedDeck = Dictionary(
      grouping: selectedCards.filter { $0.quantity > 0 },
      by: { CardCollection.normalizedCardName($0.card.name) }
    )
    var issues: [String] = []

    for (normalizedName, deckEntries) in groupedDeck {
      guard let first = deckEntries.first else { continue }
      let collectionEntries = collection.cardSelections.filter {
        CardCollection.normalizedCardName($0.cardName) == normalizedName
      }
      guard collection.contains(cardNamed: first.card.name) else {
        issues.append("Not in collection · \(first.card.name)")
        continue
      }

      let ownedQuantity = collectionEntries.isEmpty
        ? 1
        : collectionEntries.reduce(0) { $0 + $1.quantity }
      let deckQuantity = deckEntries.reduce(0) { $0 + $1.quantity }
      if ownedQuantity != deckQuantity {
        issues.append("Wrong quantity · \(first.card.name): deck \(deckQuantity), collection \(ownedQuantity)")
      }

      let entriesWithPrinting = collectionEntries.filter {
        !$0.setCode.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      }
      if !entriesWithPrinting.isEmpty {
        let wrongSetCards = deckEntries.filter { deckEntry in
          !entriesWithPrinting.contains {
            $0.setCode.caseInsensitiveCompare(deckEntry.selectedSet) == .orderedSame
          }
        }
        for wrongSetCard in wrongSetCards {
          let ownedSets = Array(Set(entriesWithPrinting.map { $0.setCode.uppercased() })).sorted().joined(separator: ", ")
          issues.append("Wrong set · \(wrongSetCard.card.name): deck \(wrongSetCard.selectedSet.uppercased()), collection \(ownedSets)")
        }
      }
    }

    return issues.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
  }

  private var collectionComparisonPanel: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack(spacing: 10) {
        Label("Compare with collection", systemImage: "rectangle.stack")
          .font(.subheadline.weight(.semibold))
        Spacer(minLength: 8)
        if comparedCollection != nil {
          Text(collectionComparisonIssues.isEmpty ? "All cards match" : "\(collectionComparisonIssues.count) issues")
            .font(.caption.weight(.medium))
            .foregroundStyle(collectionComparisonIssues.isEmpty ? Color.green : Color.orange)
        }
      }

      Picker("Collection", selection: $comparisonCollectionID) {
        Text("Off").tag(UUID?.none)
        ForEach(model.collections) { collection in
          Text(collection.name).tag(Optional(collection.id))
        }
      }
      .labelsHidden()
      .frame(maxWidth: .infinity, alignment: .leading)

      if comparedCollection != nil && !collectionComparisonIssues.isEmpty {
        ScrollView {
          LazyVStack(alignment: .leading, spacing: 4) {
            ForEach(collectionComparisonIssues, id: \.self) { issue in
              Label(issue, systemImage: "exclamationmark.circle")
                .font(.caption)
                .foregroundStyle(.orange)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
          }
        }
        .frame(maxHeight: 112)
      } else if comparedCollection != nil {
        Text("Card names, quantities, and recorded set codes match this collection.")
          .font(.caption)
          .foregroundStyle(.secondary)
      }
    }
    .padding(11)
    .frame(maxWidth: .infinity, alignment: .leading)
    .fixedSize(horizontal: false, vertical: true)
    .background(Color.secondary.opacity(0.07), in: RoundedRectangle(cornerRadius: 9))
  }

  // MARK: Selected Cards  // MARK: Selected Cards

  private var selectedSection: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack(spacing: 12) {
        Text(isCollectionMode ? "Collection Contents" : "Deck Contents")
          .font(.title2)
          .fontWeight(.semibold)

        Picker("Deck view", selection: $deckDisplayMode) {
          ForEach(DeckCardDisplayMode.allCases) { mode in
            Text(mode.title).tag(mode)
          }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .frame(width: 340)
        .help("Choose how cards are displayed in the Main Deck and Sideboard")

        Spacer(minLength: 8)

        Text("\(totalCards) cards total")
          .foregroundStyle(.secondary)
      }

      if !isCollectionMode {
        collectionComparisonPanel
          // Keep a dedicated gap below the comparison panel so the deck and preview
          // remain visually separated instead of crowding into its lower edge.
          .padding(.bottom, 48)
          .layoutPriority(1)
      }

      if !isCollectionMode
          && (model.selectedFormat == .commander
            || model.selectedFormat == .tinyLeaders
            || !commanderCards.isEmpty) {
        commanderZone
      }

      HStack(alignment: .top, spacing: 12) {
        ScrollView {
          LazyVStack(alignment: .leading, spacing: 14) {
            deckZone(isSideboard: false)

            if !isCollectionMode && sideboardTotal > 0 {
              deckZone(isSideboard: true)
            }
          }
          .frame(maxWidth: .infinity, alignment: .topLeading)
          .padding(.bottom, 4)
        }
        .scrollIndicators(.visible)
        .frame(maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)

        cardHoverPreviewPanel
      }
      .padding(.top, 14)
      .frame(maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
    }
    .frame(
      minWidth: 0,
      maxWidth: .infinity,
      minHeight: 0,
      maxHeight: .infinity,
      alignment: .topLeading
    )
  }

  private var cardHoverPreviewPanel: some View {
    VStack(alignment: .leading, spacing: 8) {
      Text("Card Preview")
        .font(.headline)
        .frame(maxWidth: .infinity, alignment: .leading)

      if let hoveredPreviewCardID,
         let selectedCard = selectedCards.first(where: { $0.id == hoveredPreviewCardID }) {
        CardArtworkPreview(
          card: selectedCard.card,
          setCode: selectedCard.selectedSet,
          cardNumber: selectedCard.selectedCardNumber,
          imageURL: selectedCard.requiresVerifiedArtwork ? nil : deckArtworkURL(for: selectedCard),
          remoteImageURL: selectedCard.verifiedArtworkURL
        )
        .id("\(selectedCard.card.id):\(selectedCard.selectedSet):\(selectedCard.selectedCardNumber):\(selectedCard.verifiedArtworkURL?.absoluteString ?? "pending")")
      } else {
        VStack(spacing: 12) {
          Image(systemName: "rectangle.portrait")
            .font(.system(size: 38))
            .foregroundStyle(.tertiary)
          Text("Hover over a card\nto preview its artwork here.")
            .font(.callout)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
        }
        .frame(width: 260, height: 365)
        .background(Color.gray.opacity(0.07))
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .padding(12)
      }
    }
    .padding(10)
    // Reserve the loaded preview's full footprint before hover changes its content.
    // This prevents the comparison panel and deck list above from being re-laid out.
    .frame(width: 306, height: 640, alignment: .topLeading)
    .background(Color.gray.opacity(0.06))
    .clipShape(RoundedRectangle(cornerRadius: 10))
    .overlay {
      RoundedRectangle(cornerRadius: 10)
        .stroke(Color.gray.opacity(0.14), lineWidth: 1)
    }
  }

  private var commanderZone: some View {
    let isTinyLeaders = model.selectedFormat == .tinyLeaders
    let zoneTitle = isTinyLeaders ? "Tiny Leader" : "Commander"
    let commanderLimit = isTinyLeaders ? 1 : 2

    return VStack(alignment: .leading, spacing: 7) {
      HStack(spacing: 8) {
        Label(zoneTitle, systemImage: "crown.fill")
          .font(.headline)
          .foregroundStyle(.purple)
        Text("\(commanderCards.count)/\(commanderLimit) selected")
          .font(.caption)
          .foregroundStyle(.secondary)
        Spacer()
        Text("\(commanderTotal) \(commanderTotal == 1 ? "card" : "cards")")
          .font(.caption)
          .foregroundStyle(.secondary)
      }

      if commanderCards.isEmpty {
        Text(isTinyLeaders
          ? "Move one eligible legendary creature or planeswalker here. The leader must have mana value 3 or less."
          : "Move a card from Main Deck into this section. Commander copies are fixed at one.")
          .font(.caption)
          .foregroundStyle(.secondary)
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(.vertical, 5)
      } else {
        ScrollView(.horizontal) {
          HStack(spacing: 8) {
            ForEach(commanderCards) { selectedCard in
              commanderCardChip(selectedCard)
            }
          }
          .padding(.vertical, 2)
        }
        .scrollIndicators(.visible)
      }
    }
    .padding(.horizontal, 10)
    .padding(.vertical, 8)
    .background(Color.purple.opacity(0.08))
    .clipShape(RoundedRectangle(cornerRadius: 9))
    .overlay {
      RoundedRectangle(cornerRadius: 9)
        .stroke(Color.purple.opacity(0.25), lineWidth: 1)
    }
  }

  private func commanderCardChip(_ selectedCard: SelectedCard) -> some View {
    HStack(spacing: 8) {
      VStack(alignment: .leading, spacing: 3) {
        Text(selectedCard.card.name)
          .font(.subheadline.weight(.semibold))
          .lineLimit(1)
        Text("\(selectedCard.selectedSet) • ×1")
          .font(.caption2)
          .foregroundStyle(.secondary)
      }
      .frame(maxWidth: 190, alignment: .leading)

      Button {
        moveCommanderToMainDeck(selectedCard)
      } label: {
        Label("Move to Main", systemImage: "arrow.uturn.backward")
          .labelStyle(.iconOnly)
      }
      .buttonStyle(.bordered)
      .controlSize(.small)
      .help("Move this card back to Main Deck")

      removeButton(for: selectedCard)
    }
    .padding(.horizontal, 9)
    .padding(.vertical, 7)
    .background(Color.purple.opacity(0.10))
    .clipShape(RoundedRectangle(cornerRadius: 7))
    .overlay {
      RoundedRectangle(cornerRadius: 7)
        .stroke(Color.purple.opacity(0.3), lineWidth: 1)
    }
    .onHover { hovering in
      if hovering { hoveredPreviewCardID = selectedCard.id }
    }
  }

  private let deckImageColumns = [
    GridItem(.adaptive(minimum: 100, maximum: 145), spacing: 10)
  ]

  private let stackCardWidth: CGFloat = 148
  private let stackTitleStripHeight: CGFloat = 30

  private var stackCardHeight: CGFloat {
    stackCardWidth * 7.0 / 5.0
  }

  private var stackOverlapSpacing: CGFloat {
    stackTitleStripHeight - stackCardHeight
  }

  private func displayItems(for cards: [SelectedCard]) -> [DeckCardDisplayItem] {
    let grouped = Dictionary(
      grouping: cards,
      by: {
        "\($0.card.id.lowercased())|\($0.selectedSet.lowercased())|\($0.selectedCardNumber.lowercased())"
      }
    )

    return grouped.values.compactMap { entries in
      guard let first = entries.first else { return nil }
      return DeckCardDisplayItem(
        selectedCard: first,
        quantity: entries.reduce(0) { $0 + $1.quantity }
      )
    }
    .sorted {
      $0.selectedCard.card.name.localizedCaseInsensitiveCompare($1.selectedCard.card.name)
        == .orderedAscending
    }
  }

  private func deckTypeHeader(
    _ group: (type: String, cards: [SelectedCard])
  ) -> some View {
    HStack {
      Text(group.type)
        .font(.subheadline.weight(.semibold))
      Spacer()
      Text("\(group.cards.reduce(0) { $0 + $1.quantity })")
        .font(.caption)
        .foregroundStyle(.secondary)
    }
    .padding(.vertical, 5)
    .padding(.horizontal, 8)
    .background(Color.accentColor.opacity(0.10))
    .clipShape(RoundedRectangle(cornerRadius: 6))
  }

  private func deckArtworkURL(for selectedCard: SelectedCard) -> URL? {
    guard let printing = selectedCard.card.selectablePrintings.first(where: {
      $0.setCode.caseInsensitiveCompare(selectedCard.selectedSet) == .orderedSame
        && $0.cardNumber.caseInsensitiveCompare(selectedCard.selectedCardNumber) == .orderedSame
    }) else {
      return nil
    }

    return CardPrintingVisibility.imageURL(
      cardName: selectedCard.card.name,
      setCode: printing.setCode,
      cardNumber: printing.cardNumber
    ) ?? printing.scryfallImageURL
  }

  private func deckPrintingID(for selectedCard: SelectedCard) -> PrintingID {
    CardImageIdentity.printingID(
      cardName: selectedCard.card.name,
      setCode: selectedCard.selectedSet,
      collectorNumber: selectedCard.selectedCardNumber
    )
  }

  private func deckArtwork(for selectedCard: SelectedCard) -> some View {
    let imageURL = CardPrintingVisibility.preferredImageURL(
      cardName: selectedCard.card.name,
      setCode: selectedCard.selectedSet,
      cardNumber: selectedCard.selectedCardNumber,
      verifiedURL: selectedCard.verifiedArtworkURL,
      fallbackURL: selectedCard.requiresVerifiedArtwork
        ? nil
        : deckArtworkURL(for: selectedCard)
    )

    return Group {
      if let imageURL {
        RemoteCardArtwork(
          url: imageURL,
          printingID: deckPrintingID(for: selectedCard),
          priority: .activeDeck
        )
          .frame(maxWidth: .infinity)
      } else {
        ZStack(alignment: .topLeading) {
          RoundedRectangle(cornerRadius: 7)
            .fill(Color.gray.opacity(0.15))
          VStack(alignment: .leading, spacing: 5) {
            Text(selectedCard.card.name)
              .font(.caption.weight(.semibold))
              .lineLimit(2)
              .multilineTextAlignment(.leading)
            Text(selectedCard.requiresVerifiedArtwork
              ? "Verified artwork unavailable"
              : "Artwork unavailable")
              .font(.caption2)
              .foregroundStyle(.secondary)
            Spacer(minLength: 0)
          }
          .padding(8)
        }
      }
    }
    .aspectRatio(5.0 / 7.0, contentMode: .fit)
    .clipShape(RoundedRectangle(cornerRadius: 7))
  }

  private func cardQuantityBadge(_ quantity: Int) -> some View {
    Text("×\(quantity)")
      .font(.caption.weight(.bold).monospacedDigit())
      .foregroundStyle(.white)
      .padding(.horizontal, 7)
      .padding(.vertical, 4)
      .background(.black.opacity(0.82), in: Capsule())
      .padding(6)
  }

  private func imageGridCard(_ item: DeckCardDisplayItem) -> some View {
    ZStack(alignment: .topTrailing) {
      deckArtwork(for: item.selectedCard)
      cardQuantityBadge(item.quantity)
    }
    .frame(maxWidth: .infinity)
    .aspectRatio(5.0 / 7.0, contentMode: .fit)
    .clipShape(RoundedRectangle(cornerRadius: 7))
    .contentShape(RoundedRectangle(cornerRadius: 7))
    .onHover { hovering in
      if hovering { hoveredPreviewCardID = item.selectedCard.id }
    }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel("\(item.selectedCard.card.name), quantity \(item.quantity)")
  }

  // One face per distinct card name, with quantity shown on that face.
  // Neighboring cards of the same type overlap vertically, exposing each
  // title strip and quantity badge while keeping the final face complete.
  // A type stack is a vertical pile of distinct cards of the same type.
  // Quantity is consolidated on each card face in Stacks mode.
  private func imageStackCard(_ item: DeckCardDisplayItem) -> some View {
    ZStack(alignment: .topTrailing) {
      deckArtwork(for: item.selectedCard)
      cardQuantityBadge(item.quantity)
    }
    .frame(width: stackCardWidth)
    .aspectRatio(5.0 / 7.0, contentMode: .fit)
    .clipShape(RoundedRectangle(cornerRadius: 7))
    .contentShape(RoundedRectangle(cornerRadius: 7))
    .onHover { hovering in
      if hovering { hoveredPreviewCardID = item.selectedCard.id }
    }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel("\(item.selectedCard.card.name), quantity \(item.quantity)")
  }

  // Split mode expands every physical copy within the same vertical type pile.
  private func splitImageCard(_ item: DeckCardDisplayItem) -> some View {
    deckArtwork(for: item.selectedCard)
      .frame(width: stackCardWidth)
      .aspectRatio(5.0 / 7.0, contentMode: .fit)
      .clipShape(RoundedRectangle(cornerRadius: 7))
      .contentShape(RoundedRectangle(cornerRadius: 7))
      .onHover { hovering in
        if hovering { hoveredPreviewCardID = item.selectedCard.id }
      }
      .accessibilityLabel(item.selectedCard.card.name)
  }

  private func imageStackTypeColumn(
    _ group: (type: String, cards: [SelectedCard]),
    splitCopies: Bool
  ) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      deckTypeHeader(group)

      VStack(alignment: .leading, spacing: stackOverlapSpacing) {
        ForEach(displayItems(for: group.cards)) { item in
          if splitCopies {
            ForEach(0..<max(0, item.quantity), id: \.self) { _ in
              splitImageCard(item)
            }
          } else {
            imageStackCard(item)
          }
        }
      }
      .fixedSize(horizontal: false, vertical: true)
    }
    .frame(width: stackCardWidth + 12, alignment: .topLeading)
  }

  private func textDeckZone(
    _ groups: [(type: String, cards: [SelectedCard])]
  ) -> some View {
    LazyVStack(alignment: .leading, spacing: 12) {
      ForEach(groups, id: \.type) { group in
        VStack(alignment: .leading, spacing: 7) {
          deckTypeHeader(group)
          ForEach(group.cards) { selectedCard in
            selectedCardRow(selectedCard)
          }
        }
      }
    }
    .frame(maxWidth: .infinity, alignment: .topLeading)
  }

  private func imageGridDeckZone(
    _ groups: [(type: String, cards: [SelectedCard])]
  ) -> some View {
    LazyVStack(alignment: .leading, spacing: 14) {
      ForEach(groups, id: \.type) { group in
        VStack(alignment: .leading, spacing: 8) {
          deckTypeHeader(group)
          LazyVGrid(columns: deckImageColumns, alignment: .leading, spacing: 10) {
            ForEach(displayItems(for: group.cards)) { item in
              imageGridCard(item)
            }
          }
        }
      }
    }
    .frame(maxWidth: .infinity, alignment: .topLeading)
  }

  private func imageStacksDeckZone(
    _ groups: [(type: String, cards: [SelectedCard])],
    splitCopies: Bool
  ) -> some View {
    BalancedStackColumnsLayout(
      columnWidth: stackCardWidth + 12,
      horizontalSpacing: 14,
      verticalSpacing: 18
    ) {
      ForEach(groups, id: \.type) { group in
        imageStackTypeColumn(group, splitCopies: splitCopies)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  private func deckZone(isSideboard: Bool) -> some View {
    let groups = selectedCardGroups(isSideboard: isSideboard)
    let cardCount = isSideboard ? sideboardTotal : mainDeckTotal

    return VStack(alignment: .leading, spacing: 8) {
      HStack {
        Text(isCollectionMode ? "Collection" : (isSideboard ? "Sideboard" : "Main Deck"))
          .font(.headline)

        Spacer(minLength: 4)

        Text("\(cardCount) cards")
          .font(.caption)
          .foregroundStyle(.secondary)
      }

      Divider()

      if groups.isEmpty {
        ContentUnavailableView(
          isCollectionMode ? "Collection is empty" : "Main deck is empty",
          systemImage: "rectangle.stack",
          description: Text(isCollectionMode
            ? "Use Search Cards to add cards to this collection."
            : "Use Add to search for cards.")
        )
        .frame(maxWidth: .infinity, alignment: .center)
        .padding(.vertical, 18)
      } else {
        switch deckDisplayMode {
        case .text:
          textDeckZone(groups)
        case .imageGrid:
          imageGridDeckZone(groups)
        case .imageStacks:
          imageStacksDeckZone(groups, splitCopies: false)
        case .imageStacksSplit:
          imageStacksDeckZone(groups, splitCopies: true)
        }
      }
    }
    .padding(10)
    .frame(maxWidth: .infinity, alignment: .topLeading)
    .background(Color.gray.opacity(0.06))
    .clipShape(RoundedRectangle(cornerRadius: 10))
  }

  // MARK: Card Legality Highlight

  private func legalityHighlight(
    for selectedCard: SelectedCard
  ) -> Color? {

    guard !isCollectionMode,
          let result = legalityReport?.cardResults.first(
      where: {
        $0.name.caseInsensitiveCompare(selectedCard.card.name)
          == .orderedSame
      }
    ) else {
      return nil
    }

    // Illegal cards take priority over copy-limit violations.

    if result.status == .illegal {
      return .red
    }

    if result.exceedsCopyLimit {
      return .yellow
    }

    return nil
  }

  private func selectedCardRow(
    _ selectedCard: SelectedCard
  ) -> some View {
    let highlight = legalityHighlight(for: selectedCard)

    return HStack(alignment: .center, spacing: 10) {
      Text(selectedCard.card.name)
        .font(.subheadline.weight(.semibold))
        .lineLimit(2)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        .onHover { hovering in
          if hovering { hoveredPreviewCardID = selectedCard.id }
        }

      HStack(spacing: 6) {
        removeButton(for: selectedCard)
        quantityField(for: selectedCard)

        Button {
          incrementCard(selectedCard)
        } label: {
          Image(systemName: "plus.circle.fill")
            .font(.title3)
            .foregroundStyle(.green)
        }
        .buttonStyle(.plain)
        .disabled(selectedCard.isCommander)

        cardOptionsButton(for: selectedCard)
      }
      .fixedSize()
    }
    .padding(9)
    .background(
      highlight.map {
        $0.opacity(0.18)
      } ?? Color.gray.opacity(0.08)
    )
    .overlay {
      RoundedRectangle(cornerRadius: 8)
        .stroke(
          highlight ?? Color.clear,
          lineWidth: highlight == nil ? 0 : 1.5
        )
    }
    .clipShape(RoundedRectangle(cornerRadius: 8))
  }

  private func cardOptionsButton(
    for selectedCard: SelectedCard
  ) -> some View {
    let isPresented = Binding<Bool>(
      get: { cardOptionsPopoverID == selectedCard.id },
      set: { presented in
        if presented {
          cardOptionsPopoverID = selectedCard.id
        } else if cardOptionsPopoverID == selectedCard.id {
          cardOptionsPopoverID = nil
        }
      }
    )

    return Button {
      cardOptionsPopoverID = selectedCard.id
    } label: {
      Image(systemName: "ellipsis")
        .font(.system(size: 15, weight: .semibold))
        .foregroundStyle(.secondary)
        .frame(width: 28, height: 28)
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .popover(isPresented: isPresented, arrowEdge: .trailing) {
      cardOptionsPopover(for: selectedCard)
    }
    .help("More card options")
    .accessibilityLabel("More options for \(selectedCard.card.name)")
  }

  private func cardOptionsPopover(
    for selectedCard: SelectedCard
  ) -> some View {
    VStack(alignment: .leading, spacing: 11) {
      Text("Card Options")
        .font(.headline)

      Menu {
        ForEach(selectedCard.card.selectablePrintings) { printing in
          let isSelected = printing.setCode == selectedCard.selectedSet
            && printing.cardNumber == selectedCard.selectedCardNumber

          Button {
            changePrinting(for: selectedCard, to: printing)
            cardOptionsPopoverID = nil
          } label: {
            Label(
              "\(printing.setCode) (#\(printing.cardNumber))",
              systemImage: isSelected ? "checkmark" : "rectangle.portrait"
            )
          }
        }
      } label: {
        HStack(spacing: 8) {
          Image(systemName: "rectangle.portrait")
          VStack(alignment: .leading, spacing: 2) {
            Text("Set / Printing")
              .font(.subheadline.weight(.medium))
            Text("\(selectedCard.selectedSet) (#\(selectedCard.selectedCardNumber))")
              .font(.caption)
              .foregroundStyle(.secondary)
          }
          Spacer(minLength: 6)
        }
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .contentShape(Rectangle())
      }
      .menuStyle(.borderedButton)
      .controlSize(.large)
      .frame(maxWidth: .infinity, minHeight: 44)

      if !isCollectionMode {
        Button {
          moveCardToOtherSection(selectedCard)
          cardOptionsPopoverID = nil
        } label: {
          Label(
            selectedCard.isSideboard ? "Move to Main Deck" : "Move to Sideboard",
            systemImage: "arrow.left.arrow.right"
          )
          .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        }
        .buttonStyle(.bordered)
        .controlSize(.large)
        .frame(maxWidth: .infinity, minHeight: 44)
  
        if !selectedCard.isSideboard
            && (model.selectedFormat == .commander || model.selectedFormat == .tinyLeaders) {
          Button {
            moveCardToCommanderZone(selectedCard)
            cardOptionsPopoverID = nil
          } label: {
            Label(
              model.selectedFormat == .tinyLeaders ? "Move to Tiny Leader" : "Move to Commander",
              systemImage: "crown"
            )
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
          }
          .buttonStyle(.bordered)
          .controlSize(.large)
          .frame(maxWidth: .infinity, minHeight: 44)
        }
  
      }
    }
    .padding(14)
    .frame(width: 270, alignment: .leading)
  }

  private func moveCardToOtherSection(_ selectedCard: SelectedCard) {
    guard let sourceIndex = selectedCards.firstIndex(where: { $0.id == selectedCard.id }) else {
      return
    }

    let destinationIsSideboard = !selectedCards[sourceIndex].isSideboard
    let destinationMatch = selectedCards.firstIndex(where: {
      $0.id != selectedCard.id
        && $0.card.id == selectedCard.card.id
        && $0.selectedSet == selectedCard.selectedSet
        && $0.selectedCardNumber == selectedCard.selectedCardNumber
        && $0.isSideboard == destinationIsSideboard
    })

    if let destinationIndex = destinationMatch {
      let destinationID = selectedCards[destinationIndex].id
      selectedCards[destinationIndex].quantity += selectedCards[sourceIndex].quantity
      quantityDrafts[destinationID] = String(selectedCards[destinationIndex].quantity)
      quantityDrafts.removeValue(forKey: selectedCard.id)
      selectedCards.remove(at: sourceIndex)
    } else {
      selectedCards[sourceIndex].isSideboard = destinationIsSideboard
      if destinationIsSideboard {
        selectedCards[sourceIndex].isCommander = false
      }
    }
  }

  private func moveCardToCommanderZone(_ selectedCard: SelectedCard) {
    guard !selectedCard.isSideboard,
          let sourceIndex = selectedCards.firstIndex(where: { $0.id == selectedCard.id })
    else { return }

    let commanderName = selectedCards[sourceIndex].card.name
      .trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    let commanderID = selectedCards[sourceIndex].id

    // Remove any additional copies of this card, including other printings.
    let duplicateIDs = selectedCards.compactMap { card -> UUID? in
      guard card.id != commanderID,
            card.card.name.trimmingCharacters(in: .whitespacesAndNewlines)
              .lowercased() == commanderName else { return nil }
      return card.id
    }
    let duplicateIDSet = Set(duplicateIDs)
    for duplicateID in duplicateIDs {
      quantityDrafts.removeValue(forKey: duplicateID)
    }
    selectedCards.removeAll { duplicateIDSet.contains($0.id) }

    guard let index = selectedCards.firstIndex(where: { $0.id == commanderID }) else {
      return
    }
    selectedCards[index].isSideboard = false
    selectedCards[index].isCommander = true
    selectedCards[index].quantity = 1
    quantityDrafts[commanderID] = "1"
  }

  private func moveCommanderToMainDeck(_ selectedCard: SelectedCard) {
    guard let index = selectedCards.firstIndex(where: { $0.id == selectedCard.id }),
          selectedCards[index].isCommander else { return }
    selectedCards[index].isCommander = false
    selectedCards[index].isSideboard = false
    selectedCards[index].quantity = 1
    quantityDrafts[selectedCard.id] = "1"
  }

  private func removeButton(
    for selectedCard: SelectedCard
  ) -> some View {

    Button {
      removeCard(selectedCard)
    } label: {
      Image(systemName: "minus.circle.fill")
        .font(.title2)
        .foregroundStyle(.red)
    }
    .buttonStyle(.plain)
  }

  private func quantityField(
    for selectedCard: SelectedCard
  ) -> some View {

    TextField(
      "0",
      text: quantityBinding(for: selectedCard)
    )
    .textFieldStyle(.roundedBorder)
    .multilineTextAlignment(.center)
    .frame(width: 48)
    .disabled(selectedCard.isCommander)
  }

  // MARK: Quantity Management

  private func quantityBinding(
    for selectedCard: SelectedCard
  ) -> Binding<String> {

    Binding(

      get: {
        quantityDrafts[selectedCard.id]
          ?? String(selectedCard.quantity)
      },

      set: { newValue in
        setQuantity(
          for: selectedCard,
          text: newValue
        )
      }
    )
  }

  private func removeCard(
    _ selectedCard: SelectedCard
  ) {

    guard let index = selectedCards.firstIndex(
      where: { $0.id == selectedCard.id }
    ) else {
      return
    }

    if selectedCards[index].isCommander {
      selectedCards[index].quantity = 0
    } else {
      selectedCards[index].quantity -= 1
    }

    if selectedCards[index].quantity <= 0 {

      quantityDrafts.removeValue(
        forKey: selectedCard.id
      )

      selectedCards.remove(at: index)
  
    } else {

      quantityDrafts[selectedCard.id] =
        String(selectedCards[index].quantity)
    }
  }

  private func incrementCard(
    _ selectedCard: SelectedCard
  ) {

    guard !selectedCard.isCommander,
          let index = selectedCards.firstIndex(where: { $0.id == selectedCard.id })
    else { return }

    selectedCards[index].quantity += 1

    quantityDrafts[selectedCard.id] =
      String(selectedCards[index].quantity)
  }

  private func setQuantity(
    for selectedCard: SelectedCard,
    text: String
  ) {

    guard !selectedCard.isCommander else {
      quantityDrafts[selectedCard.id] = "1"
      return
    }

    quantityDrafts[selectedCard.id] = text

    guard let quantity = Int(text),
          quantity >= 0
    else {
      return
    }

    if quantity == 0 {

      selectedCards.removeAll {
        $0.id == selectedCard.id
      }

      quantityDrafts.removeValue(
        forKey: selectedCard.id
      )

      return
    }

    if let index = selectedCards.firstIndex(
      where: { $0.id == selectedCard.id }
    ) {
      selectedCards[index].quantity = quantity
    }
  }

  private func changePrinting(
    for selectedCard: SelectedCard,
    to printing: CardPrinting
  ) {
    guard CardPrintingVisibility.isSelectable(
      cardName: selectedCard.card.name,
      setCode: printing.setCode,
      cardNumber: printing.cardNumber
    ),
    let index = selectedCards.firstIndex(
      where: { $0.id == selectedCard.id }
    ) else {
      return
    }

    // A verified image belongs to one exact printing. Never carry that URL
    // across a set/collector-number change, even when the card name is equal.
    selectedCards[index].selectedSet = printing.setCode
    selectedCards[index].selectedCardNumber = printing.cardNumber
    selectedCards[index].fileReference =
      "\(printing.setCode):\(printing.cardNumber)"
    if let canonicalImageURL = CardPrintingVisibility.imageURL(
      cardName: selectedCard.card.name,
      setCode: printing.setCode,
      cardNumber: printing.cardNumber
    ) {
      // Do not let the Scryfall collection verifier replace the known-good
      // image for this canonical printing.
      selectedCards[index].verifiedArtworkURL = canonicalImageURL
      selectedCards[index].requiresVerifiedArtwork = false
      return
    }

    selectedCards[index].verifiedArtworkURL = nil
    selectedCards[index].requiresVerifiedArtwork = true

    let requestedCard = selectedCards[index]
    let requestedSet = printing.setCode
    let requestedNumber = printing.cardNumber

    // Re-resolve the exact selected printing. The identity guard below prevents
    // a slower response for an earlier selection from replacing a newer one.
    Task { @MainActor in
      let verifications = await ScryfallPrintingVerifier.verifiedPrintings(
        for: [requestedCard]
      )
      guard let verification = verifications[requestedCard.id],
            let currentIndex = selectedCards.firstIndex(
              where: { $0.id == requestedCard.id }
            ) else {
        return
      }

      guard selectedCards[currentIndex].selectedSet.caseInsensitiveCompare(requestedSet) == .orderedSame,
            selectedCards[currentIndex].selectedCardNumber.caseInsensitiveCompare(requestedNumber) == .orderedSame else {
        return
      }

      let correctedPrinting = verification.printing
      selectedCards[currentIndex].verifiedArtworkURL = verification.imageURL

      if verification.correctedReference {
        var correctedCard = selectedCards[currentIndex].card
        correctedCard.printings.removeAll {
          $0.setCode.caseInsensitiveCompare(requestedSet) == .orderedSame
            && $0.cardNumber.caseInsensitiveCompare(requestedNumber) == .orderedSame
        }

        if let existingIndex = correctedCard.printings.firstIndex(where: {
          $0.setCode.caseInsensitiveCompare(correctedPrinting.setCode) == .orderedSame
            && $0.cardNumber.caseInsensitiveCompare(correctedPrinting.cardNumber) == .orderedSame
        }) {
          correctedCard.printings[existingIndex] = correctedPrinting
        } else {
          correctedCard.printings.append(correctedPrinting)
        }

        selectedCards[currentIndex].card = correctedCard
        selectedCards[currentIndex].selectedSet = correctedPrinting.setCode
        selectedCards[currentIndex].selectedCardNumber = correctedPrinting.cardNumber
        selectedCards[currentIndex].fileReference =
          "\(correctedPrinting.setCode):\(correctedPrinting.cardNumber)"
      }
    }
  }

  // MARK: Format Panel

  private var formatPanel: some View {

    VStack(alignment: .leading, spacing: 12) {

      Text("Formats")
        .font(.title2)
        .fontWeight(.semibold)

      Text("Red: illegal cards • Yellow: deck rules • Green: legal • Gray: unverified. Select one or two commanders below.")
        .font(.caption)
        .foregroundStyle(.secondary)

      ScrollView {
        VStack(spacing: 4) {
          ForEach(MTGFormatOption.allCases) { format in
            formatRow(format)
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
      }
      .frame(minHeight: 100, maxHeight: .infinity)
      .scrollIndicators(.visible)

      Divider()

      ScrollView {
        legalityDetails
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(.trailing, 4)
      }
      .frame(minHeight: 0, maxHeight: .infinity)
      .scrollIndicators(.visible)
    }
    .padding(14)
    .background(Color.gray.opacity(0.07))
    .clipShape(RoundedRectangle(cornerRadius: 10))
  }

  private func formatStatus(
    for format: MTGFormatOption
  ) -> (color: Color, symbol: String)? {

    guard let report = legalityReportsByFormat[format] else {
      return nil
    }

    if !report.illegalCards.isEmpty {
      return (.red, "xmark.circle.fill")
    }

    if (format == .commander || format == .tinyLeaders)
        && !report.constructionRulesImplemented {
      return (.secondary, "questionmark.circle")
    }

    if !report.copyLimitViolations.isEmpty
        || !report.constructionIssues.isEmpty {
      return (.yellow, "exclamationmark.triangle.fill")
    }

    if !report.formatSupportsCardLegality
        || !report.constructionRulesImplemented
        || !report.unknownCards.isEmpty {
      return (.secondary, "questionmark.circle")
    }

    return (.green, "checkmark.circle.fill")
  }

  private func formatRow(
    _ format: MTGFormatOption
  ) -> some View {

    let isSelected = model.selectedFormat == format
    let status = formatStatus(for: format)
    let rowBackground = status.map {
      $0.color.opacity(0.14)
    } ?? (isSelected ? Color.accentColor.opacity(0.15) : Color.clear)
    let rowBorder = isSelected
      ? Color.accentColor
      : (status.map { $0.color.opacity(0.35) } ?? Color.clear)

    return Button {
      model.selectedFormat = format
    } label: {
      HStack {
        Text(format.title)
          .font(
            .system(
              size: 13,
              weight: isSelected ? .semibold : .regular
            )
          )
          .foregroundStyle(.primary)

        Spacer()

        if let status {
          Image(systemName: status.symbol)
            .font(.caption.weight(.semibold))
            .foregroundStyle(status.color)
            .accessibilityLabel(
              status.symbol == "xmark.circle.fill"
                ? "Illegal cards"
                : status.symbol == "exclamationmark.triangle.fill"
                  ? "Deck construction issue"
                  : status.symbol == "checkmark.circle.fill"
                    ? "Legal"
                    : "Unverified"
            )
        }

        if isSelected {
          Image(systemName: "checkmark")
            .font(.caption.weight(.bold))
            .foregroundStyle(Color.accentColor)
        }
      }
      .padding(.horizontal, 10)
      .padding(.vertical, 7)
      .background(rowBackground)
      .clipShape(RoundedRectangle(cornerRadius: 6))
      .overlay(
        RoundedRectangle(cornerRadius: 6)
          .stroke(rowBorder, lineWidth: isSelected ? 1.2 : 0.6)
      )
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
  }

  // MARK: Legality Details

  private var legalityDetails: some View {

    VStack(alignment: .leading, spacing: 10) {

      Text("Compatibility")
        .font(.headline)

      if isCheckingLegality {

        HStack(spacing: 8) {

          ProgressView()
            .controlSize(.small)

          Text("Checking cards...")
            .font(.caption)
            .foregroundStyle(.secondary)
        }

      } else if let legalityError {

        Label(
          "Check failed",
          systemImage: "exclamationmark.triangle"
        )
        .foregroundStyle(.red)

        Text(legalityError)
          .font(.caption)
          .foregroundStyle(.secondary)
          .textSelection(.enabled)

      } else if let report = legalityReport {

        legalityStatus(report)

        if !report.illegalCards.isEmpty {

          Divider()

          Text("Illegal Cards")
            .font(.subheadline.weight(.semibold))

          ForEach(report.illegalCards) { card in
            legalityCardRow(
              card,
              symbol: "xmark.circle.fill",
              color: .red
            )
          }
        }

        if !report.copyLimitViolations.isEmpty {

          Divider()

          Text("Copy Limit Exceeded")
            .font(.subheadline.weight(.semibold))

          ForEach(report.copyLimitViolations) { card in
            legalityCardRow(
              card,
              symbol: "exclamationmark.triangle.fill",
              color: .yellow
            )
          }
        }

        if !report.constructionIssues.isEmpty {

          Divider()

          Text("Deck Construction")
            .font(.subheadline.weight(.semibold))

          ForEach(report.constructionIssues, id: \.self) { issue in

            Text(issue)
              .font(.caption)
              .foregroundStyle(.secondary)
              .fixedSize(horizontal: false, vertical: true)
          }
        }

        if !report.restrictedCards.isEmpty {

          Divider()

          Text("Restricted Cards")
            .font(.subheadline.weight(.semibold))

          ForEach(report.restrictedCards) { card in
            legalityCardRow(
              card,
              symbol: "exclamationmark.circle.fill",
              color: .orange
            )
          }
        }

        if !report.unknownCards.isEmpty {

          Divider()

          Text("Unverified Cards")
            .font(.subheadline.weight(.semibold))

          ForEach(report.unknownCards) { card in
            legalityCardRow(
              card,
              symbol: "questionmark.circle",
              color: .secondary
            )
          }
        }

      } else {

        Text(
          selectedCards.isEmpty
            ? "Add cards to check compatibility."
            : "Waiting to check..."
        )
        .font(.caption)
        .foregroundStyle(.secondary)
      }
    }
    .frame(
      maxWidth: .infinity,
      alignment: .leading
    )
  }

  private func legalityStatus(
    _ report: DeckLegalityReport
  ) -> some View {

    let color: Color
    let title: String
    let symbol: String
    let explanation: String

    if !report.illegalCards.isEmpty {

      color = .red
      title = "Illegal Cards"
      symbol = "xmark.circle.fill"
      explanation = "One or more cards are not legal in this format."

    } else if !report.copyLimitViolations.isEmpty {

      color = .yellow
      title = "Copy Limit Exceeded"
      symbol = "exclamationmark.triangle.fill"
      explanation = "One or more cards exceed the format's copy limit."

    } else if (model.selectedFormat == .commander || model.selectedFormat == .tinyLeaders)
                && !report.constructionRulesImplemented {

      color = .secondary
      title = "Unverified"
      symbol = "questionmark.circle"
      explanation = model.selectedFormat == .tinyLeaders
        ? "Tiny Leaders rules could not be fully checked because mana value or colour-identity data is missing."
        : "One or more Commander deck-construction rules or colour identities could not be verified."

    } else if !report.constructionIssues.isEmpty {

      color = .orange
      title = "Deck Invalid"
      symbol = "exclamationmark.triangle.fill"
      explanation = "Card legality passed, but deck rules are not satisfied."

    } else if !report.unknownCards.isEmpty
                || !report.formatSupportsCardLegality
                || !report.constructionRulesImplemented {

      color = .secondary
      title = "Unverified"
      symbol = "questionmark.circle"
      explanation = model.selectedFormat == .richman
        ? "Deck size is checked, but this app cannot verify that cards came from the Richman draft pool."
        : "Some compatibility rules could not be checked."

    } else {

      color = .green
      title = "Legal"
      symbol = "checkmark.circle.fill"
      explanation = "Card legality and implemented deck rules passed."
    }

    return VStack(alignment: .leading, spacing: 5) {

      Label(
        title,
        systemImage: symbol
      )
      .font(.subheadline.weight(.semibold))
      .foregroundStyle(color)

      Text(explanation)
        .font(.caption)
        .foregroundStyle(.secondary)

      Text("\(model.selectedFormat == .tinyLeaders ? "Tiny Leader" : "Commander"): \(report.commanderCards) • Main deck: \(report.mainDeckCards) • Sideboard: \(report.sideboardCards)")
        .font(.caption2)
        .foregroundStyle(.secondary)
    }
  }

  private func legalityCardRow(
    _ card: CardLegalityResult,
    symbol: String,
    color: Color
  ) -> some View {

    HStack(alignment: .top, spacing: 6) {

      Image(systemName: symbol)
        .foregroundStyle(color)

      Text(card.name)
        .lineLimit(2)

      Spacer(minLength: 2)

      Text("×\(card.quantity)")
        .foregroundStyle(.secondary)
    }
    .font(.caption)
  }

  // MARK: Import

  private func handleImport(
    _ result: Result<[URL], Error>
  ) {

    switch result {

    case .success(let urls):

      guard let url = urls.first else {
        return
      }

      let hasAccess = url.startAccessingSecurityScopedResource()

      defer {
        if hasAccess {
          url.stopAccessingSecurityScopedResource()
        }
      }

      do {

        let text = try String(
          contentsOf: url,
          encoding: .utf8
        )

          deckName = url.deletingPathExtension().lastPathComponent
          Task { await importDeck(from: text) }

      } catch {

        fileError =
          "Could not read the file: \(error.localizedDescription)"
      }

    case .failure(let error):

      fileError =
        "Import failed: \(error.localizedDescription)"
    }
  }

  private func importDeck(
    from text: String
  ) async {

    var importedCards: [SelectedCard] = []
    var importedCardIndices: [String: Int] = [:]
    var errors: [String] = []
    var printingCorrectionMessages: [String] = []

    var cardLookup: [String: Card] = [:]

    let lines = text.components(separatedBy: .newlines)

    for (index, line) in lines.enumerated() {

      let lineNumber = index + 1

      let trimmedLine = line.trimmingCharacters(
        in: .whitespacesAndNewlines
      )

      guard !trimmedLine.isEmpty,
            !trimmedLine.hasPrefix("//"),
            !trimmedLine.hasPrefix("#"),
            !trimmedLine.uppercased().hasPrefix("NAME:"),
            !trimmedLine.uppercased().hasPrefix("AUTHOR:"),
            trimmedLine.uppercased() != "SIDEBOARD:"
      else {
        continue
      }

      guard let parsed = parseDCKLine(trimmedLine) else {

        errors.append(
          "Line \(lineNumber): Could not read this entry: \(trimmedLine)"
        )

        continue
      }

      let quantity = parsed.quantity
      let isSideboard = parsed.isSideboard
      let isCommander = parsed.isCommander
      let name = parsed.name

      guard quantity > 0 else {

        errors.append(
          "Line \(lineNumber): Invalid quantity for \(name)."
        )

        continue
      }

      let lookupKey = name.lowercased()
      let matchingCard: Card

      if let cachedCard = cardLookup[lookupKey] {
        matchingCard = cachedCard
      } else {
        do {
          guard let loadedCard = try await lookupCard(name) else {
            errors.append(
              "Line \(lineNumber): Card not found in database: \(name)"
            )
            continue
          }

          cardLookup[lookupKey] = loadedCard
          matchingCard = loadedCard
        } catch {
          errors.append(
            "Line \(lineNumber): Could not look up \(name): \(error.localizedDescription)"
          )
          continue
        }
      }

      var setCode = parsed.setCode
      var cardNumber = parsed.cardNumber
      var rawReference = parsed.rawReference

      if let canonicalPrinting = CardPrintingVisibility.canonicalReference(
        cardName: matchingCard.name,
        setCode: setCode,
        cardNumber: cardNumber
      ) {
        let canonicalReference = "\(canonicalPrinting.setCode):\(canonicalPrinting.cardNumber)"
        if rawReference.caseInsensitiveCompare(canonicalReference) != .orderedSame {
          printingCorrectionMessages.append(
            "\(rawReference) \(matchingCard.name) → \(canonicalReference)"
          )
        }
        setCode = canonicalPrinting.setCode
        cardNumber = canonicalPrinting.cardNumber
        rawReference = canonicalReference
      }

      // Resolve an unspecified number from the canonical, filtered printing list.
      let matchedPrinting = cardNumber == nil
        ? matchingCard.selectablePrintings.first(where: {
            $0.setCode.caseInsensitiveCompare(setCode) == .orderedSame
          }) ?? matchingCard.selectablePrintings.first
        : nil

      let displaySet = setCode
      let displayNumber = cardNumber ?? matchedPrinting?.cardNumber ?? "1"

      let importKey = "\(matchingCard.id)|\(rawReference)|\(isSideboard ? "SB" : "MAIN")|\(isCommander ? "CMDR" : "CARD")"

      if let existingIndex = importedCardIndices[importKey] {
        importedCards[existingIndex].quantity = isCommander ? 1 : importedCards[existingIndex].quantity + quantity
      } else {
        let selectedCard = SelectedCard(
          card: matchingCard,
          quantity: isCommander ? 1 : quantity,
          selectedSet: displaySet,
          selectedCardNumber: displayNumber,
          fileReference: rawReference,
          requiresVerifiedArtwork: true,
          isSideboard: isSideboard,
          isCommander: isCommander
        )

        importedCardIndices[importKey] = importedCards.count
        importedCards.append(selectedCard)
      }
    }

    let printingVerifications = await ScryfallPrintingVerifier.verifiedPrintings(
      for: importedCards
    )
    var artworkVerificationWarnings: [String] = []

    for index in importedCards.indices {
      if let canonicalImageURL = CardPrintingVisibility.imageURL(
        cardName: importedCards[index].card.name,
        setCode: importedCards[index].selectedSet,
        cardNumber: importedCards[index].selectedCardNumber
      ) {
        // Canonical artwork wins even if the printing lookup returns a stale
        // or mismatched Scryfall image URI.
        importedCards[index].verifiedArtworkURL = canonicalImageURL
        importedCards[index].requiresVerifiedArtwork = false
        continue
      }

      guard let verification = printingVerifications[importedCards[index].id] else {
        // Scryfall's collection/search API can miss a valid printing because
        // of transient failures or collector-number formatting. The exact
        // set + collector-number image endpoint is still a safe fallback,
        // since it cannot silently substitute another printing by name.
        let selectedPrinting = importedCards[index].card.printings.first {
          $0.setCode.caseInsensitiveCompare(importedCards[index].selectedSet) == .orderedSame
            && $0.cardNumber.caseInsensitiveCompare(importedCards[index].selectedCardNumber) == .orderedSame
        }
        let fallbackPrinting = CardPrinting(
          setCode: importedCards[index].selectedSet,
          cardNumber: importedCards[index].selectedCardNumber,
          rarity: selectedPrinting?.rarity ?? "unknown",
          isNightCard: selectedPrinting?.isNightCard ?? false
        )
        if let fallbackURL = fallbackPrinting.scryfallImageURL {
          importedCards[index].verifiedArtworkURL = fallbackURL
          importedCards[index].requiresVerifiedArtwork = false
        } else {
          artworkVerificationWarnings.append(importedCards[index].card.name)
        }
        continue
      }

      let previousSet = importedCards[index].selectedSet
      let previousNumber = importedCards[index].selectedCardNumber
      let correctedPrinting = verification.printing

      importedCards[index].verifiedArtworkURL = verification.imageURL
      importedCards[index].requiresVerifiedArtwork = verification.imageURL == nil

      if verification.correctedReference {
        var correctedCard = importedCards[index].card
        correctedCard.printings.removeAll {
          $0.setCode.caseInsensitiveCompare(previousSet) == .orderedSame
            && $0.cardNumber.caseInsensitiveCompare(previousNumber) == .orderedSame
        }

        if let existingIndex = correctedCard.printings.firstIndex(where: {
          $0.setCode.caseInsensitiveCompare(correctedPrinting.setCode) == .orderedSame
            && $0.cardNumber.caseInsensitiveCompare(correctedPrinting.cardNumber) == .orderedSame
        }) {
          correctedCard.printings[existingIndex] = correctedPrinting
        } else {
          correctedCard.printings.append(correctedPrinting)
        }

        importedCards[index].card = correctedCard
        importedCards[index].selectedSet = correctedPrinting.setCode
        importedCards[index].selectedCardNumber = correctedPrinting.cardNumber
        importedCards[index].fileReference =
          "\(correctedPrinting.setCode):\(correctedPrinting.cardNumber)"

        printingCorrectionMessages.append(
          "\(previousSet):\(previousNumber) \(correctedCard.name) → \(correctedPrinting.setCode):\(correctedPrinting.cardNumber)"
        )
      } else if !importedCards[index].card.printings.contains(where: {
        $0.setCode.caseInsensitiveCompare(correctedPrinting.setCode) == .orderedSame
          && $0.cardNumber.caseInsensitiveCompare(correctedPrinting.cardNumber) == .orderedSame
      }) {
        var verifiedCard = importedCards[index].card
        verifiedCard.printings.append(correctedPrinting)
        importedCards[index].card = verifiedCard
      }
    }

    // Commander entries take precedence over same-name main-deck copies.
    var commanderNames = Set<String>()
    var duplicateCommanderIDs = Set<UUID>()
    for card in importedCards where card.isCommander {
      let name = card.card.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
      if !commanderNames.insert(name).inserted {
        duplicateCommanderIDs.insert(card.id)
      }
    }

    let displacedIDs = Set(importedCards.compactMap { card -> UUID? in
      let name = card.card.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
      if duplicateCommanderIDs.contains(card.id) {
        return card.id
      }
      if !card.isCommander && commanderNames.contains(name) {
        return card.id
      }
      return nil
    })
    for id in displacedIDs { quantityDrafts.removeValue(forKey: id) }
    importedCards.removeAll { displacedIDs.contains($0.id) }
    for index in importedCards.indices where importedCards[index].isCommander {
      importedCards[index].isSideboard = false
      importedCards[index].quantity = 1
    }

    if importedCards.isEmpty {

      if !errors.isEmpty {

        importErrorReport = """
          No cards were imported.
          Import errors:
          \(errors.joined(separator: "\n\n"))
          """

      } else {

        importErrorReport =
          "The file did not contain any valid card entries."
      }

      return
    }

    selectedCards = importedCards
    artworkPreloadTask?.cancel()
    let cardsToPreload = importedCards
    artworkPreloadTask = Task {
      await AppCardImageStorage.preload(for: cardsToPreload)
    }
    quantityDrafts.removeAll()

    for card in importedCards {
      quantityDrafts[card.id] = String(card.quantity)
    }

    if !errors.isEmpty || !printingCorrectionMessages.isEmpty || !artworkVerificationWarnings.isEmpty {
      var report = "Successfully imported \(importedCards.count) card entries."

      if !printingCorrectionMessages.isEmpty {
        report += """

        
        Corrected mismatched printing references using Scryfall:
        \(printingCorrectionMessages.joined(separator: "\n"))
        """
      }

      if !artworkVerificationWarnings.isEmpty {
        report += """

        
        Scryfall could not verify artwork for:
        \(Array(Set(artworkVerificationWarnings)).sorted().joined(separator: "\n"))
        These cards are shown without local artwork to avoid displaying the wrong card.
        """
      }

      if !errors.isEmpty {
        report += """

        
        \(errors.count) import error(s):
        \(errors.joined(separator: "\n\n"))
        """
      }

      importErrorReport = report
    }
  }

  private func parseDCKLine(_ line: String) -> ParsedDCKLine? {
    DCKLineParser.parse(line)
  }
  
      
      private var exportFilename: String {
          let cleanedName = deckName
              .trimmingCharacters(in: .whitespacesAndNewlines)
              .replacingOccurrences(of: "/", with: "-")
              .replacingOccurrences(of: ":", with: "-")

          return cleanedName.isEmpty ? "Untitled" : cleanedName
      }
  // MARK: Export

  private var exportDeckText: String {
    let commanderLines = selectedCards
      .filter { $0.isCommander && !$0.isSideboard }
      .map { selectedCard in
        "CMDR: 1 [\(selectedCard.fileReference)] \(selectedCard.card.name)"
      }

    let mainDeckLines = selectedCards
      .filter { !$0.isSideboard && !$0.isCommander }
      .map { selectedCard in
        "\(selectedCard.quantity) [\(selectedCard.fileReference)] \(selectedCard.card.name)"
      }

    let sideboardLines = selectedCards
      .filter(\.isSideboard)
      .map { selectedCard in
        "SB: \(selectedCard.quantity) [\(selectedCard.fileReference)] \(selectedCard.card.name)"
      }

    return (commanderLines + mainDeckLines + sideboardLines).joined(separator: "\n")
  }

  private func handleExport(
    _ result: Result<URL, Error>
  ) {

    switch result {

    case .success:
      break

    case .failure(let error):

      fileError =
        "Export failed: \(error.localizedDescription)"
    }
  }
}

// MARK: - Preview

#Preview {
  ContentView(model: DeckAppModel(), sessionController: XMageSessionController())
}
