import XCTest
@testable import CardSearchCore

private struct SeededBoosterTestGenerator: RandomNumberGenerator {
    var state: UInt64

    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var value = state
        value = (value ^ (value >> 30)) &* 0xBF58476D1CE4E5B9
        value = (value ^ (value >> 27)) &* 0x94D049BB133111EB
        return value ^ (value >> 31)
    }
}
final class CardSearchFilterTests: XCTestCase {
    private let printings = [
        CardSearchPrinting(setCode: "M21", cardNumber: "10", rarity: "Rare"),
        CardSearchPrinting(setCode: "M21", cardNumber: "11", rarity: "Mythic"),
        CardSearchPrinting(setCode: "DOM", cardNumber: "12", rarity: "Common")
    ]

    func testNormalizedRarityKeepsSpecialBonusAndTimeshiftedDistinct() {
        XCTAssertEqual(CardSearchFilter.normalizedRarity("special"), "Special")
        XCTAssertEqual(CardSearchFilter.normalizedRarity("bonus"), "Bonus")
        XCTAssertEqual(CardSearchFilter.normalizedRarity("timeshifted"), "Timeshifted")
    }

    func testNormalizedRarityPreservesAllPrintingRarities() {
        XCTAssertEqual(CardSearchFilter.normalizedRarity("common"), "Common")
        XCTAssertEqual(CardSearchFilter.normalizedRarity("uncommon"), "Uncommon")
        XCTAssertEqual(CardSearchFilter.normalizedRarity("rare"), "Rare")
        XCTAssertEqual(CardSearchFilter.normalizedRarity("mythic"), "Mythic Rare")
        XCTAssertEqual(CardSearchFilter.normalizedRarity("special"), "Special")
        XCTAssertEqual(CardSearchFilter.normalizedRarity("bonus"), "Bonus")
        XCTAssertEqual(CardSearchFilter.normalizedRarity("timeshifted"), "Timeshifted")
        XCTAssertEqual(CardSearchFilter.normalizedRarity("future rarity"), "Future Rarity")
    }

    func testSpecialAndBonusRaritiesStayOutOfCommonAndRareSlots() {
        let special = BoosterPackCandidate(
            id: "SPECIAL-1",
            rarity: "special",
            typeLine: "Creature",
            setCode: "TST"
        )
        let bonus = BoosterPackCandidate(
            id: "BONUS-1",
            rarity: "bonus",
            typeLine: "Creature",
            setCode: "TST"
        )

        XCTAssertEqual(special.normalizedRarity, "special")
        XCTAssertEqual(bonus.normalizedRarity, "bonus")
        XCTAssertFalse(special.isRareOrMythic)
        XCTAssertFalse(bonus.isRareOrMythic)
    }

    func testScryfallImageURLUsesImageAPIEndpoint() throws {
        let url = try XCTUnwrap(
            ScryfallCardImageURLBuilder.imageURL(
                setCode: "M21",
                collectorNumber: "1",
                isBackFace: false
            )
        )
        let components = try XCTUnwrap(
            URLComponents(url: url, resolvingAgainstBaseURL: false)
        )

        XCTAssertEqual(components.host, "api.scryfall.com")
        XCTAssertEqual(components.percentEncodedPath, "/cards/m21/1/en")
        XCTAssertEqual(components.queryItems?.first(where: { $0.name == "format" })?.value, "image")
        XCTAssertEqual(components.queryItems?.first(where: { $0.name == "version" })?.value, "normal")
        XCTAssertNil(components.queryItems?.first(where: { $0.name == "face" }))
    }

    func testScryfallImageURLEncodesCollectorNumberAndSelectsBackFace() throws {
        let url = try XCTUnwrap(
            ScryfallCardImageURLBuilder.imageURL(
                setCode: "PMEI",
                collectorNumber: "2026*",
                isBackFace: true
            )
        )
        let components = try XCTUnwrap(
            URLComponents(url: url, resolvingAgainstBaseURL: false)
        )

        XCTAssertEqual(components.host, "api.scryfall.com")
        XCTAssertEqual(components.percentEncodedPath, "/cards/pmei/2026%E2%98%85/en")
        XCTAssertEqual(components.queryItems?.first(where: { $0.name == "face" })?.value, "back")
    }

    func testCanonicalPrintingMapsPMEICardReferenceToHulkingRaptorPrinting() {
        XCTAssertEqual(
            CardPrintingVisibility.canonicalReference(
                cardName: "Hulking Raptor",
                setCode: "PMEI",
                cardNumber: "2026-9"
            ),
            CanonicalCardPrinting(setCode: "PMEI", cardNumber: "2026-7")
        )
        XCTAssertEqual(
            CardPrintingVisibility.canonicalReference(
                cardName: "hulking raptor",
                setCode: "pmei",
                cardNumber: nil
            ),
            CanonicalCardPrinting(setCode: "PMEI", cardNumber: "2026-7")
        )
    }

    func testOnlyCanonicalPMEIPrintingIsSelectableForTargetCard() {
        XCTAssertTrue(CardPrintingVisibility.isSelectable(
            cardName: "Hulking Raptor",
            setCode: "PMEI",
            cardNumber: "2026-7"
        ))
        XCTAssertFalse(CardPrintingVisibility.isSelectable(
            cardName: "Hulking Raptor",
            setCode: "PMEI",
            cardNumber: "2026-9"
        ))
        XCTAssertTrue(CardPrintingVisibility.isSelectable(
            cardName: "Hulking Raptor",
            setCode: "TST",
            cardNumber: "3"
        ))
        XCTAssertTrue(CardPrintingVisibility.isSelectable(
            cardName: "Another Creature",
            setCode: "PMEI",
            cardNumber: "2026-9"
        ))
    }

    func testCanonicalPMEIPrintingUsesTheRequestedScryfallArtworkURL() {
        XCTAssertEqual(
            CardPrintingVisibility.imageURL(
                cardName: "Hulking Raptor",
                setCode: "PMEI",
                cardNumber: "2026-7"
            )?.absoluteString,
            "https://cards.scryfall.io/normal/front/f/2/f2e5c81f-1c82-4378-bfd0-db35796f7390.jpg"
        )
        XCTAssertNil(CardPrintingVisibility.imageURL(
            cardName: "Hulking Raptor",
            setCode: "PMEI",
            cardNumber: "2026-9"
        ))
    }

    func testCanonicalArtworkOverridesMismatchedVerifierArtwork() {
        let wrongVerifiedImage = URL(string: "https://img.example/spider-man.jpg")!
        let wrongFallbackImage = URL(string: "https://img.example/old-artwork.jpg")!

        let preferred = CardPrintingVisibility.preferredImageURL(
            cardName: "Hulking Raptor",
            setCode: "PMEI",
            cardNumber: "2026-7",
            verifiedURL: wrongVerifiedImage,
            fallbackURL: wrongFallbackImage
        )

        XCTAssertEqual(
            preferred?.absoluteString,
            "https://cards.scryfall.io/normal/front/f/2/f2e5c81f-1c82-4378-bfd0-db35796f7390.jpg"
        )
    }

    func testOtherCardsStillPreferVerifiedArtwork() {
        let verifiedImage = URL(string: "https://img.example/verified.jpg")!
        let fallbackImage = URL(string: "https://img.example/fallback.jpg")!

        XCTAssertEqual(
            CardPrintingVisibility.preferredImageURL(
                cardName: "Another Creature",
                setCode: "PMEI",
                cardNumber: "2026-9",
                verifiedURL: verifiedImage,
                fallbackURL: fallbackImage
            ),
            verifiedImage
        )
    }

    func testMatchesBalambGardenFrontFaceOfDoubleFacedPrinting() {
        XCTAssertTrue(ScryfallPrintingMatcher.cardNameMatches(
            "Balamb Garden, SeeD Academy",
            combinedName: "Balamb Garden, SeeD Academy // Balamb Garden, Airborne",
            faceNames: ["Balamb Garden, SeeD Academy", "Balamb Garden, Airborne"]
        ))
        XCTAssertTrue(ScryfallPrintingMatcher.collectorNumbersMatch(
            "272",
            requested: "272"
        ))
    }

    func testMatchesEtaliFrontFaceWhenLegacyNumberOmitsSuffix() {
        XCTAssertTrue(ScryfallPrintingMatcher.cardNameMatches(
            "Etali, Primal Conqueror",
            combinedName: "Etali, Primal Conqueror // Etali, Primal Sickness",
            faceNames: ["Etali, Primal Conqueror", "Etali, Primal Sickness"]
        ))
        XCTAssertTrue(ScryfallPrintingMatcher.collectorNumbersMatch(
            "298a",
            requested: "298"
        ))
    }

    func testMatchesRosethornAcolyteAdventurePrinting() {
        XCTAssertTrue(ScryfallPrintingMatcher.cardNameMatches(
            "Rosethorn Acolyte",
            combinedName: "Rosethorn Acolyte // Seasonal Ritual",
            faceNames: ["Rosethorn Acolyte", "Seasonal Ritual"]
        ))
        XCTAssertTrue(ScryfallPrintingMatcher.collectorNumbersMatch(
            "300a",
            requested: "300"
        ))
    }

    func testMatchesNicolBolasStarCollectorNumber() {
        XCTAssertTrue(ScryfallPrintingMatcher.cardNameMatches(
            "Nicol Bolas, Dragon-God",
            combinedName: "Nicol Bolas, Dragon-God",
            faceNames: []
        ))
        XCTAssertTrue(ScryfallPrintingMatcher.collectorNumbersMatch(
            "207★",
            requested: "207*"
        ))
    }

    func testDoesNotTreatBackFaceSuffixAsFrontFaceMatch() {
        XCTAssertFalse(ScryfallPrintingMatcher.collectorNumbersMatch(
            "298b",
            requested: "298"
        ))
        XCTAssertFalse(ScryfallPrintingMatcher.cardNameMatches(
            "Etali, Primal Conqueror",
            combinedName: "Another Dinosaur",
            faceNames: ["Another Dinosaur"]
        ))
    }

    func testScryfallQueryParsesTypeAndNameAsImplicitAnd() throws {
        let expression = try XCTUnwrap(
            ScryfallSearchQueryParser.parse("angel type:creature")
        )
        guard case .and(let terms) = expression else {
            return XCTFail("Expected two implicit-AND terms.")
        }
        XCTAssertEqual(terms.count, 2)
        XCTAssertEqual(
            ScryfallSearchQueryParser.terms(in: "angel type:creature").map(\.field),
            ["name", "type"]
        )
    }

    func testScryfallQueryParsesNegationComparisonsAndFormatAliases() {
        let terms = ScryfallSearchQueryParser.terms(
            in: "type:creature -set:iko mv<=2 legal:edh"
        )
        XCTAssertEqual(terms.map(\.field), ["type", "set", "mv", "legal"])
        XCTAssertTrue(terms[1].isNegated)
        XCTAssertEqual(terms[2].comparison, "<=")
        XCTAssertEqual(terms[2].value, "2")
        XCTAssertEqual(terms[3].value, "edh")
    }

    func testScryfallQueryParsesGroupedOrExpressions() throws {
        let expression = try XCTUnwrap(
            ScryfallSearchQueryParser.parse("(type:instant or type:sorcery) oracle:draw")
        )
        guard case .and(let clauses) = expression else {
            return XCTFail("Expected the grouped OR plus an implicit-AND clause.")
        }
        XCTAssertEqual(clauses.count, 2)
        guard case .or(let alternatives) = clauses[0] else {
            return XCTFail("Expected an OR expression inside parentheses.")
        }
        XCTAssertEqual(alternatives.count, 2)
        XCTAssertTrue(ScryfallSearchQueryParser.containsDisjunction(
            in: "(type:instant or type:sorcery) oracle:draw"
        ))
    }

    func testScryfallColorOrQueryParsesGreenAndWhite() throws {
        let query = "c:g or c:w"
        let expression = try XCTUnwrap(ScryfallSearchQueryParser.parse(query))
        guard case .or(let alternatives) = expression else {
            return XCTFail("Expected green and white as OR alternatives.")
        }

        XCTAssertEqual(alternatives.count, 2)
        XCTAssertEqual(
            ScryfallSearchQueryParser.terms(in: query).map(\.field),
            ["color", "color"]
        )
        XCTAssertEqual(
            ScryfallSearchQueryParser.terms(in: query).map(\.value),
            ["g", "w"]
        )
        XCTAssertTrue(ScryfallSearchQueryParser.unsupportedTerms(in: query).isEmpty)
    }

    func testManaValueLabelNormalizesToValidScryfallSyntax() throws {
        let exact = ScryfallSearchQueryParser.normalizedQuery("Mana value: 3")
        let comparison = ScryfallSearchQueryParser.normalizedQuery("Mana value: >= 3")
        XCTAssertEqual(exact, "mv:3")
        XCTAssertEqual(comparison, "mv>=3")

        let term = try XCTUnwrap(ScryfallSearchQueryParser.terms(in: comparison).first)
        XCTAssertEqual(term.field, "mv")
        XCTAssertEqual(term.comparison, ">=")
        XCTAssertEqual(term.value, "3")
    }

