import Foundation
import Testing
@testable import ShiftLedger

struct OverviewExactCurrencyTests {
    @Test(arguments: [
        ("EUR", "0", "0"), ("EUR", "10", "10"), ("EUR", "1.2", "1.20"), ("EUR", "1.23", "1.23"),
        ("EUR", "1.005", "≈1"), ("EUR", "1.015", "≈1.02"), ("EUR", "-1.015", "≈-1.02"),
        ("EUR", "9.995", "≈10"), ("EUR", "0.004", "< 0.01"), ("EUR", "-0.004", "-< 0.01"),
        ("JPY", "0.4", "< 1"), ("JPY", "2.5", "≈2"), ("JPY", "3.5", "≈4"),
        ("KWD", "1.005", "≈1"), ("KWD", "1.015", "≈1.02"),
        ("EUR", "123456789012345678901234.565", "≈123,456,789,012,345,678,901,234.56"),
        ("EUR", "12345678901234567890123456789012345678", "12,345,678,901,234,567,890,123,456,789,012,345,678")
    ])
    func displayUsesDecimalAndCurrencyPrecision(_ sample: (String, String, String)) throws {
        let locale = Locale(identifier: "en_US")
        let amount = try #require(Decimal(string: sample.1, locale: locale))
        let money = MonetaryPresentation(currencyCode: sample.0, locale: locale)
        #expect(money.amount(amount, includesCurrency: false).text == sample.2)
    }

    @Test func localizedCurrencyAndBound() throws {
        let locale = Locale(identifier: "ru_RU")
        let money = MonetaryPresentation(currencyCode: "EUR", locale: locale)
        let fractional = try #require(Decimal(string: "1234.5", locale: Locale(identifier: "en_US")))
        let amount = money.amount(fractional)
        #expect(amount.text.filter { !$0.isWhitespace } == "1234,50€")
        let hasSpacing = amount.text.contains(where: \.isWhitespace)
        #expect(hasSpacing)
        let bound = money.amount(-0.004, signed: true)
        #expect(bound.text.filter { !$0.isWhitespace } == "-<0,01€")
        #expect(bound.accessibilityText.hasPrefix("Отрицательная"))
    }
}
