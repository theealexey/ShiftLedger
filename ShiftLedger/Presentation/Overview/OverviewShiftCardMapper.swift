import Foundation

struct OverviewShiftCardMapper {
    private enum MappingError: Error {
        case invalidFormatting
        case missingWorkType
    }

    private let currencyCode: String
    private let timeZoneIdentifier: String
    private let displayLocale: Locale

    init(
        currencyCode: String,
        timeZoneIdentifier: String,
        displayLocale: Locale
    ) {
        self.currencyCode = currencyCode
        self.timeZoneIdentifier = timeZoneIdentifier
        self.displayLocale = displayLocale
    }

    func map(
        _ shiftBreakdowns: [ShiftPayBreakdown],
        workTypeNames: [UUID: String],
        selectedShiftID: UUID?,
        expandedShiftID: UUID?
    ) throws -> [OverviewView.ShiftCard] {
        let money = MonetaryPresentation(currencyCode: currencyCode, locale: displayLocale)
        return try shiftBreakdowns.map { shiftBreakdown in
            let shift = shiftBreakdown.shift
            guard let workTypeName = workTypeNames[shift.workTypeID] else {
                throw MappingError.missingWorkType
            }
            guard
                let heading = OverviewFormatting.shiftRowHeading(
                    shift,
                    timeZoneIdentifier: timeZoneIdentifier,
                    locale: displayLocale
                ),
                let endpoints = OverviewFormatting.shiftEndpoints(
                    shift,
                    timeZoneIdentifier: timeZoneIdentifier,
                    locale: displayLocale
                ),
                let accessibilityDate = OverviewFormatting.shiftDate(
                    shift,
                    timeZoneIdentifier: timeZoneIdentifier,
                    locale: displayLocale
                ),
                let accessibilityTimeRange = OverviewFormatting.shiftTimeRange(
                    shift,
                    timeZoneIdentifier: timeZoneIdentifier,
                    locale: displayLocale
                )
            else {
                throw MappingError.invalidFormatting
            }

            let expectedAmount = money.amount(shiftBreakdown.basePay)
            let appliedRate = money.amount(shiftBreakdown.appliedPayRate.amount).per(shiftBreakdown.basePayBasis)
            let paidDuration = OverviewFormatting.duration(shiftBreakdown.paidDuration)
            let unpaidBreak = shift.unpaidBreak.map {
                OverviewFormatting.duration($0.end.timeIntervalSince($0.start))
            }
            let unpaidBreakTimeRange = shift.unpaidBreak.flatMap {
                OverviewFormatting.unpaidBreakTimeRange(
                    $0,
                    timeZoneIdentifier: timeZoneIdentifier,
                    locale: displayLocale,
                    includeDate: endpoints.startDate != nil
                )
            }
            let unpaidBreakAccessibilityInterval = shift.unpaidBreak.flatMap {
                OverviewFormatting.unpaidBreakTimeRange(
                    $0,
                    timeZoneIdentifier: timeZoneIdentifier,
                    locale: displayLocale,
                    includeDate: true
                )
            }
            let payBasis: String
            switch shiftBreakdown.basePayBasis {
            case .hourly:
                payBasis = JobSetupStrings.hourlyBasis
            case .fixedPerShift:
                payBasis = JobSetupStrings.fixedPerShiftBasis
            }
            let accessibilityLabel = [
                accessibilityDate,
                "\(PaycheckResultStrings.shiftExpected): \(expectedAmount.accessibilityText)",
                accessibilityTimeRange,
                "\(PaycheckResultStrings.paidTime): \(paidDuration)",
                unpaidBreak.map { duration in
                    ["\(AddShiftStrings.unpaidBreak): \(duration)", unpaidBreakAccessibilityInterval]
                        .compactMap { $0 }.joined(separator: ", ")
                }
            ]
            .compactMap { $0 }
            .joined(separator: ", ")

            return OverviewView.ShiftCard(
                id: shift.id,
                frontDate: heading.date,
                timeRange: heading.time,
                endpoints: endpoints,
                expectedAmount: expectedAmount.text,
                expectedAmountAccessibilityText: expectedAmount.accessibilityText,
                paidDuration: paidDuration,
                workTypeName: workTypeName,
                unpaidBreak: unpaidBreak,
                unpaidBreakTimeRange: unpaidBreakTimeRange,
                appliedRate: appliedRate.text,
                appliedRateAccessibilityText: appliedRate.accessibilityText,
                payBasis: payBasis,
                isSelected: shift.id == selectedShiftID,
                isExpanded: shift.id == expandedShiftID,
                accessibilityLabel: accessibilityLabel
            )
        }
    }
}