    func testEveryAdvancedFilterCatalogFieldIsRecognized() {
        let query = [
            "name:sol", "type:creature", "oracle:draw", "ft:ancient",
            "kw:flying", "artist:nielsen", "color:gw", "id:gw",
            "produced:w", "mana:ww", "mv>=3", "pow>=4", "tou<=3",
            "loy=4", "set:mh3", "settype:commander", "rarity:rare",
            "number:123", "year>=2020", "date>=2020-06-01", "lang:en",
            "game:paper", "layout:transform", "legal:commander",
            "banned:modern", "restricted:vintage", "in:paper", "otag:ramp",
            "atag:dragon", "is:adventure", "has:image", "border:black",
            "frame:2015", "watermark:azorius", "usd<=5", "eur<=5",
            "tix<1", "edhrec<=5000", "salt>=2", "order:edhrec", "dir:desc"
        ].joined(separator: " ")

        XCTAssertTrue(
            ScryfallSearchQueryParser.unsupportedTerms(in: query).isEmpty,
            "Every field offered by the advanced filter builder should be recognized."
        )
    }

    func testScryfallExactNameAndUnsupportedFieldsArePreserved() {
        let exactName = ScryfallSearchQueryParser.terms(in: "!" + "\"Black Lotus\"")
        XCTAssertEqual(exactName.first?.field, "name")
        XCTAssertEqual(exactName.first?.comparison, "!")
        XCTAssertEqual(exactName.first?.value, "Black Lotus")

        XCTAssertEqual(
            ScryfallSearchQueryParser.unsupportedTerms(in: "unknownfield>=2020").first?.field,
            "unknownfield"
        )
        XCTAssertTrue(ScryfallSearchQueryParser.unsupportedTerms(in: "year>=2020").isEmpty)
        XCTAssertTrue(ScryfallSearchQueryParser.unsupportedTerms(in: "type:creature").isEmpty)
    }

    func testScryfallPrintingFiltersRespectGroupedOrExpressions() {
        let filter = CardSearchFilter(query: "set:mh3 or set:woe")
        let printings = [
            CardSearchPrinting(setCode: "MH3", cardNumber: "1", rarity: "rare"),
            CardSearchPrinting(setCode: "WOE", cardNumber: "2", rarity: "common"),
            CardSearchPrinting(setCode: "M21", cardNumber: "3", rarity: "mythic")
        ]
        XCTAssertEqual(
            filter.matchingPrintings(printings).map(\.setCode),
            ["MH3", "WOE"]
        )
    }

    func testScryfallUnsupportedFieldAndPropertyValuesAreReported() {
        XCTAssertEqual(
            ScryfallSearchQueryParser.terms(in: "produced:c").first?.field,
            "produces"
        )
        XCTAssertTrue(ScryfallSearchQueryParser.unsupportedTerms(in: "produced:c").isEmpty)
        XCTAssertEqual(
            ScryfallSearchQueryParser.unsupportedTerms(in: "unknownfield:c").first?.field,
            "unknownfield"
        )
        XCTAssertEqual(
            ScryfallSearchQueryParser.unsupportedTerms(in: "is:foil").first?.value,
            "foil"
        )
        XCTAssertEqual(
            ScryfallSearchQueryParser.unsupportedTerms(in: "has:indicator").first?.value,
            "indicator"
        )
        XCTAssertTrue(ScryfallSearchQueryParser.unsupportedTerms(in: "is:permanent").isEmpty)
    }

    func testCompatibilityIncludesLegalAndRestrictedCards() {
        XCTAssertTrue(CardSearchFilter.isCompatible(legality: "legal"))
        XCTAssertTrue(CardSearchFilter.isCompatible(legality: "restricted"))
        XCTAssertTrue(CardSearchFilter.isCompatible(legality: "LEGAL"))
    }

    func testCompatibilityExcludesIllegalBannedAndUnknownCards() {
        XCTAssertFalse(CardSearchFilter.isCompatible(legality: "not_legal"))
        XCTAssertFalse(CardSearchFilter.isCompatible(legality: "banned"))
        XCTAssertFalse(CardSearchFilter.isCompatible(legality: "unknown"))
        XCTAssertFalse(CardSearchFilter.isCompatible(legality: nil))
    }

    func testMultipleCompatibilityFormatsUseAnySelectedFormat() {
        let legalities = [
            "modern": "not_legal",
            "commander": "legal",
            "legacy": "banned"
        ]

        XCTAssertTrue(CardSearchFilter.isCompatible(
            legalities: legalities,
            formatKeys: ["modern", "commander"]
        ))
        XCTAssertFalse(CardSearchFilter.isCompatible(
            legalities: legalities,
            formatKeys: ["modern", "legacy"]
        ))
    }

    func testMultipleCompatibilityFormatsCanMatchRestrictedCards() {
        XCTAssertTrue(CardSearchFilter.isCompatible(
            legalities: [
                "vintage": "restricted",
                "modern": "not_legal"
            ],
            formatKeys: ["vintage", "modern"]
        ))
    }

    func testNoFiltersMatchesAnyPrinting() {
        let filter = CardSearchFilter()

        XCTAssertTrue(filter.matchesCard(
            name: "Example Mage",
            types: ["Creature"],
            printings: printings
        ))
        XCTAssertEqual(filter.matchingPrintings(printings).count, 3)
    }

    func testNameSearchIsCaseInsensitive() {
        let filter = CardSearchFilter(query: "eXaMpLe")

        XCTAssertTrue(filter.matchesCard(
            name: "Example Mage",
            types: ["Creature"],
            printings: printings
        ))
        XCTAssertFalse(filter.matchesCard(
            name: "Different Card",
            types: ["Creature"],
            printings: printings
        ))
    }

    func testMultipleSelectedTypesUseAnyMatch() {
        let filter = CardSearchFilter(selectedTypes: ["Instant", "Creature"])

        XCTAssertTrue(filter.matchesCard(
            name: "Example Mage",
            types: ["Creature"],
            printings: printings
        ))
        XCTAssertFalse(filter.matchesCard(
            name: "Example Spell",
            types: ["Sorcery"],
            printings: printings
        ))
    }

    func testSelectedSetAndRarityCombine() {
        let filter = CardSearchFilter(
            selectedSet: "M21",
            selectedRarities: ["Mythic Rare"]
        )

        XCTAssertEqual(
            filter.matchingPrintings(printings),
            [CardSearchPrinting(setCode: "M21", cardNumber: "11", rarity: "Mythic")]
        )
    }

    func testSetAndRarityFiltersMustBothMatch() {
        let filter = CardSearchFilter(
            selectedSet: "DOM",
            selectedRarities: ["Rare"]
        )

        XCTAssertFalse(filter.matchesCard(
            name: "Example Mage",
            types: ["Creature"],
            printings: printings
        ))
    }

    func testTypeAndPrintingFiltersCombineWithNameSearch() {
        let filter = CardSearchFilter(
            query: "mage",
            selectedSet: "M21",
            selectedTypes: ["Creature"],
            selectedRarities: ["Rare"]
        )

        XCTAssertTrue(filter.matchesCard(
            name: "Example Mage",
            types: ["Creature", "Wizard"],
            printings: printings
        ))
        XCTAssertFalse(filter.matchesCard(
            name: "Example Spell",
            types: ["Instant"],
            printings: printings
        ))
    }

    func testMythicRarityAliasesNormalize() {
        XCTAssertEqual(CardSearchFilter.normalizedRarity("Mythic"), "Mythic Rare")
        XCTAssertEqual(CardSearchFilter.normalizedRarity("mythic rare"), "Mythic Rare")
    }
 
    func testSelectedColorMatchesMulticolorCards() {
        let filter = CardSearchFilter(selectedColors: ["Red"])

        XCTAssertTrue(filter.matchesCard(
            name: "Boros Recruit",
            types: ["Creature"],
            colors: ["Red", "White"],
            printings: printings
        ))
        XCTAssertFalse(filter.matchesCard(
            name: "Merfolk Adept",
            types: ["Creature"],
            colors: ["Blue"],
            printings: printings
        ))
    }

    func testMultipleSelectedColorsUseAnyMatch() {
        let filter = CardSearchFilter(selectedColors: ["Blue", "Green"])

        XCTAssertTrue(filter.matchesCard(
            name: "Simic Adept",
            types: ["Creature"],
            colors: ["Green", "Blue"],
            printings: printings
        ))
        XCTAssertFalse(filter.matchesCard(
            name: "Goblin Raider",
            types: ["Creature"],
            colors: ["Red"],
            printings: printings
        ))
    }

    func testColorlessFilterOnlyMatchesColorlessCards() {
        let filter = CardSearchFilter(selectedColors: ["Colorless"])

        XCTAssertTrue(filter.matchesCard(
            name: "Wastes",
            types: ["Basic", "Land"],
            colors: [],
            printings: printings
        ))
        XCTAssertFalse(filter.matchesCard(
            name: "Island",
            types: ["Basic", "Land"],
            colors: ["Blue"],
            printings: printings
        ))
    }

    func testColorFilterCombinesWithNameAndTypeFilters() {
        let filter = CardSearchFilter(
            query: "mage",
            selectedTypes: ["Creature"],
            selectedColors: ["Blue"]
        )

        XCTAssertTrue(filter.matchesCard(
            name: "Merfolk Mage",
            types: ["Creature", "Wizard"],
            colors: ["Blue"],
            printings: printings
        ))
        XCTAssertFalse(filter.matchesCard(
            name: "Merfolk Mage",
            types: ["Creature", "Wizard"],
            colors: ["Green"],
            printings: printings
        ))
    }
    func testCardColourAndColourIdentityAreIndependent() {
        let plainsColourFilter = CardSearchFilter(selectedColors: ["White"])
        let plainsIdentityFilter = CardSearchFilter(selectedColorIdentity: ["White"])

        XCTAssertFalse(plainsColourFilter.matchesCard(
            name: "Plains",
            types: ["Basic", "Land"],
            colors: [],
            colorIdentity: ["White"],
            printings: printings
        ))

        XCTAssertTrue(plainsIdentityFilter.matchesCard(
            name: "Plains",
            types: ["Basic", "Land"],
            colors: [],
            colorIdentity: ["White"],
            printings: printings
        ))
    }

    func testColourlessColourIdentityIsIndependentFromCardColour() {
        let identityFilter = CardSearchFilter(selectedColorIdentity: ["Colorless"])

        XCTAssertFalse(identityFilter.matchesCard(
            name: "Plains",
            types: ["Basic", "Land"],
            colors: [],
            colorIdentity: ["White"],
            printings: printings
        ))

        XCTAssertTrue(identityFilter.matchesCard(
            name: "Wastes",
            types: ["Basic", "Land"],
            colors: [],
            colorIdentity: [],
            printings: printings
        ))
    }


    func testDCKParserReadsMainDeckEntries() {
        let parsed = DCKLineParser.parse("2 [M21:123] Example Card")

        XCTAssertEqual(parsed, ParsedDCKLine(
            quantity: 2,
            setCode: "M21",
            cardNumber: "123",
            rawReference: "M21:123",
            name: "Example Card",
            isSideboard: false,
            isCommander: false
        ))
    }

    func testDCKParserReadsSideboardEntriesWithOrWithoutSpace() {
        let spaced = DCKLineParser.parse("SB: 2 [M21:123] Example Card")
        let compact = DCKLineParser.parse("sb:1 [M21:123] Example Card")

        XCTAssertEqual(spaced?.isSideboard, true)
        XCTAssertEqual(spaced?.quantity, 2)
        XCTAssertEqual(compact?.isSideboard, true)
        XCTAssertEqual(compact?.quantity, 1)
        XCTAssertEqual(compact?.name, "Example Card")
        XCTAssertEqual(spaced?.isCommander, false)
        XCTAssertEqual(compact?.isCommander, false)
    }

    func testDCKParserRejectsMalformedEntries() {
        XCTAssertNil(DCKLineParser.parse("SB: [M21:123] Example Card"))
        XCTAssertNil(DCKLineParser.parse("3 M21 Example Card"))
        XCTAssertNil(DCKLineParser.parse("1 [] Example Card"))
        XCTAssertNil(DCKLineParser.parse(""))
    }

    func testCommanderDeckAcceptsValidHundredCardSingletonDeck() {
        let result = CommanderDeckValidator.validate(makeCommanderDeck())

        XCTAssertTrue(result.issues.isEmpty, result.issues.joined(separator: "\n"))
        XCTAssertTrue(result.constructionRulesVerified)
    }

    func testCommanderDeckRequiresExactlyOneHundredMainDeckCards() {
        var deck = makeCommanderDeck()
        deck.removeLast()

        let result = CommanderDeckValidator.validate(deck)

        XCTAssertTrue(result.issues.contains {
            $0.contains("exactly 100 cards")
        })
    }

