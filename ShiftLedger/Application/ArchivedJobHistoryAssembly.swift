import Foundation

enum ArchivedJobHistoryError: Error {
    case jobNotFound(jobID: UUID)
    case jobNotArchived(jobID: UUID)
    case invalidShiftBreakdown(shiftID: UUID)
    case totalArithmeticFailed
}

@MainActor
enum ArchivedJobHistoryAssembly {
    static func load(id: UUID, stack: CoreDataStack, locale: Locale = CurrencySelectionItem.applicationDisplayLocale) throws -> ArchivedJobHistoryContent {
        let catalog = try JobStorage(stack: stack).loadCatalog()
        guard let entry = catalog.first(where: { $0.job.id == id }) else {
            throw ArchivedJobHistoryError.jobNotFound(jobID: id)
        }
        guard entry.isArchived else { throw ArchivedJobHistoryError.jobNotArchived(jobID: id) }
        let job = entry.job
        let shifts = try ShiftStorage(stack: stack).loadAll(forJobID: id).sorted {
            if $0.start != $1.start { return $0.start > $1.start }
            if $0.end != $1.end { return $0.end > $1.end }
            return $0.id.uuidString < $1.id.uuidString
        }
        let money = MonetaryPresentation(currencyCode: job.currencyCode, locale: locale)
        var showsRoundingExplanation = false
        var total = Decimal.zero
        var breakdowns: [ShiftPayBreakdown] = []
        let rows = try shifts.map { shift in
            let period = try job.payCalculationPeriod(for: shift)
            let expected = try job.expectedGrossBreakdown(for: period, from: [shift])
            guard expected.shiftBreakdowns.count == 1, let breakdown = expected.shiftBreakdowns.first,
                  breakdown.shift.id == shift.id, breakdown.basePay == expected.expectedGross else {
                throw ArchivedJobHistoryError.invalidShiftBreakdown(shiftID: shift.id)
            }
            breakdowns.append(breakdown)
            var lhs = total
            var rhs = breakdown.basePay
            guard NSDecimalAdd(&total, &lhs, &rhs, .bankers) == .noError else {
                throw ArchivedJobHistoryError.totalArithmeticFailed
            }
            let rate = money.amount(breakdown.appliedPayRate.amount).per(breakdown.basePayBasis)
            let contribution = money.amount(breakdown.basePay)
            showsRoundingExplanation = showsRoundingExplanation || rate.isAdjusted || contribution.isAdjusted
            let workType = job.workTypes.first { $0.id == shift.workTypeID }
            let name = workType?.name ?? PaycheckResultStrings.unnamedWorkType
            let workTypeName = workType?.isArchived == true ? ShiftHistoryStrings.archived(name) : name
            var details = [workTypeName,
                           "\(PaycheckResultStrings.paidTime): \(PaycheckResultFormatting.paidDuration(breakdown.paidDuration))"]
            if let unpaidBreak = shift.unpaidBreak,
               let interval = OverviewFormatting.unpaidBreakTimeRange(
                    unpaidBreak, timeZoneIdentifier: job.timeZoneIdentifier, locale: locale
               ) {
                let elapsed = unpaidBreak.end.timeIntervalSince(unpaidBreak.start)
                details.append("\(AddShiftStrings.unpaidBreak): \(PaycheckResultFormatting.paidDuration(elapsed))")
                details.append(interval)
            }
            func detail(rate: String, amount: String) -> String {
                (details + ["\(PaycheckResultStrings.rate): \(rate)",
                            "\(PaycheckResultStrings.shiftExpected): \(amount)"]).joined(separator: "\n")
            }
            return ArchivedJobHistoryContent.Row(
                id: shift.id,
                title: PaycheckResultFormatting.shiftDateTime(shift, timeZoneIdentifier: job.timeZoneIdentifier, locale: locale),
                detail: detail(rate: rate.text, amount: contribution.text),
                contribution: breakdown.basePay,
                accessibilityDetail: detail(rate: rate.accessibilityText, amount: contribution.accessibilityText)
            )
        }
        let displayedTotal = money.amount(total)
        return ArchivedJobHistoryContent(
            identity: JobSelectionItem(id: job.id, name: entry.name, currencyCode: job.currencyCode, timeZoneIdentifier: job.timeZoneIdentifier, isArchived: true),
            total: total,
            totalText: displayedTotal.text,
            totalAccessibilityText: displayedTotal.accessibilityText,
            showsRoundingExplanation: showsRoundingExplanation || displayedTotal.isAdjusted,
            rows: rows,
            breakdowns: breakdowns,
            workTypeOptions: ShiftHistoryQuery.workTypeOptions(for: job, history: breakdowns, selected: [], locale: locale),
            locale: locale
        )
    }
}
