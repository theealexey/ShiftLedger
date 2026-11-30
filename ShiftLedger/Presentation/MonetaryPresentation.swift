import Foundation

struct MonetaryPresentation {
    struct Amount {
        let text: String
        let accessibilityText: String
        let isApproximate: Bool
        let isBound: Bool

        var isAdjusted: Bool { isApproximate || isBound }

        func per(_ basis: BasePayBasis) -> Self {
            let unit = basis == .hourly ? PaycheckResultStrings.rateHour : PaycheckResultStrings.rateShift
            return Self(text: "\(text) / \(unit)", accessibilityText: "\(accessibilityText) / \(unit)",
                        isApproximate: isApproximate, isBound: isBound)
        }
    }

    private let currencyCode: String
    private let locale: Locale
    private let fractionDigits: Int
    private let minorUnit: Decimal

    init(currencyCode: String, locale: Locale) {
        self.currencyCode = currencyCode
        self.locale = locale
        let metadata = NumberFormatter()
        metadata.locale = locale
        metadata.numberStyle = .currency
        metadata.currencyCode = currencyCode
        fractionDigits = min(2, max(0, metadata.maximumFractionDigits))
        minorUnit = Decimal(sign: .plus, exponent: -fractionDigits, significand: 1)
    }

    func amount(_ source: Decimal, signed: Bool = false, includesCurrency: Bool = true) -> Amount {
        let negative = source < .zero
        let magnitude = abs(source)
        let sign = negative ? "-" : signed && source > .zero ? "+" : ""
        if magnitude != .zero, magnitude < minorUnit {
            let bound = format(minorUnit, includesCurrency: includesCurrency)
            return Amount(
                text: "\(sign)< \(bound)",
                accessibilityText: PaycheckResultStrings.belowMinorUnit(
                    bound, negative: negative, isDifference: signed, locale: locale
                ),
                isApproximate: false, isBound: true
            )
        }

        let rounded = round(source, scale: fractionDigits)
        let display = (signed && source > .zero ? "+" : "") + format(rounded, includesCurrency: includesCurrency)
        let isApproximate = !source.isNaN && rounded != source
        return Amount(
            text: isApproximate ? "≈\(display)" : display,
            accessibilityText: isApproximate ? PaycheckResultStrings.approximate(display, locale: locale) : display,
            isApproximate: isApproximate, isBound: false
        )
    }

    private func format(_ value: Decimal, includesCurrency: Bool) -> String {
        let digits = value == round(value, scale: 0) ? 0 : fractionDigits
        if includesCurrency {
            return value.formatted(.currency(code: currencyCode).locale(locale).precision(.fractionLength(digits)))
        }
        return value.formatted(.number.locale(locale).precision(.fractionLength(digits)))
    }

    private func round(_ value: Decimal, scale: Int) -> Decimal {
        guard !value.isNaN else { return value }
        var source = value
        var result = Decimal.zero
        NSDecimalRound(&result, &source, scale, .bankers)
        return result
    }
}