    func testCommanderDeckRejectsSideboardCards() {
        var deck = makeCommanderDeck()
        let first = deck[1]
        deck[1] = CommanderDeckCard(
            name: first.name,
            quantity: first.quantity,
            typeLine: first.typeLine,
            rulesText: first.rulesText,
            colorIdentity: first.colorIdentity,
            isCommander: first.isCommander,
            isSideboard: true
        )

        let result = CommanderDeckValidator.validate(deck)

        XCTAssertTrue(result.issues.contains { $0.contains("cannot contain a sideboard") })
    }

    func testCommanderDeckRequiresDesignatedCommander() {
        let deck = makeCommanderDeck().map { card in
            CommanderDeckCard(
                name: card.name,
                quantity: card.quantity,
                typeLine: card.typeLine,
                rulesText: card.rulesText,
                colorIdentity: card.colorIdentity,
                isCommander: false,
                isSideboard: card.isSideboard
            )
        }

        let result = CommanderDeckValidator.validate(deck)

        XCTAssertTrue(result.issues.contains { $0.contains("Select at least one commander") })
    }

    func testCommanderMustBeLegendaryCreatureOrExplicitlyAllowed() {
        var deck = makeCommanderDeck()
        let commander = deck[0]
        deck[0] = CommanderDeckCard(
            name: commander.name,
            quantity: commander.quantity,
            typeLine: "Creature — Wizard",
            rulesText: "",
            colorIdentity: commander.colorIdentity,
            isCommander: true,
            isSideboard: false
        )

        let result = CommanderDeckValidator.validate(deck)

        XCTAssertTrue(result.issues.contains { $0.contains("not a card that can be your commander") })
    }

    func testCommanderDeckEnforcesSingletonRule() {
        var deck = makeCommanderDeck()
        let duplicate = deck[1]
        deck[2] = CommanderDeckCard(
            name: duplicate.name,
            quantity: 1,
            typeLine: duplicate.typeLine,
            rulesText: duplicate.rulesText,
            colorIdentity: duplicate.colorIdentity,
            isCommander: false,
            isSideboard: false
        )

        let result = CommanderDeckValidator.validate(deck)

        XCTAssertTrue(result.issues.contains { $0.contains("Commander is singleton") })
    }

    func testCommanderDeckAllowsBasicLandDuplicates() {
        var deck = [
            CommanderDeckCard(
                name: "Commander",
                quantity: 1,
                typeLine: "Legendary Creature — Wizard",
                rulesText: "",
                colorIdentity: ["W", "U"],
                isCommander: true,
                isSideboard: false
            ),
            CommanderDeckCard(
                name: "Plains",
                quantity: 12,
                typeLine: "Basic Land — Plains",
                rulesText: "",
                colorIdentity: ["W"],
                isCommander: false,
                isSideboard: false
            ),
            CommanderDeckCard(
                name: "Snow-Covered Island",
                quantity: 8,
                typeLine: "Basic Snow Land — Island",
                rulesText: "",
                colorIdentity: ["U"],
                isCommander: false,
                isSideboard: false
            )
        ]
        deck.append(contentsOf: (1...79).map { index in
            CommanderDeckCard(
                name: "Unique Card \(index)",
                quantity: 1,
                typeLine: "Sorcery",
                rulesText: "",
                colorIdentity: ["U"],
                isCommander: false,
                isSideboard: false
            )
        })

        let result = CommanderDeckValidator.validate(deck)

        XCTAssertFalse(result.issues.contains { $0.contains("singleton") })
    }

    func testCommanderDeckAllowsCardsWithAnyNumberRuleText() {
        var deck = [
            CommanderDeckCard(
                name: "Commander",
                quantity: 1,
                typeLine: "Legendary Creature — Wizard",
                rulesText: "",
                colorIdentity: ["U"],
                isCommander: true,
                isSideboard: false
            ),
            CommanderDeckCard(
                name: "Persistent Petitioners",
                quantity: 10,
                typeLine: "Creature — Human Advisor",
                rulesText: "A deck can have any number of cards named Persistent Petitioners.",
                colorIdentity: ["U"],
                isCommander: false,
                isSideboard: false
            )
        ]
        deck.append(contentsOf: (1...89).map { index in
            CommanderDeckCard(
                name: "Unique Card \(index)",
                quantity: 1,
                typeLine: "Sorcery",
                rulesText: "",
                colorIdentity: ["U"],
                isCommander: false,
                isSideboard: false
            )
        })

        let result = CommanderDeckValidator.validate(deck)

        XCTAssertFalse(result.issues.contains { $0.contains("singleton") })
    }

    func testCommanderDeckRejectsCardsOutsideCommanderColorIdentity() {
        var deck = makeCommanderDeck()
        let card = deck[1]
        deck[1] = CommanderDeckCard(
            name: card.name,
            quantity: card.quantity,
            typeLine: card.typeLine,
            rulesText: card.rulesText,
            colorIdentity: ["R"],
            isCommander: false,
            isSideboard: false
        )

        let result = CommanderDeckValidator.validate(deck)

        XCTAssertTrue(result.issues.contains { $0.contains("outside the commander identity") })
    }

    func testCommanderDeckUsesCombinedIdentityForLegalPartnerCommanders() {
        var deck = [
            CommanderDeckCard(
                name: "Blue Partner",
                quantity: 1,
                typeLine: "Legendary Creature — Wizard",
                rulesText: "Partner",
                colorIdentity: ["U"],
                isCommander: true,
                isSideboard: false
            ),
            CommanderDeckCard(
                name: "Red Partner",
                quantity: 1,
                typeLine: "Legendary Creature — Warrior",
                rulesText: "Partner",
                colorIdentity: ["R"],
                isCommander: true,
                isSideboard: false
            )
        ]
        deck.append(contentsOf: (1...98).map { index in
            CommanderDeckCard(
                name: "Partner Deck Card \(index)",
                quantity: 1,
                typeLine: "Sorcery",
                rulesText: "",
                colorIdentity: ["U", "R"],
                isCommander: false,
                isSideboard: false
            )
        })

        let result = CommanderDeckValidator.validate(deck)

        XCTAssertFalse(result.issues.contains { $0.contains("valid partner ability") })
        XCTAssertFalse(result.issues.contains { $0.contains("outside the commander identity") })
    }

    func testCommanderDeckAcceptsChooseABackgroundPair() {
        var deck = [
            CommanderDeckCard(
                name: "Background Commander",
                quantity: 1,
                typeLine: "Legendary Creature — Human",
                rulesText: "Choose a Background",
                colorIdentity: ["W"],
                isCommander: true,
                isSideboard: false
            ),
            CommanderDeckCard(
                name: "Helpful Background",
                quantity: 1,
                typeLine: "Legendary Enchantment — Background",
                rulesText: "",
                colorIdentity: ["U"],
                isCommander: true,
                isSideboard: false
            )
        ]
        deck.append(contentsOf: (1...98).map { index in
            CommanderDeckCard(
                name: "Background Deck Card \(index)",
                quantity: 1,
                typeLine: "Sorcery",
                rulesText: "",
                colorIdentity: ["W", "U"],
                isCommander: false,
                isSideboard: false
            )
        })

        let result = CommanderDeckValidator.validate(deck)

        XCTAssertFalse(result.issues.contains { $0.contains("valid partner ability") })
        XCTAssertFalse(result.issues.contains { $0.contains("not a card that can be your commander") })
    }

    func testCommanderDeckMarksMissingColorIdentityAsUnverified() {
        var deck = makeCommanderDeck()
        let card = deck[1]
        deck[1] = CommanderDeckCard(
            name: card.name,
            quantity: card.quantity,
            typeLine: card.typeLine,
            rulesText: card.rulesText,
            colorIdentity: nil,
            isCommander: false,
            isSideboard: false
        )

        let result = CommanderDeckValidator.validate(deck)

        XCTAssertFalse(result.constructionRulesVerified)
        XCTAssertTrue(result.issues.contains { $0.contains("could not be verified") })
    }

    func testDCKParserReadsCommanderEntries() {
        let parsed = DCKLineParser.parse("CMDR: 1 [CMM:123] Example Commander")

        XCTAssertEqual(parsed, ParsedDCKLine(
            quantity: 1,
            setCode: "CMM",
            cardNumber: "123",
            rawReference: "CMM:123",
            name: "Example Commander",
            isSideboard: false,
            isCommander: true
        ))
    }

    func testCommanderDeckAcceptsReciprocalPartnerWithPair() {
        var deck = [
            CommanderDeckCard(
                name: "Alpha",
                quantity: 1,
                typeLine: "Legendary Creature — Human",
                rulesText: "Partner with Beta (When this creature enters the battlefield, target player draws a card.)",
                colorIdentity: ["W"],
                isCommander: true,
                isSideboard: false
            ),
            CommanderDeckCard(
                name: "Beta",
                quantity: 1,
                typeLine: "Legendary Creature — Wizard",
                rulesText: "Partner with Alpha (When this creature enters the battlefield, scry 2.)",
                colorIdentity: ["U"],
                isCommander: true,
                isSideboard: false
            )
        ]
        deck.append(contentsOf: (1...98).map { index in
            CommanderDeckCard(
                name: "Named Partner Deck Card \(index)",
                quantity: 1,
                typeLine: "Sorcery",
                rulesText: "",
                colorIdentity: ["W", "U"],
                isCommander: false,
                isSideboard: false
            )
        })

        let result = CommanderDeckValidator.validate(deck)

        XCTAssertFalse(result.issues.contains { $0.contains("valid partner ability") })
    }

    func testCommanderDeckAcceptsDoctorsCompanionPair() {
        var deck = [
            CommanderDeckCard(
                name: "The Doctor",
                quantity: 1,
                typeLine: "Legendary Creature — Time Lord Doctor",
                rulesText: "",
                colorIdentity: ["U"],
                isCommander: true,
                isSideboard: false
            ),
            CommanderDeckCard(
                name: "Companion",
                quantity: 1,
                typeLine: "Creature — Human",
                rulesText: "Doctor's companion",
                colorIdentity: ["W"],
                isCommander: true,
                isSideboard: false
            )
        ]
        deck.append(contentsOf: (1...98).map { index in
            CommanderDeckCard(
                name: "Doctor Deck Card \(index)",
                quantity: 1,
                typeLine: "Sorcery",
                rulesText: "",
                colorIdentity: ["W", "U"],
                isCommander: false,
                isSideboard: false
            )
        })

        let result = CommanderDeckValidator.validate(deck)

        XCTAssertFalse(result.issues.contains { $0.contains("valid partner ability") })
        XCTAssertFalse(result.issues.contains { $0.contains("not a card that can be your commander") })
    }

    func testCommanderDeckAllowsPlaneswalkerThatSaysItCanBeCommander() {
        var deck = makeCommanderDeck()
        let commander = deck[0]
        deck[0] = CommanderDeckCard(
            name: commander.name,
            quantity: 1,
            typeLine: "Legendary Planeswalker — Test",
            rulesText: "This card can be your commander.",
            colorIdentity: commander.colorIdentity,
            isCommander: true,
            isSideboard: false
        )

        let result = CommanderDeckValidator.validate(deck)

        XCTAssertFalse(result.issues.contains { $0.contains("not a card that can be your commander") })
    }

    func testCommanderDeckRejectsUnrelatedSecondCommander() {
        var deck = [
            CommanderDeckCard(
                name: "First",
                quantity: 1,
                typeLine: "Legendary Creature — Human",
                rulesText: "",
                colorIdentity: ["W"],
                isCommander: true,
                isSideboard: false
            ),
            CommanderDeckCard(
                name: "Second",
                quantity: 1,
                typeLine: "Legendary Creature — Wizard",
                rulesText: "",
                colorIdentity: ["U"],
                isCommander: true,
                isSideboard: false
            )
        ]
        deck.append(contentsOf: (1...98).map { index in
            CommanderDeckCard(
                name: "Unpaired Deck Card \(index)",
                quantity: 1,
                typeLine: "Sorcery",
                rulesText: "",
                colorIdentity: ["W", "U"],
                isCommander: false,
                isSideboard: false
            )
        })

        let result = CommanderDeckValidator.validate(deck)

        XCTAssertTrue(result.issues.contains { $0.contains("valid partner ability") })
    }

    func testCommanderDeckRejectsBasicLandTypesOutsideIdentity() {
        var deck = makeCommanderDeck()
        deck[1] = CommanderDeckCard(
            name: "Tropical Island",
            quantity: 1,
            typeLine: "Land — Forest Island",
            rulesText: "",
            colorIdentity: ["U"],
            isCommander: false,
            isSideboard: false
        )

        let result = CommanderDeckValidator.validate(deck)

        XCTAssertTrue(result.issues.contains {
            $0.contains("outside the commander identity")
        })
    }

    func testLegendaryVehicleCanBeCommanderWithoutPowerToughnessBox() {
        var deck = makeCommanderDeck()
        deck[0] = CommanderDeckCard(
            name: "Vehicle Commander",
            quantity: 1,
            typeLine: "Legendary Artifact — Vehicle",
            rulesText: "",
            colorIdentity: ["U"],
            isCommander: true,
            isSideboard: false
        )

        let result = CommanderDeckValidator.validate(deck)

        XCTAssertFalse(result.issues.contains {
            $0.contains("not a card that can be your commander")
        })
    }

