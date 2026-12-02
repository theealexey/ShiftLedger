import CoreData
import Foundation
import Testing
@testable import ShiftLedger

@MainActor
struct ShiftArchivePersistenceTests {
    @Test func archiveProjectionPreservesSQLiteHistoryAndPayroll() async throws {
        let fixture = try await JobSelectionTestStore.make()
        defer { try? fixture.close() }
        let dates = ISO8601DateFormatter()
        func date(_ value: String) throws -> Date { try #require(dates.date(from: value)) }
        let now = try date("2026-11-02T03:00:00Z")
        let anchor = try LocalDate(year: 2026, month: 10, day: 26)
        let rate = try #require(Decimal(string: "12.3456", locale: Locale(identifier: "en_US_POSIX")))
        let job = try Job(
            currencyCode: "EUR", timeZoneIdentifier: "America/New_York", basePayBasis: .hourly,
            payCalculationCycle: .scheduled(.weekly(anchorDate: anchor)),
            payRates: [PayRate(amount: rate, effectiveFrom: nil)]
        )
        let jobs = JobStorage(stack: fixture.stack, now: { now })
        try jobs.save(job)
        let storage = ShiftStorage(stack: fixture.stack)
        let old = try Shift(
            jobID: job.id, workTypeID: job.id,
            start: date("2026-11-01T03:00:00Z"), end: date("2026-11-01T05:00:00Z"),
            unpaidBreak: UnpaidBreak(start: date("2026-11-01T03:30:00Z"), end: date("2026-11-01T04:00:00Z"))
        )
        let active = try Shift(jobID: job.id, workTypeID: job.id,
                               start: date("2026-11-01T05:30:00Z"), end: date("2026-11-01T06:30:00Z"))
        try storage.save(old, forJobID: job.id)
        try storage.save(active, forJobID: job.id)
        let completeHistory = try storage.loadAll(forJobID: job.id)
        #expect(completeHistory == [old, active])
        let period = try job.payCalculationPeriod(for: old)
        let expected = try job.expectedGrossBreakdown(for: period, from: completeHistory)
        #expect(expected.expectedGross == Decimal(string: "30.864"))
        #expect(expected.shiftBreakdowns.map(\.basePay) == [Decimal(string: "18.5184"), Decimal(string: "12.3456")])
        #expect(expected.shiftBreakdowns.map(\.paidDuration) == [5400, 3600])
        let models = [OverviewViewModel.HistoryScope.active, .archived].map { scope in
            let model = OverviewViewModel(
                job: job, loadShifts: { try storage.loadAll(forJobID: job.id) }, currentDate: { now }
            )
            model.historyScope = scope
            model.load()
            return model
        }
        #expect(models[0].history.visible.map(\.shift.id) == [active.id])
        #expect(models[1].history.visible.map(\.shift.id) == [old.id])
        #expect(!fixture.stack.viewContext.hasChanges)
        #expect(try storage.loadAll(forJobID: job.id) == completeHistory)

        let overlap = try Shift(jobID: job.id, workTypeID: job.id, start: old.start, end: old.end)
        do {
            try storage.save(overlap, forJobID: job.id)
            Issue.record("Archived shift overlap was accepted")
        } catch ShiftStorageError.overlappingShift {}

        let newRate = try PayRate(amount: 99, effectiveFrom: anchor)
        do {
            _ = try jobs.addPayRate(newRate, toWorkTypeID: job.id, inJobID: job.id)
            Issue.record("Historical rate change was accepted")
        } catch JobStorageError.historicalCompensationWouldChange(_, let shiftID) {
            #expect(shiftID == old.id)
        }
        #expect(!fixture.stack.viewContext.hasChanges)

        let context = fixture.stack.viewContext
        let coordinator = try #require(context.persistentStoreCoordinator)
        context.reset()
        for store in coordinator.persistentStores { try coordinator.remove(store) }
        let reopened = try await CoreDataStack.load(storeURL: fixture.storeURL)
        let reopenedJob = try #require(JobStorage(stack: reopened).loadCatalog().first?.job)
        let reopenedShifts = try ShiftStorage(stack: reopened).loadAll(forJobID: job.id)
        #expect(reopenedShifts == completeHistory)
        #expect(reopenedJob == job)
        #expect(try reopenedJob.expectedGrossBreakdown(for: period, from: reopenedShifts) == expected)
        let perShiftJob = try Job(id: reopenedJob.id, currencyCode: reopenedJob.currencyCode,
                                  timeZoneIdentifier: reopenedJob.timeZoneIdentifier,
                                  payCalculationCycle: .perShift, workTypes: reopenedJob.workTypes)
        let historical = try perShiftJob.paycheckComparison(
            for: .perShift(shiftID: old.id), actualGross: ActualGross(amount: 20), from: reopenedShifts
        )
        #expect(historical.expected.expectedGross == Decimal(string: "18.5184"))
        #expect(historical.expected.shiftBreakdowns.map(\.shift.id) == [old.id])
        #expect(!reopened.viewContext.hasChanges)
        let reopenedCoordinator = try #require(reopened.viewContext.persistentStoreCoordinator)
        for store in reopenedCoordinator.persistentStores { try reopenedCoordinator.remove(store) }
    }
}
