import Foundation

enum PaycheckResultFormatting {
    static func currency(
        _ amount: Decimal,
        currencyCode: String,
        locale: Locale
    ) -> String {
        MonetaryPresentation(currencyCode: currencyCode, locale: locale).amount(amount).text
    }

    static func difference(_ amount: Decimal, currencyCode: String, locale: Locale) -> String {
        MonetaryPresentation(currencyCode: currencyCode, locale: locale).amount(amount, signed: true).text
    }

    static func explanation(for difference: Decimal) -> String {
        if difference < .zero {
            return PaycheckResultStrings.lower
        }
        if difference > .zero {
            return PaycheckResultStrings.higher
        }
        return PaycheckResultStrings.equal
    }

    static func shiftDateTime(
        _ shift: Shift,
        timeZoneIdentifier: String,
        locale: Locale
    ) -> String {
        guard let timeZone = TimeZone(identifier: timeZoneIdentifier) else {
            let formatter = ISO8601DateFormatter()
            formatter.timeZone = .gmt
            return "\(formatter.string(from: shift.start)) – \(formatter.string(from: shift.end))"
        }

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone

        let dateFormatter = DateFormatter()
        dateFormatter.calendar = calendar
        dateFormatter.locale = locale
        dateFormatter.timeZone = timeZone
        dateFormatter.dateStyle = .long
        dateFormatter.timeStyle = .none

        let timeFormatter = DateFormatter()
        timeFormatter.calendar = calendar
        timeFormatter.locale = locale
        timeFormatter.timeZone = timeZone
        timeFormatter.dateStyle = .none
        timeFormatter.timeStyle = .short

        if calendar.isDate(shift.start, inSameDayAs: shift.end) {
            return "\(dateFormatter.string(from: shift.start)) · "
                + "\(timeFormatter.string(from: shift.start))–\(timeFormatter.string(from: shift.end))"
        }

        return "\(dateFormatter.string(from: shift.start)), \(timeFormatter.string(from: shift.start)) "
            + "– \(dateFormatter.string(from: shift.end)), \(timeFormatter.string(from: shift.end))"
    }

    static func paidDuration(_ paidDuration: TimeInterval) -> String {
        if paidDuration > 0, paidDuration < 0.5 {
            return PaycheckResultStrings.durationLessThanSecond
        }

        let wholeSeconds = max(0, Int(paidDuration.rounded()))
        let hours = wholeSeconds / 3_600
        let minutes = wholeSeconds % 3_600 / 60
        let seconds = wholeSeconds % 60
        var components: [String] = []

        if hours > 0 {
            components.append("\(hours) \(PaycheckResultStrings.durationHour)")
        }
        if minutes > 0 {
            components.append("\(minutes) \(PaycheckResultStrings.durationMinute)")
        }
        if seconds > 0 || components.isEmpty {
            components.append("\(seconds) \(PaycheckResultStrings.durationSecond)")
        }

        return components.joined(separator: " ")
    }

    static func rate(
        amount: Decimal,
        basis: BasePayBasis,
        currencyCode: String,
        locale: Locale
    ) -> String {
        MonetaryPresentation(currencyCode: currencyCode, locale: locale).amount(amount).per(basis).text
    }

    static func renderModel(
        comparison: PaycheckComparison,
        currencyCode: String,
        timeZoneIdentifier: String,
        workTypes: [WorkType],
        locale: Locale
    ) -> PaycheckResultView.RenderModel {
        let context = MonetaryPresentation(currencyCode: currencyCode, locale: locale)
        let expected = context.amount(comparison.expected.expectedGross)
        let actual = context.amount(comparison.actualGross.amount)
        let difference = context.amount(comparison.difference, signed: true)
        let rows = comparison.expected.shiftBreakdowns.map { breakdown in
            PaycheckResultView.BreakdownRow(
                workTypeName: workTypes.first(where: { $0.id == breakdown.shift.workTypeID })?.name
                    ?? PaycheckResultStrings.unnamedWorkType,
                date: shiftDateTime(
                    breakdown.shift,
                    timeZoneIdentifier: timeZoneIdentifier,
                    locale: locale
                ),
                duration: paidDuration(breakdown.paidDuration),
                rate: context.amount(breakdown.appliedPayRate.amount).per(breakdown.basePayBasis),
                amount: context.amount(breakdown.basePay)
            )
        }
        let hasApproximation = [expected, actual, difference].contains(where: \.isAdjusted)
            || rows.contains { $0.rate.isAdjusted || $0.amount.isAdjusted }

        return PaycheckResultView.RenderModel(
            expectedAmount: expected,
            actualAmount: actual,
            differenceAmount: difference,
            explanation: explanation(for: comparison.difference),
            approximationNote: hasApproximation ? PaycheckResultStrings.approximationNote : nil,
            breakdownRows: rows,
            emptyBreakdownMessage: rows.isEmpty ? PaycheckResultStrings.breakdownEmpty : nil
        )
    }
}