    func testLegendarySpacecraftNeedsPowerToughnessBoxToBeCommander() {
        var deck = makeCommanderDeck()
        deck[0] = CommanderDeckCard(
            name: "Spacecraft Commander",
            quantity: 1,
            typeLine: "Legendary Artifact — Spacecraft",
            rulesText: "",
            colorIdentity: ["U"],
            hasPowerToughness: false,
            isCommander: true,
            isSideboard: false
        )

        let result = CommanderDeckValidator.validate(deck)

        XCTAssertTrue(result.issues.contains {
            $0.contains("not a card that can be your commander")
        })
    }

    func testLegendarySpacecraftWithPowerToughnessCanBeCommander() {
        var deck = makeCommanderDeck()
        deck[0] = CommanderDeckCard(
            name: "Spacecraft Commander",
            quantity: 1,
            typeLine: "Legendary Artifact — Spacecraft",
            rulesText: "",
            colorIdentity: ["U"],
            hasPowerToughness: true,
            isCommander: true,
            isSideboard: false
        )

        let result = CommanderDeckValidator.validate(deck)

        XCTAssertFalse(result.issues.contains {
            $0.contains("not a card that can be your commander")
        })
    }

    func testDoctorCompanionRequiresTimeLordDoctorWithoutOtherSubtypes() {
        var deck = [
            CommanderDeckCard(
                name: "The Doctor",
                quantity: 1,
                typeLine: "Legendary Creature — Time Lord Doctor Wizard",
                rulesText: "",
                colorIdentity: ["U"],
                isCommander: true,
                isSideboard: false
            ),
            CommanderDeckCard(
                name: "Companion",
                quantity: 1,
                typeLine: "Creature — Human",
                rulesText: "Doctor's companion",
                colorIdentity: ["W"],
                isCommander: true,
                isSideboard: false
            )
        ]
        deck.append(contentsOf: (1...98).map { index in
            CommanderDeckCard(
                name: "Doctor subtype test card \(index)",
                quantity: 1,
                typeLine: "Sorcery",
                rulesText: "",
                colorIdentity: ["U", "W"],
                isCommander: false,
                isSideboard: false
            )
        })

        let result = CommanderDeckValidator.validate(deck)

        XCTAssertTrue(result.issues.contains {
            $0.contains("valid partner ability")
        })
    }

    func testRulebreakerCommanderAllowsAnyColorIdentity() {
        var deck = makeCommanderDeck()
        let commander = deck[0]
        deck[0] = CommanderDeckCard(
            name: "Rulebreaker Commander",
            quantity: 1,
            typeLine: commander.typeLine,
            rulesText: "Rulebreaker — A deck with this commander can include cards of any color identity and any basic land cards.",
            colorIdentity: ["W"],
            isCommander: true,
            isSideboard: false
        )
        let offColour = deck[1]
        deck[1] = CommanderDeckCard(
            name: offColour.name,
            quantity: offColour.quantity,
            typeLine: offColour.typeLine,
            rulesText: offColour.rulesText,
            colorIdentity: ["U", "B"],
            isCommander: false,
            isSideboard: false
        )

        let result = CommanderDeckValidator.validate(deck)

        XCTAssertFalse(result.issues.contains {
            $0.contains("outside the commander identity")
        })
        XCTAssertTrue(result.constructionRulesVerified)
    }

    func testUnknownCommanderDeckConstructionOverrideIsUnverified() {
        var deck = makeCommanderDeck()
        let commander = deck[0]
        deck[0] = CommanderDeckCard(
            name: "Unknown Rule Commander",
            quantity: 1,
            typeLine: commander.typeLine,
            rulesText: "A deck with this commander has an unusual deckbuilding restriction.",
            colorIdentity: commander.colorIdentity,
            isCommander: true,
            isSideboard: false
        )

        let result = CommanderDeckValidator.validate(deck)

        XCTAssertFalse(result.constructionRulesVerified)
        XCTAssertTrue(result.issues.contains {
            $0.contains("not implemented")
        })
    }

    func testCommanderDeckRequiresCommanderQuantityOne() {
        var deck = makeCommanderDeck()
        deck[0] = CommanderDeckCard(
            name: "Commander",
            quantity: 2,
            typeLine: "Legendary Creature — Wizard",
            rulesText: "",
            colorIdentity: ["U"],
            isCommander: true,
            isSideboard: false
        )
        deck[1] = CommanderDeckCard(
            name: "Deck Card 1",
            quantity: 0,
            typeLine: "Sorcery",
            rulesText: "",
            colorIdentity: ["U"],
            isCommander: false,
            isSideboard: false
        )

        let result = CommanderDeckValidator.validate(deck)

        XCTAssertTrue(result.issues.contains {
            $0.contains("must have a quantity of exactly one")
        })
    }

    func testCommanderDeckRejectsMoreThanTwoDesignatedCommanders() {
        var deck = makeCommanderDeck()
        for index in 0..<3 {
            let card = deck[index]
            deck[index] = CommanderDeckCard(
                name: card.name,
                quantity: 1,
                typeLine: "Legendary Creature — Wizard",
                rulesText: "",
                colorIdentity: ["U"],
                isCommander: true,
                isSideboard: false
            )
        }

        let result = CommanderDeckValidator.validate(deck)

        XCTAssertTrue(result.issues.contains {
            $0.contains("one commander or a legal pair of two")
        })
    }

    func testCommanderZoneAlwaysNormalizesPositiveQuantityToOne() {
        XCTAssertEqual(
            CommanderZoneRules.normalizedQuantity(8, isCommander: true),
            1
        )
        XCTAssertEqual(
            CommanderZoneRules.normalizedQuantity(1, isCommander: true),
            1
        )
        XCTAssertEqual(
            CommanderZoneRules.normalizedQuantity(0, isCommander: true),
            0
        )
    }

    func testNormalDeckQuantityIsNotChangedByCommanderNormalization() {
        XCTAssertEqual(
            CommanderZoneRules.normalizedQuantity(8, isCommander: false),
            8
        )
    }

    func testCommanderZoneCardsAreExcludedFromMainDeckDisplay() {
        XCTAssertFalse(
            CommanderZoneRules.belongsInMainDeck(
                isSideboard: false,
                isCommander: true
            )
        )
        XCTAssertTrue(
            CommanderZoneRules.belongsInMainDeck(
                isSideboard: false,
                isCommander: false
            )
        )
        XCTAssertFalse(
            CommanderZoneRules.belongsInMainDeck(
                isSideboard: true,
                isCommander: false
            )
        )
        XCTAssertTrue(
            CommanderZoneRules.belongsInCommanderZone(isSideboard: false, isCommander: true)
        )
        XCTAssertFalse(
            CommanderZoneRules.belongsInCommanderZone(isSideboard: false, isCommander: false)
        )
        XCTAssertFalse(
            CommanderZoneRules.belongsInCommanderZone(isSideboard: true, isCommander: true)
        )
    }

    private func makeCommanderDeck() -> [CommanderDeckCard] {
        var deck = [
            CommanderDeckCard(
                name: "Commander",
                quantity: 1,
                typeLine: "Legendary Creature — Wizard",
                rulesText: "",
                colorIdentity: ["U"],
                isCommander: true,
                isSideboard: false
            )
        ]
        deck.append(contentsOf: (1...99).map { index in
            CommanderDeckCard(
                name: "Deck Card \(index)",
                quantity: 1,
                typeLine: "Sorcery",
                rulesText: "",
                colorIdentity: ["U"],
                isCommander: false,
                isSideboard: false
            )
        })
        return deck
    }

}

final class TinyLeadersDeckValidatorTests: XCTestCase {
    func testAcceptsAValid49CardDeckWithOneLeader() {
        let result = TinyLeadersDeckValidator.validate(makeDeck())

        XCTAssertTrue(result.issues.isEmpty, result.issues.joined(separator: "\n"))
        XCTAssertTrue(result.constructionRulesVerified)
    }

    func testRequiresExactly49MainDeckCards() {
        var deck = makeDeck()
        deck.removeLast()

        let result = TinyLeadersDeckValidator.validate(deck)

        XCTAssertTrue(result.issues.contains { $0.contains("exactly 49 Main Deck cards") })
    }

    func testRequiresExactlyOneLeader() {
        var deck = makeDeck()
        deck[1] = TinyLeadersDeckCard(
            name: "Second Leader",
            quantity: 1,
            typeLine: "Legendary Creature — Wizard",
            rulesText: "",
            manaValue: 2,
            colorIdentity: ["U"],
            isLeader: true,
            isSideboard: false
        )

        let result = TinyLeadersDeckValidator.validate(deck)

        XCTAssertTrue(result.issues.contains { $0.contains("exactly one designated leader") })
    }

    func testLeaderMustBeLegendaryCreatureOrPlaneswalker() {
        var deck = makeDeck()
        deck[0] = TinyLeadersDeckCard(
            name: "Ordinary Wizard",
            quantity: 1,
            typeLine: "Creature — Wizard",
            rulesText: "",
            manaValue: 2,
            colorIdentity: ["U"],
            isLeader: true,
            isSideboard: false
        )

        let result = TinyLeadersDeckValidator.validate(deck)

        XCTAssertTrue(result.issues.contains { $0.contains("not an eligible Tiny Leader") })
    }

    func testPlaneswalkerCanBeLeader() {
        var deck = makeDeck()
        deck[0] = TinyLeadersDeckCard(
            name: "Planeswalker Leader",
            quantity: 1,
            typeLine: "Planeswalker — Test",
            rulesText: "",
            manaValue: 3,
            colorIdentity: ["U"],
            isLeader: true,
            isSideboard: false
        )

        let result = TinyLeadersDeckValidator.validate(deck)

        XCTAssertFalse(result.issues.contains { $0.contains("not an eligible Tiny Leader") })
    }

    func testRejectsManaValueAboveThree() {
        var deck = makeDeck()
        deck[1] = TinyLeadersDeckCard(
            name: "Too Expensive",
            quantity: 1,
            typeLine: "Sorcery",
            rulesText: "",
            manaValue: 4,
            colorIdentity: ["U"],
            isLeader: false,
            isSideboard: false
        )

        let result = TinyLeadersDeckValidator.validate(deck)

        XCTAssertTrue(result.issues.contains { $0.contains("maximum 3 in Tiny Leaders") })
    }

    func testRejectsCardsOutsideLeaderColorIdentity() {
        var deck = makeDeck()
        deck[1] = TinyLeadersDeckCard(
            name: "Off Colour",
            quantity: 1,
            typeLine: "Sorcery",
            rulesText: "",
            manaValue: 1,
            colorIdentity: ["R"],
            isLeader: false,
            isSideboard: false
        )

        let result = TinyLeadersDeckValidator.validate(deck)

        XCTAssertTrue(result.issues.contains { $0.contains("outside Tiny Leader") })
    }

    func testRejectsSideboardLargerThanTenCards() {
        var deck = makeDeck()
        deck.append(contentsOf: (1...11).map { index in
            TinyLeadersDeckCard(
                name: "Sideboard Card \(index)",
                quantity: 1,
                typeLine: "Instant",
                rulesText: "",
                manaValue: 1,
                colorIdentity: ["U"],
                isLeader: false,
                isSideboard: true
            )
        })

        let result = TinyLeadersDeckValidator.validate(deck)

        XCTAssertTrue(result.issues.contains { $0.contains("maximum 10") })
    }

    func testSingletonRuleIncludesSideboardAndLeader() {
        var deck = makeDeck()
        deck.append(
            TinyLeadersDeckCard(
                name: "Tiny Leader Card 1",
                quantity: 1,
                typeLine: "Sorcery",
                rulesText: "",
                manaValue: 1,
                colorIdentity: ["U"],
                isLeader: false,
                isSideboard: true
            )
        )

        let result = TinyLeadersDeckValidator.validate(deck)

        XCTAssertTrue(result.copyLimitViolationNames.contains("tiny leader card 1"))
    }

    func testBasicLandsCanHaveMultipleCopies() {
        var deck = makeDeck()
        deck.append(
            TinyLeadersDeckCard(
                name: "Island",
                quantity: 20,
                typeLine: "Basic Land — Island",
                rulesText: "",
                manaValue: 0,
                colorIdentity: ["U"],
                isLeader: false,
                isSideboard: false
            )
        )
        deck[1] = TinyLeadersDeckCard(
            name: "Island",
            quantity: 20,
            typeLine: "Basic Land — Island",
            rulesText: "",
            manaValue: 0,
            colorIdentity: ["U"],
            isLeader: false,
            isSideboard: false
        )

        let result = TinyLeadersDeckValidator.validate(deck)

        XCTAssertFalse(result.copyLimitViolationNames.contains("island"))
    }

