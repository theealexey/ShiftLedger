import CoreData
import Foundation
import Testing
@testable import ShiftLedger

@MainActor
struct ShiftArchivePersistenceTests {
    @Test func archiveProjectionPreservesSQLiteHistoryAndPayroll() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let originalURL = directory.appendingPathComponent("ShiftLedger.sqlite")
        let dates = ISO8601DateFormatter()
        func date(_ value: String) throws -> Date { try #require(dates.date(from: value)) }
        let now = try date("2026-11-02T03:00:00Z")
        let anchor = try LocalDate(year: 2026, month: 10, day: 26)
        let rawRate = "12.345678901234567890123456789012"
        let rate = try PayRateDecimalCodec.decode(rawRate)
        let job = try Job(
            currencyCode: "EUR", timeZoneIdentifier: "America/New_York", basePayBasis: .hourly,
            payCalculationCycle: .scheduled(.weekly(anchorDate: anchor)),
            payRates: [PayRate(amount: rate, effectiveFrom: nil)]
        )
        let old = try Shift(
            jobID: job.id, workTypeID: job.id,
            start: date("2026-11-01T03:00:00Z"), end: date("2026-11-01T05:00:00Z"),
            unpaidBreak: UnpaidBreak(start: date("2026-11-01T03:30:00Z"), end: date("2026-11-01T04:00:00Z"))
        )
        let active = try Shift(jobID: job.id, workTypeID: job.id,
                               start: date("2026-11-01T05:30:00Z"), end: date("2026-11-01T06:30:00Z"))
        let period = try job.payCalculationPeriod(for: old)
        let expected = try job.expectedGrossBreakdown(for: period, from: [old, active])
        try makeOriginalV7(at: originalURL, job: job, shifts: [old, active], anchor: anchor, rate: rawRate)
        let stack = try await CoreDataStack.load(storeURL: originalURL)
        let jobs = JobStorage(stack: stack, now: { now })
        #expect(try jobs.load() == job)
        let storage = ShiftStorage(stack: stack)
        let completeHistory = try storage.loadAll(forJobID: job.id)
        #expect(completeHistory == [old, active])
        #expect(try job.expectedGrossBreakdown(for: period, from: completeHistory) == expected)
        #expect(expected.expectedGross == Decimal(string: "30.8641972530864197253086419725300"))
        #expect(expected.shiftBreakdowns.map(\.basePay) == [Decimal(string: "18.5185183518518518351851851835180"), Decimal(string: "12.345678901234567890123456789012")])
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
        #expect(!stack.viewContext.hasChanges)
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
        #expect(!stack.viewContext.hasChanges)

        let perShiftJob = try Job(id: job.id, currencyCode: job.currencyCode,
                                  timeZoneIdentifier: job.timeZoneIdentifier,
                                  payCalculationCycle: .perShift, workTypes: job.workTypes)
        let reported = try ActualGross(amount: 20)
        let singlePeriod = PayCalculationPeriod.perShift(shiftID: old.id)
        let baseline = try perShiftJob.paycheckComparison(for: singlePeriod, actualGross: reported, from: completeHistory)
        func verifyFinancialHistory(_ rows: [Shift]) throws {
            #expect(rows.map(\.id) == completeHistory.map(\.id))
            for (shift, original) in zip(rows, completeHistory) {
                #expect(shift.jobID == original.jobID)
                #expect(shift.workTypeID == original.workTypeID)
                #expect(shift.start == original.start)
                #expect(shift.end == original.end)
                #expect(shift.unpaidBreak == original.unpaidBreak)
                #expect(shift.paidDuration == original.paidDuration)
            }
            let scheduled = try job.expectedGrossBreakdown(for: period, from: rows)
            #expect(scheduled.period == expected.period)
            #expect(scheduled.expectedGross == expected.expectedGross)
            #expect(scheduled.shiftBreakdowns.map(\.basePay) == expected.shiftBreakdowns.map(\.basePay))
            #expect(scheduled.shiftBreakdowns.map(\.appliedPayRate) == expected.shiftBreakdowns.map(\.appliedPayRate))
            #expect(scheduled.shiftBreakdowns.map(\.basePayBasis) == expected.shiftBreakdowns.map(\.basePayBasis))
            #expect(scheduled.shiftBreakdowns.map(\.paidDuration) == expected.shiftBreakdowns.map(\.paidDuration))
            let single = try perShiftJob.paycheckComparison(for: singlePeriod, actualGross: reported, from: rows)
            #expect(single.expected.period == baseline.expected.period)
            #expect(single.expected.expectedGross == baseline.expected.expectedGross)
            #expect(single.difference == baseline.difference)
            #expect(single.difference == Decimal(string: "1.4814816481481481648148148164820"))
        }
        try storage.changeArchiveDisposition(.archive, shiftID: active.id, jobID: job.id, now: now)
        let manuallyArchived = try storage.loadAll(forJobID: job.id)
        #expect(manuallyArchived.last?.archiveDisposition == .forceArchived)
        try verifyFinancialHistory(manuallyArchived)
        let manualOverlap = try Shift(jobID: job.id, workTypeID: job.id,
                                      start: active.start, end: active.end)
        do {
            try storage.save(manualOverlap, forJobID: job.id)
            Issue.record("Overlap in archived history was accepted")
        } catch ShiftStorageError.overlappingShift {}
        try storage.changeArchiveDisposition(.restore, shiftID: old.id, jobID: job.id, now: now)
        let manuallyRestored = try storage.loadAll(forJobID: job.id)
        #expect(manuallyRestored.first?.archiveDisposition == .forceActive)
        try verifyFinancialHistory(manuallyRestored)
        do {
            _ = try jobs.addPayRate(newRate, toWorkTypeID: job.id, inJobID: job.id)
            Issue.record("Archive disposition bypassed historical rate protection")
        } catch JobStorageError.historicalCompensationWouldChange(_, let shiftID) {
            #expect(shiftID == old.id)
        }

        let context = stack.viewContext
        let coordinator = try #require(context.persistentStoreCoordinator)
        context.reset()
        for store in coordinator.persistentStores { try coordinator.remove(store) }
        let reopened = try await CoreDataStack.load(storeURL: originalURL)
        let reopenedJob = try #require(JobStorage(stack: reopened).loadCatalog().first?.job)
        let reopenedShifts = try ShiftStorage(stack: reopened).loadAll(forJobID: job.id)
        #expect(reopenedShifts == manuallyRestored)
        #expect(reopenedJob == job)
        try verifyFinancialHistory(reopenedShifts)
        let historical = try perShiftJob.paycheckComparison(
            for: singlePeriod, actualGross: reported, from: reopenedShifts
        )
        #expect(historical.expected.expectedGross == Decimal(string: "18.5185183518518518351851851835180"))
        #expect(historical.expected.shiftBreakdowns.map(\.shift.id) == [old.id])
        #expect(!reopened.viewContext.hasChanges)
        let reopenedCoordinator = try #require(reopened.viewContext.persistentStoreCoordinator)
        for store in reopenedCoordinator.persistentStores { try reopenedCoordinator.remove(store) }
    }

