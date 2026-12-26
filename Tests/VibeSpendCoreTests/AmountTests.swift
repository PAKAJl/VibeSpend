import Testing
@testable import VibeSpendCore

@Suite("Amounts")
struct AmountTests {
    @Test("Parses valid amounts into minor units", arguments: [
        ("1234", 123_400),
        ("1 234,50", 123_450),
        ("1\u{00A0}234,5", 123_450),
        ("99.9", 9_990),
        ("0,01", 1),
        ("  500 ", 50_000),
        (",50", 50),
    ])
    func parsesValid(input: String, expected: Int) {
        #expect(AmountParser.parseMinor(input) == expected)
    }

    @Test("Rejects invalid amounts", arguments: [
        "", "   ", "0", "0,00", "-5", "abc", "1,234", "1.2.3", "12,345", "1e3", "12abc", "1234567890",
    ])
    func rejectsInvalid(input: String) {
        #expect(AmountParser.parseMinor(input) == nil)
    }

    @Test("Formats amounts with grouping and symbol")
    func formats() {
        #expect(AmountFormatter.string(minor: 124_000, symbol: "₽") == "1 240 ₽")
        #expect(AmountFormatter.string(minor: 124_000, symbol: "₽", showMinus: true) == "−1 240 ₽")
        #expect(AmountFormatter.string(minor: 0, symbol: "₽", showMinus: true) == "0 ₽")
        #expect(AmountFormatter.string(minor: 123_456, symbol: "₽") == "1 234,56 ₽")
        #expect(AmountFormatter.string(minor: 999_00, symbol: "$") == "999 $")
        #expect(AmountFormatter.string(minor: 100_00, symbol: "€") == "100 €")
        #expect(AmountFormatter.string(minor: 100_000_000, symbol: "₽") == "1 000 000 ₽")
        #expect(AmountFormatter.string(minor: 5, symbol: "₽") == "0,05 ₽")
    }

    @Test("Formats signed balances with plus, minus or nothing")
    func formatsSigned() {
        #expect(AmountFormatter.string(minor: 50_000, symbol: "₽", showPlus: true) == "+500 ₽")
        #expect(AmountFormatter.string(minor: 137_655, symbol: "$", showPlus: true) == "+1 376,55 $")
        #expect(AmountFormatter.string(minor: -50_000, symbol: "₽", showPlus: true) == "−500 ₽")
        #expect(AmountFormatter.string(minor: 0, symbol: "₽", showPlus: true) == "0 ₽")
        // showPlus wins over showMinus for positive values.
        #expect(AmountFormatter.string(minor: 50_000, symbol: "₽", showMinus: true, showPlus: true) == "+500 ₽")
    }
}