    func testAllowsCardsWithAnyNumberOfCopiesRuleText() {
        var deck = makeDeck()
        deck[1] = TinyLeadersDeckCard(
            name: "Persistent Petitioners",
            quantity: 4,
            typeLine: "Creature — Human Advisor",
            rulesText: "A deck can have any number of cards named Persistent Petitioners.",
            manaValue: 2,
            colorIdentity: ["U"],
            isLeader: false,
            isSideboard: false
        )

        let result = TinyLeadersDeckValidator.validate(deck)

        XCTAssertFalse(result.copyLimitViolationNames.contains("persistent petitioners"))
    }

    func testRejectsBannedCardsAndBannedLeaders() {
        var deck = makeDeck()
        deck[1] = TinyLeadersDeckCard(
            name: "Ancestral Recall",
            quantity: 1,
            typeLine: "Instant",
            rulesText: "",
            manaValue: 1,
            colorIdentity: ["U"],
            isLeader: false,
            isSideboard: false
        )

        let bannedCardResult = TinyLeadersDeckValidator.validate(deck)
        XCTAssertTrue(bannedCardResult.illegalCardNames.contains("ancestral recall"))

        deck[0] = TinyLeadersDeckCard(
            name: "Erayo, Soratami Ascendant",
            quantity: 1,
            typeLine: "Legendary Creature — Moonfolk Monk",
            rulesText: "",
            manaValue: 2,
            colorIdentity: ["U"],
            isLeader: true,
            isSideboard: false
        )

        let bannedLeaderResult = TinyLeadersDeckValidator.validate(deck)
        XCTAssertTrue(bannedLeaderResult.illegalCardNames.contains("erayo, soratami ascendant"))
    }

    func testMultiFaceManaValueIsUnverifiedWithoutFaceSpecificValues() {
        var deck = makeDeck()
        deck[1] = TinyLeadersDeckCard(
            name: "Split Card",
            quantity: 1,
            typeLine: "Instant",
            rulesText: "",
            manaValue: 4,
            colorIdentity: ["U"],
            isLeader: false,
            isSideboard: false,
            requiresFaceManaValueCheck: true
        )

        let result = TinyLeadersDeckValidator.validate(deck)

        XCTAssertFalse(result.constructionRulesVerified)
        XCTAssertTrue(result.unverifiedCardNames.contains("split card"))
        XCTAssertFalse(result.illegalCardNames.contains("split card"))
    }

    func testMissingMetadataMakesTinyLeadersUnverified() {
        var deck = makeDeck()
        deck[1] = TinyLeadersDeckCard(
            name: "Unknown Identity",
            quantity: 1,
            typeLine: "Sorcery",
            rulesText: "",
            manaValue: nil,
            colorIdentity: nil,
            isLeader: false,
            isSideboard: false
        )

        let result = TinyLeadersDeckValidator.validate(deck)

        XCTAssertFalse(result.constructionRulesVerified)
        XCTAssertTrue(result.unverifiedCardNames.contains("unknown identity"))
    }

    func testTinyLeadersBannedLeaderCanStillBeIncludedInDeck() {
        XCTAssertEqual(
            TinyLeadersDeckValidator.isCardCompatible(
                name: "Erayo, Soratami Ascendant",
                manaValue: 2,
                colorIdentity: ["U"],
                leaderColorIdentity: ["U"]
            ),
            true
        )
    }

    func testTinyLeadersSearchLeavesMultiFaceManaValueUnverified() {
        XCTAssertNil(
            TinyLeadersDeckValidator.isCardCompatible(
                name: "Split Card",
                manaValue: 4,
                colorIdentity: ["U"],
                leaderColorIdentity: ["U"],
                requiresFaceManaValueCheck: true
            )
        )
    }

    func testTinyLeadersSearchCompatibilityUsesManaValueBanListAndLeaderIdentity() {
        XCTAssertEqual(
            TinyLeadersDeckValidator.isCardCompatible(
                name: "Cheap Blue Card",
                manaValue: 2,
                colorIdentity: ["U"],
                leaderColorIdentity: ["U", "W"]
            ),
            true
        )
        XCTAssertEqual(
            TinyLeadersDeckValidator.isCardCompatible(
                name: "Too Expensive",
                manaValue: 4,
                colorIdentity: ["U"],
                leaderColorIdentity: ["U"]
            ),
            false
        )
        XCTAssertEqual(
            TinyLeadersDeckValidator.isCardCompatible(
                name: "Ancestral Recall",
                manaValue: 1,
                colorIdentity: ["U"],
                leaderColorIdentity: ["U"]
            ),
            false
        )
        XCTAssertEqual(
            TinyLeadersDeckValidator.isCardCompatible(
                name: "Off Colour",
                manaValue: 1,
                colorIdentity: ["R"],
                leaderColorIdentity: ["U"]
            ),
            false
        )
    }

    func testOpenFormatsRequireFortyMainDeckCards() {
        XCTAssertTrue(
            OpenDeckFormatValidator.validate(
                mainDeckCount: 40,
                minimumCards: 40,
                formatName: "Freeform"
            ).isEmpty
        )
        XCTAssertEqual(
            OpenDeckFormatValidator.validate(
                mainDeckCount: 39,
                minimumCards: 40,
                formatName: "Richman Draft"
            ),
            ["Richman Draft requires at least 40 Main Deck cards. Currently: 39."]
        )
    }

    func testCollectionMembershipIgnoresCaseAndSurroundingWhitespace() {
        let collection = CardCollection(
            name: "Commander Staples",
            cardNames: ["Sol Ring", "Arcane Signet"]
        )

        XCTAssertTrue(collection.contains(cardNamed: "  sol ring "))
        XCTAssertTrue(collection.contains(cardNamed: "ARCANE SIGNET"))
        XCTAssertFalse(collection.contains(cardNamed: "Mana Crypt"))
    }

    func testCollectionAddDoesNotCreateCaseInsensitiveDuplicates() {
        var collection = CardCollection(name: "Wishlist")

        collection.add(cardNamed: "Sol Ring")
        collection.add(cardNamed: " sol ring ")
        collection.add(cardNamed: "Arcane Signet")

        XCTAssertEqual(collection.cardNames.count, 2)
        XCTAssertTrue(collection.contains(cardNamed: "SOL RING"))
    }

    func testCollectionRemoveUsesNormalizedCardName() {
        var collection = CardCollection(
            name: "Trade Binder",
            cardNames: ["Sol Ring", "Arcane Signet"]
        )

        collection.remove(cardNamed: " sol RING ")

        XCTAssertEqual(collection.cardNames, ["Arcane Signet"])
        XCTAssertFalse(collection.contains(cardNamed: "Sol Ring"))
    }

    func testCollectionNameMatchingNormalizesPunctuationAndWhitespace() {
        var collection = CardCollection(name: "Split Cards")
        collection.add(cardNamed: "Fire // Ice")
        collection.add(cardNamed: "Sisay’s Ring")

        XCTAssertTrue(collection.contains(cardNamed: "Fire/Ice"))
        XCTAssertTrue(collection.contains(cardNamed: "Sisay's Ring"))
    }

    func testCollectionUpdatesPreserveUnresolvedLegacyNames() {
        var collection = CardCollection(
            name: "Older Binder",
            cardNames: ["Legacy Card", "Lightning Bolt"]
        )

        collection.setCardSelections(
            [
                CollectionCardSelection(
                    cardName: "Lightning Bolt",
                    quantity: 2,
                    setCode: "M11",
                    cardNumber: "146"
                )
            ],
            preservingCardNames: ["Legacy Card"]
        )

        XCTAssertTrue(collection.contains(cardNamed: "Legacy Card"))
        XCTAssertTrue(collection.contains(cardNamed: "Lightning Bolt"))
        XCTAssertEqual(collection.cardCount, 2)
        XCTAssertEqual(collection.totalQuantity, 3)
    }

    func testCollectionEncodesAndDecodesWithStableIdentifier() throws {
        let original = CardCollection(
            id: UUID(uuidString: "D3D5F3B5-E201-49F1-B97B-52F1D351A6E8")!,
            name: "Modern Staples",
            cardNames: ["Lightning Bolt", "Counterspell"]
        )

        let data = try JSONEncoder().encode(original)
        let decoded = try JSONDecoder().decode(CardCollection.self, from: data)

        XCTAssertEqual(decoded, original)
    }

    func testCollectionPersistsQuantityAndSelectedPrinting() throws {
        var collection = CardCollection(name: "Binder")
        collection.setCardSelections([
            CollectionCardSelection(
                cardName: "Lightning Bolt",
                quantity: 4,
                setCode: "M11",
                cardNumber: "146"
            )
        ])

        let data = try JSONEncoder().encode(collection)
        let decoded = try JSONDecoder().decode(CardCollection.self, from: data)

        XCTAssertTrue(decoded.contains(cardNamed: "LIGHTNING BOLT"))
        XCTAssertEqual(decoded.cardCount, 1)
        XCTAssertEqual(decoded.totalQuantity, 4)
        XCTAssertEqual(decoded.cardSelections.first?.setCode, "M11")
        XCTAssertEqual(decoded.cardSelections.first?.cardNumber, "146")
    }

    func testLegacyNameOnlyCollectionJSONStillLoads() throws {
        let json = """
        {
          "id": "D3D5F3B5-E201-49F1-B97B-52F1D351A6E8",
          "name": "Old Collection",
          "cardNames": ["Sol Ring", "Arcane Signet"]
        }
        """
        let collection = try JSONDecoder().decode(CardCollection.self, from: Data(json.utf8))

        XCTAssertEqual(collection.cardNames, ["Arcane Signet", "Sol Ring"])
        XCTAssertTrue(collection.cardSelections.isEmpty)
        XCTAssertTrue(collection.contains(cardNamed: "sol ring"))
    }

    func testBoosterPackCollatorCreatesFifteenDistinctCardsWithClassicSlots() {
        var candidates: [BoosterPackCandidate] = []
        candidates += (1...20).map {
            BoosterPackCandidate(id: "C\($0)", rarity: "common", typeLine: "Creature — Bear")
        }
        candidates += (1...6).map {
            BoosterPackCandidate(id: "U\($0)", rarity: "uncommon", typeLine: "Instant")
        }
        candidates += (1...8).map {
            BoosterPackCandidate(id: "R\($0)", rarity: "rare", typeLine: "Creature — Dragon")
        }
        candidates += (1...2).map {
            BoosterPackCandidate(id: "M\($0)", rarity: "mythic", typeLine: "Planeswalker")
        }
        candidates += (1...5).map {
            BoosterPackCandidate(id: "L\($0)", rarity: "common", typeLine: "Basic Land — Forest")
        }

        var generator = SystemRandomNumberGenerator()
        let pack = BoosterPackCollator.makePack(from: candidates, using: &generator)

        XCTAssertEqual(pack.count, 15)
        XCTAssertEqual(Set(pack.map(\.id)).count, 15)
        XCTAssertEqual(pack.filter { $0.normalizedRarity == "common" && !$0.isBasicLand }.count, 10)
        XCTAssertEqual(pack.filter { $0.normalizedRarity == "uncommon" }.count, 3)
        XCTAssertEqual(pack.filter { ["rare", "mythic"].contains($0.normalizedRarity) }.count, 1)
        XCTAssertEqual(pack.filter(\.isBasicLand).count, 1)
    }

    func testBoosterPackCollatorRejectsPoolsWithoutDocumentedStandardSlots() {
        let candidates = (1...6).map {
            BoosterPackCandidate(id: "S\($0)", rarity: "special", typeLine: "Artifact")
        }

        XCTAssertFalse(BoosterPackCollator.canMakeStandardDraftBooster(from: candidates))
        var generator = SystemRandomNumberGenerator()
        XCTAssertTrue(BoosterPackCollator.makePack(from: candidates, using: &generator).isEmpty)
    }

    func testBoosterPackCollatorRequiresEachStandardDraftBoosterSlot() {
        let candidates = (1...10).map {
            BoosterPackCandidate(id: "C\($0)", rarity: "common", typeLine: "Creature")
        } + (1...3).map {
            BoosterPackCandidate(id: "U\($0)", rarity: "uncommon", typeLine: "Instant")
        } + [
            BoosterPackCandidate(id: "R1", rarity: "rare", typeLine: "Creature"),
            BoosterPackCandidate(id: "L1", rarity: "common", typeLine: "Basic Land — Island")
        ]

        XCTAssertTrue(BoosterPackCollator.canMakeStandardDraftBooster(from: candidates))
        var generator = SystemRandomNumberGenerator()
        let pack = BoosterPackCollator.makePack(from: candidates, using: &generator)
        XCTAssertEqual(pack.count, 15)
        XCTAssertEqual(pack.filter { $0.normalizedRarity == "common" && !$0.isBasicLand }.count, 10)
        XCTAssertEqual(pack.filter { $0.normalizedRarity == "uncommon" }.count, 3)
        XCTAssertEqual(pack.filter { ["rare", "mythic"].contains($0.normalizedRarity) }.count, 1)
        XCTAssertEqual(pack.filter(\.isBasicLand).count, 1)
    }