    private func makeOriginalV7(at url: URL, job: Job, shifts: [Shift], anchor: LocalDate, rate: String) throws {
        let model = try PayRateStoreMigrator.model(version: 7)
        let coordinator = NSPersistentStoreCoordinator(managedObjectModel: model)
        let store = try coordinator.addPersistentStore(type: .sqlite, at: url)
        let context = NSManagedObjectContext(concurrencyType: .mainQueueConcurrencyType)
        context.persistentStoreCoordinator = coordinator

        let owner = try #require(NSEntityDescription.insertNewObject(forEntityName: "JobEntity", into: context) as? JobEntity)
        owner.id = job.id
        owner.currencyCode = job.currencyCode
        owner.timeZoneIdentifier = job.timeZoneIdentifier
        owner.createdAt = job.createdAt
        owner.payPeriodKind = "weekly"
        let zone = try #require(TimeZone(identifier: job.timeZoneIdentifier))
        owner.payPeriodAnchorDate = try anchor.startOfDay(in: zone)
        let type = try #require(NSEntityDescription.insertNewObject(forEntityName: "WorkTypeEntity", into: context) as? WorkTypeEntity)
        type.id = job.id
        type.basePayKind = "hourly"
        type.job = owner
        let payRate = try #require(NSEntityDescription.insertNewObject(forEntityName: "PayRateEntity", into: context) as? PayRateV7Entity)
        payRate.id = try #require(job.soleWorkType?.payRates.first?.id)
        payRate.amount = rate
        payRate.job = owner
        payRate.workType = type
        for shift in shifts {
            let row = try #require(NSEntityDescription.insertNewObject(forEntityName: "ShiftEntity", into: context) as? ShiftEntity)
            row.id = shift.id
            row.start = shift.start
            row.end = shift.end
            row.unpaidBreakStart = shift.unpaidBreak?.start
            row.unpaidBreakEnd = shift.unpaidBreak?.end
            row.job = owner
            row.workType = type
        }
        try context.save()
        context.reset()
        try coordinator.remove(store)
    }
}
