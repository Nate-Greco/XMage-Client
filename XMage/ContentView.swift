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

struct CardPrinting: Identifiable, Hashable {
  var id: String { "\(setCode):\(cardNumber)" }

  let setCode: String
  let cardNumber: String
  let rarity: String
  let isNightCard: Bool

  var scryfallImageURL: URL? {
    let cleanNumber = cardNumber
      .replacingOccurrences(of: "*", with: "")
      .replacingOccurrences(of: "†", with: "")
      .lowercased()

    let face = isNightCard ? "&face=back" : ""

    return URL(
      string:
        "https://scryfall.com/card/\(setCode.lowercased())/\(cleanNumber)?format=image&version=normal\(face)"
    )
  }
}

struct Card: Identifiable {
  let id: String
  let name: String
  let manaCost: String
  let typeLine: String
  let rulesText: String
  let statsLine: String?
  let types: [String]
  let colors: [String]
  var printings: [CardPrinting]

  var sets: [String] {
    var seen = Set<String>()

    return printings.compactMap { printing in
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
  let card: Card
  var quantity: Int
  var selectedSet: String
  var selectedCardNumber: String
  var fileReference: String

  init(
    card: Card,
    quantity: Int,
    selectedSet: String,
    selectedCardNumber: String? = nil,
    fileReference: String? = nil
  ) {
    self.id = UUID()
    self.card = card
    self.quantity = quantity
    self.selectedSet = selectedSet

    let resolvedNumber =
      selectedCardNumber
      ?? card.printings.first(where: { $0.setCode == selectedSet })?.cardNumber
      ?? card.printings.first?.cardNumber
      ?? "1"

    self.selectedCardNumber = resolvedNumber
    self.fileReference = fileReference ?? "\(selectedSet):\(resolvedNumber)"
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
    case .richman: return "Richman"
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

private struct ScryfallCollectionResponse: Decodable {
  struct Card: Decodable {
    let name: String
    let legalities: [String: String]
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

  private var cache: [String: [String: String]] = [:]

  private func normalizedName(_ name: String) -> String {
    name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
  }

  func legalities(
    for cardNames: [String]
  ) async throws -> [String: [String: String]] {

    let uniqueNames = Array(
      Set(cardNames.map { normalizedName($0) })
    )

    var results: [String: [String: String]] = [:]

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
              "Scryfall could not return card legality data."
          ]
        )
      }

      let decoded = try JSONDecoder().decode(
        ScryfallCollectionResponse.self,
        from: data
      )

      for card in decoded.data {
        let key = normalizedName(card.name)
        cache[key] = card.legalities
        results[key] = card.legalities
      }

      // Cache cards that Scryfall did not find as unknown.
      let returnedNames = Set(
        decoded.data.map { normalizedName($0.name) }
      )

      for name in batch where !returnedNames.contains(name) {
        cache[name] = [:]
        results[name] = [:]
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

    // Group printings by card name so different printings
    // contribute to the same copy count.

    let groupedCards = Dictionary(
      grouping: cards,
      by: { $0.card.name.lowercased() }
    )

    let quantities = groupedCards.mapValues { entries in
      entries.reduce(0) { $0 + $1.quantity }
    }

    let names = groupedCards.values.compactMap {
      $0.first?.card.name
    }

    let totalCards = cards.reduce(0) {
      $0 + $1.quantity
    }

    let constructionRulesImplemented =
      format.constructionRule != nil

    // Formats without a Scryfall legality key cannot be checked.

    guard let formatKey = format.scryfallKey else {

      let unknownResults: [CardLegalityResult] =
        groupedCards.values.compactMap { entries in

          guard let first = entries.first else {
            return nil
          }

          return CardLegalityResult(
            name: first.card.name,
            quantity: entries.reduce(0) {
              $0 + $1.quantity
            },
            status: .unknown,
            exceedsCopyLimit: false
          )
        }

      return DeckLegalityReport(
        cardResults: unknownResults,
        constructionIssues: [],
        totalCards: totalCards,
        formatSupportsCardLegality: false,
        constructionRulesImplemented: constructionRulesImplemented
      )
    }

    let legalityData = try await ScryfallLegalityService.shared.legalities(
      for: names
    )

    var cardResults: [CardLegalityResult] = []
    var issues: [String] = []

    for (normalizedName, entries) in groupedCards {

      guard let first = entries.first else {
        continue
      }

      let quantity = quantities[normalizedName] ?? 0
      let legality = legalityData[normalizedName]?[formatKey]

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

    // Check minimum deck size.

    if let rule = format.constructionRule,
       totalCards < rule.minimumCards {

      issues.append(
        "Deck needs at least \(rule.minimumCards) cards. Currently: \(totalCards)."
      )
    }

    return DeckLegalityReport(
      cardResults: cardResults.sorted {
        $0.name.localizedCaseInsensitiveCompare($1.name)
          == .orderedAscending
      },
      constructionIssues: issues,
      totalCards: totalCards,
      formatSupportsCardLegality: true,
      constructionRulesImplemented: constructionRulesImplemented
    )
  }
}

// MARK: - Database Loader

enum CardDatabaseLoader {

  static func loadFromBundle() async throws -> [Card] {

    guard let url = Bundle.main.url(
      forResource: "cards",
      withExtension: "json"
    ) else {
      throw NSError(
        domain: "CardDatabase",
        code: 404,
        userInfo: [
          NSLocalizedDescriptionKey:
            "cards.json was not found in the app bundle."
        ]
      )
    }

    return try await Task.detached(
      priority: .userInitiated
    ) {

      let data = try Data(contentsOf: url)

      let rawCards = try JSONDecoder().decode(
        [XMageRawCard].self,
        from: data
      )

      var grouped: [
        String: (sample: XMageRawCard, printings: [CardPrinting])
      ] = [:]

      for raw in rawCards {

        if raw.nightCard == true || raw.splitCardHalf == true {
          continue
        }

        let printing = CardPrinting(
          setCode: raw.setCode,
          cardNumber: raw.cardNumber,
          rarity: raw.rarity ?? "",
          isNightCard: raw.nightCard ?? false
        )

        if grouped[raw.name] != nil {
          grouped[raw.name]?.printings.append(printing)
        } else {
          grouped[raw.name] = (
            sample: raw,
            printings: [printing]
          )
        }
      }

      let loadedCards: [Card] = grouped.values.map { entry in

        let sample: XMageRawCard = entry.sample

        let formattedMana = (sample.manaCosts ?? "")
          .replacingOccurrences(of: "@@@", with: "")

        let supers = (sample.supertypes ?? "")
          .components(separatedBy: "@@@")
          .filter { !$0.isEmpty }

        let types = (sample.types ?? "")
          .components(separatedBy: "@@@")
          .filter { !$0.isEmpty }

        let colors = [
          ("White", sample.white == true),
          ("Blue", sample.blue == true),
          ("Black", sample.black == true),
          ("Red", sample.red == true),
          ("Green", sample.green == true)
        ]
        .compactMap { $0.1 ? $0.0 : nil }

        let subs = (sample.subtypes ?? "")
          .components(separatedBy: "@@@")
          .filter { !$0.isEmpty }

        let mainTypes = (supers + types)
          .map { $0.capitalized }
          .joined(separator: " ")

        let typeLine = subs.isEmpty
          ? mainTypes
          : "\(mainTypes) — \(subs.joined(separator: " "))"

        let rulesText = (sample.rules ?? "")
          .components(separatedBy: "@@@")
          .filter { !$0.isEmpty }
          .joined(separator: "\n")
          .replacingOccurrences(of: "{this}", with: sample.name)
          .replacingOccurrences(of: "<br>", with: "\n")
          .replacingOccurrences(of: "<i>", with: "")
          .replacingOccurrences(of: "</i>", with: "")

        let statsLine: String? = {

          let isCreatureOrVehicle = types.contains {
            $0.caseInsensitiveCompare("Creature") == .orderedSame
              || $0.caseInsensitiveCompare("Vehicle") == .orderedSame
          }

          if isCreatureOrVehicle,
             let power = sample.power,
             let toughness = sample.toughness,
             !power.isEmpty,
             !toughness.isEmpty {
            return "\(power)/\(toughness)"
          }

          if let loyalty = sample.startingLoyalty,
             !loyalty.isEmpty {
            return "Loyalty: \(loyalty)"
          }

          if let defense = sample.startingDefense,
             !defense.isEmpty {
            return "Defense: \(defense)"
          }

          return nil
        }()

        return Card(
          id: sample.name,
          name: sample.name,
          manaCost: formattedMana,
          typeLine: typeLine,
          rulesText: rulesText,
          statsLine: statsLine,
          types: types,
          colors: colors,
          printings: entry.printings
        )
      }

      // Only one return is needed here.

      return loadedCards.sorted {
        $0.name.localizedCaseInsensitiveCompare($1.name)
          == .orderedAscending
      }

    }.value
  }
}

// MARK: - Local Card Artwork

enum CardArtworkResolver {

  private static func normalized(_ value: String) -> String {
    value
      .decomposedStringWithCanonicalMapping
      .folding(
        options: [.diacriticInsensitive, .caseInsensitive],
        locale: .current
      )
      .filter {
        $0.isLetter || $0.isNumber
      }
  }

  static func imageURL(
    cardName: String,
    setCode: String,
    cardNumber: String
  ) -> URL? {

    guard let resourceURL = Bundle.main.resourceURL else {
      return nil
    }

    let setDirectory = resourceURL
      .appendingPathComponent("Card_Images", isDirectory: true)
      .appendingPathComponent("images", isDirectory: true)
      .appendingPathComponent(setCode, isDirectory: true)

    guard let files = try? FileManager.default.contentsOfDirectory(
      at: setDirectory,
      includingPropertiesForKeys: nil,
      options: [.skipsHiddenFiles]
    ) else {
      return nil
    }

    let targetName = normalized(cardName)
    let targetNumber = normalized(cardNumber)

    if let exactNumbered = files.first(where: { url in

      let filename = url.lastPathComponent

      guard filename.lowercased().hasSuffix(".full.jpg") else {
        return false
      }

      let stem = String(filename.dropLast(".full.jpg".count))

      guard let separator = stem.lastIndex(of: ".") else {
        return false
      }

      let namePart = String(stem[..<separator])
      let numberPart = String(stem[stem.index(after: separator)...])

      return normalized(namePart) == targetName
        && normalized(numberPart) == targetNumber
    }) {
      return exactNumbered
    }

    if let unnumbered = files.first(where: { url in

      let filename = url.lastPathComponent

      guard filename.lowercased().hasSuffix(".full.jpg") else {
        return false
      }

      let stem = String(filename.dropLast(".full.jpg".count))

      return normalized(stem) == targetName
    }) {
      return unnumbered
    }

    return files.first(where: { url in

      let filename = url.lastPathComponent

      guard filename.lowercased().hasSuffix(".full.jpg") else {
        return false
      }

      let stem = String(filename.dropLast(".full.jpg".count))

      let namePart: String

      if let separator = stem.lastIndex(of: ".") {
        let suffix = String(stem[stem.index(after: separator)...])

        namePart =
          suffix.allSatisfy(\.isNumber)
          ? String(stem[..<separator])
          : stem
      } else {
        namePart = stem
      }

      return normalized(namePart) == targetName
    })
  }
}

private struct ManaCostPart: Identifiable {
  let id: Int
  let value: String
  let isSymbol: Bool
}

private enum ManaSymbolResolver {

  static func imageURL(for token: String) -> URL? {

    guard let resources = Bundle.main.resourceURL else {
      return nil
    }

    let filename = token.uppercased()
      .replacingOccurrences(of: "/", with: "") + ".png"

    let url = resources
      .appendingPathComponent("Card_Images", isDirectory: true)
      .appendingPathComponent("images", isDirectory: true)
      .appendingPathComponent("symbols", isDirectory: true)
      .appendingPathComponent("png", isDirectory: true)
      .appendingPathComponent(filename)

    return FileManager.default.fileExists(atPath: url.path)
      ? url
      : nil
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

          if let url = ManaSymbolResolver.imageURL(for: part.value),
             let image = NSImage(contentsOf: url) {

            Image(nsImage: image)
              .resizable()
              .interpolation(.high)
              .aspectRatio(contentMode: .fit)
              .frame(width: symbolSize, height: symbolSize)

          } else {
            Text("{\(part.value)}")
          }

        } else {
          Text(part.value)
        }
      }
    }
    .fixedSize()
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

    return CardArtworkResolver.imageURL(
      cardName: card.name,
      setCode: printing.setCode,
      cardNumber: printing.cardNumber
    )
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
          imageURL: artworkURL
        )
      }
  }
}