    func testPlayBoosterCollatorCreatesFourteenCardsWithDocumentedBaselineSlots() {
        var candidates: [BoosterPackCandidate] = []
        candidates += (1...14).map {
            BoosterPackCandidate(id: "PC\($0)", rarity: "common", typeLine: "Creature")
        }
        candidates += (1...6).map {
            BoosterPackCandidate(id: "PU\($0)", rarity: "uncommon", typeLine: "Instant")
        }
        candidates += (1...8).map {
            BoosterPackCandidate(id: "PR\($0)", rarity: "rare", typeLine: "Creature")
        }
        candidates += (1...3).map {
            BoosterPackCandidate(id: "PM\($0)", rarity: "mythic", typeLine: "Planeswalker")
        }
        candidates += (1...5).map {
            BoosterPackCandidate(id: "PL\($0)", rarity: "common", typeLine: "Basic Land — Forest")
        }

        XCTAssertTrue(BoosterPackCollator.canMakePlayBooster(from: candidates))
        var generator = SystemRandomNumberGenerator()
        let pack = BoosterPackCollator.makePlayBooster(from: candidates, using: &generator)

        XCTAssertEqual(pack.count, 14)
        XCTAssertEqual(Set(pack.map(\.id)).count, 14)
        XCTAssertGreaterThanOrEqual(pack.filter { $0.normalizedRarity == "common" && !$0.isBasicLand }.count, 7)
        XCTAssertGreaterThanOrEqual(pack.filter { $0.normalizedRarity == "uncommon" }.count, 3)
        XCTAssertGreaterThanOrEqual(pack.filter { ["rare", "mythic"].contains($0.normalizedRarity) }.count, 1)
        XCTAssertLessThanOrEqual(pack.filter { ["rare", "mythic"].contains($0.normalizedRarity) }.count, 3)
        XCTAssertEqual(pack.filter(\.isBasicLand).count, 1)
        XCTAssertEqual(pack.filter(\.isFoil).count, 1)
    }

    func testPlayBoosterRarityUsesSlotWeightsRatherThanPrintingCounts() {
        var candidates: [BoosterPackCandidate] = []
        candidates += (1...100).map {
            BoosterPackCandidate(id: "WR-C\($0)", rarity: "common", typeLine: "Creature")
        }
        candidates += (1...80).map {
            BoosterPackCandidate(id: "WR-U\($0)", rarity: "uncommon", typeLine: "Instant")
        }
        candidates += (1...60).map {
            BoosterPackCandidate(id: "WR-R\($0)", rarity: "rare", typeLine: "Creature")
        }
        candidates += (1...20).map {
            BoosterPackCandidate(id: "WR-M\($0)", rarity: "mythic", typeLine: "Planeswalker")
        }
        candidates += (1...20).map {
            BoosterPackCandidate(id: "WR-L\($0)", rarity: "common", typeLine: "Basic Land - Forest")
        }

        var generator = SeededBoosterTestGenerator(state: 0xB0057E2)
        var rareOrMythicCount = 0
        var mythicCount = 0
        let sampleCount = 2_000
        for _ in 0..<sampleCount {
            let pack = BoosterPackCollator.makePlayBooster(from: candidates, using: &generator)
            XCTAssertEqual(pack.count, 14)
            rareOrMythicCount += pack.filter { $0.isRareOrMythic }.count
            mythicCount += pack.filter { $0.normalizedRarity == "mythic" }.count
        }

        let mythicShare = Double(mythicCount) / Double(rareOrMythicCount)
        let averageRareOrMythicPerPack = Double(rareOrMythicCount) / Double(sampleCount)
        XCTAssertTrue((0.11...0.17).contains(mythicShare))
        XCTAssertTrue((1.32...1.52).contains(averageRareOrMythicPerPack))
    }

    func testPlayBoosterCollatorRejectsIncompletePools() {
        let candidates = (1...10).map {
            BoosterPackCandidate(id: "PC\($0)", rarity: "common", typeLine: "Creature")
        }
        XCTAssertFalse(BoosterPackCollator.canMakePlayBooster(from: candidates))
        var generator = SystemRandomNumberGenerator()
        XCTAssertTrue(BoosterPackCollator.makePlayBooster(from: candidates, using: &generator).isEmpty)
    }

    func test2027BoosterPackCollatorProducesFourteenCardsWithFoilRareBranch() {
        var candidates: [BoosterPackCandidate] = []
        candidates += (1...12).map {
            BoosterPackCandidate(id: "27C\($0)", rarity: "common", typeLine: "Creature", setCode: "TST")
        }
        candidates += (1...8).map {
            BoosterPackCandidate(id: "27U\($0)", rarity: "uncommon", typeLine: "Instant", setCode: "TST")
        }
        candidates += (1...9).map {
            BoosterPackCandidate(id: "27R\($0)", rarity: "rare", typeLine: "Creature", setCode: "TST")
        }
        candidates += (1...3).map {
            BoosterPackCandidate(id: "27M\($0)", rarity: "mythic", typeLine: "Planeswalker", setCode: "TST")
        }
        candidates += (1...4).map {
            BoosterPackCandidate(id: "27L\($0)", rarity: "common", typeLine: "Basic Land — Island", setCode: "TST")
        }

        XCTAssertTrue(BoosterPackCollator.canMake2027BoosterPack(from: candidates, mainSetCode: "TST"))
        var generator = SystemRandomNumberGenerator()
        let pack = BoosterPackCollator.make2027BoosterPack(from: candidates, mainSetCode: "TST", using: &generator)

        XCTAssertEqual(pack.count, 14)
        XCTAssertEqual(Set(pack.map(\.id)).count, 14)
        XCTAssertTrue((7...8).contains(pack.filter { $0.normalizedRarity == "common" && !$0.isBasicLand }.count))
        XCTAssertTrue((3...4).contains(pack.filter { $0.normalizedRarity == "uncommon" }.count))
        XCTAssertEqual(pack.filter(\.isBasicLand).count, 1)
        XCTAssertLessThanOrEqual(pack.filter(\.isFoil).count, 1)
    }

    func testCollectorBoosterCollatorCreatesFifteenCardsAndTwelveOrThirteenFoils() {
        var candidates: [BoosterPackCandidate] = []
        candidates += (1...16).map {
            BoosterPackCandidate(id: "CB-C\($0)", rarity: "common", typeLine: "Creature")
        }
        candidates += (1...8).map {
            BoosterPackCandidate(id: "CB-U\($0)", rarity: "uncommon", typeLine: "Instant")
        }
        candidates += (1...10).map {
            BoosterPackCandidate(id: "CB-R\($0)", rarity: "rare", typeLine: "Creature")
        }
        candidates += (1...4).map {
            BoosterPackCandidate(id: "CB-M\($0)", rarity: "mythic", typeLine: "Planeswalker")
        }
        candidates += (1...3).map {
            BoosterPackCandidate(id: "CB-L\($0)", rarity: "common", typeLine: "Basic Land — Forest")
        }

        XCTAssertTrue(BoosterPackCollator.canMakeCollectorBooster(from: candidates))
        var generator = SystemRandomNumberGenerator()
        let pack = BoosterPackCollator.makeCollectorBooster(from: candidates, using: &generator)

        XCTAssertEqual(pack.count, 15)
        XCTAssertEqual(Set(pack.map(\.id)).count, 15)
        XCTAssertTrue((12...13).contains(pack.filter(\.isFoil).count))
        XCTAssertEqual(pack.filter(\.isBasicLand).count, 1)
        XCTAssertEqual(pack.filter { $0.isRareOrMythic }.count, 5)
        XCTAssertEqual(pack.filter { $0.normalizedRarity == "uncommon" }.count, 4)
        XCTAssertEqual(pack.filter { $0.normalizedRarity == "common" && !$0.isBasicLand }.count, 5)
    }

    func test2027CollectorBoosterRequiresPublishedRelatedSetPoolsAndBoosterFun() {
        var candidates: [BoosterPackCandidate] = []
        candidates += (1...4).map {
            BoosterPackCandidate(id: "N27C\($0)", rarity: "common", typeLine: "Creature", setCode: "NAU", availableFinishes: ["foil"])
        }
        candidates += (1...4).map {
            BoosterPackCandidate(id: "N27U\($0)", rarity: "uncommon", typeLine: "Instant", setCode: "NAU", availableFinishes: ["foil"])
        }
        candidates.append(
            BoosterPackCandidate(id: "N27L1", rarity: "common", typeLine: "Basic Land — Island", setCode: "NAU", availableFinishes: ["foil", "nonfoil"])
        )
        candidates.append(
            BoosterPackCandidate(id: "N27R1", rarity: "rare", typeLine: "Creature", setCode: "NAU", availableFinishes: ["foil"])
        )
        candidates.append(
            BoosterPackCandidate(id: "N27C1R", rarity: "rare", typeLine: "Creature", setCode: "NAC", availableFinishes: ["nonfoil"])
        )
        candidates += (1...3).map {
            BoosterPackCandidate(id: "N27SPG-N\($0)", rarity: "mythic", typeLine: "Creature", setCode: "SPG", availableFinishes: ["nonfoil"], isBoosterFun: true)
        }
        candidates += (1...2).map {
            BoosterPackCandidate(id: "N27SPG-F\($0)", rarity: "mythic", typeLine: "Creature", setCode: "SPG", availableFinishes: ["foil"], isBoosterFun: true)
        }

        XCTAssertTrue(BoosterPackCollator.canMakeCollectorBooster(from: candidates, is2027Product: true))
        var generator = SystemRandomNumberGenerator()
        let pack = BoosterPackCollator.makeCollectorBooster(from: candidates, is2027Product: true, using: &generator)

        XCTAssertEqual(pack.count, 12)
        XCTAssertEqual(pack.filter { $0.normalizedRarity == "common" && !$0.isBasicLand && $0.isFoil }.count, 3)
        XCTAssertEqual(pack.filter { $0.normalizedRarity == "uncommon" && $0.isFoil }.count, 3)
        XCTAssertEqual(pack.filter { $0.isRareOrMythic && $0.setCode == "NAC" && !$0.isFoil }.count, 1)
        XCTAssertEqual(pack.filter { $0.isRareOrMythic && $0.isBoosterFun && $0.isFoil }.count, 1)
        XCTAssertEqual(pack.filter { $0.isRareOrMythic && $0.isBoosterFun && !$0.isFoil }.count, 2)
    }

    func testMTGJSONBoosterCatalogDecodesWeightedProductRecipes() throws {
        let json = """
        {
          "data": {
            "code": "TST",
            "name": "Test Set",
            "cards": [],
            "booster": {
              "default": {
                "name": "Play Booster",
                "boostersTotalWeight": 4,
                "boosters": [
                  { "contents": { "common": 2, "foil": 1 }, "weight": 3 },
                  { "contents": { "collector": 3 }, "weight": 1 }
                ],
                "sheets": {
                  "common": {
                    "allowDuplicates": false,
                    "cards": { "TST-C1": 70, "TST-C2": 30 },
                    "foil": false,
                    "totalWeight": 100
                  },
                  "foil": {
                    "cards": { "TST-C3": 100 },
                    "foil": true,
                    "totalWeight": 100
                  },
                  "collector": {
                    "cards": { "TST-R1": 100 },
                    "foil": false,
                    "totalWeight": 100
                  }
                },
                "sourceSetCodes": ["TST"]
              },
              "collector": {
                "name": "Collector Booster",
                "boostersTotalWeight": 1,
                "boosters": [
                  { "contents": { "collector": 2 }, "weight": 1 }
                ],
                "sheets": {
                  "collector": {
                    "cards": { "TST-R1": 100 },
                    "foil": false,
                    "totalWeight": 100
                  }
                },
                "sourceSetCodes": ["TST"]
              }
            }
          }
        }
        """

        let data = try JSONDecoder().decode(MTGJSONSetFile.self, from: Data(json.utf8))
        let options = try XCTUnwrap(data.data.booster).productOptions(defaultProductName: "Draft Booster")

        XCTAssertEqual(Set(options.map(\.key)), ["default", "collector"])
        XCTAssertEqual(
            options.first(where: { $0.key == "default" })?.displayName,
            "Play Booster"
        )
        XCTAssertEqual(
            options.first(where: { $0.key == "collector" })?.displayName,
            "Collector Booster"
        )
        XCTAssertEqual(
            options.first(where: { $0.key == "default" })?.cardCountLabel,
            "3 cards"
        )
    }

