import XCTest
@testable import CardSearchCore

final class XMageDeckListPayloadTests: XCTestCase {
    func testEncodesExactPrintingIdentityAndSeparateSideboard() throws {
        let payload = try XMageDeckListsPayload(
            cards: [
                XMageDeckCardEntry(
                    amount: 2,
                    cardName: "Sol Ring",
                    setCode: "CMM",
                    cardNumber: "392"
                ),
                XMageDeckCardEntry(
                    amount: 1,
                    cardName: "Hulking Raptor",
                    setCode: "PMEI",
                    cardNumber: "2026-7"
                ),
                XMageDeckCardEntry(
                    amount: 1,
                    cardName: "Hulking Raptor",
                    setCode: "MOM",
                    cardNumber: "191"
                )
            ],
            sideboard: [
                XMageDeckCardEntry(
                    amount: 3,
                    cardName: "Swords to Plowshares",
                    setCode: "CMM",
                    cardNumber: "62"
                )
            ]
        )

        let json = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(payload.encodedJSON().utf8)) as? [String: Any]
        )
        let cards = try XCTUnwrap(json["cards"] as? [[String: Any]])
        let sideboard = try XCTUnwrap(json["sideboard"] as? [[String: Any]])

        XCTAssertEqual(cards.count, 3)
        XCTAssertEqual(cards[1]["card_name"] as? String, "Hulking Raptor")
        XCTAssertEqual(cards[1]["set_code"] as? String, "PMEI")
        XCTAssertEqual(cards[1]["card_number"] as? String, "2026-7")
        XCTAssertEqual(cards[2]["set_code"] as? String, "MOM")
        XCTAssertEqual(sideboard.count, 1)
        XCTAssertEqual(sideboard[0]["amount"] as? Int, 3)
    }

    func testRejectsEmptyMainDeck() {
        XCTAssertThrowsError(try XMageDeckListsPayload(cards: [], sideboard: [])) { error in
            XCTAssertEqual(error as? XMageDeckListsValidationError, .emptyMainDeck)
        }
    }

    func testRejectsInvalidQuantitiesAndMissingPrintingIdentity() {
        let invalidAmount = XMageDeckCardEntry(
            amount: 0,
            cardName: "Sol Ring",
            setCode: "CMM",
            cardNumber: "392"
        )
        XCTAssertThrowsError(
            try XMageDeckListsPayload(cards: [invalidAmount], sideboard: [])
        ) { error in
            XCTAssertEqual(error as? XMageDeckListsValidationError, .invalidAmount)
        }

        let missingPrinting = XMageDeckCardEntry(
            amount: 1,
            cardName: "Sol Ring",
            setCode: " ",
            cardNumber: "392"
        )
        XCTAssertThrowsError(
            try XMageDeckListsPayload(cards: [missingPrinting], sideboard: [])
        ) { error in
            XCTAssertEqual(error as? XMageDeckListsValidationError, .emptyCardIdentity)
        }
    }

    func testRejectsMoreThanTwoThousandTotalCards() {
        let entry = XMageDeckCardEntry(
            amount: 2_000,
            cardName: "Sol Ring",
            setCode: "CMM",
            cardNumber: "392"
        )
        let sideboardEntry = XMageDeckCardEntry(
            amount: 1,
            cardName: "Swords to Plowshares",
            setCode: "CMM",
            cardNumber: "62"
        )
        XCTAssertThrowsError(
            try XMageDeckListsPayload(cards: [entry], sideboard: [sideboardEntry])
        ) { error in
            XCTAssertEqual(error as? XMageDeckListsValidationError, .tooManyCards)
        }
    }

    func testRejectsMoreThanOneThousandDistinctEntries() {
        let entry = XMageDeckCardEntry(
            amount: 1,
            cardName: "Sol Ring",
            setCode: "CMM",
            cardNumber: "392"
        )
        XCTAssertThrowsError(
            try XMageDeckListsPayload(
                cards: Array(repeating: entry, count: 1_000),
                sideboard: [entry]
            )
        ) { error in
            XCTAssertEqual(error as? XMageDeckListsValidationError, .tooManyEntries)
        }
    }
}