struct CardArtworkPreview: View {

  let card: Card
  let setCode: String?
  let cardNumber: String?
  let imageURL: URL?

  var body: some View {

    VStack(spacing: 10) {

      if let imageURL,
         let image = NSImage(contentsOf: imageURL) {

        Image(nsImage: image)
          .resizable()
          .aspectRatio(contentMode: .fit)
          .frame(width: 260, height: 365)
          .clipShape(RoundedRectangle(cornerRadius: 10))

      } else {
        textCardPreview
      }

      if let setCode, let cardNumber {
        Text("\(setCode) • #\(cardNumber)")
          .font(.caption)
          .foregroundStyle(.secondary)
      }
    }
    .padding(12)
    .frame(width: 286)
  }

  private var textCardPreview: some View {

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

      ScrollView {
        Text(
          card.rulesText.isEmpty
            ? "No rules text available."
            : card.rulesText
        )
        .font(.system(size: 12))
        .frame(maxWidth: .infinity, alignment: .leading)
        .textSelection(.enabled)
      }
      .frame(maxHeight: 205)

      if let statsLine = card.statsLine {
        Divider()

        Text(statsLine)
          .font(.headline)
          .frame(maxWidth: .infinity, alignment: .trailing)
      }

      Spacer(minLength: 0)
    }
    .padding(12)
    .frame(width: 260, height: 365)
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
    @Published var allCards: [Card] = []
    @Published var isLoadingCards = true
    @Published var loadError: String?
    @Published var deckName = "Untitled"
    @Published var quantityDrafts: [UUID: String] = [:]
    @Published var searchText = ""
    @Published var selectedSetFilter = "All Sets"
    @Published var selectedCardTypes: Set<String> = []
    @Published var selectedRarities: Set<String> = []
    @Published var selectedColors: Set<String> = []
    @Published var isFullSearchMode = false
}