    func testMTGJSONSetListIncludesHistoricalAndSupplementalSetFamilies() throws {
        let json = """
        {
          "data": [
            {
              "code": "MM3",
              "name": "Modern Masters 2017",
              "type": "masters",
              "releaseDate": "2017-03-17",
              "totalSetSize": 494
            },
            {
              "code": "KLD",
              "name": "Kaladesh",
              "type": "expansion",
              "releaseDate": "2016-09-30",
              "totalSetSize": 264
            },
            {
              "code": "MPS",
              "name": "Masterpiece Series",
              "type": "masterpiece",
              "releaseDate": "2016-09-30",
              "totalSetSize": 54
            }
          ]
        }
        """

        let file = try JSONDecoder().decode(MTGJSONSetListFile.self, from: Data(json.utf8))
        let setsByCode = Dictionary(uniqueKeysWithValues: file.data.map { ($0.code, $0) })

        XCTAssertEqual(file.data.count, 3)
        XCTAssertEqual(setsByCode["MM3"]?.name, "Modern Masters 2017")
        XCTAssertEqual(setsByCode["MM3"]?.releaseYear, 2017)
        XCTAssertEqual(setsByCode["MM3"]?.playProductName, "Draft Booster")
        XCTAssertEqual(setsByCode["KLD"]?.releaseYear, 2016)
        XCTAssertEqual(setsByCode["MPS"]?.setType, "masterpiece")
    }

    func testMTGJSONSetListDecodesEmbeddedProductsDecksAndGroupedContents() throws {
        let json = """
        {
          "data": [
            {
              "code": "AKH",
              "name": "Amonkhet",
              "type": "expansion",
              "releaseDate": "2017-04-28",
              "totalSetSize": 287,
              "decks": [
                {
                  "code": "akh",
                  "name": "Fixed Content",
                  "mainBoard": [{ "count": 2, "uuid": "AKH-CARD-1" }],
                  "sideBoard": [],
                  "sourceSetCodes": ["akh"]
                }
              ],
              "sealedProduct": [
                {
                  "uuid": "AKH-TOOLKIT",
                  "name": "Amonkhet Deck Builder's Toolkit",
                  "category": "KIT",
                  "subtype": "DECK_BUILDERS_TOOLKIT",
                  "cardCount": 100,
                  "contents": {
                    "deck": [{ "name": "Fixed Content", "set": "akh" }],
                    "sealed": [
                      { "count": 2, "name": "Amonkhet Booster Pack", "set": "akh", "uuid": "AKH-BOOSTER" },
                      { "count": 1, "name": "Kaladesh Booster Pack", "set": "kld" },
                      { "count": 1, "name": "Aether Revolt Booster Pack", "set": "aer" }
                    ],
                    "variable": [
                      {
                        "configs": [
                          {
                            "deck": [
                              { "name": "Blue and Black", "set": "akh" },
                              { "name": "Black and Green", "set": "akh" },
                              { "name": "Black and Red", "set": "akh" },
                              { "name": "Blue and Colorless", "set": "akh" }
                            ],
                            "variable_config": [{ "chance": 1, "weight": 330 }]
                          },
                          {
                            "deck": [
                              { "name": "Blue and Green", "set": "akh" },
                              { "name": "Blue and White", "set": "akh" },
                              { "name": "Green and White", "set": "akh" },
                              { "name": "Red and White", "set": "akh" }
                            ],
                            "variable_config": [{ "chance": 1, "weight": 330 }]
                          }
                        ]
                      }
                    ],
                    "other": [{ "name": "Deck Builder's Guide" }]
                  }
                }
              ]
            },
            {
              "code": "MM3",
              "name": "Modern Masters 2017",
              "type": "masters",
              "releaseDate": "2017-03-17",
              "totalSetSize": 494
            },
            {
              "code": "KLD",
              "name": "Kaladesh",
              "type": "expansion",
              "releaseDate": "2016-09-30",
              "totalSetSize": 264
            }
          ]
        }
        """
        let file = try JSONDecoder().decode(MTGJSONSetListFile.self, from: Data(json.utf8))
        let byCode = Dictionary(uniqueKeysWithValues: file.data.map { ($0.code, $0) })
        let amonkhet = try XCTUnwrap(byCode["AKH"])
        let toolkit = try XCTUnwrap(amonkhet.sealedProduct?.first)
        let group = try XCTUnwrap(toolkit.contents?.variable?.first)

        XCTAssertEqual(Set(file.data.map(\.code)), ["AKH", "MM3", "KLD"])
        XCTAssertEqual(byCode["MM3"]?.name, "Modern Masters 2017")
        XCTAssertEqual(byCode["KLD"]?.releaseYear, 2016)
        XCTAssertEqual(amonkhet.decks?.first?.allCards.first?.count, 2)
        XCTAssertEqual(toolkit.subtype, "DECK_BUILDERS_TOOLKIT")
        XCTAssertEqual(group.configs.count, 2)
        XCTAssertEqual(group.configs[0].deck?.count, 4)
        XCTAssertEqual(group.configs[1].deck?.count, 4)
        XCTAssertEqual(group.configs[0].variableSelectionWeight, 1.0 / 330.0, accuracy: 0.000001)
        XCTAssertEqual(toolkit.contents?.sealed?.count, 3)
        XCTAssertEqual(toolkit.contents?.sealed?.first?.uuid, "AKH-BOOSTER")
        XCTAssertEqual(toolkit.contents?.other?.first?.name, "Deck Builder's Guide")
        XCTAssertTrue(toolkit.contents?.hasOpenableEntries == true)
    }

    func testMTGJSONSealedProductDecodesDeckBuilderToolkitContentsAndRarities() throws {
        let json = """
        {
          "data": {
            "code": "TST",
            "name": "Test Set",
            "cards": [
              {
                "uuid": "TST-CARD-1",
                "name": "Rare Toolkit Card",
                "number": "1",
                "rarity": "rare",
                "setCode": "TST",
                "type": "Creature",
                "finishes": ["nonfoil"]
              },
              {
                "uuid": "TST-CARD-2",
                "name": "Foil Toolkit Card",
                "number": "2",
                "rarity": "uncommon",
                "setCode": "TST",
                "type": "Instant",
                "finishes": ["foil", "nonfoil"]
              }
            ],
            "tokens": [
              {
                "uuid": "TST-TOKEN-1",
                "name": "Zombie Token",
                "number": "T1",
                "setCode": "TST",
                "type": "Token Creature — Zombie",
                "types": ["Creature"],
                "colors": ["B"],
                "finishes": ["nonfoil"]
              }
            ],
            "decks": [
              {
                "code": "TST",
                "name": "Fixed Content",
                "mainBoard": [
                  { "count": 2, "uuid": "TST-CARD-1" }
                ],
                "sideBoard": [],
                "sourceSetCodes": ["TST"]
              },
              {
                "code": "TST",
                "name": "Variable Deck",
                "mainBoard": [
                  { "count": 1, "uuid": "TST-CARD-2", "isFoil": true }
                ],
                "sideBoard": [],
                "sourceSetCodes": ["TST"]
              },
              {
                "code": "TST",
                "name": "Second Variable Deck",
                "mainBoard": [
                  { "count": 1, "uuid": "TST-CARD-1" }
                ],
                "sideBoard": [],
                "sourceSetCodes": ["TST"]
              }
            ],
            "sealedProduct": [
              {
                "uuid": "TST-TOOLKIT",
                "name": "Test Set Deck Builder's Toolkit",
                "category": "KIT",
                "subtype": "DECK_BUILDERS_TOOLKIT",
                "cardCount": 3,
                "contents": {
                  "deck": [
                    { "name": "Fixed Content", "set": "tst" }
                  ],
                  "sealed": [
                    {
                      "count": 2,
                      "name": "Test Booster Pack",
                      "set": "tst",
                      "uuid": "TST-BOOSTER"
                    }
                  ],
                  "variable": [
                    {
                      "configs": [
                        {
                          "deck": [
                            { "name": "Variable Deck", "set": "tst" },
                            { "name": "Second Variable Deck", "set": "tst" }
                          ],
                          "variable_config": [
                            { "chance": 3, "weight": 4 }
                          ]
                        },
                        {
                          "card": [
                            {
                              "uuid": "TST-CARD-2",
                              "name": "Foil Toolkit Card",
                              "number": "2",
                              "set": "tst",
                              "foil": true
                            }
                          ],
                          "variable_config": [
                            { "chance": 1, "weight": 4 }
                          ]
                        }
                      ]
                    }
                  ]
                }
              },
              {
                "uuid": "TST-BOOSTER",
                "name": "Test Booster Pack",
                "category": "BOOSTER_PACK",
                "subtype": "DRAFT",
                "contents": {
                  "pack": [
                    { "code": "draft", "set": "tst" }
                  ]
                }
              }
            ]
          }
        }
        """

        let file = try JSONDecoder().decode(MTGJSONSetFile.self, from: Data(json.utf8))
        let product = try XCTUnwrap(file.data.sealedProduct?.first)
        let fixedDeck = try XCTUnwrap(file.data.decks?.first)
        let variableGroup = try XCTUnwrap(product.contents?.variable?.first)
        let nestedBooster = try XCTUnwrap(file.data.sealedProduct?.first(where: { $0.uuid == "TST-BOOSTER" }))
        let token = try XCTUnwrap(file.data.tokens?.first)

        XCTAssertEqual(product.name, "Test Set Deck Builder's Toolkit")
        XCTAssertEqual(product.category, "KIT")
        XCTAssertEqual(product.subtype, "DECK_BUILDERS_TOOLKIT")
        XCTAssertEqual(product.cardCount, 3)
        XCTAssertEqual(fixedDeck.allCards.first?.count, 2)
        XCTAssertEqual(file.data.cards.first(where: { $0.uuid == "TST-CARD-1" })?.rarity, "rare")
        XCTAssertEqual(token.uuid, "TST-TOKEN-1")
        XCTAssertEqual(token.rarity, "token")
        XCTAssertEqual(variableGroup.configs.count, 2)
        XCTAssertEqual(variableGroup.configs[0].deck?.count, 2)
        XCTAssertEqual(variableGroup.configs[0].variableSelectionWeight, 0.75, accuracy: 0.0001)
        XCTAssertEqual(variableGroup.configs[1].variableSelectionWeight, 0.25, accuracy: 0.0001)
        XCTAssertEqual(product.contents?.sealed?.first?.uuid, nestedBooster.uuid)
        XCTAssertEqual(nestedBooster.contents?.pack?.first?.code, "draft")
        XCTAssertTrue(file.data.referencedSetCodes.contains("TST"))
    }

    func testMTGJSONBoosterValidationRejectsMissingCardOrWrongFinish() {
        let sheet = MTGJSONBoosterSheet(
            allowDuplicates: false,
            balanceColors: false,
            cards: ["A": 1, "B": 1],
            fixed: false,
            foil: true,
            totalWeight: 2
        )
        let configuration = MTGJSONBoosterConfiguration(
            boosters: [
                MTGJSONBoosterPackConfiguration(
                    contents: ["foil-slot": 1],
                    weight: 1
                )
            ],
            boostersTotalWeight: 1,
            name: "Test Booster",
            sheets: ["foil-slot": sheet],
            sourceSetCodes: ["TST"]
        )
        let cardA = MTGJSONBoosterCard(
            uuid: "A",
            name: "Card A",
            candidate: BoosterPackCandidate(
                id: "A",
                rarity: "rare",
                typeLine: "Creature",
                setCode: "TST",
                availableFinishes: ["nonfoil"]
            )
        )
        let cardB = MTGJSONBoosterCard(
            uuid: "B",
            name: "Card B",
            candidate: BoosterPackCandidate(
                id: "B",
                rarity: "rare",
                typeLine: "Creature",
                setCode: "TST",
                availableFinishes: ["foil"]
            )
        )

        XCTAssertFalse(configuration.isStructurallyOpenable(cardsByUUID: ["A": cardA]))
        XCTAssertFalse(configuration.isStructurallyOpenable(cardsByUUID: ["A": cardA, "B": cardB]))
    }

    func testMTGJSONFixedSheetPreservesExactFoilCopies() throws {
        let configuration = MTGJSONBoosterConfiguration(
            boosters: [
                MTGJSONBoosterPackConfiguration(
                    contents: ["theme": 5],
                    weight: 1
                )
            ],
            boostersTotalWeight: 1,
            name: "Fixed Theme Booster",
            sheets: [
                "theme": MTGJSONBoosterSheet(
                    allowDuplicates: false,
                    balanceColors: false,
                    cards: ["A": 2, "B": 3],
                    fixed: true,
                    foil: true,
                    totalWeight: 5
                )
            ],
            sourceSetCodes: ["TST"]
        )
        let cardA = MTGJSONBoosterCard(
            uuid: "A",
            name: "Card A",
            candidate: BoosterPackCandidate(
                id: "A",
                rarity: "rare",
                typeLine: "Creature",
                setCode: "TST",
                availableFinishes: ["foil"]
            )
        )
        let cardB = MTGJSONBoosterCard(
            uuid: "B",
            name: "Card B",
            candidate: BoosterPackCandidate(
                id: "B",
                rarity: "common",
                typeLine: "Creature",
                setCode: "TST",
                availableFinishes: ["foil"]
            )
        )
        let cards = ["A": cardA, "B": cardB]

        XCTAssertTrue(configuration.isStructurallyOpenable(cardsByUUID: cards))

        var generator = SeededBoosterTestGenerator(state: 0xF1CED)
        let pack = MTGJSONBoosterCollator.makePack(
            from: configuration,
            cardsByUUID: cards,
            using: &generator
        )

        XCTAssertEqual(pack.count, 5)
        XCTAssertEqual(pack.filter { $0.id == "A" }.count, 2)
        XCTAssertEqual(pack.filter { $0.id == "B" }.count, 3)
        XCTAssertTrue(pack.allSatisfy(\.isFoil))
        XCTAssertTrue(pack.allSatisfy { $0.pullProbability == 1 })
    }

