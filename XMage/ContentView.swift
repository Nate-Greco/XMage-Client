import SwiftUI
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

  var scryfallImageURL: URL? {
    // XMage uses an ASCII asterisk for Scryfall's star collector-number
    // suffix. Preserve that identity instead of collapsing it to another
    // printing with the same numeric prefix.
    let collectorNumber = cardNumber
      .replacingOccurrences(of: "*", with: "★")
      .replacingOccurrences(of: "†", with: "")
      .lowercased()
    guard let encodedNumber = collectorNumber.addingPercentEncoding(
      withAllowedCharacters: .urlPathAllowed
    ) else {
      return nil
    }

    let face = isNightCard ? "&face=back" : ""
    return URL(
      string: "https://scryfall.com/card/\(setCode.lowercased())/\(encodedNumber)?format=image&version=normal\(face)"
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
    let rarity: String?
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
            rarity: resolvedRecord.rarity ?? existingPrinting?.rarity ?? "rare",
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
      let printing = CardPrinting(
        setCode: selectedCard.selectedSet,
        cardNumber: selectedCard.selectedCardNumber,
        rarity: "rare",
        isNightCard: false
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

@MainActor
final class DeckAppModel: ObservableObject {
    @Published var selectedCards: [SelectedCard] = []
    @Published var isAddingToSideboard = false
    @Published var cardCount = 0
    @Published var isLoadingCards = true
    @Published var loadError: String?
    @Published var deckName = "Untitled"
    @Published var quantityDrafts: [UUID: String] = [:]
    @Published var searchText = ""
    @Published var selectedSetFilter = "All Sets"
    @Published var selectedCardTypes: Set<String> = []
    @Published var selectedRarities: Set<String> = []
    @Published var selectedColors: Set<String> = []
    @Published var selectedColorIdentity: Set<String> = []
    @Published var selectedFormat: MTGFormatOption = .standard
    @Published var selectedCompatibilityFormats: Set<MTGFormatOption> = []
    @Published var compatibilityFilterEnabled = false
    @Published var isFullSearchMode = false
    @Published var setCodes: [String] = []
    @Published var quickSearchResults: [Card] = []
    @Published var fullSearchResults: [Card] = []
    @Published var fullSearchResultCount = 0
    @Published var fullSearchScannedCount = 0
    @Published var isSearching = false
    @Published var isLoadingMoreSearchResults = false
    @Published var searchError: String?

    var hasMoreFullSearchResults: Bool {
        fullSearchScannedCount < fullSearchResultCount
    }

    private var database: CardDatabase?
    private var cancellables = Set<AnyCancellable>()
    private var searchTask: Task<Void, Never>?
    private var searchGeneration = 0

    init() {
        Publishers.CombineLatest3(
            Publishers.CombineLatest(
                Publishers.CombineLatest4(
                    $searchText,
                    $selectedSetFilter,
                    $selectedCardTypes,
                    $selectedRarities
                ),
                Publishers.CombineLatest($selectedColors, $selectedColorIdentity)
            ),
            $selectedCompatibilityFormats,
            $compatibilityFilterEnabled
        )
        .debounce(for: .milliseconds(120), scheduler: DispatchQueue.main)
        .sink { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refreshSearchResults()
            }
        }
        .store(in: &cancellables)
    }

    func loadDatabase() async throws {
        guard database == nil else { return }

        let loadedDatabase = try CardDatabaseLoader.openFromBundle()
        database = loadedDatabase

        async let loadedCount = loadedDatabase.cardCount()
        async let loadedSets = loadedDatabase.setCodes()

        cardCount = try await loadedCount
        setCodes = try await loadedSets
        isLoadingCards = false
        refreshSearchResults()
    }

    func refreshSearchResults() {
        guard let database else { return }

        searchGeneration += 1
        let generation = searchGeneration
        let filter = CardSearchFilter(
            query: searchText,
            selectedSet: selectedSetFilter == "All Sets" ? nil : selectedSetFilter,
            selectedTypes: selectedCardTypes,
            selectedRarities: selectedRarities,
            selectedColors: selectedColors,
            selectedColorIdentity: selectedColorIdentity
        )
        let databaseFilter = CardDatabaseSearch(filter: filter)
        let shouldLoadFullResults = isFullSearchMode
        let compatibilityFormats = selectedCompatibilityFormats
        let tinyLeader = selectedCards.first(where: { $0.isCommander && !$0.isSideboard })?.card
        let shouldFilterForCompatibility =
            compatibilityFilterEnabled && !compatibilityFormats.isEmpty

        searchTask?.cancel()
        isSearching = true
        isLoadingMoreSearchResults = false
        searchError = nil
        quickSearchResults = []

        if shouldLoadFullResults {
            fullSearchResults = []
            fullSearchResultCount = 0
            fullSearchScannedCount = 0
        }

        searchTask = Task { [weak self] in
            do {
                let quickRecords = try await database.search(databaseFilter, limit: 8)
                let quickCards = try quickRecords.map {
                    try CardDatabaseLoader.makeCard(from: $0)
                }
                let visibleQuickCards: [Card]
                if shouldFilterForCompatibility {
                    visibleQuickCards = try await Self.compatibleCards(
                        quickCards,
                        for: compatibilityFormats,
                        tinyLeader: tinyLeader
                    )
                } else {
                    visibleQuickCards = quickCards
                }

                guard let self,
                      generation == self.searchGeneration,
                      !Task.isCancelled else { return }

                self.quickSearchResults = visibleQuickCards

                if shouldLoadFullResults {
                    async let totalCount = database.countMatches(databaseFilter)
                    let fullRecords = try await database.search(databaseFilter, limit: 100)
                    let fullCount = try await totalCount
                    let fullCards = try fullRecords.map {
                        try CardDatabaseLoader.makeCard(from: $0)
                    }
                    let visibleFullCards: [Card]
                    if shouldFilterForCompatibility {
                        visibleFullCards = try await Self.compatibleCards(
                            fullCards,
                            for: compatibilityFormats,
                            tinyLeader: tinyLeader
                        )
                    } else {
                        visibleFullCards = fullCards
                    }

                    guard generation == self.searchGeneration,
                          !Task.isCancelled else { return }

                    self.fullSearchResults = visibleFullCards
                    self.fullSearchResultCount = fullCount
                    self.fullSearchScannedCount = fullRecords.count
                }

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
        guard let database,
              !isLoadingMoreSearchResults,
              hasMoreFullSearchResults else { return }

        let generation = searchGeneration
        let offset = fullSearchScannedCount
        let compatibilityFormats = selectedCompatibilityFormats
        let tinyLeader = selectedCards.first(where: { $0.isCommander && !$0.isSideboard })?.card
        let shouldFilterForCompatibility =
            compatibilityFilterEnabled && !compatibilityFormats.isEmpty
        let filter = CardSearchFilter(
            query: searchText,
            selectedSet: selectedSetFilter == "All Sets" ? nil : selectedSetFilter,
            selectedTypes: selectedCardTypes,
            selectedRarities: selectedRarities,
            selectedColors: selectedColors,
            selectedColorIdentity: selectedColorIdentity
        )
        let databaseFilter = CardDatabaseSearch(filter: filter)

        isLoadingMoreSearchResults = true
        Task { [weak self] in
            do {
                let records = try await database.search(
                    databaseFilter,
                    limit: 100,
                    offset: offset
                )
                let cards = try records.map {
                    try CardDatabaseLoader.makeCard(from: $0)
                }
                let visibleCards: [Card]
                if shouldFilterForCompatibility {
                    visibleCards = try await Self.compatibleCards(
                        cards,
                        for: compatibilityFormats,
                        tinyLeader: tinyLeader
                    )
                } else {
                    visibleCards = cards
                }

                guard let self, generation == self.searchGeneration else { return }
                self.fullSearchResults.append(contentsOf: visibleCards)
                self.fullSearchScannedCount += records.count
                if records.isEmpty {
                    self.fullSearchScannedCount = self.fullSearchResultCount
                }
                self.isLoadingMoreSearchResults = false
            } catch {
                guard let self, generation == self.searchGeneration else { return }
                self.isLoadingMoreSearchResults = false
                self.searchError = error.localizedDescription
            }
        }
    }

    private static func compatibleCards(
        _ cards: [Card],
        for formats: Set<MTGFormatOption>,
        tinyLeader: Card?
    ) async throws -> [Card] {
        // Freeform has no card restrictions, so it makes every card compatible.
        if formats.contains(.freeform) {
            return cards
        }

        let formatKeys = Array(
            Set(formats.compactMap(\.scryfallKey))
        ).sorted()
        let checksTinyLeaders = formats.contains(.tinyLeaders)

        guard !formatKeys.isEmpty || checksTinyLeaders else {
            // Richman is a draft format and requires a known draft pool.
            return cards
        }

        let names = cards.map(\.name) + (tinyLeader.map { [$0.name] } ?? [])
        let cardData = try await ScryfallLegalityService.shared.cardData(for: names)
        let leaderName = tinyLeader?.name
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        let leaderIdentity = leaderName.flatMap { cardData[$0]?.colorIdentity }.map {
            Set($0)
        }

        return cards.filter { card in
            let nameKey = card.name
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()

            if checksTinyLeaders {
                let identity = cardData[nameKey]?.colorIdentity.map { Set($0) }
                let tinyLeaderCompatible = TinyLeadersDeckValidator.isCardCompatible(
                    name: card.name,
                    manaValue: card.manaValue,
                    colorIdentity: identity,
                    leaderColorIdentity: leaderIdentity,
                    requiresFaceManaValueCheck: card.requiresFaceManaValueCheck
                ) ?? true
                if tinyLeaderCompatible {
                    return true
                }
            }

            guard !formatKeys.isEmpty else {
                return false
            }

            return CardSearchFilter.isCompatible(
                legalities: cardData[nameKey]?.legalities ?? [:],
                formatKeys: formatKeys
            )
        }
    }
}

// MARK: - Home Screen

struct ContentView: View {
    @ObservedObject var model: DeckAppModel
    let sessionController: XMageSessionController

    @Environment(\.openWindow) private var openWindow

    private var totalCards: Int {
        model.selectedCards.reduce(0) {
            $0 + $1.quantity
        }
    }

    var body: some View {
        VStack(spacing: 24) {
            HStack(alignment: .center) {
                Text("My Deck")
                    .font(.largeTitle)
                    .fontWeight(.bold)

                Spacer()

                XMageConnectionStatusButton(status: sessionController.status) {
                    openWindow(id: "xmage-network")
                }
            }

            if model.isLoadingCards {
                ProgressView("Loading XMage card database...")
            } else if let loadError = model.loadError {
                Text(loadError)
                    .foregroundStyle(.red)
                    .multilineTextAlignment(.center)
            } else {
                Text(
                    "\(totalCards) cards • \(model.cardCount) unique cards loaded"
                )
                .font(.title3)
                .foregroundStyle(.secondary)
            }

            if model.selectedCards.isEmpty {
                Text("Your deck is currently empty.")
                    .foregroundStyle(.secondary)
            } else {
                List(model.selectedCards) { selectedCard in
                    HStack {
                        Text(selectedCard.card.name)
                        Spacer()
                        Text("×\(selectedCard.quantity)")
                            .foregroundStyle(.secondary)
                        Text("[\(selectedCard.fileReference)]")
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(minHeight: 200)
            }

            HStack(spacing: 10) {
                Button {
                    openWindow(id: "battlefield-preview")
                } label: {
                    Label("Preview Battlefield", systemImage: "rectangle.on.rectangle")
                }
                .buttonStyle(.bordered)

                Button("Open Deck Builder") {
                    openWindow(id: "deck-builder")
                }
                .buttonStyle(.borderedProminent)
                .disabled(
                    model.isLoadingCards || model.cardCount == 0
                )
            }
        }
        .padding(32)
        .frame(minWidth: 500, minHeight: 400)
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
            selectedSetFilter: $model.selectedSetFilter,
            selectedCardTypes: $model.selectedCardTypes,
            selectedRarities: $model.selectedRarities,
            selectedColors: $model.selectedColors,
            selectedColorIdentity: $model.selectedColorIdentity,
            isFullSearchMode: $model.isFullSearchMode,
            isAddingToSideboard: $model.isAddingToSideboard,
            quickSearchResults: model.quickSearchResults,
            isSearching: model.isSearching,
            lookupCard: { name in try await model.card(named: name) }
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
        }
        .buttonStyle(.bordered)
        .help(status.lastError ?? (status.isConnected
            ? "XMage session is connected"
            : "Open the XMage connection window"))
    }
}

struct CardSearchWindowView: View {
 @ObservedObject var model: DeckAppModel
 let onDone: () -> Void
 @State private var searchQuantityDrafts: [String: String] = [:]
 private let colors = ["White", "Blue", "Black", "Red", "Green", "Colorless"]
 private let types = ["Creature","Instant","Sorcery","Artifact","Enchantment","Planeswalker","Land","Battle","Tribal","Kindred"]
 private let rarities = ["Common","Uncommon","Rare","Mythic Rare","Special"]
 private let columns = [GridItem(.adaptive(minimum: 175, maximum: 220), spacing: 16)]
 private var sets: [String] {
  model.setCodes
 }
 private var searchFilter: CardSearchFilter {
  CardSearchFilter(
   query: model.searchText,
   selectedSet: model.selectedSetFilter == "All Sets" ? nil : model.selectedSetFilter,
   selectedTypes: model.selectedCardTypes,
   selectedRarities: model.selectedRarities,
   selectedColors: model.selectedColors,
   selectedColorIdentity: model.selectedColorIdentity
  )
 }
 private func printings(_ card: Card) -> [CardPrinting] {
  let availablePrintings = card.selectablePrintings
  let matchedIDs = Set(searchFilter.matchingPrintings(availablePrintings.map {
   CardSearchPrinting(setCode: $0.setCode, cardNumber: $0.cardNumber, rarity: $0.rarity)
  }).map { "\($0.setCode):\($0.cardNumber)" })
  return availablePrintings.filter { matchedIDs.contains("\($0.setCode):\($0.cardNumber)") }
 }
 private var results: [Card] {
  model.isFullSearchMode ? model.fullSearchResults : model.quickSearchResults
 }
 private func typeBinding(_ t: String) -> Binding<Bool> {
  Binding(get: { model.selectedCardTypes.contains(t) }, set: { v in if v { model.selectedCardTypes.insert(t) } else { model.selectedCardTypes.remove(t) } })
 }
 private func rarityBinding(_ r: String) -> Binding<Bool> {
  Binding(get: { model.selectedRarities.contains(r) }, set: { v in if v { model.selectedRarities.insert(r) } else { model.selectedRarities.remove(r) } })
 }
 private func colorBinding(_ color: String) -> Binding<Bool> {
  Binding(get: { model.selectedColors.contains(color) }, set: { v in if v { model.selectedColors.insert(color) } else { model.selectedColors.remove(color) } })
 }
 private func colorIdentityBinding(_ color: String) -> Binding<Bool> {
  Binding(get: { model.selectedColorIdentity.contains(color) }, set: { v in if v { model.selectedColorIdentity.insert(color) } else { model.selectedColorIdentity.remove(color) } })
 }
 private var filters: some View {
  Menu {
   Section("Colours") { ForEach(colors,id:\.self) { Toggle($0,isOn:colorBinding($0)).toggleStyle(.checkbox) } }
   Section("Colour Identity") { ForEach(colors,id:\.self) { Toggle($0,isOn:colorIdentityBinding($0)).toggleStyle(.checkbox) } }
   Section("Card Types") { ForEach(types,id:\.self) { Toggle($0,isOn:typeBinding($0)).toggleStyle(.checkbox) } }
   Section("Rarity") { ForEach(rarities,id:\.self) { Toggle($0,isOn:rarityBinding($0)).toggleStyle(.checkbox) } }
   Divider()
   Button("Clear Filters") { model.selectedColors.removeAll(); model.selectedColorIdentity.removeAll(); model.selectedCardTypes.removeAll(); model.selectedRarities.removeAll() }
  } label: { Label("Filters (\(model.selectedColors.count + model.selectedColorIdentity.count + model.selectedCardTypes.count + model.selectedRarities.count))",systemImage:"line.3.horizontal.decrease.circle") }
 }
 private var compatibilityToggle: Binding<Bool> {
  Binding(
   get: { model.compatibilityFilterEnabled },
   set: { enabled in
    if enabled && model.selectedCompatibilityFormats.isEmpty {
     let defaultFormat = model.selectedFormat.supportsCompatibilityFilter
      ? model.selectedFormat
      : MTGFormatOption.standard
     model.selectedCompatibilityFormats.insert(defaultFormat)
    }
    model.compatibilityFilterEnabled = enabled
   }
  )
 }
 private func compatibilityFormatBinding(_ format: MTGFormatOption) -> Binding<Bool> {
  Binding(
   get: { model.selectedCompatibilityFormats.contains(format) },
   set: { selected in
    if selected {
     model.selectedCompatibilityFormats.insert(format)
     model.compatibilityFilterEnabled = true
    } else {
     model.selectedCompatibilityFormats.remove(format)
     if model.selectedCompatibilityFormats.isEmpty {
      model.compatibilityFilterEnabled = false
     }
    }
   }
  )
 }
 private var compatibilityFilter: some View {
  Menu {
   Toggle("Only show compatible cards", isOn: compatibilityToggle)
   Divider()
   Section("Formats • match any selected") {
    ForEach(MTGFormatOption.allCases) { format in
     Toggle(
      format.title,
      isOn: compatibilityFormatBinding(format)
     )
     .disabled(!format.supportsCompatibilityFilter)
    }
   }
   Text("Legal or compatible in at least one selected format.")
   Text("Tiny Leaders checks mana value, its ban list, and the selected leader's colour identity. Freeform allows all cards. Richman needs a draft pool, which this app does not track.")
  } label: {
   Label(
    model.compatibilityFilterEnabled
     ? "Compatibility On (\(model.selectedCompatibilityFormats.count))"
     : "Compatibility (\(model.selectedCompatibilityFormats.count))",
    systemImage: "checkmark.shield"
   )
  }
 }
 var body: some View {
  VStack(spacing:0) {
   HStack(spacing:10) {
    TextField("Search \(model.cardCount) cards...",text:$model.searchText).textFieldStyle(.roundedBorder).font(.title3).onSubmit { model.isFullSearchMode = true }
    Picker("Set",selection:$model.selectedSetFilter) { Text("All Sets").tag("All Sets"); ForEach(sets,id:\.self) { Text($0).tag($0) } }.frame(width:145)
    Picker("Add to",selection:$model.isAddingToSideboard) {
     Text("Main Deck").tag(false)
     Text("Sideboard").tag(true)
    }.frame(width:130)
    filters
    compatibilityFilter
    Button("Back to Deck") { onDone() }.keyboardShortcut(.cancelAction)
   }.padding(16)
   Divider()
   if model.isFullSearchMode { fullResults } else { quickResults }
  }
  .frame(minWidth:model.isFullSearchMode ? 1000:620,minHeight:model.isFullSearchMode ? 680:450)
  .background(Color(nsColor:.windowBackgroundColor))
  .onAppear { model.refreshSearchResults() }
  .onChange(of: model.isFullSearchMode) { _, isFullSearch in
   if isFullSearch { model.refreshSearchResults() }
  }
 }
 private var quickResults: some View {
  VStack(alignment:.leading,spacing:10) {
   HStack { Text("Quick Add").font(.title2.weight(.semibold)); Spacer(); Text("\(model.selectedCards.reduce(0){$0+$1.quantity}) cards in deck").font(.caption).foregroundStyle(.secondary) }.padding(.horizontal,16).padding(.top,12)
   if model.searchText.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty {
    ContentUnavailableView("Search for a card",systemImage:"magnifyingglass",description:Text("Type a card name. Press Return to open full search results.")).frame(maxWidth:.infinity,maxHeight:.infinity)
   } else if model.isSearching && results.isEmpty {
    ProgressView("Searching card database...")
     .frame(maxWidth:.infinity,maxHeight:.infinity)
   } else if let searchError = model.searchError {
    ContentUnavailableView("Search failed",systemImage:"exclamationmark.triangle",description:Text(searchError))
     .frame(maxWidth:.infinity,maxHeight:.infinity)
   } else if results.isEmpty {
    ContentUnavailableView("No matching cards",systemImage:"magnifyingglass",description:Text("Try another name or adjust your filters.")).frame(maxWidth:.infinity,maxHeight:.infinity)
   } else {
    ScrollView { LazyVStack(spacing:6) { ForEach(Array(results.prefix(12))) { c in quickRow(c) } }.padding(.horizontal,12).padding(.bottom,12) }
   }
   HStack { Text("Click a result to add one copy.").font(.caption).foregroundStyle(.secondary); Spacer(); Text("Press Return for full artwork").font(.caption).foregroundStyle(.secondary) }.padding(.horizontal,16).padding(.bottom,12)
  }
 }
 private func quickRow(_ card: Card) -> some View {
  HStack(spacing: 12) {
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

 private func searchQuantityKey(for card: Card, isSideboard: Bool) -> String {
  "\(isSideboard ? "sideboard" : "main"):\(card.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())"
 }

 private func selectedQuantity(for card: Card, isSideboard: Bool) -> Int {
  model.selectedCards
   .filter {
    $0.card.name.caseInsensitiveCompare(card.name) == .orderedSame
     && $0.isSideboard == isSideboard
     && !$0.isCommander
   }
   .reduce(0) { $0 + $1.quantity }
 }

 private func searchQuantityBinding(
  for card: Card,
  isSideboard: Bool
 ) -> Binding<String> {
  let key = searchQuantityKey(for: card, isSideboard: isSideboard)
  return Binding(
   get: {
    searchQuantityDrafts[key] ?? String(selectedQuantity(for: card, isSideboard: isSideboard))
   },
   set: { newValue in
    searchQuantityDrafts[key] = newValue
   }
  )
 }

 private func commitSearchQuantity(for card: Card, isSideboard: Bool) {
  let key = searchQuantityKey(for: card, isSideboard: isSideboard)
  guard let value = Int(searchQuantityDrafts[key] ?? ""),
        value >= 0 else {
   searchQuantityDrafts[key] = String(selectedQuantity(for: card, isSideboard: isSideboard))
   return
  }

  setSearchQuantity(value, for: card, isSideboard: isSideboard)
  searchQuantityDrafts[key] = String(selectedQuantity(for: card, isSideboard: isSideboard))
 }

 private func setSearchQuantity(
  _ quantity: Int,
  for card: Card,
  isSideboard: Bool
 ) {
  guard quantity >= 0 else { return }

  let matchingIDs = model.selectedCards
   .filter {
    $0.card.name.caseInsensitiveCompare(card.name) == .orderedSame
     && $0.isSideboard == isSideboard
     && !$0.isCommander
   }
   .map(\.id)
  let currentQuantity = matchingIDs.reduce(0) { total, id in
   total + (model.selectedCards.first(where: { $0.id == id })?.quantity ?? 0)
  }

  if quantity == 0 {
   let ids = Set(matchingIDs)
   model.selectedCards.removeAll { ids.contains($0.id) }
   for id in matchingIDs {
    model.quantityDrafts.removeValue(forKey: id)
   }
  } else if quantity > currentQuantity {
   let difference = quantity - currentQuantity

   if let firstID = matchingIDs.first,
      let firstIndex = model.selectedCards.firstIndex(where: { $0.id == firstID }) {
    model.selectedCards[firstIndex].quantity += difference
    model.quantityDrafts[firstID] = String(model.selectedCards[firstIndex].quantity)
   } else if let printing = printings(card).first {
    let item = SelectedCard(
     card: card,
     quantity: quantity,
     selectedSet: printing.setCode,
     selectedCardNumber: printing.cardNumber,
     isSideboard: isSideboard
    )
    model.selectedCards.append(item)
    model.quantityDrafts[item.id] = String(quantity)
   }
  } else if quantity < currentQuantity {
   var remainingToRemove = currentQuantity - quantity

   for id in matchingIDs.reversed() where remainingToRemove > 0 {
    guard let index = model.selectedCards.firstIndex(where: { $0.id == id }) else {
     continue
    }

    let removed = min(model.selectedCards[index].quantity, remainingToRemove)
    let updatedQuantity = model.selectedCards[index].quantity - removed
    remainingToRemove -= removed

    if updatedQuantity == 0 {
     model.selectedCards.remove(at: index)
     model.quantityDrafts.removeValue(forKey: id)
    } else {
     model.selectedCards[index].quantity = updatedQuantity
     model.quantityDrafts[id] = String(updatedQuantity)
    }
   }
  }

  searchQuantityDrafts[searchQuantityKey(for: card, isSideboard: isSideboard)] =
   String(selectedQuantity(for: card, isSideboard: isSideboard))
 }

 private func searchQuantityEditor(
  for card: Card,
  label: String,
  isSideboard: Bool
 ) -> some View {
  let quantity = selectedQuantity(for: card, isSideboard: isSideboard)

  return HStack(spacing: 3) {
   Text(label)
    .font(.system(size: 9, weight: .semibold))
    .frame(width: 23, alignment: .leading)

   Button {
    setSearchQuantity(quantity - 1, for: card, isSideboard: isSideboard)
   } label: {
    Image(systemName: "minus")
     .font(.system(size: 9, weight: .bold))
     .frame(width: 15, height: 17)
   }
   .buttonStyle(.plain)
   .disabled(quantity == 0)
   .opacity(quantity == 0 ? 0.35 : 1)

   TextField(
    "0",
    text: searchQuantityBinding(for: card, isSideboard: isSideboard)
   )
   .textFieldStyle(.plain)
   .font(.system(size: 10, weight: .semibold, design: .monospaced))
   .multilineTextAlignment(.center)
   .frame(width: 26)
   .padding(.vertical, 2)
   .background(Color.primary.opacity(0.08))
   .clipShape(RoundedRectangle(cornerRadius: 3))
   .onSubmit {
    commitSearchQuantity(for: card, isSideboard: isSideboard)
   }

   Button {
    setSearchQuantity(quantity + 1, for: card, isSideboard: isSideboard)
   } label: {
    Image(systemName: "plus")
     .font(.system(size: 9, weight: .bold))
     .frame(width: 15, height: 17)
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
  let mainQuantity = selectedQuantity(for: card, isSideboard: false)
  let sideboardQuantity = selectedQuantity(for: card, isSideboard: true)

  return Group {
   if mainQuantity == 0 && sideboardQuantity == 0 {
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
    .help("Add one copy to \(model.isAddingToSideboard ? "Sideboard" : "Main Deck")")
   } else {
    VStack(alignment: .trailing, spacing: 3) {
     if mainQuantity > 0 || !model.isAddingToSideboard {
      searchQuantityEditor(for: card, label: "Main", isSideboard: false)
     }
     if sideboardQuantity > 0 || model.isAddingToSideboard {
      searchQuantityEditor(for: card, label: "SB", isSideboard: true)
     }
    }
   }
  }
 }

 private var fullResults: some View {
  VStack(alignment:.leading,spacing:10) {
   HStack {
    Text("Search Results").font(.title2.weight(.semibold))
    Spacer()
    Text(
     model.compatibilityFilterEnabled
      ? "\(model.fullSearchResults.count) compatible • \(model.fullSearchScannedCount) scanned"
      : "\(model.fullSearchResultCount) cards"
    ).font(.caption).foregroundStyle(.secondary)
   }.padding(.horizontal,16).padding(.top,12)

   if model.isSearching && model.fullSearchResults.isEmpty {
    ProgressView("Searching card database...")
     .frame(maxWidth:.infinity,maxHeight:.infinity)
   } else if let searchError = model.searchError {
    ContentUnavailableView("Search failed",systemImage:"exclamationmark.triangle",description:Text(searchError))
     .frame(maxWidth:.infinity,maxHeight:.infinity)
   } else if model.fullSearchResults.isEmpty && !model.hasMoreFullSearchResults {
    ContentUnavailableView(
     "No matching cards",
     systemImage:"magnifyingglass",
     description:Text("Try another name or adjust your filters.")
    )
     .frame(maxWidth:.infinity,maxHeight:.infinity)
   } else {
    ScrollView {
     if model.fullSearchResults.isEmpty {
      ContentUnavailableView(
       "No compatible cards in this batch",
       systemImage:"checkmark.shield",
       description:Text("Load more results to continue checking cards against the selected formats.")
      )
      .frame(maxWidth:.infinity,minHeight:220)
     } else {
      LazyVGrid(columns:columns,alignment:.leading,spacing:16) {
       ForEach(model.fullSearchResults) { c in artworkCard(c) }
      }.padding(16)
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
      .padding(.bottom,16)
     }
    }
   }
  }
 }
 private func artworkCard(_ card: Card) -> some View {
  let printing = printings(card).first
  let imageURL = printing.flatMap {
   CardPrintingVisibility.imageURL(
    cardName: card.name,
    setCode: $0.setCode,
    cardNumber: $0.cardNumber
   ) ?? $0.scryfallImageURL
  }
  let printingID = printing.map {
   CardImageIdentity.printingID(
    cardName: card.name,
    setCode: $0.setCode,
    collectorNumber: $0.cardNumber
   )
  }

  return VStack(alignment: .leading, spacing: 7) {
   ZStack(alignment: .topTrailing) {
    Button {
     add(card)
    } label: {
     Group {
      if let imageURL, let printingID {
       RemoteCardArtwork(url: imageURL, printingID: printingID)
        .frame(maxWidth: .infinity)
        .clipShape(RoundedRectangle(cornerRadius: 8))
      } else {
       ZStack {
        RoundedRectangle(cornerRadius: 8)
         .fill(Color.gray.opacity(0.15))

        VStack(spacing: 8) {
         Image(systemName: "rectangle.portrait")
          .font(.largeTitle)

         Text(card.name)
          .font(.headline)
          .multilineTextAlignment(.center)

         Text("Artwork unavailable")
          .font(.caption)
          .foregroundStyle(.secondary)
        }
        .padding(12)
       }
       .aspectRatio(5.0 / 7.0, contentMode: .fit)
      }
     }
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

 private func add(_ c: Card) {
  add(c, isSideboard: model.isAddingToSideboard)
 }

 private func add(_ c: Card, isSideboard: Bool) {
  guard let p = printings(c).first else { return }
  if let i = model.selectedCards.firstIndex(where: {
    $0.card.name.caseInsensitiveCompare(c.name) == .orderedSame
      && $0.selectedSet == p.setCode
      && $0.selectedCardNumber == p.cardNumber
      && $0.isSideboard == isSideboard
      && !$0.isCommander
  }) {
    model.selectedCards[i].quantity += 1
    model.quantityDrafts[model.selectedCards[i].id] = String(model.selectedCards[i].quantity)
  } else {
    let item = SelectedCard(
      card: c,
      quantity: 1,
      selectedSet: p.setCode,
      selectedCardNumber: p.cardNumber,
      isSideboard: isSideboard
    )
    model.selectedCards.append(item)
    model.quantityDrafts[item.id] = "1"
  }

  searchQuantityDrafts[searchQuantityKey(for: c, isSideboard: isSideboard)] =
   String(selectedQuantity(for: c, isSideboard: isSideboard))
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
    @Binding var selectedSetFilter: String
    @Binding var selectedCardTypes: Set<String>
    @Binding var selectedRarities: Set<String>
    @Binding var selectedColors: Set<String>
    @Binding var selectedColorIdentity: Set<String>
    @Binding var isFullSearchMode: Bool
    @Binding var isAddingToSideboard: Bool

    let quickSearchResults: [Card]
    let isSearching: Bool
    let lookupCard: (String) async throws -> Card?

  @State private var showingCardSearch = false
  @State private var showingImporter = false
  @State private var showingExporter = false
  @State private var artworkPreloadTask: Task<Void, Never>?

  @State private var fileError: String?
  @State private var importErrorReport: String?
  @State private var deckDisplayMode: DeckCardDisplayMode = .text
  @State private var hoveredPreviewCardID: UUID?
  @State private var cardOptionsPopoverID: UUID?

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
              onDone: {
                showingCardSearch = false
                isFullSearchMode = false
              }
            )
          } else {
            mainContent
              .searchable(
                text: $searchText,
                placement: .toolbar,
                prompt: "Search cards..."
              )
              .searchSuggestions {
                if !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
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
          minWidth: 1000,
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
        await refreshLegality()
      }
      .onDisappear {
        artworkPreloadTask?.cancel()
      }
    }

  // MARK: Main Content Layout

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

            Text("\(commanderTotal) commander • \(mainDeckTotal) main • \(sideboardTotal) sideboard")
                .font(.title3)
                .foregroundStyle(.secondary)
        }
    }

  // MARK: File Controls

  private var fileControls: some View {

    HStack(spacing: 12) {

      Button {
        showingImporter = true
      } label: {
        Label("Import .dck", systemImage: "folder")
      }
      .buttonStyle(.bordered)

      Button {
        isAddingToSideboard = false
        openFullCardSearch()
      } label: {
        Label("Search Cards", systemImage: "magnifyingglass")
      }
      .buttonStyle(.bordered)

      Button {
        showingExporter = true
      } label: {
        Label("Export .dck", systemImage: "square.and.arrow.up")
      }
      .buttonStyle(.bordered)

      Spacer(minLength: 12)
    }
  }

  private func openFullCardSearch() {
    isFullSearchMode = true
    showingCardSearch = true
    model.refreshSearchResults()
  }

  private func addQuickSearchCard(_ card: Card) {
    let filter = CardSearchFilter(
      query: searchText,
      selectedSet: selectedSetFilter == "All Sets" ? nil : selectedSetFilter,
      selectedTypes: selectedCardTypes,
      selectedRarities: selectedRarities,
      selectedColors: selectedColors,
      selectedColorIdentity: selectedColorIdentity
    )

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
        && $0.isSideboard == isAddingToSideboard
    }) {
      selectedCards[index].quantity += 1
      quantityDrafts[selectedCards[index].id] = String(selectedCards[index].quantity)
    } else {
      let selectedCard = SelectedCard(
        card: card,
        quantity: 1,
        selectedSet: printing.setCode,
        selectedCardNumber: printing.cardNumber,
        isSideboard: isAddingToSideboard
      )
      selectedCards.append(selectedCard)
      quantityDrafts[selectedCard.id] = "1"
    }

  }

  // MARK: Selected Cards  // MARK: Selected Cards

  private var selectedSection: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack(spacing: 12) {
        Text("Deck Contents")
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

      if model.selectedFormat == .commander
          || model.selectedFormat == .tinyLeaders
          || !commanderCards.isEmpty {
        commanderZone
      }

      HStack(alignment: .top, spacing: 12) {
        ScrollView {
          LazyVStack(alignment: .leading, spacing: 14) {
            deckZone(isSideboard: false)

            if sideboardTotal > 0 {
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
    .frame(width: 306, alignment: .topLeading)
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
        Text(isSideboard ? "Sideboard" : "Main Deck")
          .font(.headline)

        Spacer(minLength: 4)

        Text("\(cardCount) cards")
          .font(.caption)
          .foregroundStyle(.secondary)
      }

      Divider()

      if groups.isEmpty {
        ContentUnavailableView(
          "Main deck is empty",
          systemImage: "rectangle.stack",
          description: Text("Use Add to search for cards.")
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

    guard let result = legalityReport?.cardResults.first(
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
    refreshTinyLeaderCompatibilityIfNeeded()
  }

  private func moveCommanderToMainDeck(_ selectedCard: SelectedCard) {
    guard let index = selectedCards.firstIndex(where: { $0.id == selectedCard.id }),
          selectedCards[index].isCommander else { return }
    selectedCards[index].isCommander = false
    selectedCards[index].isSideboard = false
    selectedCards[index].quantity = 1
    quantityDrafts[selectedCard.id] = "1"
    refreshTinyLeaderCompatibilityIfNeeded()
  }

  private func refreshTinyLeaderCompatibilityIfNeeded() {
    guard model.compatibilityFilterEnabled,
          model.selectedCompatibilityFormats.contains(.tinyLeaders) else {
      return
    }
    model.refreshSearchResults()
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
      refreshTinyLeaderCompatibilityIfNeeded()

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
        let fallbackPrinting = CardPrinting(
          setCode: importedCards[index].selectedSet,
          cardNumber: importedCards[index].selectedCardNumber,
          rarity: "rare",
          isNightCard: false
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
    isAddingToSideboard = false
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
