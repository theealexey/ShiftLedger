import Foundation
import Testing
@testable import ShiftLedger

struct ShiftArchivePolicyTests {
    @Test(arguments: [
        ("2026-03-01T04:59:59Z", "2026-03-01T05:30:00Z", "2026-03-01T05:29:59Z", false),
        ("2026-03-01T04:59:59Z", "2026-03-01T05:30:00Z", "2026-03-01T05:30:00Z", true),
        ("2026-03-01T05:00:00Z", "2026-03-01T06:00:00Z", "2026-03-31T12:00:00Z", false),
        ("2026-04-01T04:00:00Z", "2026-04-01T05:00:00Z", "2026-03-31T12:00:00Z", false),
        ("2026-12-31T12:00:00Z", "2026-12-31T13:00:00Z", "2027-01-01T05:00:00Z", true),
        ("2024-02-29T12:00:00Z", "2024-02-29T13:00:00Z", "2024-03-01T05:00:00Z", true),
        ("2026-03-08T06:30:00Z", "2026-03-08T07:30:00Z", "2026-04-01T04:00:00Z", true),
        ("2026-11-01T05:30:00Z", "2026-11-01T06:30:00Z", "2026-12-01T05:00:00Z", true),
        ("2026-10-31T23:00:00Z", "2026-11-01T00:00:00Z", "2026-11-01T01:00:00Z", false)
    ])
    func classifies(start: String, end: String, now: String, archived: Bool) throws {
        let dates = ISO8601DateFormatter()
        let zone = try #require(TimeZone(identifier: "America/New_York"))
        let instant = try #require(dates.date(from: now))
        let first = try #require(dates.date(from: start))
        let last = try #require(dates.date(from: end))
        let dispositions: [ShiftArchiveDisposition] = [.automatic, .forceArchived, .forceActive]
        for disposition in dispositions {
            let shift = try Shift(
                jobID: UUID(), workTypeID: UUID(), start: first, end: last, archiveDisposition: disposition
            )
            for enabled in [true, false] {
                let policy = try #require(ShiftArchivePolicy(
                    timeZone: zone, now: instant, automaticArchivingEnabled: enabled
                ))
                #expect(policy.isArchived(shift) == (disposition == .forceArchived || (disposition == .automatic && enabled && archived)))
                let rolledBack = try #require(ShiftArchivePolicy(
                    timeZone: zone, now: first.addingTimeInterval(-1), automaticArchivingEnabled: enabled
                ))
                #expect(rolledBack.isArchived(shift) == (disposition == .forceArchived))
            }
        }
    }

    @MainActor
    @Test func refreshKeepsPayrollAndQuery() throws {
        let dates = ISO8601DateFormatter()
        var now = try #require(dates.date(from: "2026-10-31T23:00:00Z"))
        let locale = Locale(identifier: "en_US_POSIX")
        let rate = try #require(Decimal(string: "12.3456", locale: locale))
        let gross = try #require(Decimal(string: "18.5184", locale: locale))
        let job = try Job(
            currencyCode: "EUR", timeZoneIdentifier: "Europe/London", basePayBasis: .hourly,
            payCalculationCycle: .perShift, payRates: [PayRate(amount: rate, effectiveFrom: nil)]
        )
        let start = try #require(dates.date(from: "2026-10-31T18:00:00Z"))
        let shift = try Shift(jobID: job.id, workTypeID: job.id, start: start, end: start.addingTimeInterval(7200),
                              unpaidBreak: UnpaidBreak(start: start.addingTimeInterval(1800),
                                                       end: start.addingTimeInterval(3600)))
        var loads = 0
        let active = OverviewViewModel(job: job, loadShifts: { loads += 1; return [shift] }, currentDate: { now })
        active.historyScope = .active
        active.load()
        active.tapHistoryRow(shift.id)
        var query = ShiftHistoryQuery()
        query.searchText = "31"
        #expect(active.applyHistoryQuery(query))
        #expect(active.history.totalCount == 1)
        let initialPayroll = active.state
        now = try #require(dates.date(from: "2026-11-01T00:00:00Z"))
        #expect(active.refreshArchiveMembership())
        #expect(active.history.visible.isEmpty)
        #expect(active.history.totalCount == 0)
        #expect(active.history.expandedID == nil)
        #expect(active.history.selectedID == nil)
        #expect(active.history.query == query)
        #expect(active.state == initialPayroll)
        #expect(loads == 1)
        let archive = OverviewViewModel(job: job, loadShifts: { [shift] }, currentDate: { now })
        archive.historyScope = .archived
        archive.load()
        let row = try #require(archive.history.visible.first)
        #expect(row.shift == shift)
        #expect(row.paidDuration == 5400)
        #expect(row.appliedPayRate.amount == rate)
        #expect(row.basePay == gross)
        #expect(archive.history.totalCount == 1)
        #expect(Set(active.history.visible.map(\.shift.id)).isDisjoint(with: archive.history.visible.map(\.shift.id)))
        #expect(Set((active.history.visible + archive.history.visible).map(\.shift.id)) == [shift.id])
    }

    @MainActor
    @Test(arguments: [false, true])
    func foregroundRefreshUpdatesPeriodRailWithoutReloading(weekly: Bool) throws {
        let dates = ISO8601DateFormatter()
        func date(_ string: String) throws -> Date { try #require(dates.date(from: string)) }
        func day(_ year: Int, _ month: Int, _ day: Int) throws -> LocalDate {
            try LocalDate(year: year, month: month, day: day)
        }

        let november30 = try day(2026, 11, 30)
        let december1 = try day(2026, 12, 1)
        let december7 = try day(2026, 12, 7)
        let before = try date("2026-11-30T20:00:00Z")
        let after = try date(weekly ? "2026-12-07T05:00:00Z" : "2026-12-01T05:00:00Z")
        let selected = PayCalculationPeriod.scheduled(PayPeriod(
            start: weekly ? november30 : try day(2026, 11, 1),
            endExclusive: weekly ? december7 : december1
        ))
        let next = PayCalculationPeriod.scheduled(PayPeriod(
            start: weekly ? december7 : december1,
            endExclusive: weekly ? try day(2026, 12, 14) : try day(2027, 1, 1)
        ))
        let rate = try #require(Decimal(string: "12.3456", locale: Locale(identifier: "en_US_POSIX")))
        let job = try Job(
            currencyCode: "EUR", timeZoneIdentifier: "America/New_York", basePayBasis: .hourly,
            payCalculationCycle: .scheduled(weekly ? .weekly(anchorDate: november30) : .calendarMonthly),
            payRates: [PayRate(amount: rate, effectiveFrom: nil)]
        )
        let shift = try Shift(
            jobID: job.id, workTypeID: job.id,
            start: date("2026-11-30T14:00:00Z"), end: date("2026-11-30T15:00:00Z")
        )
        var now = before
        var clockReads = 0
        var loads = 0
        let vm = OverviewViewModel(
            job: job, loadShifts: { loads += 1; return [shift] },
            currentDate: { clockReads += 1; return now }
        )
        func content() throws -> OverviewViewModel.Content {
            let value: OverviewViewModel.Content? = if case let .content(content) = vm.state { content } else { nil }
            return try #require(value)
        }

        vm.load()
        let initial = try content()
        #expect(initial.selectedPeriod == selected)
        #expect(!initial.canNavigateNext)
        #expect(initial.expectedBreakdown?.expectedGross == rate)
        let beforeActivation = clockReads
        // While the scene is inactive, the clock advances without refreshing the model.
        now = after
        #expect(vm.state == .content(initial))
        #expect(vm.refreshArchiveMembership())
        #expect(clockReads == beforeActivation + 1)
        let reopened = try content()
        #expect(reopened.selectedPeriod == selected)
        #expect(reopened.expectedBreakdown == initial.expectedBreakdown)
        #expect(reopened.canNavigateNext)
        #expect(reopened.railPeriods.map(\.period) == initial.railPeriods.map(\.period) + [next])
        #expect(loads == 1)

        vm.navigateToNextPeriod()
        #expect(try content().selectedPeriod == next)
        vm.navigateToPreviousPeriod()
        #expect(try content().selectedPeriod == selected)
        now = before
        #expect(vm.refreshArchiveMembership())
        #expect(try content() == initial)
        #expect(!vm.refreshArchiveMembership())
        #expect(loads == 1)
    }

}