    func testMTGJSONFixedSheetRejectsLayoutCountMismatch() {
        let sheet = MTGJSONBoosterSheet(
            allowDuplicates: false,
            balanceColors: false,
            cards: ["A": 2, "B": 3],
            fixed: true,
            foil: false,
            totalWeight: 5
        )
        let configuration = MTGJSONBoosterConfiguration(
            boosters: [MTGJSONBoosterPackConfiguration(contents: ["fixed": 4], weight: 1)],
            boostersTotalWeight: 1,
            name: "Invalid Fixed Booster",
            sheets: ["fixed": sheet],
            sourceSetCodes: ["TST"]
        )
        let cards = [
            "A": MTGJSONBoosterCard(uuid: "A", name: "Card A", candidate: BoosterPackCandidate(id: "A", rarity: "common", typeLine: "Creature", setCode: "TST", availableFinishes: ["nonfoil"])),
            "B": MTGJSONBoosterCard(uuid: "B", name: "Card B", candidate: BoosterPackCandidate(id: "B", rarity: "common", typeLine: "Creature", setCode: "TST", availableFinishes: ["nonfoil"]))
        ]

        XCTAssertFalse(configuration.isStructurallyOpenable(cardsByUUID: cards))
    }

    func testMTGJSONLayoutMixesFixedAndRandomSheets() throws {
        let configuration = MTGJSONBoosterConfiguration(
            boosters: [MTGJSONBoosterPackConfiguration(contents: ["fixed": 2, "random": 2], weight: 1)],
            boostersTotalWeight: 1,
            name: "Mixed Booster",
            sheets: [
                "fixed": MTGJSONBoosterSheet(allowDuplicates: false, balanceColors: false, cards: ["A": 2], fixed: true, foil: true, totalWeight: 2),
                "random": MTGJSONBoosterSheet(allowDuplicates: true, balanceColors: false, cards: ["B": 1, "C": 1], fixed: false, foil: false, totalWeight: 2)
            ],
            sourceSetCodes: ["TST"]
        )
        let cards = [
            "A": MTGJSONBoosterCard(uuid: "A", name: "Fixed Card", candidate: BoosterPackCandidate(id: "A", rarity: "rare", typeLine: "Creature", setCode: "TST", availableFinishes: ["foil"])),
            "B": MTGJSONBoosterCard(uuid: "B", name: "Random B", candidate: BoosterPackCandidate(id: "B", rarity: "common", typeLine: "Creature", setCode: "TST", availableFinishes: ["nonfoil"])),
            "C": MTGJSONBoosterCard(uuid: "C", name: "Random C", candidate: BoosterPackCandidate(id: "C", rarity: "common", typeLine: "Creature", setCode: "TST", availableFinishes: ["nonfoil"]))
        ]

        XCTAssertTrue(configuration.isStructurallyOpenable(cardsByUUID: cards))
        var generator = SeededBoosterTestGenerator(state: 0xA11CE)
        let pack = MTGJSONBoosterCollator.makePack(from: configuration, cardsByUUID: cards, using: &generator)

        XCTAssertEqual(pack.count, 4)
        XCTAssertEqual(pack.filter { $0.id == "A" }.count, 2)
        XCTAssertTrue(pack.filter { $0.id == "A" }.allSatisfy(\.isFoil))
        XCTAssertTrue(pack.filter { $0.id != "A" }.allSatisfy { !$0.isFoil })
        let fixedProbability = try XCTUnwrap(MTGJSONBoosterCollator.pullProbability(
            for: "A", finish: "foil", in: configuration, cardsByUUID: cards
        ))
        XCTAssertEqual(fixedProbability.value, 1, accuracy: 0.000001)
    }

    func testMTGJSONBalancedSheetsContainAllFiveMonoColorsAcrossSeeds() {
        let colors = ["W", "U", "B", "R", "G"]
        let cards = Dictionary(uniqueKeysWithValues: colors.enumerated().map { index, color in
            let uuid = "COLOR-\(color)"
            return (uuid, MTGJSONBoosterCard(
                uuid: uuid,
                name: "Color \(color)",
                candidate: BoosterPackCandidate(id: uuid, rarity: "common", typeLine: "Creature", setCode: "TST", availableFinishes: ["nonfoil"]),
                colors: [color]
            ))
        })
        let configuration = MTGJSONBoosterConfiguration(
            boosters: [MTGJSONBoosterPackConfiguration(contents: ["balanced": 10], weight: 1)],
            boostersTotalWeight: 1,
            name: "Balanced Color Booster",
            sheets: ["balanced": MTGJSONBoosterSheet(
                allowDuplicates: true,
                balanceColors: true,
                cards: Dictionary(uniqueKeysWithValues: colors.map { ("COLOR-\($0)", 1) }),
                fixed: false,
                foil: false,
                totalWeight: 5
            )],
            sourceSetCodes: ["TST"]
        )

        for seed in 0..<64 {
            var generator = SeededBoosterTestGenerator(state: UInt64(seed) &+ 0xBADA55)
            let pack = MTGJSONBoosterCollator.makePack(from: configuration, cardsByUUID: cards, using: &generator)
            XCTAssertEqual(pack.count, 10, "Seed \(seed) should produce a full sheet")
            let pulledColors = Set(pack.compactMap { cards[$0.id]?.colors.first })
            XCTAssertEqual(pulledColors, Set(colors), "Seed \(seed) should include WUBRG")
            XCTAssertTrue(pack.allSatisfy(\.probabilityIsApproximate))
        }
    }

    func testMTGJSONImpossibleBalancedSheetFallsBackToFullUnbalancedPack() {
        let colors = ["W", "U", "B", "R"]
        let cards = Dictionary(uniqueKeysWithValues: colors.map { color in
            let uuid = "COLOR-\(color)"
            return (uuid, MTGJSONBoosterCard(
                uuid: uuid,
                name: "Color \(color)",
                candidate: BoosterPackCandidate(id: uuid, rarity: "common", typeLine: "Creature", setCode: "TST", availableFinishes: ["nonfoil"]),
                colors: [color]
            ))
        })
        let configuration = MTGJSONBoosterConfiguration(
            boosters: [MTGJSONBoosterPackConfiguration(contents: ["balanced": 5], weight: 1)],
            boostersTotalWeight: 1,
            name: "Impossible Balanced Booster",
            sheets: ["balanced": MTGJSONBoosterSheet(
                allowDuplicates: true,
                balanceColors: true,
                cards: Dictionary(uniqueKeysWithValues: colors.map { ("COLOR-\($0)", 1) }),
                fixed: false,
                foil: false,
                totalWeight: 4
            )],
            sourceSetCodes: ["TST"]
        )
        var generator = SeededBoosterTestGenerator(state: 0xBAD)
        let pack = MTGJSONBoosterCollator.makePack(from: configuration, cardsByUUID: cards, using: &generator)

        XCTAssertEqual(pack.count, 5)
        XCTAssertTrue(pack.allSatisfy(\.probabilityIsApproximate))
    }

    func testMTGJSONCollatorUsesWeightedVariantsAndReportsCardPullProbability() throws {
        let configuration = MTGJSONBoosterConfiguration(
            boosters: [
                MTGJSONBoosterPackConfiguration(
                    contents: ["regular": 1],
                    weight: 3
                ),
                MTGJSONBoosterPackConfiguration(
                    contents: ["foil": 1],
                    weight: 1
                )
            ],
            boostersTotalWeight: 4,
            name: "Weighted Test Booster",
            sheets: [
                "regular": MTGJSONBoosterSheet(
                    allowDuplicates: false,
                    balanceColors: false,
                    cards: ["A": 1, "B": 3],
                    fixed: false,
                    foil: false,
                    totalWeight: 4
                ),
                "foil": MTGJSONBoosterSheet(
                    allowDuplicates: false,
                    balanceColors: false,
                    cards: ["B": 1],
                    fixed: false,
                    foil: true,
                    totalWeight: 1
                )
            ],
            sourceSetCodes: ["TST"]
        )
        let cardA = MTGJSONBoosterCard(
            uuid: "A",
            name: "Card A",
            candidate: BoosterPackCandidate(
                id: "A",
                rarity: "common",
                typeLine: "Creature",
                setCode: "TST",
                availableFinishes: ["nonfoil"]
            )
        )
        let cardB = MTGJSONBoosterCard(
            uuid: "B",
            name: "Card B",
            candidate: BoosterPackCandidate(
                id: "B",
                rarity: "rare",
                typeLine: "Creature",
                setCode: "TST",
                availableFinishes: ["nonfoil", "foil"]
            )
        )
        let cards = ["A": cardA, "B": cardB]

        XCTAssertTrue(configuration.isStructurallyOpenable(cardsByUUID: cards))
        let probabilityA = try XCTUnwrap(
            MTGJSONBoosterCollator.pullProbability(
                for: "A", finish: "nonfoil", in: configuration, cardsByUUID: cards
            )
        )
        let probabilityBNonfoil = try XCTUnwrap(
            MTGJSONBoosterCollator.pullProbability(
                for: "B", finish: "nonfoil", in: configuration, cardsByUUID: cards
            )
        )
        let probabilityBFoil = try XCTUnwrap(
            MTGJSONBoosterCollator.pullProbability(
                for: "B", finish: "foil", in: configuration, cardsByUUID: cards
            )
        )
        XCTAssertEqual(probabilityA.value, 0.1875, accuracy: 0.000001)
        XCTAssertEqual(probabilityBNonfoil.value, 0.5625, accuracy: 0.000001)
        XCTAssertEqual(probabilityBFoil.value, 0.25, accuracy: 0.000001)
        XCTAssertFalse(probabilityA.isApproximate)
        XCTAssertFalse(probabilityBNonfoil.isApproximate)
        XCTAssertFalse(probabilityBFoil.isApproximate)

        var generator = SeededBoosterTestGenerator(state: 0xB0057E2)
        let pack = MTGJSONBoosterCollator.makePack(
            from: configuration,
            cardsByUUID: cards,
            using: &generator
        )
        XCTAssertEqual(pack.count, 1)
        let pull = try XCTUnwrap(pack.first)
        XCTAssertEqual(
            try XCTUnwrap(pull.pullProbability),
            pull.id == "A" ? 0.1875 : (pull.isFoil ? 0.25 : 0.5625),
            accuracy: 0.000001
        )
        XCTAssertFalse(pull.probabilityIsApproximate)
        if pull.isFoil {
            XCTAssertEqual(pull.id, "B")
        }
    }

    func testMTGJSONBalancedColorSheetsMarkProbabilityAsApproximate() throws {
        let configuration = MTGJSONBoosterConfiguration(
            boosters: [
                MTGJSONBoosterPackConfiguration(
                    contents: ["balanced": 1],
                    weight: 1
                )
            ],
            boostersTotalWeight: 1,
            name: "Color Balanced Booster",
            sheets: [
                "balanced": MTGJSONBoosterSheet(
                    allowDuplicates: false,
                    balanceColors: true,
                    cards: ["A": 1],
                    fixed: false,
                    foil: false,
                    totalWeight: 1
                )
            ],
            sourceSetCodes: ["TST"]
        )
        let card = MTGJSONBoosterCard(
            uuid: "A",
            name: "Card A",
            candidate: BoosterPackCandidate(
                id: "A",
                rarity: "common",
                typeLine: "Creature",
                setCode: "TST",
                availableFinishes: ["nonfoil"]
            )
        )

        let probability = try XCTUnwrap(
            MTGJSONBoosterCollator.pullProbability(
                for: "A",
                finish: "nonfoil",
                in: configuration,
                cardsByUUID: ["A": card]
            )
        )
        XCTAssertEqual(probability.value, 1, accuracy: 0.000001)
        XCTAssertTrue(probability.isApproximate)
    }

    private func makeDeck() -> [TinyLeadersDeckCard] {
        var deck = [
            TinyLeadersDeckCard(
                name: "Tiny Leader",
                quantity: 1,
                typeLine: "Legendary Creature — Wizard",
                rulesText: "",
                manaValue: 2,
                colorIdentity: ["U"],
                isLeader: true,
                isSideboard: false
            )
        ]
        deck.append(contentsOf: (1...49).map { index in
            TinyLeadersDeckCard(
                name: "Tiny Leader Card \(index)",
                quantity: 1,
                typeLine: "Sorcery",
                rulesText: "",
                manaValue: 1,
                colorIdentity: ["U"],
                isLeader: false,
                isSideboard: false
            )
        })
        return deck
    }
}