// MARK: - Home Screen

struct ContentView: View {
    @ObservedObject var model: DeckAppModel

    @Environment(\.openWindow) private var openWindow

    private var totalCards: Int {
        model.selectedCards.reduce(0) {
            $0 + $1.quantity
        }
    }

    var body: some View {
        VStack(spacing: 24) {
            Text("My Deck")
                .font(.largeTitle)
                .fontWeight(.bold)

            if model.isLoadingCards {
                ProgressView("Loading XMage card database...")
            } else if let loadError = model.loadError {
                Text(loadError)
                    .foregroundStyle(.red)
                    .multilineTextAlignment(.center)
            } else {
                Text(
                    "\(totalCards) cards • \(model.allCards.count) unique cards loaded"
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

            Button("Open Deck Builder") {
                openWindow(id: "deck-builder")
            }
            .buttonStyle(.borderedProminent)
            .disabled(
                model.isLoadingCards || model.allCards.isEmpty
            )
        }
        .padding(32)
        .frame(minWidth: 500, minHeight: 400)
        .task {
            guard model.allCards.isEmpty,
                  model.isLoadingCards else {
                return
            }

            do {
                model.allCards = try await CardDatabaseLoader.loadFromBundle()
                model.isLoadingCards = false
            } catch {
                model.loadError = error.localizedDescription
                model.isLoadingCards = false
            }
        }
    }
}

// MARK: - Deck Builder Window

struct DeckBuilderWindowHost: View {
    @ObservedObject var model: DeckAppModel

    var body: some View {
        DeckBuilderView(
            selectedCards: $model.selectedCards,
            deckName: $model.deckName,
            quantityDrafts: $model.quantityDrafts,
            searchText: $model.searchText,
            selectedSetFilter: $model.selectedSetFilter,
            selectedCardTypes: $model.selectedCardTypes,
            selectedRarities: $model.selectedRarities,
            selectedColors: $model.selectedColors,
            isFullSearchMode: $model.isFullSearchMode,
            cards: model.allCards
        )
        .background(InitialWindowSizer())
    }
}

// MARK: - Separate Card Search Window
struct CardSearchWindowHost: View {
 @ObservedObject var model: DeckAppModel
 var body: some View { CardSearchWindowView(model: model).background(SearchWindowSizer(isExpanded: model.isFullSearchMode)) }
}
private struct SearchWindowSizer: NSViewRepresentable {
 let isExpanded: Bool
 func makeNSView(context: Context) -> SearchWindowFrameView { SearchWindowFrameView() }
 func updateNSView(_ view: SearchWindowFrameView, context: Context) { view.setExpanded(isExpanded) }
}
private final class SearchWindowFrameView: NSView {
 private var expanded: Bool?
 override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); resize() }
 func setExpanded(_ value: Bool) { guard expanded != value else { return }; expanded = value; resize() }
 private func resize() {
  DispatchQueue.main.async { [weak self] in
   guard let self, let w = self.window, let screen = w.screen ?? NSScreen.main else { return }
   if self.expanded == true { w.setFrame(screen.visibleFrame, display: true, animate: true) }
   else { let width: CGFloat = 760, height: CGFloat = 620
    w.setFrame(NSRect(x: screen.visibleFrame.midX-width/2, y: screen.visibleFrame.midY-height/2, width: width, height: height), display: true, animate: true)
   }
  }
 }
}
struct CardSearchWindowView: View {
 @ObservedObject var model: DeckAppModel
 @Environment(\.dismiss) private var dismiss
 private let colors = ["White", "Blue", "Black", "Red", "Green", "Colorless"]
 private let types = ["Creature","Instant","Sorcery","Artifact","Enchantment","Planeswalker","Land","Battle","Tribal","Kindred"]
 private let rarities = ["Common","Uncommon","Rare","Mythic Rare","Special"]
 private let columns = [GridItem(.adaptive(minimum: 175, maximum: 220), spacing: 16)]
 private var sets: [String] {
  Array(Set(model.allCards.flatMap { $0.printings.map(\.setCode) })).sorted()
 }
 private var searchFilter: CardSearchFilter {
  CardSearchFilter(
   query: model.searchText,
   selectedSet: model.selectedSetFilter == "All Sets" ? nil : model.selectedSetFilter,
   selectedTypes: model.selectedCardTypes,
   selectedRarities: model.selectedRarities,
   selectedColors: model.selectedColors
  )
 }
 private func printings(_ card: Card) -> [CardPrinting] {
  let matchedIDs = Set(searchFilter.matchingPrintings(card.printings.map {
   CardSearchPrinting(setCode: $0.setCode, cardNumber: $0.cardNumber, rarity: $0.rarity)
  }).map { "\($0.setCode):\($0.cardNumber)" })
  return card.printings.filter { matchedIDs.contains("\($0.setCode):\($0.cardNumber)") }
 }
 private var results: [Card] {
  model.allCards.filter { card in
   searchFilter.matchesCard(
    name: card.name,
    types: card.types,
    colors: card.colors,
    printings: card.printings.map {
     CardSearchPrinting(setCode: $0.setCode, cardNumber: $0.cardNumber, rarity: $0.rarity)
    }
   )
  }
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
 private var filters: some View {
  Menu {
   Section("Colors") { ForEach(colors,id:\.self) { Toggle($0,isOn:colorBinding($0)).toggleStyle(.checkbox) } }
   Section("Card Types") { ForEach(types,id:\.self) { Toggle($0,isOn:typeBinding($0)).toggleStyle(.checkbox) } }
   Section("Rarity") { ForEach(rarities,id:\.self) { Toggle($0,isOn:rarityBinding($0)).toggleStyle(.checkbox) } }
   Divider()
   Button("Clear Filters") { model.selectedColors.removeAll(); model.selectedCardTypes.removeAll(); model.selectedRarities.removeAll() }
  } label: { Label("Filters (\(model.selectedColors.count + model.selectedCardTypes.count + model.selectedRarities.count))",systemImage:"line.3.horizontal.decrease.circle") }
 }
 var body: some View {
  VStack(spacing:0) {
   HStack(spacing:10) {
    TextField("Search \(model.allCards.count) cards...",text:$model.searchText).textFieldStyle(.roundedBorder).font(.title3).onSubmit { model.isFullSearchMode = true }
    Picker("Set",selection:$model.selectedSetFilter) { Text("All Sets").tag("All Sets"); ForEach(sets,id:\.self) { Text($0).tag($0) } }.frame(width:145)
    filters
    Button("Done") { model.isFullSearchMode = false; dismiss() }.keyboardShortcut(.cancelAction)
   }.padding(16)
   Divider()
   if model.isFullSearchMode { fullResults } else { quickResults }
  }.frame(minWidth:model.isFullSearchMode ? 1000:620,minHeight:model.isFullSearchMode ? 680:450).background(Color(nsColor:.windowBackgroundColor))
 }
 private var quickResults: some View {
  VStack(alignment:.leading,spacing:10) {
   HStack { Text("Quick Add").font(.title2.weight(.semibold)); Spacer(); Text("\(model.selectedCards.reduce(0){$0+$1.quantity}) cards in deck").font(.caption).foregroundStyle(.secondary) }.padding(.horizontal,16).padding(.top,12)
   if model.searchText.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty {
    ContentUnavailableView("Search for a card",systemImage:"magnifyingglass",description:Text("Type a card name. Press Return to open full search results.")).frame(maxWidth:.infinity,maxHeight:.infinity)
   } else if results.isEmpty {
    ContentUnavailableView("No matching cards",systemImage:"magnifyingglass",description:Text("Try another name or adjust your filters.")).frame(maxWidth:.infinity,maxHeight:.infinity)
   } else {
    ScrollView { LazyVStack(spacing:6) { ForEach(Array(results.prefix(12))) { c in quickRow(c) } }.padding(.horizontal,12).padding(.bottom,12) }
   }
   HStack { Text("Click a result to add one copy.").font(.caption).foregroundStyle(.secondary); Spacer(); Text("Press Return for full artwork").font(.caption).foregroundStyle(.secondary) }.padding(.horizontal,16).padding(.bottom,12)
  }
 }
 private func quickRow(_ card: Card) -> some View {
  Button {
   add(card)
  } label: {
   HStack(spacing: 12) {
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

    Spacer()

    Image(systemName: "plus.circle.fill")
     .font(.title2)
     .foregroundStyle(.green)
   }
   .padding(10)
   .frame(maxWidth: .infinity, alignment: .leading)
   .background(Color.gray.opacity(0.09))
   .clipShape(RoundedRectangle(cornerRadius: 8))
   .contentShape(Rectangle())
  }
  .buttonStyle(.plain)
 }

 private var fullResults: some View {
  VStack(alignment:.leading,spacing:10) {
   HStack { Text("Search Results").font(.title2.weight(.semibold)); Spacer(); Text("\(results.count) cards").font(.caption).foregroundStyle(.secondary) }.padding(.horizontal,16).padding(.top,12)
   ScrollView { LazyVGrid(columns:columns,alignment:.leading,spacing:16) { ForEach(results) { c in artworkCard(c) } }.padding(16) }
  }
 }
 private func artworkCard(_ card: Card) -> some View {
  let printing = printings(card).first
  let imageURL = printing.flatMap { selectedPrinting in
   CardArtworkResolver.imageURL(
    cardName: card.name,
    setCode: selectedPrinting.setCode,
    cardNumber: selectedPrinting.cardNumber
   )
  }

  return Button {
   add(card)
  } label: {
   VStack(alignment: .leading, spacing: 7) {
    if let imageURL, let image = NSImage(contentsOf: imageURL) {
     Image(nsImage: image)
      .resizable()
      .interpolation(.high)
      .aspectRatio(contentMode: .fit)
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
   .contentShape(Rectangle())
  }
  .buttonStyle(.plain)
 }

 private func add(_ c: Card) {
  guard let p=printings(c).first else { return }
  if let i=model.selectedCards.firstIndex(where:{$0.card.id==c.id && $0.selectedSet==p.setCode && $0.selectedCardNumber==p.cardNumber}) {
   model.selectedCards[i].quantity += 1; model.quantityDrafts[model.selectedCards[i].id]=String(model.selectedCards[i].quantity)
  } else {
   let item=SelectedCard(card:c,quantity:1,selectedSet:p.setCode,selectedCardNumber:p.cardNumber)
   model.selectedCards.append(item); model.quantityDrafts[item.id]="1"
  }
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

private struct OpaqueQuickSearchDropdown: NSViewRepresentable {
  let cards: [Card]
  let colorScheme: ColorScheme
  let onSelect: (Card) -> Void

  func makeNSView(context: Context) -> OpaqueQuickSearchDropdownView {
    let view = OpaqueQuickSearchDropdownView()
    configure(view)
    return view
  }

  func updateNSView(
    _ view: OpaqueQuickSearchDropdownView,
    context: Context
  ) {
    configure(view)
  }

  private func configure(_ view: OpaqueQuickSearchDropdownView) {
    let backgroundColor = colorScheme == .dark
      ? NSColor(calibratedRed: 0.14, green: 0.14, blue: 0.15, alpha: 1.0)
      : NSColor(calibratedRed: 1.0, green: 1.0, blue: 1.0, alpha: 1.0)

    let borderColor = colorScheme == .dark
      ? NSColor.white.withAlphaComponent(0.18)
      : NSColor.black.withAlphaComponent(0.14)

    view.configure(
      backgroundColor: backgroundColor,
      borderColor: borderColor,
      rootView: AnyView(dropdownContent)
    )
  }

  private var dropdownContent: some View {
    VStack(spacing: 0) {
      if cards.isEmpty {
        Text("No matching cards")
          .font(.callout)
          .foregroundStyle(.secondary)
          .frame(maxWidth: .infinity, alignment: .leading)
          .frame(height: 36)
          .padding(.horizontal, 10)
      } else {
        ForEach(cards) { card in
          Button {
            onSelect(card)
          } label: {
            Text(card.name)
              .font(.callout)
              .foregroundStyle(.primary)
              .frame(maxWidth: .infinity, alignment: .leading)
              .padding(.horizontal, 10)
              .frame(height: 36)
              .contentShape(Rectangle())
          }
          .buttonStyle(.plain)

          if card.id != cards.last?.id {
            Divider()
          }
        }
      }
    }
    .padding(4)
    .frame(width: 320)
    .background(Color.clear)
  }
}

private final class OpaqueQuickSearchDropdownView: NSView {
  private var hostingView: NSHostingView<AnyView>?
  private var fillColor = NSColor.white
  private var outlineColor = NSColor.black.withAlphaComponent(0.14)

  override var isOpaque: Bool { true }
  override var allowsVibrancy: Bool { false }

  override func draw(_ dirtyRect: NSRect) {
    super.draw(dirtyRect)

    // Paint the native view itself. This is deliberately not a SwiftUI
    // material or semantic window colour, so content behind it cannot show through.
    fillColor.setFill()
    NSBezierPath(rect: dirtyRect).fill()

    outlineColor.setStroke()
    let border = NSBezierPath(
      roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5),
      xRadius: 8,
      yRadius: 8
    )
    border.lineWidth = 0.75
    border.stroke()
  }

  func configure(
    backgroundColor: NSColor,
    borderColor: NSColor,
    rootView: AnyView
  ) {
    fillColor = backgroundColor
    outlineColor = borderColor
    wantsLayer = true
    layer?.isOpaque = true
    layer?.backgroundColor = backgroundColor.cgColor
    needsDisplay = true

    if let hostingView {
      hostingView.rootView = rootView
      return
    }

    let newHostingView = NSHostingView(rootView: rootView)
    newHostingView.translatesAutoresizingMaskIntoConstraints = false
    newHostingView.wantsLayer = true
    newHostingView.layer?.backgroundColor = NSColor.clear.cgColor
    addSubview(newHostingView)

    NSLayoutConstraint.activate([
      newHostingView.leadingAnchor.constraint(equalTo: leadingAnchor),
      newHostingView.trailingAnchor.constraint(equalTo: trailingAnchor),
      newHostingView.topAnchor.constraint(equalTo: topAnchor),
      newHostingView.bottomAnchor.constraint(equalTo: bottomAnchor)
    ])

    hostingView = newHostingView
  }
}

// MARK: - Deck Builder

struct DeckBuilderView: View {

    @Binding var selectedCards: [SelectedCard]
    @Binding var deckName: String
    @Binding var quantityDrafts: [UUID: String]
    @Binding var searchText: String
    @Binding var selectedSetFilter: String
    @Binding var selectedCardTypes: Set<String>
    @Binding var selectedRarities: Set<String>
    @Binding var selectedColors: Set<String>
    @Binding var isFullSearchMode: Bool

    let cards: [Card]

    @Environment(\.openWindow) private var openWindow
    @Environment(\.colorScheme) private var colorScheme
    @FocusState private var isQuickSearchFocused: Bool

    private var quickSearchDropdownHeight: CGFloat {
      let rowCount = max(1, quickSearchResults.count)
      return CGFloat(rowCount * 36 + max(0, rowCount - 1) + 8)
    }

  @State private var showingImporter = false
  @State private var showingExporter = false

  @State private var fileError: String?
  @State private var importErrorReport: String?

  // MARK: Legality State

  @State private var selectedFormat: MTGFormatOption = .standard
  @State private var legalityReport: DeckLegalityReport?
  @State private var isCheckingLegality = false
  @State private var legalityError: String?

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

  private var quickSearchResults: [Card] {
    let filter = CardSearchFilter(
      query: searchText,
      selectedSet: selectedSetFilter == "All Sets" ? nil : selectedSetFilter,
      selectedTypes: selectedCardTypes,
      selectedRarities: selectedRarities,
      selectedColors: selectedColors
    )

    return Array(cards.lazy.filter { card in
      filter.matchesCard(
        name: card.name,
        types: card.types,
        colors: card.colors,
        printings: card.printings.map {
          CardSearchPrinting(
            setCode: $0.setCode,
            cardNumber: $0.cardNumber,
            rarity: $0.rarity
          )
        }
      )
    }.prefix(8))
  }

  private var selectedCardGroups: [
    (type: String, cards: [SelectedCard])
  ] {

    let grouped = Dictionary(
      grouping: selectedCards
    ) {
      cardTypeGroup(for: $0.card)
    }

    return selectedCardTypeOrder.compactMap { type in

      guard let cards = grouped[type],
            !cards.isEmpty
      else {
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
        "\($0.card.name.lowercased())=\($0.quantity)"
      }
      .sorted()
      .joined(separator: "|")

    return "\(selectedFormat.rawValue):\(deck)"
  }

  private func refreshLegality() async {

    guard !selectedCards.isEmpty else {
      legalityReport = nil
      legalityError = nil
      isCheckingLegality = false
      return
    }

    isCheckingLegality = true
    legalityError = nil

    defer {
      isCheckingLegality = false
    }

    do {

      let report = try await DeckLegalityChecker.check(
        cards: selectedCards,
        format: selectedFormat
      )

      guard !Task.isCancelled else {
        return
      }

      legalityReport = report

    } catch {

      guard !Task.isCancelled else {
        return
      }

      legalityReport = nil
      legalityError = error.localizedDescription
    }
  }

  // MARK: Main Layout


    var body: some View {
      NavigationStack {
        mainContent
          .frame(
            minWidth: 1000,
            maxWidth: .infinity,
            minHeight: 750,
            maxHeight: .infinity
          )
          .background(Color.white)
          .navigationTitle(deckName)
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
          .alert(
            "Import Completed with Errors",
            isPresented: Binding(
              get: { importErrorReport != nil },
              set: {
                if !$0 {
                  importErrorReport = nil
                }
              }
            )
          ) {
            Button("OK") {
              importErrorReport = nil
            }
          } message: {
            Text(importErrorReport ?? "")
          }
      }
      .task(id: legalityTaskKey) {
        await refreshLegality()
      }
    }

  // MARK: Main Content Layout

  private var mainContent: some View {
    HStack(alignment:.top,spacing:16) {
     VStack(alignment:.leading,spacing:16) {
      titleView
      fileControls
      selectedSection.frame(maxWidth:.infinity,maxHeight:.infinity)
     }.frame(minWidth:650,maxWidth:.infinity,maxHeight:.infinity)
     formatPanel.frame(width:285).frame(maxHeight:.infinity)
    }.padding(20)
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

            Text("\(totalCards) cards")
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
        showingExporter = true
      } label: {
        Label("Export .dck", systemImage: "square.and.arrow.up")
      }
      .buttonStyle(.bordered)

      Spacer(minLength: 12)

      quickSearchBar
    }
  }

  private var quickSearchBar: some View {
    HStack(spacing: 8) {
      Image(systemName: "magnifyingglass")
        .foregroundStyle(.secondary)

      TextField("Search cards...", text: $searchText)
        .textFieldStyle(.plain)
        .focused($isQuickSearchFocused)
        .onSubmit {
          openFullCardSearch()
        }
    }
    .padding(.horizontal, 10)
    .padding(.vertical, 8)
    .frame(width: 320)
    .background(Color.gray.opacity(0.12))
    .clipShape(RoundedRectangle(cornerRadius: 8))
    .overlay(alignment: .topLeading) {
      if isQuickSearchFocused
        && !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {

        OpaqueQuickSearchDropdown(
          cards: quickSearchResults,
          colorScheme: colorScheme,
          onSelect: addQuickSearchCard
        )
        .frame(width: 320, height: quickSearchDropdownHeight)
        .shadow(color: .black.opacity(0.24), radius: 12, y: 5)
        .offset(y: 40)
        .zIndex(20)
      }
    }
    .zIndex(10)
  }

  private func openFullCardSearch() {
    isQuickSearchFocused = false
    isFullSearchMode = true
    openWindow(id: "card-search")
  }

  private func addQuickSearchCard(_ card: Card) {
    let filter = CardSearchFilter(
      query: searchText,
      selectedSet: selectedSetFilter == "All Sets" ? nil : selectedSetFilter,
      selectedTypes: selectedCardTypes,
      selectedRarities: selectedRarities,
      selectedColors: selectedColors
    )

    let matchingPrintings = filter.matchingPrintings(
      card.printings.map {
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
    }) {
      selectedCards[index].quantity += 1
      quantityDrafts[selectedCards[index].id] = String(selectedCards[index].quantity)
    } else {
      let selectedCard = SelectedCard(
        card: card,
        quantity: 1,
        selectedSet: printing.setCode,
        selectedCardNumber: printing.cardNumber
      )
      selectedCards.append(selectedCard)
      quantityDrafts[selectedCard.id] = "1"
    }

    isQuickSearchFocused = true
  }

  // MARK: Selected Cards  // MARK: Selected Cards

  private var selectedSection: some View {

    VStack(alignment: .leading, spacing: 12) {

        
        Spacer(minLength: 2).frame(height: 2)
      HStack {
        Text("Selected Cards")
          .font(.title2)
          .fontWeight(.semibold)

        Spacer()

        Text("\(totalCards) cards")
          .foregroundStyle(.secondary)
      }
      if selectedCards.isEmpty {

        Text("No cards selected.")
          .foregroundStyle(.secondary)
          .frame(
            maxWidth: .infinity,
            alignment: .topLeading
          )
          .padding(.top, 4)

        Spacer(minLength: 0)

      } else {

        ScrollView {
          LazyVStack(
            alignment: .leading,
            spacing: 14
          ) {
            ForEach(selectedCardGroups, id: \.type) { group in

              VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Spacer()
                  Text(group.type)
                    .font(.headline)

                  Text(
                    "\(group.cards.reduce(0) { $0 + $1.quantity })"
                  )
                  .font(.caption)
                  .foregroundStyle(.secondary)

                  Spacer()
                }
                .padding(.vertical, 5)
                .padding(.horizontal, 9)
                .background(Color.accentColor.opacity(0.10))
                .clipShape(RoundedRectangle(cornerRadius: 6))

                ForEach(group.cards) { selectedCard in
                  selectedCardRow(selectedCard)
                }
              }
            }
          }
          .frame(maxWidth: .infinity, alignment: .topLeading)
          .padding(.bottom, 4)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
      }
    }
    .frame(
      maxWidth: .infinity,
      maxHeight: .infinity,
      alignment: .topLeading
    )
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

    return HStack(spacing: 16) {

      Text(selectedCard.card.name)
        .font(.headline)
        .frame(width: 220, alignment: .leading)
        .modifier(
          CardArtworkHoverModifier(
            card: selectedCard.card,
            printing: selectedCard.card.printings.first(where: {
              $0.setCode == selectedCard.selectedSet
                && $0.cardNumber == selectedCard.selectedCardNumber
            })
          )
        )

      setMenu(for: selectedCard)

      Spacer()

      removeButton(for: selectedCard)

      quantityField(for: selectedCard)

      Button {
        incrementCard(selectedCard)
      } label: {
        Image(systemName: "plus.circle.fill")
          .font(.title2)
          .foregroundStyle(.green)
      }
      .buttonStyle(.plain)
    }
    .padding(12)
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

  private func setMenu(
    for selectedCard: SelectedCard
  ) -> some View {

    Menu {

      ForEach(selectedCard.card.printings) { printing in

        Button(
          "\(printing.setCode) (#\(printing.cardNumber))"
        ) {
          changePrinting(
            for: selectedCard,
            to: printing
          )
        }
      }

    } label: {

      HStack {
        Text(
          "\(selectedCard.selectedSet) (#\(selectedCard.selectedCardNumber))"
        )
      }
      .foregroundStyle(.primary)
      .padding(.horizontal, 10)
      .padding(.vertical, 6)
      .background(Color.gray.opacity(0.15))
      .clipShape(RoundedRectangle(cornerRadius: 6))
    }
    .menuStyle(.borderlessButton)
    .frame(width: 190)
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
    .frame(width: 55)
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

    selectedCards[index].quantity -= 1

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

    guard let index = selectedCards.firstIndex(
      where: { $0.id == selectedCard.id }
    ) else {
      return
    }

    selectedCards[index].quantity += 1

    quantityDrafts[selectedCard.id] =
      String(selectedCards[index].quantity)
  }

  private func setQuantity(
    for selectedCard: SelectedCard,
    text: String
  ) {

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

    guard let index = selectedCards.firstIndex(
      where: { $0.id == selectedCard.id }
    ) else {
      return
    }

    selectedCards[index].selectedSet = printing.setCode
    selectedCards[index].selectedCardNumber = printing.cardNumber

    selectedCards[index].fileReference =
      "\(printing.setCode):\(printing.cardNumber)"
  }

  // MARK: Format Panel

  private var formatPanel: some View {

    VStack(alignment: .leading, spacing: 12) {

      Text("Formats")
        .font(.title2)
        .fontWeight(.semibold)

      Text("Select a format to check compatibility.")
        .font(.caption)
        .foregroundStyle(.secondary)

      ScrollView {

        VStack(spacing: 4) {

          ForEach(MTGFormatOption.allCases) { format in
            formatRow(format)
          }
        }
      }
      .frame(maxHeight: .infinity)

      Divider()

      legalityDetails
    }
    .padding(14)
    .background(Color.gray.opacity(0.07))
    .clipShape(RoundedRectangle(cornerRadius: 10))
  }

  private func formatRow(
    _ format: MTGFormatOption
  ) -> some View {

    Button {

      selectedFormat = format

    } label: {

      HStack {

        Text(format.title)
          .font(
            .system(
              size: 13,
              weight: selectedFormat == format
                ? .semibold
                : .regular
            )
          )
          .foregroundStyle(.primary)

        Spacer()

        if selectedFormat == format {

          Image(systemName: "checkmark")
            .font(.caption.weight(.bold))
            .foregroundStyle(Color.accentColor)
        }
      }
      .padding(.horizontal, 10)
      .padding(.vertical, 7)
      .background(
        selectedFormat == format
          ? Color.accentColor.opacity(0.15)
          : Color.clear
      )
      .clipShape(RoundedRectangle(cornerRadius: 6))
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
      explanation = "Some compatibility rules could not be checked."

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

      Text("\(report.totalCards) cards")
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
          importDeck(from: text)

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
  ) {

    var importedCards: [SelectedCard] = []
    var errors: [String] = []

    let cardLookup = Dictionary(
      cards.map {
        ($0.name.lowercased(), $0)
      },
      uniquingKeysWith: { first, _ in first }
    )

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
      let setCode = parsed.setCode
      let cardNumber = parsed.cardNumber
      let rawReference = parsed.rawReference
      let name = parsed.name

      guard quantity > 0 else {

        errors.append(
          "Line \(lineNumber): Invalid quantity for \(name)."
        )

        continue
      }

      guard let matchingCard = cardLookup[name.lowercased()] else {

        errors.append(
          "Line \(lineNumber): Card not found in database: \(name)"
        )

        continue
      }

      let matchedPrinting =
        matchingCard.printings.first(where: {

          $0.setCode.caseInsensitiveCompare(setCode) == .orderedSame
            && (cardNumber == nil || $0.cardNumber == cardNumber)

        })
        ?? matchingCard.printings.first(where: {
          $0.setCode.caseInsensitiveCompare(setCode) == .orderedSame
        })
        ?? matchingCard.printings.first

      let displaySet = matchedPrinting?.setCode ?? setCode
      let displayNumber = matchedPrinting?.cardNumber ?? cardNumber ?? "1"

      if let existingIndex = importedCards.firstIndex(
        where: {
          $0.card.id == matchingCard.id
            && $0.fileReference == rawReference
        }
      ) {

        importedCards[existingIndex].quantity += quantity

      } else {

        let selectedCard = SelectedCard(
          card: matchingCard,
          quantity: quantity,
          selectedSet: displaySet,
          selectedCardNumber: displayNumber,
          fileReference: rawReference
        )

        importedCards.append(selectedCard)
      }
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
    quantityDrafts.removeAll()

    for card in importedCards {
      quantityDrafts[card.id] = String(card.quantity)
    }

    if !errors.isEmpty {

      importErrorReport = """
        Successfully imported \(importedCards.count) card entries.
        \(errors.count) import error(s):
        \(errors.joined(separator: "\n\n"))
        """
    }
  }

  private func parseDCKLine(
    _ line: String
  ) -> (
    quantity: Int,
    setCode: String,
    cardNumber: String?,
    rawReference: String,
    name: String
  )? {

    let workingLine =
      line.hasPrefix("SB:")
      ? String(line.dropFirst(3))
        .trimmingCharacters(in: .whitespaces)
      : line

    let parts = workingLine.split(
      separator: " ",
      maxSplits: 1,
      omittingEmptySubsequences: true
    )

    guard parts.count == 2,
          let quantity = Int(parts[0])
    else {
      return nil
    }

    let remaining = String(parts[1])

    guard remaining.first == "[",
          let closingBracket = remaining.firstIndex(of: "]")
    else {
      return nil
    }

    let referenceStart = remaining.index(
      after: remaining.startIndex
    )

    let rawReference = String(
      remaining[referenceStart..<closingBracket]
    )

    let refParts = rawReference.split(
      separator: ":",
      maxSplits: 1
    )

    let setCode = String(refParts[0])
      .trimmingCharacters(in: .whitespaces)

    let cardNumber =
      refParts.count > 1
      ? String(refParts[1]).trimmingCharacters(in: .whitespaces)
      : nil

    let nameStart = remaining.index(
      after: closingBracket
    )

    let name = String(remaining[nameStart...])
      .trimmingCharacters(in: .whitespaces)

    guard !setCode.isEmpty,
          !name.isEmpty
    else {
      return nil
    }

    return (
      quantity,
      setCode,
      cardNumber,
      rawReference,
      name
    )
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

    selectedCards
      .map { selectedCard in

        "\(selectedCard.quantity) [\(selectedCard.fileReference)] \(selectedCard.card.name)"

      }
      .joined(separator: "\n")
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
  ContentView(model: DeckAppModel())
}
