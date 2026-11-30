import CoreData
import Foundation
import Testing
@testable import ShiftLedger

@MainActor
struct JobStorageTests {
    @Test func archivesOnlyRequestedJobAndPreservesFinancialHistoryAfterReopen() async throws {
        let fixture = try await JobSelectionTestStore.make()
        defer { try? fixture.close() }
        let target = try fixture.insertJob(index: 1, name: "Lecturer")
        let targetID = target.id
        let remainingID = try fixture.insertJob(index: 2).id
        _ = try fixture.insertJob(index: 3, archived: true)
        let context = fixture.stack.viewContext
        let workType = try #require(target.workTypes?.allObjects.first as? WorkTypeEntity)
        let storage = JobStorage(stack: fixture.stack)
        let originalWorkType = try #require(try storage.load(forJobID: targetID).soleWorkType)
        let start = Date(timeIntervalSince1970: 1_791_446_400)
        let locale = Locale(identifier: "en_US_POSIX")
        let input = "1.00412345678901234567890123456789"
        let preciseRate = try #require(Decimal(string: input, locale: locale))
        let editor = ChangePayRateViewModel(workType: originalWorkType, currencyCode: "USD",
                                           timeZoneIdentifier: "America/New_York", decimalInputLocale: locale,
                                           initialEffectiveDate: start) { id, rate in
            do { return .success(try storage.addPayRate(rate, toWorkTypeID: id, inJobID: targetID)) }
            catch { return .failure(.persistence) }
        }
        #expect(editor.amountText.isEmpty)
        editor.updateAmountText(input)
        #expect(editor.amountText == input)
        #expect(editor.amount == preciseRate)
        guard case let .saved(updatedJob) = editor.save() else {
            Issue.record("Dated rate was not saved")
            return
        }
        let updatedRates = try #require(updatedJob.soleWorkType?.payRates)
        #expect(updatedRates.count == originalWorkType.payRates.count + 1)
        #expect(originalWorkType.payRates.allSatisfy { updatedRates.contains($0) })
        let shift = try Shift(jobID: targetID, workTypeID: workType.id, start: start,
                              end: start.addingTimeInterval(3600),
                              unpaidBreak: .init(start: start.addingTimeInterval(600), end: start.addingTimeInterval(900)))
        let shifts = ShiftStorage(stack: fixture.stack)
        try shifts.save(shift, forJobID: targetID)
        workType.isArchived = true
        try context.save()
        let before = try storage.loadCatalog()
        let financialJob = try storage.load(forJobID: targetID)
        let period = try financialJob.payCalculationPeriod(for: shift)
        let gross = try financialJob.expectedGrossBreakdown(for: period, from: [shift]).expectedGross
        #expect(try financialJob.applicablePayRate(for: shift).amount == preciseRate)
        #expect(gross == preciseRate)

        try storage.archiveJob(id: targetID)
        let saved = try storage.loadCatalog()
        #expect(saved == before.map { entry in
            JobCatalogEntry(job: entry.job, name: entry.name, isArchived: entry.isArchived || entry.job.id == targetID)
        })
        #expect(try shifts.loadAll(forJobID: targetID) == [shift])
        do {
            try shifts.delete(id: shift.id, inJobID: targetID)
            Issue.record("Archived Shift was writable")
        } catch ShiftStorageError.jobArchived(let id) {
            #expect(id == targetID)
        }

        try close(fixture.stack)
        let reopened = try await CoreDataStack.load(storeURL: fixture.storeURL)
        defer { try? close(reopened) }
        #expect(try JobStorage(stack: reopened).loadCatalog() == saved)
        #expect(try ShiftStorage(stack: reopened).loadAll(forJobID: targetID) == [shift])
        let history = try ArchivedJobHistoryAssembly.load(id: targetID, stack: reopened)
        #expect(history.total == preciseRate)
        #expect(history.totalText.hasPrefix("≈"))
        #expect(!history.totalText.contains(input))
        #expect(history.rows.map(\.id) == [shift.id])
        let recoveredStorage = JobStorage(stack: reopened)
        try recoveredStorage.restoreJob(id: targetID)
        #expect(try recoveredStorage.loadCatalog() == before)
        let recoveredJob = try recoveredStorage.load(forJobID: targetID)
        #expect(recoveredJob == financialJob)
        #expect(try recoveredJob.applicablePayRate(for: shift) == financialJob.applicablePayRate(for: shift))
        #expect(try recoveredJob.expectedGrossBreakdown(for: period, from: [shift]).expectedGross == gross)
        #expect(try ShiftStorage(stack: reopened).loadAll(forJobID: targetID) == [shift])
        try ShiftStorage(stack: reopened).update(shift, forJobID: targetID)
        try close(reopened)

        let restored = try await CoreDataStack.load(storeURL: fixture.storeURL)
        defer { try? close(restored) }
        let restoredStorage = JobStorage(stack: restored)
        #expect(try restoredStorage.loadCatalog() == before)
        #expect(try ShiftStorage(stack: restored).loadAll(forJobID: targetID) == [shift])
        try restoredStorage.archiveJob(id: targetID)
        try close(restored)

        let archivedAgain = try await CoreDataStack.load(storeURL: fixture.storeURL)
        defer { try? close(archivedAgain) }
        #expect(try JobStorage(stack: archivedAgain).loadCatalog() == saved)
        #expect(try ArchivedJobHistoryAssembly.load(id: targetID, stack: archivedAgain) == history)
        let finalStorage = JobStorage(stack: archivedAgain)
        try finalStorage.archiveJob(id: remainingID)
        #expect(try finalStorage.loadCatalog().allSatisfy(\.isArchived))
        #expect(try ArchivedJobHistoryAssembly.load(id: targetID, stack: archivedAgain) == history)
    }

    @Test(arguments: ["unknown", "duplicate", "archived", "pending", "readOnly"])
    func archiveRejectsInvalidRequestsAndRollsBack(reason: String) async throws {
        let fixture = try await JobSelectionTestStore.make()
        defer { try? fixture.close() }
        let target = try fixture.insertJob(index: 1, archived: reason == "archived")
        let id = target.id
        let other = try fixture.insertJob(index: 2)
        let context = fixture.stack.viewContext
        if reason == "duplicate" {
            other.id = id
            try context.save()
        } else if reason == "pending" {
            other.name = "Unrelated edit"
        } else if reason == "readOnly" {
            let url = try #require(context.persistentStoreCoordinator?.persistentStores.first?.url)
            try close(fixture.stack)
            let coordinator = try #require(context.persistentStoreCoordinator)
            _ = try coordinator.addPersistentStore(ofType: NSSQLiteStoreType, configurationName: nil,
                                                   at: url, options: [NSReadOnlyPersistentStoreOption: true])
        }
        do {
            try JobStorage(stack: fixture.stack).archiveJob(id: reason == "unknown" ? UUID() : id)
            Issue.record("Archive unexpectedly succeeded")
        } catch JobStorageError.jobNotFound where reason == "unknown" {
        } catch JobStorageError.corruptedData(.duplicateJobIdentity(let duplicate)) where reason == "duplicate" {
            #expect(duplicate == id)
        } catch JobStorageError.jobArchived(let archived) where reason == "archived" {
            #expect(archived == id)
        } catch JobStorageError.pendingContextChanges where reason == "pending" {
            #expect(context.hasChanges)
            #expect(other.name == "Unrelated edit")
        } catch JobStorageError.saveFailed where reason == "readOnly" {
            #expect(!context.hasChanges)
        }
        let jobs = try context.fetch(NSFetchRequest<JobEntity>(entityName: "JobEntity"))
        #expect(jobs.filter(\.isArchived).count == (reason == "archived" ? 1 : 0))
    }

    @Test(arguments: ["missing", "duplicate", "active", "repeated", "pending", "readOnly"])
    func restoreRejectsInvalidRequestsAndRollsBack(_ reason: String) async throws {
        let fixture = try await JobSelectionTestStore.make()
        defer { try? fixture.close() }
        let target = try fixture.insertJob(index: 1, archived: reason != "active")
        let id = target.id
        let other = try fixture.insertJob(index: 2, archived: true)
        let context = fixture.stack.viewContext
        let storage = JobStorage(stack: fixture.stack)
        if reason == "repeated" {
            try storage.restoreJob(id: id)
        } else if reason == "duplicate" {
            other.id = id
            try context.save()
        } else if reason == "pending" {
            other.name = "Unrelated edit"
        } else if reason == "readOnly" {
            let url = try #require(context.persistentStoreCoordinator?.persistentStores.first?.url)
            try close(fixture.stack)
            let coordinator = try #require(context.persistentStoreCoordinator)
            _ = try coordinator.addPersistentStore(ofType: NSSQLiteStoreType, configurationName: nil,
                                                   at: url, options: [NSReadOnlyPersistentStoreOption: true])
        }
        do {
            try storage.restoreJob(id: reason == "missing" ? UUID() : id)
            Issue.record("Invalid restore succeeded")
        } catch JobStorageError.jobNotFound where reason == "missing" {
        } catch JobStorageError.corruptedData(.duplicateJobIdentity(let duplicate)) where reason == "duplicate" {
            #expect(duplicate == id)
        } catch JobStorageError.jobAlreadyActive(let active) where reason == "active" || reason == "repeated" {
            #expect(active == id)
        } catch JobStorageError.pendingContextChanges where reason == "pending" {
            #expect(context.hasChanges)
            #expect(other.name == "Unrelated edit")
        } catch JobStorageError.saveFailed where reason == "readOnly" {
            #expect(!context.hasChanges)
        }
        let jobs = try context.fetch(NSFetchRequest<JobEntity>(entityName: "JobEntity"))
        #expect(jobs.filter(\.isArchived).count == (reason == "active" || reason == "repeated" ? 1 : 2))
    }

    private let renameJobID = UUID(uuid: (0x79, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1))
    private let renameTargetID = UUID(uuid: (0x79, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 2))
    private let renameOtherID = UUID(uuid: (0x79, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 3))
    private let renameInitialRateID = UUID(uuid: (0x79, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 4))
    private let renameDatedRateID = UUID(uuid: (0x79, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 5))
    private let renameOtherRateID = UUID(uuid: (0x79, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 6))
    private let addedRateID = UUID(uuid: (0x79, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 7))

    private struct StoredRateState: Equatable {
        let objectID: NSManagedObjectID
        let amount: Decimal
        let effectiveFrom: Date?
        let jobID: UUID
        let workTypeID: UUID?
    }

    @Test("Job с perShift сохраняется и восстанавливается новым Core Data stack")
    func persistsPerShiftJobAcrossNewCoreDataStack() async throws {
        let storeURL = try makeTemporaryStoreURL()
        var stacks: [CoreDataStack] = []
        defer { removeTemporaryStoreDirectory(for: storeURL, stacks: stacks) }

        let payRate = try PayRate(
            amount: 24.50,
            effectiveFrom: nil
        )
        let job = try makeJob(
            id: try #require(UUID(uuidString: "D5E1C53B-CA4E-4C37-98DC-B8E4F6A0B56F")),
            payRates: [payRate],
            basePayBasis: .fixedPerShift,
            payCalculationCycle: .perShift
        )

        let stackA = try await CoreDataStack.load(storeURL: storeURL)
        stacks.append(stackA)
        try JobStorage(stack: stackA).save(job)
        let savedWorkTypes = try stackA.viewContext.fetch(
            NSFetchRequest<WorkTypeEntity>(entityName: "WorkTypeEntity")
        )
        #expect(savedWorkTypes.count == 1)
        #expect(savedWorkTypes.first?.id == job.soleWorkType?.id)
        #expect(savedWorkTypes.first?.basePayKind == "fixedPerShift")

        try close(stackA)

        let stackB = try await CoreDataStack.load(storeURL: storeURL)
        stacks.append(stackB)
        let restoredJob = try #require(try JobStorage(stack: stackB).load())

        #expect(restoredJob == job)
        #expect(restoredJob.soleWorkType?.basePayBasis == .fixedPerShift)
        #expect(
            try stackB.viewContext.fetch(
                NSFetchRequest<WorkTypeEntity>(entityName: "WorkTypeEntity")
            ).count == 1
        )
    }

    @Test("Multi-WorkType Job сохраняет независимые истории и восстанавливается новым stack")
    func persistsMultiWorkTypeJobAcrossNewCoreDataStack() async throws {
        let storeURL = try makeTemporaryStoreURL()
        var stacks: [CoreDataStack] = []
        defer { removeTemporaryStoreDirectory(for: storeURL, stacks: stacks) }

        let jobID = try #require(UUID(uuidString: "01000000-0000-0000-0000-000000000001"))
        let firstWorkTypeID = try #require(UUID(uuidString: "01000000-0000-0000-0000-000000000002"))
        let secondWorkTypeID = try #require(UUID(uuidString: "01000000-0000-0000-0000-000000000003"))
        let firstInitialRateID = try #require(UUID(uuidString: "01000000-0000-0000-0000-000000000004"))
        let firstDatedRateID = try #require(UUID(uuidString: "01000000-0000-0000-0000-000000000005"))
        let secondInitialRateID = try #require(UUID(uuidString: "01000000-0000-0000-0000-000000000006"))
        let secondDatedRateID = try #require(UUID(uuidString: "01000000-0000-0000-0000-000000000007"))
        let firstEffectiveFrom = try LocalDate(year: 2026, month: 2, day: 1)
        let secondEffectiveFrom = try LocalDate(year: 2026, month: 3, day: 1)
        let first = WorkType(
            id: firstWorkTypeID,
            name: "Lectures",
            basePayBasis: .hourly,
            payRateHistory: try PayRateHistory(
                payRates: [
                    try PayRate(id: firstInitialRateID, amount: 100, effectiveFrom: nil),
                    try PayRate(
                        id: firstDatedRateID,
                        amount: 125,
                        effectiveFrom: firstEffectiveFrom
                    )
                ]
            )
        )
        let second = WorkType(
            id: secondWorkTypeID,
            name: "Exams",
            basePayBasis: .fixedPerShift,
            payRateHistory: try PayRateHistory(
                payRates: [
                    try PayRate(id: secondInitialRateID, amount: 500, effectiveFrom: nil),
                    try PayRate(
                        id: secondDatedRateID,
                        amount: 650,
                        effectiveFrom: secondEffectiveFrom
                    )
                ]
            )
        )
        let job = try Job(
            id: jobID,
            currencyCode: "EUR",
            timeZoneIdentifier: "Europe/Stockholm",
            payCalculationCycle: .perShift,
            workTypes: [second, first],
            createdAt: Date(timeIntervalSinceReferenceDate: 100_000)
        )

        let stackA = try await CoreDataStack.load(storeURL: storeURL)
        stacks.append(stackA)
        try JobStorage(stack: stackA).save(job)

        let persistedJobs = try stackA.viewContext.fetch(
            NSFetchRequest<JobEntity>(entityName: "JobEntity")
        )
        let persistedWorkTypes = try stackA.viewContext.fetch(
            NSFetchRequest<WorkTypeEntity>(entityName: "WorkTypeEntity")
        )
        let persistedPayRates = try stackA.viewContext.fetch(
            NSFetchRequest<PayRateV7Entity>(entityName: "PayRateEntity")
        )
        let persistedJob = try #require(persistedJobs.first)
        let persistedFirst = try #require(
            persistedWorkTypes.first { $0.id == firstWorkTypeID }
        )
        let persistedSecond = try #require(
            persistedWorkTypes.first { $0.id == secondWorkTypeID }
        )

        #expect(persistedJobs.count == 1)
        #expect(persistedWorkTypes.count == 2)
        #expect(persistedPayRates.count == 4)
        #expect(persistedJob.basePayKind == nil)
        #expect(persistedFirst.name == "Lectures")
        #expect(persistedSecond.name == "Exams")
        #expect(persistedFirst.basePayKind == "hourly")
        #expect(persistedSecond.basePayKind == "fixedPerShift")
        #expect(persistedFirst.job.objectID == persistedJob.objectID)
        #expect(persistedSecond.job.objectID == persistedJob.objectID)
        #expect(
            Set(persistedFirst.payRates?.compactMap { ($0 as? PayRateV7Entity)?.id } ?? [])
                == Set([firstInitialRateID, firstDatedRateID])
        )
        #expect(
            Set(persistedSecond.payRates?.compactMap { ($0 as? PayRateV7Entity)?.id } ?? [])
                == Set([secondInitialRateID, secondDatedRateID])
        )
        #expect(persistedPayRates.allSatisfy { $0.job.objectID == persistedJob.objectID })
        #expect(
            persistedPayRates
                .filter { [firstInitialRateID, firstDatedRateID].contains($0.id) }
                .allSatisfy { $0.workType?.objectID == persistedFirst.objectID }
        )
        #expect(
            persistedPayRates
                .filter { [secondInitialRateID, secondDatedRateID].contains($0.id) }
                .allSatisfy { $0.workType?.objectID == persistedSecond.objectID }
        )

        try close(stackA)

        let stackB = try await CoreDataStack.load(storeURL: storeURL)
        stacks.append(stackB)
        let restoredJob = try #require(try JobStorage(stack: stackB).load())

        #expect(restoredJob == job)
        #expect(restoredJob.workType(id: firstWorkTypeID) == first)
        #expect(restoredJob.workType(id: secondWorkTypeID) == second)
        #expect(restoredJob.workType(id: firstWorkTypeID)?.name == "Lectures")
        #expect(restoredJob.workType(id: secondWorkTypeID)?.name == "Exams")
        #expect(
            try stackB.viewContext.fetch(
                NSFetchRequest<WorkTypeEntity>(entityName: "WorkTypeEntity")
            ).count == 2
        )
    }

    @Test("Rename обновляет только имя существующего WorkType и сохраняет историю выплат")
    func renamesWorkTypeInPlaceAcrossNewCoreDataStack() async throws {
        let storeURL = try makeTemporaryStoreURL()
        var stacks: [CoreDataStack] = []
        defer { removeTemporaryStoreDirectory(for: storeURL, stacks: stacks) }

        let originalJob = try makeRenameJob()
        let target = try #require(originalJob.workType(id: renameTargetID))
        let other = try #require(originalJob.workType(id: renameOtherID))
        let timeZone = try #require(TimeZone(identifier: originalJob.timeZoneIdentifier))
        let beforeDate = try LocalDate(year: 2026, month: 1, day: 31)
        let afterDate = try LocalDate(year: 2026, month: 2, day: 2)
        let beforeStart = try beforeDate.startOfDay(in: timeZone).addingTimeInterval(9 * 60 * 60)
        let afterStart = try afterDate.startOfDay(in: timeZone).addingTimeInterval(9 * 60 * 60)
        let beforeShift = try Shift(
            jobID: originalJob.id,
            workTypeID: renameTargetID,
            start: beforeStart,
            end: beforeStart.addingTimeInterval(2 * 60 * 60)
        )
        let afterShift = try Shift(
            jobID: originalJob.id,
            workTypeID: renameTargetID,
            start: afterStart,
            end: afterStart.addingTimeInterval(2 * 60 * 60)
        )
        let beforeRate = try originalJob.applicablePayRate(for: beforeShift)
        let afterRate = try originalJob.applicablePayRate(for: afterShift)
        let beforePay = try originalJob.basePay(for: beforeShift)
        let afterPay = try originalJob.basePay(for: afterShift)
        let beforeGross = try originalJob.expectedGross(
            for: .perShift(shiftID: beforeShift.id), from: [beforeShift, afterShift]
        )
        let afterGross = try originalJob.expectedGross(
            for: .perShift(shiftID: afterShift.id), from: [beforeShift, afterShift]
        )
        #expect(beforeRate.id == renameInitialRateID)
        #expect(afterRate.id == renameDatedRateID)
        #expect(beforePay == 200)
        #expect(afterPay == 250)

        let stackA = try await CoreDataStack.load(storeURL: storeURL)
        stacks.append(stackA)
        let storage = JobStorage(stack: stackA)
        try storage.save(originalJob)
        let context = stackA.viewContext
        let storedJob = try #require(try context.fetch(
            NSFetchRequest<JobEntity>(entityName: "JobEntity")
        ).first)
        let workTypesBefore = try context.fetch(
            NSFetchRequest<WorkTypeEntity>(entityName: "WorkTypeEntity")
        )
        let targetBefore = try #require(workTypesBefore.first { $0.id == renameTargetID })
        let otherBefore = try #require(workTypesBefore.first { $0.id == renameOtherID })
        let jobObjectID = storedJob.objectID
        let targetObjectID = targetBefore.objectID
        let otherObjectID = otherBefore.objectID
        let rateStatesBefore = storedRateStates(try context.fetch(
            NSFetchRequest<PayRateV7Entity>(entityName: "PayRateEntity")
        ))
        #expect(rateStatesBefore.count == 3)
        #expect(Set(rateStatesBefore.keys) == Set([
            renameInitialRateID, renameDatedRateID, renameOtherRateID
        ]))

        let renamedJob = try storage.renameWorkType(id: renameTargetID, to: "  Senior Lectures \n", inJobID: originalJob.id)

        #expect(renamedJob.id == originalJob.id)
        #expect(renamedJob.currencyCode == originalJob.currencyCode)
        #expect(renamedJob.timeZoneIdentifier == originalJob.timeZoneIdentifier)
        #expect(renamedJob.payCalculationCycle == originalJob.payCalculationCycle)
        #expect(renamedJob.createdAt == originalJob.createdAt)
        #expect(renamedJob.workTypes.map(\.id) == originalJob.workTypes.map(\.id))
        #expect(renamedJob.workType(id: renameTargetID)?.name == "Senior Lectures")
        #expect(renamedJob.workType(id: renameTargetID)?.basePayBasis == target.basePayBasis)
        #expect(renamedJob.workType(id: renameTargetID)?.payRates == target.payRates)
        #expect(renamedJob.workType(id: renameOtherID) == other)
        #expect(try renamedJob.applicablePayRate(for: beforeShift) == beforeRate)
        #expect(try renamedJob.applicablePayRate(for: afterShift) == afterRate)
        #expect(try renamedJob.basePay(for: beforeShift) == beforePay)
        #expect(try renamedJob.basePay(for: afterShift) == afterPay)
        #expect(try renamedJob.expectedGross(
            for: .perShift(shiftID: beforeShift.id), from: [beforeShift, afterShift]
        ) == beforeGross)
        #expect(try renamedJob.expectedGross(
            for: .perShift(shiftID: afterShift.id), from: [beforeShift, afterShift]
        ) == afterGross)

        let jobsAfter = try context.fetch(NSFetchRequest<JobEntity>(entityName: "JobEntity"))
        let workTypesAfter = try context.fetch(
            NSFetchRequest<WorkTypeEntity>(entityName: "WorkTypeEntity")
        )
        let targetAfter = try #require(workTypesAfter.first { $0.id == renameTargetID })
        let otherAfter = try #require(workTypesAfter.first { $0.id == renameOtherID })
        let rateStatesAfter = storedRateStates(try context.fetch(
            NSFetchRequest<PayRateV7Entity>(entityName: "PayRateEntity")
        ))
        #expect(jobsAfter.count == 1)
        #expect(workTypesAfter.count == 2)
        #expect(jobsAfter.first?.objectID == jobObjectID)
        #expect(storedJob.id == originalJob.id)
        #expect(storedJob.currencyCode == originalJob.currencyCode)
        #expect(storedJob.timeZoneIdentifier == originalJob.timeZoneIdentifier)
        #expect(storedJob.createdAt == originalJob.createdAt)
        #expect(storedJob.payPeriodKind == "perShift")
        #expect(storedJob.payPeriodAnchorDate == nil)
        #expect(storedJob.basePayKind == nil)
        #expect(targetAfter.objectID == targetObjectID)
        #expect(targetAfter.name == "Senior Lectures")
        #expect(targetAfter.basePayKind == "hourly")
        #expect(targetAfter.job.objectID == jobObjectID)
        #expect(otherAfter.objectID == otherObjectID)
        #expect(otherAfter.name == other.name)
        #expect(otherAfter.basePayKind == "fixedPerShift")
        #expect(otherAfter.job.objectID == jobObjectID)
        #expect(rateStatesAfter == rateStatesBefore)
        #expect(rateStatesAfter[renameInitialRateID]?.amount == 100)
        #expect(rateStatesAfter[renameInitialRateID]?.effectiveFrom == nil)
        #expect(rateStatesAfter[renameDatedRateID]?.amount == 125)
        let expectedDatedRateDate = try LocalDate(
            year: 2026, month: 2, day: 1
        ).startOfDay(in: timeZone)
        #expect(rateStatesAfter[renameDatedRateID]?.effectiveFrom == expectedDatedRateDate)
        #expect(rateStatesAfter[renameOtherRateID]?.amount == 500)
        #expect(context.hasChanges == false)

        try close(stackA)
        let stackB = try await CoreDataStack.load(storeURL: storeURL)
        stacks.append(stackB)
        let restoredJob = try #require(try JobStorage(stack: stackB).load())
        #expect(restoredJob == renamedJob)
        #expect(restoredJob.workType(id: renameTargetID)?.name == "Senior Lectures")
    }

    @Test("Archive updates one WorkType in place and survives SQLite reopen")
    func archivesWorkTypeInPlaceAcrossNewCoreDataStack() async throws {
        let storeURL = try makeTemporaryStoreURL()
        var stacks: [CoreDataStack] = []
        defer { removeTemporaryStoreDirectory(for: storeURL, stacks: stacks) }

        let originalJob = try makeRenameJob()
        let target = try #require(originalJob.workType(id: renameTargetID))
        let other = try #require(originalJob.workType(id: renameOtherID))
        let timeZone = try #require(TimeZone(identifier: originalJob.timeZoneIdentifier))
        let shiftDate = try LocalDate(year: 2026, month: 2, day: 2)
        let shiftStart = try shiftDate.startOfDay(in: timeZone)
            .addingTimeInterval(9 * 60 * 60)
        let shift = try Shift(
            id: UUID(uuid: (0x79, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 8)),
            jobID: originalJob.id,
            workTypeID: renameTargetID,
            start: shiftStart,
            end: shiftStart.addingTimeInterval(2 * 60 * 60)
        )
        let originalRate = try originalJob.applicablePayRate(for: shift)
        let originalBasePay = try originalJob.basePay(for: shift)
        let originalGross = try originalJob.expectedGross(
            for: .perShift(shiftID: shift.id),
            from: [shift]
        )

        let stackA = try await CoreDataStack.load(storeURL: storeURL)
        stacks.append(stackA)
        let storage = JobStorage(stack: stackA)
        try storage.save(originalJob)
        try ShiftStorage(stack: stackA).save(shift, forJobID: shift.jobID)

        let context = stackA.viewContext
        let storedJobBefore = try #require(try context.fetch(
            NSFetchRequest<JobEntity>(entityName: "JobEntity")
        ).first)
        let workTypesBefore = try context.fetch(
            NSFetchRequest<WorkTypeEntity>(entityName: "WorkTypeEntity")
        )
        let targetBefore = try #require(workTypesBefore.first { $0.id == renameTargetID })
        let otherBefore = try #require(workTypesBefore.first { $0.id == renameOtherID })
        let storedShiftBefore = try #require(try context.fetch(
            NSFetchRequest<ShiftEntity>(entityName: "ShiftEntity")
        ).first)
        let jobObjectID = storedJobBefore.objectID
        let targetObjectID = targetBefore.objectID
        let otherObjectID = otherBefore.objectID
        let shiftObjectID = storedShiftBefore.objectID
        let rateStatesBefore = storedRateStates(try context.fetch(
            NSFetchRequest<PayRateV7Entity>(entityName: "PayRateEntity")
        ))

        let archivedJob = try storage.archiveWorkType(id: renameTargetID, inJobID: renameJobID)

        let archivedTarget = try #require(archivedJob.workType(id: renameTargetID))
        #expect(archivedJob.id == originalJob.id)
        #expect(archivedJob.currencyCode == originalJob.currencyCode)
        #expect(archivedJob.timeZoneIdentifier == originalJob.timeZoneIdentifier)
        #expect(archivedJob.payCalculationCycle == originalJob.payCalculationCycle)
        #expect(archivedJob.createdAt == originalJob.createdAt)
        #expect(archivedTarget.id == target.id)
        #expect(archivedTarget.name == target.name)
        #expect(archivedTarget.basePayBasis == target.basePayBasis)
        #expect(archivedTarget.payRates == target.payRates)
        #expect(archivedTarget.isArchived)
        #expect(archivedJob.workType(id: renameOtherID) == other)
        #expect(originalJob.workType(id: renameTargetID)?.isArchived == false)
        #expect(try archivedJob.applicablePayRate(for: shift) == originalRate)
        #expect(try archivedJob.basePay(for: shift) == originalBasePay)
        #expect(try archivedJob.expectedGross(
            for: .perShift(shiftID: shift.id),
            from: [shift]
        ) == originalGross)

        let storedJobAfter = try #require(try context.fetch(
            NSFetchRequest<JobEntity>(entityName: "JobEntity")
        ).first)
        let workTypesAfter = try context.fetch(
            NSFetchRequest<WorkTypeEntity>(entityName: "WorkTypeEntity")
        )
        let targetAfter = try #require(workTypesAfter.first { $0.id == renameTargetID })
        let otherAfter = try #require(workTypesAfter.first { $0.id == renameOtherID })
        let storedShiftAfter = try #require(try context.fetch(
            NSFetchRequest<ShiftEntity>(entityName: "ShiftEntity")
        ).first)
        #expect(storedJobAfter.objectID == jobObjectID)
        #expect(targetAfter.objectID == targetObjectID)
        #expect(otherAfter.objectID == otherObjectID)
        #expect(targetAfter.isArchived)
        #expect(otherAfter.isArchived == false)
        #expect(storedShiftAfter.objectID == shiftObjectID)
        #expect(storedShiftAfter.workType?.objectID == targetObjectID)
        #expect(storedShiftAfter.job?.objectID == jobObjectID)
        #expect(storedRateStates(try context.fetch(
            NSFetchRequest<PayRateV7Entity>(entityName: "PayRateEntity")
        )) == rateStatesBefore)
        #expect(context.hasChanges == false)

        try close(stackA)
        let stackB = try await CoreDataStack.load(storeURL: storeURL)
        stacks.append(stackB)
        let restoredJob = try #require(try JobStorage(stack: stackB).load())
        let restoredShifts = try ShiftStorage(stack: stackB).loadAll(forJobID: originalJob.id)
        #expect(restoredJob == archivedJob)
        #expect(restoredJob.workType(id: renameTargetID)?.isArchived == true)
        #expect(restoredShifts == [shift])
        #expect(try restoredJob.basePay(for: shift) == originalBasePay)
        #expect(try restoredJob.expectedGross(
            for: .perShift(shiftID: shift.id),
            from: restoredShifts
        ) == originalGross)
    }

    @Test("Invalid archive operations leave the persisted Job unchanged")
    func invalidArchivesDoNotMutatePersistedJob() async throws {
        let storeURL = try makeTemporaryStoreURL()
        var stacks: [CoreDataStack] = []
        defer { removeTemporaryStoreDirectory(for: storeURL, stacks: stacks) }

        let originalJob = try makeRenameJob()
        let stack = try await CoreDataStack.load(storeURL: storeURL)
        stacks.append(stack)
        let storage = JobStorage(stack: stack)
        try storage.save(originalJob)
        let context = stack.viewContext
        let unknownID = UUID(uuid: (0x79, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 9))
        let objectIDsBefore = try context.fetch(
            NSFetchRequest<WorkTypeEntity>(entityName: "WorkTypeEntity")
        ).reduce(into: [UUID: NSManagedObjectID]()) { result, entity in
            result[entity.id] = entity.objectID
        }
        let rateStatesBefore = storedRateStates(try context.fetch(
            NSFetchRequest<PayRateV7Entity>(entityName: "PayRateEntity")
        ))

        do {
            _ = try storage.archiveWorkType(id: unknownID, inJobID: renameJobID)
            Issue.record("Unknown WorkType archive was accepted")
        } catch JobStorageError.workTypeNotFound(let workTypeID) {
            #expect(workTypeID == unknownID)
        }
        #expect(try storage.load() == originalJob)
        #expect(context.hasChanges == false)

        let archivedJob = try storage.archiveWorkType(id: renameTargetID, inJobID: renameJobID)
        do {
            _ = try storage.archiveWorkType(id: renameTargetID, inJobID: renameJobID)
            Issue.record("Repeated WorkType archive was accepted")
        } catch JobStorageError.workTypeAlreadyArchived(let workTypeID) {
            #expect(workTypeID == renameTargetID)
        }

        let workTypesAfter = try context.fetch(
            NSFetchRequest<WorkTypeEntity>(entityName: "WorkTypeEntity")
        )
        #expect(try storage.load() == archivedJob)
        #expect(workTypesAfter.first { $0.id == renameTargetID }?.isArchived == true)
        #expect(workTypesAfter.first { $0.id == renameOtherID }?.isArchived == false)
        #expect(Dictionary(uniqueKeysWithValues: workTypesAfter.map { ($0.id, $0.objectID) }) == objectIDsBefore)
        #expect(storedRateStates(try context.fetch(
            NSFetchRequest<PayRateV7Entity>(entityName: "PayRateEntity")
        )) == rateStatesBefore)
        #expect(context.hasChanges == false)
    }

    @Test("Archiving a WorkType in an empty store returns jobNotFound")
    func archiveInEmptyStoreReturnsJobNotFound() async throws {
        let storeURL = try makeTemporaryStoreURL()
        var stacks: [CoreDataStack] = []
        defer { removeTemporaryStoreDirectory(for: storeURL, stacks: stacks) }

        let stack = try await CoreDataStack.load(storeURL: storeURL)
        stacks.append(stack)

        do {
            _ = try JobStorage(stack: stack).archiveWorkType(id: renameTargetID, inJobID: renameJobID)
            Issue.record("WorkType archive without a persisted Job was accepted")
        } catch JobStorageError.jobNotFound(let jobID) {
            #expect(jobID == renameJobID)
        }

        #expect(try stack.viewContext.fetch(
            NSFetchRequest<JobEntity>(entityName: "JobEntity")
        ).isEmpty)
        #expect(try stack.viewContext.fetch(
            NSFetchRequest<WorkTypeEntity>(entityName: "WorkTypeEntity")
        ).isEmpty)
        #expect(stack.viewContext.hasChanges == false)
    }

    @Test("Dated rate addition inserts one rate and survives SQLite reopen")
    func addsDatedPayRateAcrossNewCoreDataStack() async throws {
        let storeURL = try makeTemporaryStoreURL()
        var stacks: [CoreDataStack] = []
        defer { removeTemporaryStoreDirectory(for: storeURL, stacks: stacks) }

        let original = try makeRenameJob()
        let targetBefore = try #require(original.workType(id: renameTargetID))
        let otherBefore = try #require(original.workType(id: renameOtherID))
        let timeZone = try #require(TimeZone(identifier: original.timeZoneIdentifier))
        let effectiveDate = try LocalDate(year: 2026, month: 3, day: 1)
        let added = try PayRate(id: addedRateID, amount: 150, effectiveFrom: effectiveDate)
        let beforeDate = try LocalDate(year: 2026, month: 2, day: 28)
        let beforeStart = try beforeDate.startOfDay(in: timeZone).addingTimeInterval(9 * 60 * 60)
        let afterStart = try effectiveDate.startOfDay(in: timeZone).addingTimeInterval(9 * 60 * 60)
        let beforeShift = try Shift(
            jobID: original.id,
            workTypeID: renameTargetID,
            start: beforeStart,
            end: beforeStart.addingTimeInterval(2 * 60 * 60)
        )
        let afterShift = try Shift(
            jobID: original.id,
            workTypeID: renameTargetID,
            start: afterStart,
            end: afterStart.addingTimeInterval(2 * 60 * 60)
        )
        let beforeRate = try original.applicablePayRate(for: beforeShift)
        let beforePay = try original.basePay(for: beforeShift)
        let beforeGross = try original.expectedGross(
            for: .perShift(shiftID: beforeShift.id), from: [beforeShift, afterShift]
        )

        let stackA = try await CoreDataStack.load(storeURL: storeURL)
        stacks.append(stackA)
        let storage = JobStorage(stack: stackA)
        try storage.save(original)
        let context = stackA.viewContext
        let jobEntity = try #require(try context.fetch(
            NSFetchRequest<JobEntity>(entityName: "JobEntity")
        ).first)
        let workTypes = try context.fetch(
            NSFetchRequest<WorkTypeEntity>(entityName: "WorkTypeEntity")
        )
        let targetEntity = try #require(workTypes.first { $0.id == renameTargetID })
        let otherEntity = try #require(workTypes.first { $0.id == renameOtherID })
        let jobObjectID = jobEntity.objectID
        let targetObjectID = targetEntity.objectID
        let otherObjectID = otherEntity.objectID
        let rateStatesBefore = storedRateStates(try context.fetch(
            NSFetchRequest<PayRateV7Entity>(entityName: "PayRateEntity")
        ))

        let updated = try storage.addPayRate(added, toWorkTypeID: renameTargetID, inJobID: renameJobID)

        #expect(updated.id == original.id)
        #expect(updated.currencyCode == original.currencyCode)
        #expect(updated.timeZoneIdentifier == original.timeZoneIdentifier)
        #expect(updated.payCalculationCycle == original.payCalculationCycle)
        #expect(updated.createdAt == original.createdAt)
        #expect(updated.workType(id: renameOtherID) == otherBefore)
        #expect(updated.workType(id: renameTargetID)?.id == targetBefore.id)
        #expect(updated.workType(id: renameTargetID)?.name == targetBefore.name)
        #expect(updated.workType(id: renameTargetID)?.basePayBasis == targetBefore.basePayBasis)
        #expect(updated.workType(id: renameTargetID)?.payRates == targetBefore.payRates + [added])
        #expect(try updated.applicablePayRate(for: beforeShift) == beforeRate)
        #expect(try updated.basePay(for: beforeShift) == beforePay)
        #expect(try updated.expectedGross(
            for: .perShift(shiftID: beforeShift.id), from: [beforeShift, afterShift]
        ) == beforeGross)
        #expect(try updated.applicablePayRate(for: afterShift) == added)
        #expect(try updated.basePay(for: afterShift) == 300)
        #expect(try updated.expectedGross(
            for: .perShift(shiftID: afterShift.id), from: [beforeShift, afterShift]
        ) == 300)

        let jobsAfter = try context.fetch(NSFetchRequest<JobEntity>(entityName: "JobEntity"))
        let workTypesAfter = try context.fetch(
            NSFetchRequest<WorkTypeEntity>(entityName: "WorkTypeEntity")
        )
        let ratesAfter = try context.fetch(NSFetchRequest<PayRateV7Entity>(entityName: "PayRateEntity"))
        let rateStatesAfter = storedRateStates(ratesAfter)
        #expect(jobsAfter.count == 1)
        #expect(jobsAfter.first?.objectID == jobObjectID)
        #expect(workTypesAfter.count == 2)
        #expect(workTypesAfter.first { $0.id == renameTargetID }?.objectID == targetObjectID)
        #expect(workTypesAfter.first { $0.id == renameOtherID }?.objectID == otherObjectID)
        #expect(ratesAfter.count == rateStatesBefore.count + 1)
        for (id, state) in rateStatesBefore {
            #expect(rateStatesAfter[id] == state)
        }
        let addedState = try #require(rateStatesAfter[addedRateID])
        #expect(addedState.amount == 150)
        #expect(addedState.effectiveFrom == (try effectiveDate.startOfDay(in: timeZone)))
        #expect(addedState.jobID == original.id)
        #expect(addedState.workTypeID == renameTargetID)
        #expect(context.hasChanges == false)

        try close(stackA)
        let stackB = try await CoreDataStack.load(storeURL: storeURL)
        stacks.append(stackB)
        let restored = try #require(try JobStorage(stack: stackB).load())
        #expect(restored == updated)
        #expect(try restored.applicablePayRate(for: beforeShift) == beforeRate)
        #expect(try restored.applicablePayRate(for: afterShift) == added)
    }

    @Test("Invalid dated rate additions leave persisted Job unchanged")
    func rejectsInvalidPayRateAdditionsWithoutMutation() async throws {
        let storeURL = try makeTemporaryStoreURL()
        var stacks: [CoreDataStack] = []
        defer { removeTemporaryStoreDirectory(for: storeURL, stacks: stacks) }

        let original = try makeRenameJob()
        let stack = try await CoreDataStack.load(storeURL: storeURL)
        stacks.append(stack)
        let storage = JobStorage(stack: stack)
        try storage.save(original)
        let context = stack.viewContext
        let rateStatesBefore = storedRateStates(try context.fetch(
            NSFetchRequest<PayRateV7Entity>(entityName: "PayRateEntity")
        ))
        let duplicateDate = try PayRate(
            id: addedRateID,
            amount: 150,
            effectiveFrom: LocalDate(year: 2026, month: 2, day: 1)
        )
        let duplicateID = try PayRate(
            id: renameDatedRateID,
            amount: 150,
            effectiveFrom: LocalDate(year: 2026, month: 3, day: 1)
        )
        let initial = try PayRate(id: addedRateID, amount: 150, effectiveFrom: nil)
        let valid = try PayRate(
            id: addedRateID,
            amount: 150,
            effectiveFrom: LocalDate(year: 2026, month: 3, day: 1)
        )
        let unknownID = UUID(uuid: (0x79, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 9))

        var rejectedDuplicateDate = false
        do {
            _ = try storage.addPayRate(duplicateDate, toWorkTypeID: renameTargetID, inJobID: renameJobID)
            Issue.record("Duplicate effective date was accepted")
        } catch JobStorageError.invalidPayRateChange(
            underlying: .invalidHistory(.duplicatePayRateEffectiveFrom)
        ) {
            rejectedDuplicateDate = true
        } catch {
            Issue.record("Duplicate effective date returned an unexpected error")
        }
        var rejectedDuplicateID = false
        do {
            _ = try storage.addPayRate(duplicateID, toWorkTypeID: renameTargetID, inJobID: renameJobID)
            Issue.record("Duplicate PayRate ID was accepted")
        } catch JobStorageError.invalidPayRateChange(
            underlying: .invalidHistory(.duplicatePayRateID)
        ) {
            rejectedDuplicateID = true
        } catch {
            Issue.record("Duplicate PayRate ID returned an unexpected error")
        }
        var rejectedInitial = false
        do {
            _ = try storage.addPayRate(initial, toWorkTypeID: renameTargetID, inJobID: renameJobID)
            Issue.record("Another initial PayRate was accepted")
        } catch JobStorageError.invalidPayRateChange(underlying: .initialPayRateNotAllowed) {
            rejectedInitial = true
        } catch {
            Issue.record("Initial PayRate addition returned an unexpected error")
        }
        var rejectedUnknownID = false
        do {
            _ = try storage.addPayRate(valid, toWorkTypeID: unknownID, inJobID: renameJobID)
            Issue.record("Unknown WorkType ID was accepted")
        } catch JobStorageError.workTypeNotFound(workTypeID: let receivedID) {
            #expect(receivedID == unknownID)
            rejectedUnknownID = true
        } catch {
            Issue.record("Unknown WorkType ID returned an unexpected error")
        }

        #expect(rejectedDuplicateDate)
        #expect(rejectedDuplicateID)
        #expect(rejectedInitial)
        #expect(rejectedUnknownID)
        #expect(try storage.load() == original)
        #expect(storedRateStates(try context.fetch(
            NSFetchRequest<PayRateV7Entity>(entityName: "PayRateEntity")
        )) == rateStatesBefore)
        #expect(context.hasChanges == false)
    }

    @Test("Adding a rate to an empty store returns jobNotFound without insertion")
    func rejectsPayRateAdditionWhenNoJobExists() async throws {
        let storeURL = try makeTemporaryStoreURL()
        var stacks: [CoreDataStack] = []
        defer { removeTemporaryStoreDirectory(for: storeURL, stacks: stacks) }
        let stack = try await CoreDataStack.load(storeURL: storeURL)
        stacks.append(stack)
        let context = stack.viewContext
        let rate = try PayRate(
            id: addedRateID,
            amount: 150,
            effectiveFrom: LocalDate(year: 2026, month: 3, day: 1)
        )

        var rejectedMissingJob = false
        do {
            _ = try JobStorage(stack: stack).addPayRate(rate, toWorkTypeID: renameTargetID, inJobID: renameJobID)
            Issue.record("Rate addition succeeded without a Job")
        } catch JobStorageError.jobNotFound(let jobID) {
            #expect(jobID == renameJobID)
            rejectedMissingJob = true
        } catch {
            Issue.record("Empty store returned an unexpected error")
        }
        #expect(rejectedMissingJob)
        #expect(try context.fetch(NSFetchRequest<JobEntity>(entityName: "JobEntity")).isEmpty)
        #expect(try context.fetch(NSFetchRequest<WorkTypeEntity>(entityName: "WorkTypeEntity")).isEmpty)
        #expect(try context.fetch(NSFetchRequest<PayRateV7Entity>(entityName: "PayRateEntity")).isEmpty)
        #expect(context.hasChanges == false)
    }

    @Test("Blank rename leaves persisted Job and managed objects unchanged")
    func rejectsBlankWorkTypeRenameWithoutMutation() async throws {
        let storeURL = try makeTemporaryStoreURL()
        var stacks: [CoreDataStack] = []
        defer { removeTemporaryStoreDirectory(for: storeURL, stacks: stacks) }

        let originalJob = try makeRenameJob()
        let stackA = try await CoreDataStack.load(storeURL: storeURL)
        stacks.append(stackA)
        let storage = JobStorage(stack: stackA)
        try storage.save(originalJob)
        let context = stackA.viewContext
        let target = try #require(try context.fetch(
            NSFetchRequest<WorkTypeEntity>(entityName: "WorkTypeEntity")
        ).first { $0.id == renameTargetID })
        let targetObjectID = target.objectID
        let originalName = target.name
        let rateStatesBefore = storedRateStates(try context.fetch(
            NSFetchRequest<PayRateV7Entity>(entityName: "PayRateEntity")
        ))

        var receivedExpectedError = false
        do {
            _ = try storage.renameWorkType(id: renameTargetID, to: " \n\t ", inJobID: renameJobID)
            Issue.record("Blank WorkType name was persisted")
        } catch JobStorageError.invalidWorkTypeName(underlying: .empty) {
            receivedExpectedError = true
        } catch {
            Issue.record("Blank WorkType name returned an unexpected error")
        }

        #expect(receivedExpectedError)
        #expect(try storage.load() == originalJob)
        #expect(target.objectID == targetObjectID)
        #expect(target.name == originalName)
        #expect(storedRateStates(try context.fetch(
            NSFetchRequest<PayRateV7Entity>(entityName: "PayRateEntity")
        )) == rateStatesBefore)
        #expect(context.hasChanges == false)

        try close(stackA)
        let stackB = try await CoreDataStack.load(storeURL: storeURL)
        stacks.append(stackB)
        #expect(try JobStorage(stack: stackB).load() == originalJob)
    }

    @Test("Unknown WorkType ID rejects rename without persisted mutation")
    func rejectsUnknownWorkTypeRenameWithoutMutation() async throws {
        let storeURL = try makeTemporaryStoreURL()
        var stacks: [CoreDataStack] = []
        defer { removeTemporaryStoreDirectory(for: storeURL, stacks: stacks) }

        let originalJob = try makeRenameJob()
        let unknownID = UUID(uuid: (0x79, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 9))
        let stack = try await CoreDataStack.load(storeURL: storeURL)
        stacks.append(stack)
        let storage = JobStorage(stack: stack)
        try storage.save(originalJob)
        let context = stack.viewContext
        let jobCount = try context.fetch(NSFetchRequest<JobEntity>(entityName: "JobEntity")).count
        let workTypeCount = try context.fetch(
            NSFetchRequest<WorkTypeEntity>(entityName: "WorkTypeEntity")
        ).count
        let rateStatesBefore = storedRateStates(try context.fetch(
            NSFetchRequest<PayRateV7Entity>(entityName: "PayRateEntity")
        ))

        var receivedExpectedError = false
        do {
            _ = try storage.renameWorkType(id: unknownID, to: "New Name", inJobID: renameJobID)
            Issue.record("Unknown WorkType ID was renamed")
        } catch JobStorageError.workTypeNotFound(workTypeID: let receivedID) {
            #expect(receivedID == unknownID)
            receivedExpectedError = true
        } catch {
            Issue.record("Unknown WorkType ID returned an unexpected error")
        }

        #expect(receivedExpectedError)
        #expect(try storage.load() == originalJob)
        #expect(try context.fetch(NSFetchRequest<JobEntity>(entityName: "JobEntity")).count == jobCount)
        #expect(try context.fetch(
            NSFetchRequest<WorkTypeEntity>(entityName: "WorkTypeEntity")
        ).count == workTypeCount)
        #expect(storedRateStates(try context.fetch(
            NSFetchRequest<PayRateV7Entity>(entityName: "PayRateEntity")
        )) == rateStatesBefore)
        #expect(context.hasChanges == false)
    }

    @Test("Rename in an empty store returns jobNotFound without creating entities")
    func rejectsWorkTypeRenameWhenNoJobExists() async throws {
        let storeURL = try makeTemporaryStoreURL()
        var stacks: [CoreDataStack] = []
        defer { removeTemporaryStoreDirectory(for: storeURL, stacks: stacks) }

        let stack = try await CoreDataStack.load(storeURL: storeURL)
        stacks.append(stack)
        let context = stack.viewContext

        var receivedExpectedError = false
        do {
            _ = try JobStorage(stack: stack).renameWorkType(id: renameTargetID, to: "Lectures", inJobID: renameJobID)
            Issue.record("WorkType rename succeeded without a persisted Job")
        } catch JobStorageError.jobNotFound(let jobID) {
            #expect(jobID == renameJobID)
            receivedExpectedError = true
        } catch {
            Issue.record("Empty store returned an unexpected rename error")
        }

        #expect(receivedExpectedError)
        #expect(try context.fetch(NSFetchRequest<JobEntity>(entityName: "JobEntity")).isEmpty)
        #expect(try context.fetch(
            NSFetchRequest<WorkTypeEntity>(entityName: "WorkTypeEntity")
        ).isEmpty)
        #expect(try context.fetch(
            NSFetchRequest<PayRateV7Entity>(entityName: "PayRateEntity")
        ).isEmpty)
        #expect(context.hasChanges == false)
    }

    @Test("Scoped rename selects the requested Job while startup rejects multiple Jobs")
    func renamesWorkTypeWithMultipleJobs() async throws {
        let storeURL = try makeTemporaryStoreURL()
        var stacks: [CoreDataStack] = []
        defer { removeTemporaryStoreDirectory(for: storeURL, stacks: stacks) }

        let stack = try await CoreDataStack.load(storeURL: storeURL)
        stacks.append(stack)
        let context = stack.viewContext
        try insertPersistedJob(
            id: renameJobID,
            payRateID: renameInitialRateID,
            payRateEffectiveFrom: nil,
            payPeriodKind: "perShift",
            payPeriodAnchorDate: nil,
            in: context
        )
        try insertPersistedJob(
            id: renameOtherID,
            payRateID: renameOtherRateID,
            payRateEffectiveFrom: nil,
            payPeriodKind: "perShift",
            payPeriodAnchorDate: nil,
            in: context
        )
        try context.save()

        let storage = JobStorage(stack: stack)
        let otherBefore = try storage.load(forJobID: renameOtherID)
        let updated = try storage.renameWorkType(id: renameJobID, to: "New Name", inJobID: renameJobID)
        #expect(updated.workType(id: renameJobID)?.name == "New Name")
        #expect(try storage.load(forJobID: renameOtherID) == otherBefore)
        var receivedExpectedError = false
        do {
            _ = try storage.load()
            Issue.record("Startup load accepted multiple persisted Jobs")
        } catch JobStorageError.multipleJobsFound {
            receivedExpectedError = true
        } catch {
            Issue.record("Multiple Jobs returned an unexpected rename error")
        }

        #expect(receivedExpectedError)
        #expect(try context.fetch(NSFetchRequest<JobEntity>(entityName: "JobEntity")).count == 2)
        #expect(context.hasChanges == false)
    }

    @Test("WorkType добавляется к существующему Job и восстанавливается новым stack")
    func addsWorkTypeToPersistedJobAcrossNewCoreDataStack() async throws {
        let storeURL = try makeTemporaryStoreURL()
        var stacks: [CoreDataStack] = []
        defer { removeTemporaryStoreDirectory(for: storeURL, stacks: stacks) }

        let jobID = UUID(uuid: (0x71, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1))
        let lecturesID = UUID(uuid: (0x71, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 2))
        let examsID = UUID(uuid: (0x71, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 3))
        let lecturesInitialRateID = UUID(uuid: (0x71, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 4))
        let lecturesDatedRateID = UUID(uuid: (0x71, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 5))
        let examsInitialRateID = UUID(uuid: (0x71, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 6))
        let examsDatedRateID = UUID(uuid: (0x71, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 7))
        let lecturesEffectiveFrom = try LocalDate(year: 2026, month: 2, day: 1)
        let examsEffectiveFrom = try LocalDate(year: 2026, month: 3, day: 1)
        let lectures = WorkType(
            id: lecturesID,
            name: "Lectures",
            basePayBasis: .hourly,
            payRateHistory: try PayRateHistory(
                payRates: [
                    try PayRate(id: lecturesInitialRateID, amount: 100, effectiveFrom: nil),
                    try PayRate(
                        id: lecturesDatedRateID,
                        amount: 125,
                        effectiveFrom: lecturesEffectiveFrom
                    )
                ]
            )
        )
        let exams = WorkType(
            id: examsID,
            name: "Exams",
            basePayBasis: .fixedPerShift,
            payRateHistory: try PayRateHistory(
                payRates: [
                    try PayRate(id: examsInitialRateID, amount: 500, effectiveFrom: nil),
                    try PayRate(
                        id: examsDatedRateID,
                        amount: 650,
                        effectiveFrom: examsEffectiveFrom
                    )
                ]
            )
        )
        let originalJob = try Job(
            id: jobID,
            currencyCode: "EUR",
            timeZoneIdentifier: "Europe/Stockholm",
            payCalculationCycle: .perShift,
            workTypes: [lectures],
            createdAt: Date(timeIntervalSinceReferenceDate: 700_000)
        )

        let stackA = try await CoreDataStack.load(storeURL: storeURL)
        stacks.append(stackA)
        let storageA = JobStorage(stack: stackA)
        try storageA.save(originalJob)

        let originalPersistedWorkType = try #require(
            try stackA.viewContext.fetch(
                NSFetchRequest<WorkTypeEntity>(entityName: "WorkTypeEntity")
            ).first
        )
        let originalPersistedPayRates = try stackA.viewContext.fetch(
            NSFetchRequest<PayRateV7Entity>(entityName: "PayRateEntity")
        )
        let originalWorkTypeObjectID = originalPersistedWorkType.objectID
        let originalPayRateObjectIDs = Set(originalPersistedPayRates.map(\.objectID))

        let updatedJob = try storageA.addWorkType(exams, toJobID: jobID)

        #expect(updatedJob.id == originalJob.id)
        #expect(updatedJob.currencyCode == originalJob.currencyCode)
        #expect(updatedJob.timeZoneIdentifier == originalJob.timeZoneIdentifier)
        #expect(updatedJob.payCalculationCycle == originalJob.payCalculationCycle)
        #expect(updatedJob.createdAt == originalJob.createdAt)
        #expect(updatedJob.workTypes.count == 2)
        #expect(updatedJob.workType(id: lecturesID) == lectures)
        #expect(updatedJob.workType(id: examsID) == exams)

        let persistedJobs = try stackA.viewContext.fetch(
            NSFetchRequest<JobEntity>(entityName: "JobEntity")
        )
        let persistedWorkTypes = try stackA.viewContext.fetch(
            NSFetchRequest<WorkTypeEntity>(entityName: "WorkTypeEntity")
        )
        let persistedPayRates = try stackA.viewContext.fetch(
            NSFetchRequest<PayRateV7Entity>(entityName: "PayRateEntity")
        )
        let persistedJob = try #require(persistedJobs.first)
        let persistedLectures = try #require(
            persistedWorkTypes.first { $0.id == lecturesID }
        )
        let persistedExams = try #require(
            persistedWorkTypes.first { $0.id == examsID }
        )
        let persistedLecturesInitialRate = try #require(
            persistedPayRates.first { $0.id == lecturesInitialRateID }
        )
        let persistedLecturesDatedRate = try #require(
            persistedPayRates.first { $0.id == lecturesDatedRateID }
        )
        let persistedExamsInitialRate = try #require(
            persistedPayRates.first { $0.id == examsInitialRateID }
        )
        let persistedExamsDatedRate = try #require(
            persistedPayRates.first { $0.id == examsDatedRateID }
        )
        let timeZone = try #require(TimeZone(identifier: originalJob.timeZoneIdentifier))
        let persistedLecturesEffectiveFrom = try lecturesEffectiveFrom.startOfDay(in: timeZone)
        let persistedExamsEffectiveFrom = try examsEffectiveFrom.startOfDay(in: timeZone)
        #expect(persistedLectures.objectID == originalWorkTypeObjectID)

        let persistedLecturesRateObjectIDs = Set(
            persistedPayRates
                .filter { [lecturesInitialRateID, lecturesDatedRateID].contains($0.id) }
                .map(\.objectID)
        )
        #expect(persistedLecturesRateObjectIDs == originalPayRateObjectIDs)
        #expect(persistedJobs.count == 1)
        #expect(persistedWorkTypes.count == 2)
        #expect(persistedPayRates.count == 4)
        #expect(persistedJob.id == originalJob.id)
        #expect(persistedJob.currencyCode == originalJob.currencyCode)
        #expect(persistedJob.timeZoneIdentifier == originalJob.timeZoneIdentifier)
        #expect(persistedJob.payPeriodKind == "perShift")
        #expect(persistedJob.payPeriodAnchorDate == nil)
        #expect(persistedJob.createdAt == originalJob.createdAt)
        #expect(persistedJob.basePayKind == nil)
        #expect(persistedLectures.name == "Lectures")
        #expect(persistedLectures.basePayKind == "hourly")
        #expect(persistedLectures.job.objectID == persistedJob.objectID)
        #expect(
            Set(persistedLectures.payRates?.compactMap { ($0 as? PayRateV7Entity)?.id } ?? [])
                == Set([lecturesInitialRateID, lecturesDatedRateID])
        )
        #expect(NSDecimalNumber(string: persistedLecturesInitialRate.amount, locale: Locale(identifier: "en_US_POSIX")).decimalValue == 100)
        #expect(persistedLecturesInitialRate.effectiveFrom == nil)
        #expect(NSDecimalNumber(string: persistedLecturesDatedRate.amount, locale: Locale(identifier: "en_US_POSIX")).decimalValue == 125)
        #expect(persistedLecturesDatedRate.effectiveFrom == persistedLecturesEffectiveFrom)
        #expect(persistedExams.id == examsID)
        #expect(persistedExams.name == "Exams")
        #expect(persistedExams.basePayKind == "fixedPerShift")
        #expect(persistedExams.job.objectID == persistedJob.objectID)
        #expect(
            Set(persistedExams.payRates?.compactMap { ($0 as? PayRateV7Entity)?.id } ?? [])
                == Set([examsInitialRateID, examsDatedRateID])
        )
        #expect(NSDecimalNumber(string: persistedExamsInitialRate.amount, locale: Locale(identifier: "en_US_POSIX")).decimalValue == 500)
        #expect(persistedExamsInitialRate.effectiveFrom == nil)
        #expect(NSDecimalNumber(string: persistedExamsDatedRate.amount, locale: Locale(identifier: "en_US_POSIX")).decimalValue == 650)
        #expect(persistedExamsDatedRate.effectiveFrom == persistedExamsEffectiveFrom)
        #expect(
            persistedPayRates
                .filter { [examsInitialRateID, examsDatedRateID].contains($0.id) }
                .allSatisfy {
                    $0.job.objectID == persistedJob.objectID
                        && $0.workType?.objectID == persistedExams.objectID
                }
        )

        try close(stackA)

        let stackB = try await CoreDataStack.load(storeURL: storeURL)
        stacks.append(stackB)
        let restoredJob = try #require(try JobStorage(stack: stackB).load())

        #expect(restoredJob == updatedJob)
        #expect(restoredJob.workType(id: lecturesID) == lectures)
        #expect(restoredJob.workType(id: examsID) == exams)
    }

    @Test("Повторяющийся WorkType ID отклоняется без изменения persisted Job")
    func rejectsDuplicateWorkTypeAdditionWithoutMutation() async throws {
        let storeURL = try makeTemporaryStoreURL()
        var stacks: [CoreDataStack] = []
        defer { removeTemporaryStoreDirectory(for: storeURL, stacks: stacks) }

        let jobID = UUID(uuid: (0x72, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1))
        let workTypeID = UUID(uuid: (0x72, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 2))
        let originalRateID = UUID(uuid: (0x72, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 3))
        let suppliedRateID = UUID(uuid: (0x72, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 4))
        let originalWorkType = WorkType(
            id: workTypeID,
            name: "Lectures",
            basePayBasis: .hourly,
            payRateHistory: try PayRateHistory(
                payRates: [try PayRate(id: originalRateID, amount: 100, effectiveFrom: nil)]
            )
        )
        let duplicateWorkType = WorkType(
            id: workTypeID,
            name: "Exams",
            basePayBasis: .fixedPerShift,
            payRateHistory: try PayRateHistory(
                payRates: [try PayRate(id: suppliedRateID, amount: 500, effectiveFrom: nil)]
            )
        )
        let originalJob = try Job(
            id: jobID,
            currencyCode: "EUR",
            timeZoneIdentifier: "Europe/Stockholm",
            payCalculationCycle: .perShift,
            workTypes: [originalWorkType],
            createdAt: Date(timeIntervalSinceReferenceDate: 710_000)
        )

        let stackA = try await CoreDataStack.load(storeURL: storeURL)
        stacks.append(stackA)
        let storageA = JobStorage(stack: stackA)
        try storageA.save(originalJob)

        var receivedExpectedError = false
        do {
            _ = try storageA.addWorkType(duplicateWorkType, toJobID: jobID)
            Issue.record("WorkType с повторяющимся ID был добавлен")
        } catch JobStorageError.invalidWorkTypeAddition(underlying: .duplicateWorkTypeID) {
            receivedExpectedError = true
        } catch {
            Issue.record("Повторяющийся WorkType ID вернул неверную ошибку")
        }

        let persistedJobs = try stackA.viewContext.fetch(
            NSFetchRequest<JobEntity>(entityName: "JobEntity")
        )
        let persistedWorkTypes = try stackA.viewContext.fetch(
            NSFetchRequest<WorkTypeEntity>(entityName: "WorkTypeEntity")
        )
        let persistedPayRates = try stackA.viewContext.fetch(
            NSFetchRequest<PayRateV7Entity>(entityName: "PayRateEntity")
        )
        let persistedJob = try #require(persistedJobs.first)

        #expect(receivedExpectedError)
        #expect(try storageA.load() == originalJob)
        #expect(persistedWorkTypes.count == 1)
        #expect(persistedPayRates.count == 1)
        #expect(persistedJob.basePayKind == "hourly")
        #expect(persistedPayRates.contains { $0.id == originalRateID })
        #expect(persistedPayRates.contains { $0.id == suppliedRateID } == false)
        #expect(stackA.viewContext.hasChanges == false)

        try close(stackA)

        let stackB = try await CoreDataStack.load(storeURL: storeURL)
        stacks.append(stackB)
        #expect(try JobStorage(stack: stackB).load() == originalJob)
    }

    @Test("Добавление WorkType в пустой store возвращает jobNotFound")
    func rejectsWorkTypeAdditionWhenNoJobExists() async throws {
        let storeURL = try makeTemporaryStoreURL()
        var stacks: [CoreDataStack] = []
        defer { removeTemporaryStoreDirectory(for: storeURL, stacks: stacks) }

        let workType = WorkType(
            id: UUID(uuid: (0x73, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1)),
            name: nil,
            basePayBasis: .hourly,
            payRateHistory: try PayRateHistory(
                payRates: [
                    try PayRate(
                        id: UUID(uuid: (0x73, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 2)),
                        amount: 100,
                        effectiveFrom: nil
                    )
                ]
            )
        )
        let stack = try await CoreDataStack.load(storeURL: storeURL)
        stacks.append(stack)

        var receivedExpectedError = false
        do {
            _ = try JobStorage(stack: stack).addWorkType(workType, toJobID: renameJobID)
            Issue.record("WorkType был добавлен без persisted Job")
        } catch JobStorageError.jobNotFound(let jobID) {
            #expect(jobID == renameJobID)
            receivedExpectedError = true
        } catch {
            Issue.record("Пустой store вернул неверную ошибку")
        }

        #expect(receivedExpectedError)
        #expect(
            try stack.viewContext.fetch(
                NSFetchRequest<JobEntity>(entityName: "JobEntity")
            ).isEmpty
        )
        #expect(
            try stack.viewContext.fetch(
                NSFetchRequest<WorkTypeEntity>(entityName: "WorkTypeEntity")
            ).isEmpty
        )
        #expect(
            try stack.viewContext.fetch(
                NSFetchRequest<PayRateV7Entity>(entityName: "PayRateEntity")
            ).isEmpty
        )
        #expect(stack.viewContext.hasChanges == false)
    }

    @Test("Sole WorkType с произвольной identity сохраняется и восстанавливается")
    func persistsSoleArbitraryWorkTypeIdentityAcrossNewCoreDataStack() async throws {
        let storeURL = try makeTemporaryStoreURL()
        var stacks: [CoreDataStack] = []
        defer { removeTemporaryStoreDirectory(for: storeURL, stacks: stacks) }

        let jobID = try #require(UUID(uuidString: "03000000-0000-0000-0000-000000000001"))
        let workTypeID = try #require(UUID(uuidString: "03000000-0000-0000-0000-000000000002"))
        let payRateID = try #require(UUID(uuidString: "03000000-0000-0000-0000-000000000003"))
        let workType = WorkType(
            id: workTypeID,
            basePayBasis: .fixedPerShift,
            payRateHistory: try PayRateHistory(
                payRates: [try PayRate(id: payRateID, amount: 100, effectiveFrom: nil)]
            )
        )
        let job = try Job(
            id: jobID,
            currencyCode: "EUR",
            timeZoneIdentifier: "Europe/Stockholm",
            payCalculationCycle: .perShift,
            workTypes: [workType],
            createdAt: Date(timeIntervalSinceReferenceDate: 0)
        )
        let stackA = try await CoreDataStack.load(storeURL: storeURL)
        stacks.append(stackA)
        try JobStorage(stack: stackA).save(job)

        let persistedJob = try #require(
            try stackA.viewContext.fetch(
                NSFetchRequest<JobEntity>(entityName: "JobEntity")
            ).first
        )
        let persistedWorkType = try #require(
            try stackA.viewContext.fetch(
                NSFetchRequest<WorkTypeEntity>(entityName: "WorkTypeEntity")
            ).first
        )
        #expect(persistedWorkType.id == workTypeID)
        #expect(persistedWorkType.id != persistedJob.id)
        #expect(persistedWorkType.name == nil)
        #expect(persistedJob.basePayKind == "fixedPerShift")

        try close(stackA)

        let stackB = try await CoreDataStack.load(storeURL: storeURL)
        stacks.append(stackB)
        let restoredJob = try #require(try JobStorage(stack: stackB).load())

        #expect(restoredJob == job)
        #expect(restoredJob.soleWorkType?.id == workTypeID)
        #expect(restoredJob.soleWorkType?.name == nil)
    }

    @Test("Неизвестная база оплаты в SQLite отклоняется")
    func rejectsUnknownBasePayKind() async throws {
        let storeURL = try makeTemporaryStoreURL()
        var stacks: [CoreDataStack] = []
        defer { removeTemporaryStoreDirectory(for: storeURL, stacks: stacks) }

        let timeZone = try #require(TimeZone(identifier: "Europe/Stockholm"))
        let effectiveFrom = try LocalDate(year: 2026, month: 1, day: 1)
        let stack = try await CoreDataStack.load(storeURL: storeURL)
        stacks.append(stack)

        try insertPersistedJob(
            id: try #require(UUID(uuidString: "2A6D58B5-6B9D-4D60-9EAE-9B9A0B7F2D6A")),
            payRateID: try #require(UUID(uuidString: "4B5A3AF5-1E65-459B-A7D0-2AC5B5E77B26")),
            payRateEffectiveFrom: nil,
            workTypeBasePayKind: "unknown",
            payPeriodAnchorDate: try effectiveFrom.startOfDay(in: timeZone),
            in: stack.viewContext
        )
        try stack.viewContext.save()

        do {
            _ = try JobStorage(stack: stack).load()
            Issue.record("Неизвестная база оплаты была принята")
        } catch JobStorageError.corruptedData(.unknownBasePayKind("unknown")) {
        } catch {
            Issue.record("Неизвестная база оплаты вернула неверную ошибку")
        }
    }

    @Test("Job без canonical WorkType отклоняется")
    func rejectsMissingWorkType() async throws {
        let storeURL = try makeTemporaryStoreURL()
        var stacks: [CoreDataStack] = []
        defer { removeTemporaryStoreDirectory(for: storeURL, stacks: stacks) }

        let stack = try await CoreDataStack.load(storeURL: storeURL)
        stacks.append(stack)
        try insertPersistedJob(
            id: try #require(UUID(uuidString: "7A000000-0000-0000-0000-000000000001")),
            payRateID: try #require(UUID(uuidString: "7A000000-0000-0000-0000-000000000002")),
            payRateEffectiveFrom: nil,
            includeWorkType: false,
            payPeriodAnchorDate: nil,
            in: stack.viewContext
        )
        try stack.viewContext.save()

        do {
            _ = try JobStorage(stack: stack).load()
            Issue.record("Job без WorkType была принята")
        } catch JobStorageError.corruptedData(.missingWorkType) {
        } catch {
            Issue.record("Job без WorkType вернула неверную ошибку: \(error)")
        }
    }

    @Test("Повторяющиеся WorkType ID в SQLite отклоняются Domain validation")
    func rejectsPersistedJobWithDuplicateWorkTypeIDs() async throws {
        let storeURL = try makeTemporaryStoreURL()
        var stacks: [CoreDataStack] = []
        defer { removeTemporaryStoreDirectory(for: storeURL, stacks: stacks) }

        let jobID = try #require(UUID(uuidString: "7B000000-0000-0000-0000-000000000001"))
        let duplicateWorkTypeID = try #require(
            UUID(uuidString: "7B000000-0000-0000-0000-000000000002")
        )
        let stack = try await CoreDataStack.load(storeURL: storeURL)
        stacks.append(stack)
        let persisted = try insertPersistedJob(
            id: jobID,
            payRateID: try #require(UUID(uuidString: "7B000000-0000-0000-0000-000000000003")),
            payRateEffectiveFrom: nil,
            workTypeID: duplicateWorkTypeID,
            payPeriodKind: "perShift",
            payPeriodAnchorDate: nil,
            in: stack.viewContext
        )
        let workTypeEntityDescription = try #require(
            NSEntityDescription.entity(forEntityName: "WorkTypeEntity", in: stack.viewContext)
        )
        let payRateEntityDescription = try #require(
            NSEntityDescription.entity(forEntityName: "PayRateEntity", in: stack.viewContext)
        )
        let duplicateWorkType = WorkTypeEntity(
            entity: workTypeEntityDescription,
            insertInto: stack.viewContext
        )
        duplicateWorkType.id = duplicateWorkTypeID
        duplicateWorkType.basePayKind = "fixedPerShift"
        duplicateWorkType.job = persisted.job

        let duplicateWorkTypeRate = PayRateV7Entity(
            entity: payRateEntityDescription,
            insertInto: stack.viewContext
        )
        duplicateWorkTypeRate.id = try #require(
            UUID(uuidString: "7B000000-0000-0000-0000-000000000004")
        )
        duplicateWorkTypeRate.amount = String(describing: 500)
        duplicateWorkTypeRate.effectiveFrom = nil
        duplicateWorkTypeRate.job = persisted.job
        duplicateWorkTypeRate.workType = duplicateWorkType
        try stack.viewContext.save()

        do {
            _ = try JobStorage(stack: stack).load()
            Issue.record("Job с повторяющимся WorkType ID была принята")
        } catch JobStorageError.corruptedData(.invalidJob(underlying: .duplicateWorkTypeID)) {
        } catch {
            Issue.record("Job с повторяющимся WorkType ID вернула неверную ошибку: \(error)")
        }
    }

    @Test("Неизвестная часовая зона в SQLite отклоняется с точной ошибкой")
    func rejectsPersistedJobWithInvalidTimeZone() async throws {
        let storeURL = try makeTemporaryStoreURL()
        var stacks: [CoreDataStack] = []
        defer { removeTemporaryStoreDirectory(for: storeURL, stacks: stacks) }

        let timeZone = try #require(TimeZone(identifier: "Europe/Stockholm"))
        let anchorDate = try LocalDate(year: 2026, month: 9, day: 1)
        let stack = try await CoreDataStack.load(storeURL: storeURL)
        stacks.append(stack)

        try insertPersistedJob(
            id: try #require(UUID(uuidString: "13A2E4F6-8B10-4C2D-9E7F-6A5B4C3D2E1F")),
            payRateID: try #require(UUID(uuidString: "24B3F5A7-9C21-4D3E-8F60-7B6C5D4E3F20")),
            payRateEffectiveFrom: nil,
            timeZoneIdentifier: "Europe/Unknown",
            payPeriodAnchorDate: try anchorDate.startOfDay(in: timeZone),
            in: stack.viewContext
        )
        try stack.viewContext.save()

        do {
            _ = try JobStorage(stack: stack).load()
            Issue.record("Неизвестная часовая зона была принята")
        } catch JobStorageError.corruptedData(.invalidTimeZoneIdentifier(let identifier)) {
            #expect(identifier == "Europe/Unknown")
        } catch {
            Issue.record("Неизвестная часовая зона вернула неверную ошибку")
        }
    }

    @Test("Canonical WorkType определяет basis независимо от legacy Job mirror")
    func readsBasePayKindFromCanonicalWorkType() async throws {
        let storeURL = try makeTemporaryStoreURL()
        var stacks: [CoreDataStack] = []
        defer { removeTemporaryStoreDirectory(for: storeURL, stacks: stacks) }

        let timeZone = try #require(TimeZone(identifier: "Europe/Stockholm"))
        let anchorDate = try LocalDate(year: 2026, month: 9, day: 1)
        let stack = try await CoreDataStack.load(storeURL: storeURL)
        stacks.append(stack)

        try insertPersistedJob(
            id: try #require(UUID(uuidString: "35C4A6F8-0B32-4E5D-9C71-8A6B5C4D3E2F")),
            payRateID: try #require(UUID(uuidString: "46D5B7A9-1C43-5F6E-8D82-9B7C6D5E4F30")),
            payRateEffectiveFrom: nil,
            workTypeBasePayKind: "fixedPerShift",
            legacyBasePayKind: nil,
            payPeriodAnchorDate: try anchorDate.startOfDay(in: timeZone),
            in: stack.viewContext
        )
        try stack.viewContext.save()

        let restoredJob = try #require(try JobStorage(stack: stack).load())

        #expect(restoredJob.soleWorkType?.basePayBasis == .fixedPerShift)
    }

    @Test("Job сохраняется в SQLite и восстанавливается новым Core Data stack")
    func persistsJobAcrossNewCoreDataStack() async throws {
        let storeURL = try makeTemporaryStoreURL()
        var stacks: [CoreDataStack] = []
        defer { removeTemporaryStoreDirectory(for: storeURL, stacks: stacks) }

        let jobID = try #require(UUID(uuidString: "7F807529-1C39-4980-A9C1-237D56B6A407"))
        let initialPayRateID = try #require(UUID(uuidString: "A4D3E2F1-0B9C-4D8E-8F71-4C2B6A9D3E10"))
        let earlierPayRateID = try #require(UUID(uuidString: "E11289B7-AFBF-4688-ACF2-F7B343EF2CF4"))
        let laterPayRateID = try #require(UUID(uuidString: "B8D7E993-B2CA-44C6-8B67-A01A0DE190DD"))
        let earlierAmount = try #require(
            Decimal(string: "123.45", locale: Locale(identifier: "en_US_POSIX"))
        )
        let laterAmount = try #require(
            Decimal(string: "234.56", locale: Locale(identifier: "en_US_POSIX"))
        )
        let anchorDate = try LocalDate(year: 2026, month: 3, day: 29)
        let laterEffectiveFrom = try LocalDate(year: 2026, month: 4, day: 1)
        let initialPayRate = try PayRate(
            id: initialPayRateID,
            amount: 100,
            effectiveFrom: nil
        )
        let earlierPayRate = try PayRate(
            id: earlierPayRateID,
            amount: earlierAmount,
            effectiveFrom: anchorDate
        )
        let laterPayRate = try PayRate(
            id: laterPayRateID,
            amount: laterAmount,
            effectiveFrom: laterEffectiveFrom
        )
        let createdAt = Date(timeIntervalSinceReferenceDate: 500_000)
        let job = try Job(
            id: jobID,
            currencyCode: "eur",
            timeZoneIdentifier: "Europe/Stockholm",
            basePayBasis: .hourly,
            payCalculationCycle: .scheduled(.weekly(anchorDate: anchorDate)),
            payRates: [laterPayRate, earlierPayRate, initialPayRate],
            createdAt: createdAt
        )

        let stackA = try await CoreDataStack.load(storeURL: storeURL)
        stacks.append(stackA)
        let storageA = JobStorage(stack: stackA)
        try storageA.save(job)

        let persistedJobs = try stackA.viewContext.fetch(
            NSFetchRequest<JobEntity>(entityName: "JobEntity")
        )
        let persistedWorkTypes = try stackA.viewContext.fetch(
            NSFetchRequest<WorkTypeEntity>(entityName: "WorkTypeEntity")
        )
        let persistedPayRates = try stackA.viewContext.fetch(
            NSFetchRequest<PayRateV7Entity>(entityName: "PayRateEntity")
        )
        let persistedJob = try #require(persistedJobs.first)
        let persistedWorkType = try #require(persistedWorkTypes.first)
        let persistedInitialRate = try #require(
            persistedPayRates.first { $0.id == initialPayRateID }
        )
        let persistedEarlierRate = try #require(
            persistedPayRates.first { $0.id == earlierPayRateID }
        )
        let persistedLaterRate = try #require(
            persistedPayRates.first { $0.id == laterPayRateID }
        )
        let timeZone = try #require(TimeZone(identifier: job.timeZoneIdentifier))
        let persistedEarlierEffectiveFrom = try anchorDate.startOfDay(in: timeZone)
        let persistedLaterEffectiveFrom = try laterEffectiveFrom.startOfDay(in: timeZone)

        #expect(persistedJobs.count == 1)
        #expect(persistedWorkTypes.count == 1)
        #expect(persistedWorkType.id == job.soleWorkType?.id)
        #expect(persistedWorkType.id == persistedJob.id)
        #expect(persistedWorkType.basePayKind == "hourly")
        #expect(persistedWorkType.job.objectID == persistedJob.objectID)
        #expect(persistedJob.basePayKind == "hourly")
        #expect(
            Set(persistedWorkType.payRates?.compactMap { ($0 as? PayRateV7Entity)?.id } ?? [])
                == Set(job.soleWorkType?.payRates.map(\.id) ?? [])
        )
        #expect(
            persistedPayRates.allSatisfy {
                $0.workType?.objectID == persistedWorkType.objectID
            }
        )
        #expect(
            persistedPayRates.allSatisfy {
                $0.job.objectID == persistedJob.objectID
            }
        )
        #expect(NSDecimalNumber(string: persistedInitialRate.amount, locale: Locale(identifier: "en_US_POSIX")).decimalValue == 100)
        #expect(persistedInitialRate.effectiveFrom == nil)
        #expect(NSDecimalNumber(string: persistedEarlierRate.amount, locale: Locale(identifier: "en_US_POSIX")).decimalValue == earlierAmount)
        #expect(persistedEarlierRate.effectiveFrom == persistedEarlierEffectiveFrom)
        #expect(NSDecimalNumber(string: persistedLaterRate.amount, locale: Locale(identifier: "en_US_POSIX")).decimalValue == laterAmount)
        #expect(persistedLaterRate.effectiveFrom == persistedLaterEffectiveFrom)

        try close(stackA)

        let stackB = try await CoreDataStack.load(storeURL: storeURL)
        stacks.append(stackB)
        let storageB = JobStorage(stack: stackB)
        let restoredJob = try #require(try storageB.load())

        #expect(restoredJob.id == jobID)
        #expect(restoredJob.currencyCode == "EUR")
        #expect(restoredJob.timeZoneIdentifier == "Europe/Stockholm")
        #expect(restoredJob.payCalculationCycle == .scheduled(.weekly(anchorDate: anchorDate)))
        #expect(restoredJob.createdAt == createdAt)
        #expect(restoredJob.soleWorkType?.payRates.count == 3)
        #expect(restoredJob.soleWorkType?.payRates == [initialPayRate, earlierPayRate, laterPayRate])
        #expect(
            try stackB.viewContext.fetch(
                NSFetchRequest<WorkTypeEntity>(entityName: "WorkTypeEntity")
            ).count == 1
        )
    }

    @Test("Пустой SQLite store не содержит Job")
    func loadsNilFromEmptyStore() async throws {
        let storeURL = try makeTemporaryStoreURL()
        var stacks: [CoreDataStack] = []
        defer { removeTemporaryStoreDirectory(for: storeURL, stacks: stacks) }

        let stack = try await CoreDataStack.load(storeURL: storeURL)
        stacks.append(stack)
        let storage = JobStorage(stack: stack)
        let loadedJob = try storage.load()

        #expect(loadedJob == nil)
    }

    @Test("Вторая Job отклоняется без потери первой")
    func rejectsSecondJobAndPreservesFirstJob() async throws {
        let storeURL = try makeTemporaryStoreURL()
        var stacks: [CoreDataStack] = []
        defer { removeTemporaryStoreDirectory(for: storeURL, stacks: stacks) }

        let firstPayRate = try PayRate(
            id: try #require(UUID(uuidString: "38A1902D-198E-4DA0-BDC8-A3FDCD08FA60")),
            amount: 120,
            effectiveFrom: nil
        )
        let firstJob = try makeJob(
            id: try #require(UUID(uuidString: "34199544-BFCC-4D8A-9F71-1A825CDEDF6C")),
            payRates: [firstPayRate]
        )
        let secondPayRate = try PayRate(
            id: try #require(UUID(uuidString: "7B9BA4E5-9A0F-47A1-A3E9-19BC1B9323D5")),
            amount: 130,
            effectiveFrom: nil
        )
        let secondJob = try makeJob(
            id: try #require(UUID(uuidString: "851433A4-C26C-4A23-9FBC-E58AC4AAC7A9")),
            payRates: [secondPayRate]
        )

        let stackA = try await CoreDataStack.load(storeURL: storeURL)
        stacks.append(stackA)
        let storageA = JobStorage(stack: stackA)
        try storageA.save(firstJob)

        do {
            try storageA.save(secondJob)
            Issue.record("Вторая работа была сохранена")
        } catch JobStorageError.jobAlreadyExists {
        } catch {
            Issue.record("Вторая работа вернула неверную ошибку")
        }

        let loadedFromStackA = try #require(try storageA.load())
        #expect(loadedFromStackA == firstJob)

        let stackB = try await CoreDataStack.load(storeURL: storeURL)
        stacks.append(stackB)
        let storageB = JobStorage(stack: stackB)
        let loadedFromStackB = try #require(try storageB.load())
        #expect(loadedFromStackB == firstJob)
    }

    @Test("Неканоническая дата ставки в SQLite отклоняется")
    func rejectsNonCanonicalPayRateEffectiveFrom() async throws {
        let storeURL = try makeTemporaryStoreURL()
        var stacks: [CoreDataStack] = []
        defer { removeTemporaryStoreDirectory(for: storeURL, stacks: stacks) }

        let timeZone = try #require(TimeZone(identifier: "Europe/Stockholm"))
        let anchorDate = try LocalDate(year: 2026, month: 9, day: 1)
        let canonicalAnchorDate = try anchorDate.startOfDay(in: timeZone)
        let canonicalPayRateDate = try anchorDate.startOfDay(in: timeZone)
        let nonCanonicalPayRateDate = canonicalPayRateDate.addingTimeInterval(60 * 60)
        let stack = try await CoreDataStack.load(storeURL: storeURL)
        stacks.append(stack)

        try insertPersistedJob(
            id: try #require(UUID(uuidString: "EF86AAAC-F75C-4E1F-AE61-D53A483FC4F4")),
            payRateID: try #require(UUID(uuidString: "1E8C105B-11D7-4BD1-B95D-E27A2B3DDFCA")),
            payRateEffectiveFrom: nonCanonicalPayRateDate,
            payPeriodAnchorDate: canonicalAnchorDate,
            in: stack.viewContext
        )
        try stack.viewContext.save()

        let storage = JobStorage(stack: stack)

        do {
            _ = try storage.load()
            Issue.record("Неканоническая дата ставки была принята")
        } catch JobStorageError.corruptedData(.nonCanonicalPayRateEffectiveFrom) {
        } catch {
            Issue.record("Неканоническая дата ставки вернула неверную ошибку")
        }
    }

    @Test("Noncanonical PayRate date precedes invalid amount without repair across SQLite reopen")
    func payRateDateCorruptionPrecedesInvalidAmount() async throws {
        let storeURL = try makeTemporaryStoreURL()
        var stacks: [CoreDataStack] = []
        defer { removeTemporaryStoreDirectory(for: storeURL, stacks: stacks) }
        let zone = try #require(TimeZone(identifier: "Europe/Stockholm"))
        let anchor = try LocalDate(year: 2026, month: 9, day: 1).startOfDay(in: zone)
        let storedDate = anchor.addingTimeInterval(1)
        let rateID = try #require(UUID(uuidString: "00000000-0000-0000-0000-000000005502"))
        let stack = try await CoreDataStack.load(storeURL: storeURL)
        stacks.append(stack)
        try insertPersistedJob(
            id: try #require(UUID(uuidString: "00000000-0000-0000-0000-000000005501")),
            payRateID: rateID,
            payRateEffectiveFrom: storedDate,
            payRateAmount: 0,
            payPeriodAnchorDate: anchor,
            in: stack.viewContext
        )
        try stack.viewContext.save()
        for attempt in 0...1 {
            let current: CoreDataStack
            if attempt == 0 {
                current = stack
            } else {
                current = try await CoreDataStack.load(storeURL: storeURL)
                stacks.append(current)
            }
            do {
                _ = try JobStorage(stack: current).load()
                Issue.record("Invalid PayRate was accepted")
            } catch JobStorageError.corruptedData(let corruption) {
                switch corruption {
                case .nonCanonicalPayRateEffectiveFrom:
                    #expect(current.viewContext.hasChanges == false)
                default:
                    Issue.record("Unexpected corruption: \(corruption)")
                }
            }
            #expect(current.viewContext.hasChanges == false)
            let request = NSFetchRequest<PayRateV7Entity>(entityName: "PayRateEntity")
            let rate = try #require(current.viewContext.fetch(request).first { $0.id == rateID })
            #expect(rate.effectiveFrom == storedDate)
            #expect(NSDecimalNumber(string: rate.amount, locale: Locale(identifier: "en_US_POSIX")).decimalValue == 0)
            try close(current)
        }
    }

    @Test("Некорректная сумма ставки в SQLite отклоняется typed corruption")
    func rejectsPersistedPayRateWithInvalidAmount() async throws {
        let storeURL = try makeTemporaryStoreURL()
        var stacks: [CoreDataStack] = []
        defer { removeTemporaryStoreDirectory(for: storeURL, stacks: stacks) }

        let timeZone = try #require(TimeZone(identifier: "Europe/Stockholm"))
        let anchorDate = try LocalDate(year: 2026, month: 9, day: 1)
        let stack = try await CoreDataStack.load(storeURL: storeURL)
        stacks.append(stack)

        try insertPersistedJob(
            id: try #require(UUID(uuidString: "B1C2D3E4-F506-4789-ABCD-EF0123456780")),
            payRateID: try #require(UUID(uuidString: "C1D2E3F4-A506-4789-BCDE-F01234567890")),
            payRateEffectiveFrom: nil,
            payRateAmount: 0,
            payPeriodAnchorDate: try anchorDate.startOfDay(in: timeZone),
            in: stack.viewContext
        )
        try stack.viewContext.save()

        do {
            _ = try JobStorage(stack: stack).load()
            Issue.record("Некорректная сумма ставки была принята")
        } catch JobStorageError.corruptedData(.invalidCanonicalPayRateAmount(payRateID: _, underlying: .nonFiniteOrNonPositive)) {
        } catch {
            Issue.record("Некорректная сумма ставки вернула неверную ошибку")
        }
    }

    @Test("SQLite без initial ставки отклоняется typed corruption")
    func rejectsPersistedJobWithoutInitialPayRate() async throws {
        let storeURL = try makeTemporaryStoreURL()
        var stacks: [CoreDataStack] = []
        defer { removeTemporaryStoreDirectory(for: storeURL, stacks: stacks) }

        let timeZone = try #require(TimeZone(identifier: "Europe/Stockholm"))
        let datedRateDate = try LocalDate(year: 2026, month: 9, day: 1)
        let stack = try await CoreDataStack.load(storeURL: storeURL)
        stacks.append(stack)

        try insertPersistedJob(
            id: try #require(UUID(uuidString: "C9C6B1F0-0D82-4C67-A6E5-56F8D8BE1B4A")),
            payRateID: try #require(UUID(uuidString: "B95A0E3B-2D33-4D69-BF20-8C4B52B56A21")),
            payRateEffectiveFrom: try datedRateDate.startOfDay(in: timeZone),
            includeInitialPayRate: false,
            payPeriodAnchorDate: try datedRateDate.startOfDay(in: timeZone),
            in: stack.viewContext
        )
        try stack.viewContext.save()

        do {
            _ = try JobStorage(stack: stack).load()
            Issue.record("Job без initial ставки был принят")
        } catch JobStorageError.corruptedData(.invalidJob(underlying: JobValidationError.missingInitialPayRate)) {
        } catch {
            Issue.record("Job без initial ставки вернул неверную ошибку")
        }
    }

    @Test("SQLite с двумя initial ставками отклоняется typed corruption")
    func rejectsPersistedJobWithMultipleInitialPayRates() async throws {
        let storeURL = try makeTemporaryStoreURL()
        var stacks: [CoreDataStack] = []
        defer { removeTemporaryStoreDirectory(for: storeURL, stacks: stacks) }

        let stack = try await CoreDataStack.load(storeURL: storeURL)
        stacks.append(stack)
        let anchorDate = try LocalDate(year: 2026, month: 9, day: 1)
        let timeZone = try #require(TimeZone(identifier: "Europe/Stockholm"))

        try insertPersistedJob(
            id: try #require(UUID(uuidString: "D09B3C3E-4CE8-4C5B-BAA5-0E80F3AD6D27")),
            payRateID: try #require(UUID(uuidString: "F5BB5780-59C6-4A7E-8F22-6A4BEB36CD29")),
            payRateEffectiveFrom: nil,
            additionalInitialPayRate: true,
            payPeriodAnchorDate: try anchorDate.startOfDay(in: timeZone),
            in: stack.viewContext
        )
        try stack.viewContext.save()

        do {
            _ = try JobStorage(stack: stack).load()
            Issue.record("Job с двумя initial ставками был принят")
        } catch JobStorageError.corruptedData(.invalidJob(underlying: JobValidationError.multipleInitialPayRates)) {
        } catch {
            Issue.record("Job с двумя initial ставками вернул неверную ошибку")
        }
    }

    @Test("Одинаковые ID ставок в SQLite отклоняются typed corruption")
    func rejectsPersistedJobWithDuplicatePayRateIDs() async throws {
        let storeURL = try makeTemporaryStoreURL()
        var stacks: [CoreDataStack] = []
        defer { removeTemporaryStoreDirectory(for: storeURL, stacks: stacks) }

        let timeZone = try #require(TimeZone(identifier: "Europe/Stockholm"))
        let firstEffectiveFrom = try LocalDate(year: 2026, month: 9, day: 1)
        let secondEffectiveFrom = try LocalDate(year: 2026, month: 10, day: 1)
        let duplicatePayRateID = try #require(UUID(uuidString: "6A7B8C9D-0E1F-4A2B-8C3D-4E5F60718293"))
        let stack = try await CoreDataStack.load(storeURL: storeURL)
        stacks.append(stack)

        try insertPersistedJob(
            id: try #require(UUID(uuidString: "A1B2C3D4-E5F6-4789-ABCD-EF0123456789")),
            payRateID: duplicatePayRateID,
            payRateEffectiveFrom: try firstEffectiveFrom.startOfDay(in: timeZone),
            payPeriodAnchorDate: try firstEffectiveFrom.startOfDay(in: timeZone),
            in: stack.viewContext
        )

        let jobEntity = try #require(
            try stack.viewContext.fetch(NSFetchRequest<JobEntity>(entityName: "JobEntity")).first
        )
        let workTypeEntity = try #require(
            jobEntity.workTypes?.anyObject() as? WorkTypeEntity
        )
        let payRateEntityDescription = try #require(
            NSEntityDescription.entity(forEntityName: "PayRateEntity", in: stack.viewContext)
        )
        let duplicatePayRateEntity = PayRateV7Entity(entity: payRateEntityDescription, insertInto: stack.viewContext)
        duplicatePayRateEntity.id = duplicatePayRateID
        duplicatePayRateEntity.amount = String(describing: 130)
        duplicatePayRateEntity.effectiveFrom = try secondEffectiveFrom.startOfDay(in: timeZone)
        duplicatePayRateEntity.job = jobEntity
        duplicatePayRateEntity.workType = workTypeEntity
        try stack.viewContext.save()

        do {
            _ = try JobStorage(stack: stack).load()
            Issue.record("Job с повторяющимся ID ставки был принят")
        } catch JobStorageError.corruptedData(.invalidJob(underlying: .duplicatePayRateID)) {
        } catch {
            Issue.record("Job с повторяющимся ID ставки вернул неверную ошибку")
        }
    }

    @Test("Per-shift с anchor в SQLite отклоняется")
    func rejectsPerShiftAnchorDate() async throws {
        let storeURL = try makeTemporaryStoreURL()
        var stacks: [CoreDataStack] = []
        defer { removeTemporaryStoreDirectory(for: storeURL, stacks: stacks) }

        let timeZone = try #require(TimeZone(identifier: "Europe/Stockholm"))
        let anchorDate = try LocalDate(year: 2026, month: 9, day: 1)
        let canonicalAnchorDate = try anchorDate.startOfDay(in: timeZone)
        let stack = try await CoreDataStack.load(storeURL: storeURL)
        stacks.append(stack)

        try insertPersistedJob(
            id: try #require(UUID(uuidString: "E8F6E9E9-AC78-4FBA-AE10-9B2B6CA5D83F")),
            payRateID: try #require(UUID(uuidString: "9A09E6D7-73D7-4DA8-83EF-247A2B933CB4")),
            payRateEffectiveFrom: canonicalAnchorDate,
            payPeriodKind: "perShift",
            payPeriodAnchorDate: canonicalAnchorDate,
            in: stack.viewContext
        )
        try stack.viewContext.save()

        do {
            _ = try JobStorage(stack: stack).load()
            Issue.record("Per-shift с anchor был принят")
        } catch JobStorageError.corruptedData(.unexpectedPayPeriodAnchorDate(payPeriodKind: "perShift")) {
        } catch {
            Issue.record("Per-shift с anchor вернул неверную ошибку")
        }
    }

    @Test("Invalid persisted cycle values fail precisely without repair across reopen",
          arguments: 0...5)
    func rejectsInvalidCycleValues(_ scenario: Int) async throws {
        let storeURL = try makeTemporaryStoreURL()
        var stacks: [CoreDataStack] = []
        defer { removeTemporaryStoreDirectory(for: storeURL, stacks: stacks) }
        let zone = try #require(TimeZone(identifier: "Europe/Stockholm"))
        let date = try LocalDate(year: 2026, month: 9, day: 1).startOfDay(in: zone)
        let kinds = ["unknown", "weekly", "biweekly", "calendarMonthly", "weekly", "biweekly"]
        let kind = kinds[scenario]
        let anchor: Date? = switch scenario {
        case 1, 2: nil
        case 4, 5: date.addingTimeInterval(1)
        default: date
        }
        let stack = try await CoreDataStack.load(storeURL: storeURL)
        stacks.append(stack)
        try insertPersistedJob(
            id: try #require(UUID(uuidString: "00000000-0000-0000-0000-000000005501")),
            payRateID: try #require(UUID(uuidString: "00000000-0000-0000-0000-000000005502")),
            payRateEffectiveFrom: nil,
            payPeriodKind: kind,
            payPeriodAnchorDate: anchor,
            in: stack.viewContext
        )
        try stack.viewContext.save()
        for attempt in 0...1 {
            let current: CoreDataStack
            if attempt == 0 {
                current = stack
            } else {
                current = try await CoreDataStack.load(storeURL: storeURL)
                stacks.append(current)
            }
            do {
                _ = try JobStorage(stack: current).load()
                Issue.record("Invalid cycle was accepted")
            } catch JobStorageError.corruptedData(let corruption) {
                switch (scenario, corruption) {
                case (0, .unknownPayPeriodKind(let value)):
                    #expect(value == kind)
                case (1...2, .missingPayPeriodAnchorDate(let value)):
                    #expect(value == kind)
                case (3, .unexpectedPayPeriodAnchorDate(let value)):
                    #expect(value == kind)
                case (4...5, .nonCanonicalPayPeriodAnchorDate(let value)):
                    #expect(value == kind)
                default:
                    Issue.record("Unexpected cycle corruption: \(corruption)")
                }
            }
            #expect(current.viewContext.hasChanges == false)
            let request = NSFetchRequest<JobEntity>(entityName: "JobEntity")
            let entity = try #require(current.viewContext.fetch(request).first)
            #expect(entity.payPeriodKind == kind)
            #expect(entity.payPeriodAnchorDate == anchor)
            try close(current)
        }
    }

    @Test("Несколько Job в SQLite отклоняются как corruption")
    func rejectsMultiplePersistedJobs() async throws {
        let storeURL = try makeTemporaryStoreURL()
        var stacks: [CoreDataStack] = []
        defer { removeTemporaryStoreDirectory(for: storeURL, stacks: stacks) }

        let timeZone = try #require(TimeZone(identifier: "Europe/Stockholm"))
        let anchorDate = try LocalDate(year: 2026, month: 9, day: 1)
        let canonicalAnchorDate = try anchorDate.startOfDay(in: timeZone)
        let firstPayRateDate = try LocalDate(year: 2026, month: 9, day: 1).startOfDay(in: timeZone)
        let secondPayRateDate = try LocalDate(year: 2026, month: 10, day: 1).startOfDay(in: timeZone)
        let stack = try await CoreDataStack.load(storeURL: storeURL)
        stacks.append(stack)

        try insertPersistedJob(
            id: try #require(UUID(uuidString: "F2C97089-8A9D-4705-8370-2CF7796E9F85")),
            payRateID: try #require(UUID(uuidString: "A00C6FB1-A739-4752-80E3-380F6DB0C1EF")),
            payRateEffectiveFrom: firstPayRateDate,
            payPeriodAnchorDate: canonicalAnchorDate,
            in: stack.viewContext
        )
        try insertPersistedJob(
            id: try #require(UUID(uuidString: "5FF3F4FA-43F0-4343-B645-D73E5A858A34")),
            payRateID: try #require(UUID(uuidString: "4FB0D747-EA47-49A2-BD66-A0E2CF3C1E5D")),
            payRateEffectiveFrom: secondPayRateDate,
            payPeriodAnchorDate: canonicalAnchorDate,
            in: stack.viewContext
        )
        try stack.viewContext.save()

        let storage = JobStorage(stack: stack)

        do {
            _ = try storage.load()
            Issue.record("Несколько сохранённых работ были приняты")
        } catch JobStorageError.multipleJobsFound {
        } catch {
            Issue.record("Несколько сохранённых работ вернули неверную ошибку")
        }
    }

    @Test("Direct rate writes use fresh persisted Shifts and capture save-time now once")
    func rejectsStartedPayrollUsingFreshSnapshotAndClock() async throws {
        let storeURL = try makeTemporaryStoreURL()
        var stacks: [CoreDataStack] = []
        defer { removeTemporaryStoreDirectory(for: storeURL, stacks: stacks) }
        let stack = try await CoreDataStack.load(storeURL: storeURL)
        stacks.append(stack)
        let shift = try rateProtectionShift(day: 10)
        var currentTime = shift.start.addingTimeInterval(-1)
        var clockCalls = 0
        let storage = JobStorage(stack: stack, now: {
            clockCalls += 1
            return currentTime
        })
        let original = try makeRenameJob()
        try storage.save(original)
        // The rate form/storage exists before the Shift is persisted or started.
        #expect(try ShiftStorage(stack: stack).loadAll(forJobID: original.id).isEmpty)
        try ShiftStorage(stack: stack).save(shift, forJobID: shift.jobID)
        currentTime = shift.start
        let added = try PayRate(id: addedRateID, amount: 150, effectiveFrom: LocalDate(year: 2026, month: 3, day: 1))
        let context = stack.viewContext
        let before = storedRateStates(try context.fetch(NSFetchRequest<PayRateV7Entity>(entityName: "PayRateEntity")))
        var rejected = false
        do {
            _ = try storage.addPayRate(added, toWorkTypeID: renameTargetID, inJobID: renameJobID)
            Issue.record("A direct write changed started payroll")
        } catch JobStorageError.historicalCompensationWouldChange(let workTypeID, let shiftID) {
            #expect(workTypeID == renameTargetID)
            #expect(shiftID == shift.id)
            rejected = true
        }
        #expect(rejected)
        #expect(clockCalls == 1)
        #expect(try storage.load() == original)
        #expect(storedRateStates(try context.fetch(NSFetchRequest<PayRateV7Entity>(entityName: "PayRateEntity"))) == before)
        #expect(context.hasChanges == false)
        try close(stack)
        let reopened = try await CoreDataStack.load(storeURL: storeURL)
        stacks.append(reopened)
        let restored = try #require(try JobStorage(stack: reopened).load())
        #expect(restored == original)
        #expect(restored.workType(id: renameTargetID)?.payRates.contains { $0.id == addedRateID } == false)
        #expect(try ShiftStorage(stack: reopened).loadAll(forJobID: original.id) == [shift])
    }

    @Test("Accepted future rate persists without changing historical payroll across SQLite reopen")
    func futureRatePreservesPersistedHistory() async throws {
        let storeURL = try makeTemporaryStoreURL()
        var stacks: [CoreDataStack] = []
        defer { removeTemporaryStoreDirectory(for: storeURL, stacks: stacks) }
        let stack = try await CoreDataStack.load(storeURL: storeURL)
        stacks.append(stack)
        let original = try makeRenameJob()
        let historical = try rateProtectionShift(day: 1)
        let future = try rateProtectionShift(day: 10)
        let storage = JobStorage(stack: stack, now: { historical.end })
        try storage.save(original)
        let shiftStorage = ShiftStorage(stack: stack)
        try shiftStorage.save(historical, forJobID: historical.jobID)
        try shiftStorage.save(future, forJobID: future.jobID)
        let added = try PayRate(id: addedRateID, amount: 150, effectiveFrom: LocalDate(year: 2026, month: 3, day: 5))
        let updated = try storage.addPayRate(added, toWorkTypeID: renameTargetID, inJobID: renameJobID)
        #expect(try updated.applicablePayRate(for: historical).amount == 125)
        #expect(try updated.applicablePayRate(for: future).amount == 150)
        #expect(try updated.basePay(for: historical) == 250)
        #expect(try updated.basePay(for: future) == 300)
        try close(stack)
        let reopened = try await CoreDataStack.load(storeURL: storeURL)
        stacks.append(reopened)
        let restored = try #require(try JobStorage(stack: reopened).load())
        #expect(restored == updated)
        #expect(try ShiftStorage(stack: reopened).loadAll(forJobID: original.id) == [historical, future])
        #expect(try restored.basePay(for: historical) == 250)
        #expect(try restored.basePay(for: future) == 300)
    }

    @Test("Same exact rate amount with a new ID is persisted for protected Shifts")
    func persistsSameAmountNewRateIdentity() async throws {
        let storeURL = try makeTemporaryStoreURL()
        var stacks: [CoreDataStack] = []
        defer { removeTemporaryStoreDirectory(for: storeURL, stacks: stacks) }
        let stack = try await CoreDataStack.load(storeURL: storeURL)
        stacks.append(stack)
        let shift = try rateProtectionShift(day: 10)
        let storage = JobStorage(stack: stack, now: { shift.end })
        try storage.save(makeRenameJob())
        try ShiftStorage(stack: stack).save(shift, forJobID: shift.jobID)
        let added = try PayRate(id: addedRateID, amount: 125, effectiveFrom: LocalDate(year: 2026, month: 3, day: 1))
        let updated = try storage.addPayRate(added, toWorkTypeID: renameTargetID, inJobID: renameJobID)
        #expect(try updated.applicablePayRate(for: shift) == added)
        #expect(try updated.basePay(for: shift) == 250)
        let rates = try stack.viewContext.fetch(NSFetchRequest<PayRateV7Entity>(entityName: "PayRateEntity"))
        #expect(rates.filter { $0.id == addedRateID }.count == 1)
        #expect(stack.viewContext.hasChanges == false)
    }

    @Test("Corrupted Shift loading fails closed before any PayRate insertion")
    func shiftLoadFailureDoesNotInsertRate() async throws {
        let storeURL = try makeTemporaryStoreURL()
        var stacks: [CoreDataStack] = []
        defer { removeTemporaryStoreDirectory(for: storeURL, stacks: stacks) }
        let stack = try await CoreDataStack.load(storeURL: storeURL)
        stacks.append(stack)
        var clockCalls = 0
        let storage = JobStorage(stack: stack, now: {
            clockCalls += 1
            return Date(timeIntervalSinceReferenceDate: 0)
        })
        let original = try makeRenameJob()
        try storage.save(original)
        let shift = try rateProtectionShift(day: 10)
        try ShiftStorage(stack: stack).save(shift, forJobID: shift.jobID)
        let context = stack.viewContext
        let entity = try #require(try context.fetch(NSFetchRequest<ShiftEntity>(entityName: "ShiftEntity")).first)
        entity.workType = nil
        try context.save()
        let before = storedRateStates(try context.fetch(NSFetchRequest<PayRateV7Entity>(entityName: "PayRateEntity")))
        let added = try PayRate(id: addedRateID, amount: 150, effectiveFrom: LocalDate(year: 2026, month: 3, day: 1))
        var rejected = false
        do {
            _ = try storage.addPayRate(added, toWorkTypeID: renameTargetID, inJobID: renameJobID)
            Issue.record("A rate was saved without a valid persisted Shift snapshot")
        } catch JobStorageError.shiftLoadFailed(underlying: .corruptedData(.missingShiftWorkType(let shiftID))) {
            #expect(shiftID == shift.id)
            rejected = true
        }
        #expect(rejected)
        #expect(clockCalls == 0)
        #expect(try storage.load() == original)
        #expect(storedRateStates(try context.fetch(NSFetchRequest<PayRateV7Entity>(entityName: "PayRateEntity"))) == before)
        #expect(context.hasChanges == false)
    }

    @Test("A real read-only SQLite save failure rolls back the accepted candidate")
    func acceptedRateSaveFailureRollsBack() async throws {
        let storeURL = try makeTemporaryStoreURL()
        var stacks: [CoreDataStack] = []
        defer { removeTemporaryStoreDirectory(for: storeURL, stacks: stacks) }
        let stack = try await CoreDataStack.load(storeURL: storeURL)
        stacks.append(stack)
        let original = try makeRenameJob()
        try JobStorage(stack: stack).save(original)
        let selectedURL = try #require(stack.viewContext.persistentStoreCoordinator?.persistentStores.first?.url)
        try close(stack)
        let context = stack.viewContext
        let coordinator = try #require(context.persistentStoreCoordinator)
        _ = try coordinator.addPersistentStore(
            ofType: NSSQLiteStoreType, configurationName: nil, at: selectedURL,
            options: [NSReadOnlyPersistentStoreOption: true]
        )
        let storage = JobStorage(stack: stack, now: { Date(timeIntervalSinceReferenceDate: 0) })
        let before = storedRateStates(try context.fetch(NSFetchRequest<PayRateV7Entity>(entityName: "PayRateEntity")))
        let added = try PayRate(id: addedRateID, amount: 150, effectiveFrom: LocalDate(year: 2026, month: 3, day: 1))
        var rejected = false
        do {
            _ = try storage.addPayRate(added, toWorkTypeID: renameTargetID, inJobID: renameJobID)
            Issue.record("A read-only store accepted a write")
        } catch JobStorageError.saveFailed {
            rejected = true
        }
        #expect(rejected)
        #expect(context.hasChanges == false)
        #expect(try storage.load() == original)
        #expect(storedRateStates(try context.fetch(NSFetchRequest<PayRateV7Entity>(entityName: "PayRateEntity"))) == before)
    }

    @Test("Job rename rejects pending metadata without saving or rolling back it",
          arguments: [false, true])
    func rejectsJobRenameWithPendingMetadata(_ readOnly: Bool) async throws {
        let url = try makeTemporaryStoreURL()
        var stacks: [CoreDataStack] = []
        defer { removeTemporaryStoreDirectory(for: url, stacks: stacks) }
        let stack = try await CoreDataStack.load(storeURL: url)
        stacks.append(stack)
        try seedScopedJobs(in: stack.viewContext)
        if readOnly {
            let selectedURL = try #require(stack.viewContext.persistentStoreCoordinator?.persistentStores.first?.url)
            try close(stack)
            let coordinator = try #require(stack.viewContext.persistentStoreCoordinator)
            _ = try coordinator.addPersistentStore(
                ofType: NSSQLiteStoreType, configurationName: nil, at: selectedURL,
                options: [NSReadOnlyPersistentStoreOption: true]
            )
        }
        let context = stack.viewContext
        let storage = JobStorage(stack: stack)
        let originalA = try storage.load(forJobID: renameJobID)
        let originalB = try storage.load(forJobID: renameOtherID)
        let jobs = try context.fetch(NSFetchRequest<JobEntity>(entityName: "JobEntity"))
        let sentinel = try #require(jobs.first { $0.id == renameOtherID })
        #expect(sentinel.name == nil)
        #expect(!context.hasChanges)
        sentinel.name = "Pending B"
        #expect(context.hasChanges)
        var rejected = false
        do {
            _ = try storage.renameWorkType(id: renameTargetID, to: "Committed A", inJobID: renameJobID)
            Issue.record("Dirty context accepted Job rename")
        } catch JobStorageError.pendingContextChanges {
            rejected = true
        }
        #expect(rejected)
        #expect(try storage.load(forJobID: renameJobID) == originalA)
        #expect(sentinel.name == "Pending B")
        #expect(context.hasChanges)
        // Clean-entry lookup would reject this missing identity instead.
        do {
            _ = try storage.renameWorkType(id: renameTargetID, to: "Missing Job", inJobID: addedRateID)
            Issue.record("Missing identity bypassed the dirty-context precondition")
        } catch JobStorageError.pendingContextChanges {
            #expect(sentinel.name == "Pending B")
        }
        #expect(try storage.load(forJobID: renameOtherID) == originalB)
        #expect(try context.fetch(NSFetchRequest<WorkTypeEntity>(entityName: "WorkTypeEntity")).count == 2)
        #expect(try context.fetch(NSFetchRequest<PayRateV7Entity>(entityName: "PayRateEntity")).count == 2)
        try close(stack)
        let reopened = try await CoreDataStack.load(storeURL: url)
        stacks.append(reopened)
        let restored = JobStorage(stack: reopened)
        #expect(try restored.load(forJobID: renameJobID) == originalA)
        #expect(try restored.load(forJobID: renameOtherID) == originalB)
        let catalog = try restored.loadCatalog()
        #expect(catalog.count == 2)
        #expect(catalog.first { $0.job.id == renameOtherID }?.name == nil)
        #expect(!reopened.viewContext.hasChanges)
    }

    @Test("Job save/addWorkType/archive reject dirty entry and preserve the committed graph",
          arguments: 0...2)
    func rejectsRemainingJobWritersWithPendingMetadata(_ operation: Int) async throws {
        let url = try makeTemporaryStoreURL()
        var stacks: [CoreDataStack] = []
        defer { removeTemporaryStoreDirectory(for: url, stacks: stacks) }
        let stack = try await CoreDataStack.load(storeURL: url)
        stacks.append(stack)
        let storage = JobStorage(stack: stack)
        let original = try makeRenameJob()
        try storage.save(original)
        let context = stack.viewContext
        let sentinel = try #require(context.fetch(NSFetchRequest<JobEntity>(entityName: "JobEntity")).first)
        let ratesBefore = storedRateStates(try context.fetch(NSFetchRequest<PayRateV7Entity>(entityName: "PayRateEntity")))
        #expect(!context.hasChanges)
        sentinel.name = "Pending Job metadata"
        #expect(context.hasChanges)
        let inserted = context.insertedObjects
        let updated = context.updatedObjects
        let deleted = context.deletedObjects
        let extra = WorkType(id: addedRateID, name: "Extra", basePayBasis: .hourly,
                             payRateHistory: try PayRateHistory(payRates: [
                                PayRate(id: renameJobID, amount: 200, effectiveFrom: nil)
                             ]))
        var rejected = false
        do {
            switch operation {
            case 0: try storage.save(original)
            case 1: _ = try storage.addWorkType(extra, toJobID: original.id)
            default: _ = try storage.archiveWorkType(id: renameTargetID, inJobID: original.id)
            }
            Issue.record("Job writer accepted pending context changes")
        } catch JobStorageError.pendingContextChanges {
            rejected = true
        }
        #expect(rejected)
        #expect(sentinel.name == "Pending Job metadata")
        #expect(context.hasChanges)
        #expect(context.insertedObjects == inserted)
        #expect(context.updatedObjects == updated)
        #expect(context.deletedObjects == deleted)
        #expect(try storage.load(forJobID: original.id) == original)
        #expect(try context.fetch(NSFetchRequest<JobEntity>(entityName: "JobEntity")).count == 1)
        #expect(try context.fetch(NSFetchRequest<WorkTypeEntity>(entityName: "WorkTypeEntity")).count == original.workTypes.count)
        #expect(storedRateStates(try context.fetch(NSFetchRequest<PayRateV7Entity>(entityName: "PayRateEntity"))) == ratesBefore)
        try close(stack)
        let reopened = try await CoreDataStack.load(storeURL: url)
        stacks.append(reopened)
        let catalog = try JobStorage(stack: reopened).loadCatalog()
        #expect(catalog.count == 1)
        #expect(catalog.first?.job == original)
        #expect(catalog.first?.name == nil)
        #expect(!reopened.viewContext.hasChanges)
    }

    @Test("Characterization: read-only catalog sees pending metadata without committing it")
    func characterizesPendingCatalogRead() async throws {
        let url = try makeTemporaryStoreURL()
        var stacks: [CoreDataStack] = []
        defer { removeTemporaryStoreDirectory(for: url, stacks: stacks) }
        let stack = try await CoreDataStack.load(storeURL: url)
        stacks.append(stack)
        try seedScopedJobs(in: stack.viewContext)
        let storage = JobStorage(stack: stack)
        let baseline = try storage.loadCatalog()
        let entity = try #require(stack.viewContext.fetch(
            NSFetchRequest<JobEntity>(entityName: "JobEntity")).first { $0.id == renameOtherID })
        #expect(entity.name == nil)
        entity.name = "Unsaved catalog name"
        #expect(stack.viewContext.hasChanges)
        let pending = try storage.loadCatalog()
        #expect(pending.count == baseline.count)
        #expect(pending.map(\.job) == baseline.map(\.job))
        #expect(pending.first { $0.job.id == renameOtherID }?.name == "Unsaved catalog name")
        #expect(stack.viewContext.hasChanges)
        try close(stack)
        let reopened = try await CoreDataStack.load(storeURL: url)
        stacks.append(reopened)
        #expect(try JobStorage(stack: reopened).loadCatalog() == baseline)
        #expect(!reopened.viewContext.hasChanges)
    }

    @Test("PayRate writes reject pending Shift insert/update/delete before history and clock",
          arguments: 0...2)
    func rejectsPayRateWithPendingHistoricalSnapshot(_ operation: Int) async throws {
        let url = try makeTemporaryStoreURL()
        var stacks: [CoreDataStack] = []
        defer { removeTemporaryStoreDirectory(for: url, stacks: stacks) }
        let stack = try await CoreDataStack.load(storeURL: url)
        stacks.append(stack)
        let original = try makeRenameJob()
        try JobStorage(stack: stack).save(original)
        let shift = try Shift(
            id: addedRateID, jobID: renameJobID, workTypeID: renameTargetID,
            start: rateProtectionShift(day: 10).start,
            end: rateProtectionShift(day: 10).end
        )
        let history = ShiftStorage(stack: stack)
        if operation != 0 { try history.save(shift, forJobID: renameJobID) }
        let committedHistory = operation == 0 ? [] : [shift]
        #expect(try history.loadAll(forJobID: renameJobID) == committedHistory)
        let context = stack.viewContext
        let ratesBefore = try context.fetch(NSFetchRequest<PayRateV7Entity>(entityName: "PayRateEntity")).count
        #expect(!context.hasChanges)
        var pendingHistory: [Shift] = []
        if operation == 0 {
            let description = try #require(NSEntityDescription.entity(forEntityName: "ShiftEntity", in: context))
            let entity = ShiftEntity(entity: description, insertInto: context)
            let type = try #require(context.fetch(NSFetchRequest<WorkTypeEntity>(entityName: "WorkTypeEntity"))
                .first { $0.id == renameTargetID })
            entity.id = shift.id
            entity.start = shift.start
            entity.end = shift.end
            entity.job = type.job
            entity.workType = type
            pendingHistory = [shift]
        } else {
            let entity = try #require(context.fetch(NSFetchRequest<ShiftEntity>(entityName: "ShiftEntity")).first)
            if operation == 1 {
                let future = try Shift(id: shift.id, jobID: shift.jobID, workTypeID: shift.workTypeID,
                                       start: shift.start.addingTimeInterval(30 * 86_400),
                                       end: shift.end.addingTimeInterval(30 * 86_400))
                entity.start = future.start
                entity.end = future.end
                pendingHistory = [future]
            } else {
                context.delete(entity)
            }
        }
        #expect(context.hasChanges)
        #expect(try history.loadAll(forJobID: renameJobID) == pendingHistory)
        #expect(context.hasChanges)
        let inserted = context.insertedObjects
        let updated = context.updatedObjects
        let deleted = context.deletedObjects
        var clockCalls = 0
        let storage = JobStorage(stack: stack, now: { clockCalls += 1; return shift.end })
        let rate = try PayRate(id: renameJobID, amount: 150,
                               effectiveFrom: LocalDate(year: 2026, month: 3, day: 1))
        var rejected = false
        do {
            _ = try storage.addPayRate(rate, toWorkTypeID: renameTargetID, inJobID: renameJobID)
            Issue.record("Dirty Shift snapshot accepted PayRate mutation")
        } catch JobStorageError.pendingContextChanges {
            rejected = true
        }
        #expect(clockCalls == 0)
        #expect(rejected)
        #expect(context.hasChanges)
        #expect(context.insertedObjects == inserted)
        #expect(context.updatedObjects == updated)
        #expect(context.deletedObjects == deleted)
        #expect(try history.loadAll(forJobID: renameJobID) == pendingHistory)
        let ratesAfter = try context.fetch(NSFetchRequest<PayRateV7Entity>(entityName: "PayRateEntity"))
        #expect(ratesAfter.count == ratesBefore)
        #expect(!ratesAfter.contains { $0.id == rate.id })
        #expect(try storage.load(forJobID: renameJobID) == original)
        try close(stack)
        let reopened = try await CoreDataStack.load(storeURL: url)
        stacks.append(reopened)
        let restoredJob = try JobStorage(stack: reopened).load(forJobID: renameJobID)
        #expect(restoredJob == original)
        #expect(try ShiftStorage(stack: reopened).loadAll(forJobID: renameJobID)
                == committedHistory)
        #expect(try reopened.viewContext.fetch(NSFetchRequest<ShiftEntity>(entityName: "ShiftEntity")).count
                == committedHistory.count)
        #expect(try reopened.viewContext.fetch(NSFetchRequest<PayRateV7Entity>(entityName: "PayRateEntity")).count
                == ratesBefore)
        #expect(!reopened.viewContext.hasChanges)
    }

    private func rateProtectionShift(day: Int) throws -> Shift {
        let zone = try #require(TimeZone(identifier: "Europe/Stockholm"))
        let start = try LocalDate(year: 2026, month: 3, day: day).startOfDay(in: zone).addingTimeInterval(9 * 3_600)
        return try Shift(jobID: renameJobID, workTypeID: renameTargetID, start: start, end: start.addingTimeInterval(2 * 3_600))
    }

    @Test("Scoped mutations isolate colliding WorkType IDs and survive SQLite reopen")
    func scopedWorkTypeMutationsSurviveReopen() async throws {
        let url = try makeTemporaryStoreURL()
        var stacks: [CoreDataStack] = []
        defer { removeTemporaryStoreDirectory(for: url, stacks: stacks) }
        let stack = try await CoreDataStack.load(storeURL: url)
        stacks.append(stack)
        try seedScopedJobs(in: stack.viewContext)
        let storage = JobStorage(stack: stack)
        let originalA = try storage.load(forJobID: renameJobID)
        let originalB = try storage.load(forJobID: renameOtherID)
        #expect(originalA.id != originalB.id)
        let renamed = try storage.renameWorkType(id: renameTargetID, to: " Job A ", inJobID: renameJobID)
        #expect(renamed.workType(id: renameTargetID)?.name == "Job A")
        let extra = WorkType(id: addedRateID, name: "Extra", basePayBasis: .fixedPerShift,
                            payRateHistory: try PayRateHistory(payRates: [
                                PayRate(id: renameDatedRateID, amount: #require(Decimal(string: "1.004")), effectiveFrom: nil)
                            ]))
        let added = try storage.addWorkType(extra, toJobID: renameJobID)
        #expect(added.workType(id: extra.id) == extra)
        #expect(try storage.load(forJobID: renameOtherID) == originalB)
        #expect(throws: JobStorageError.self) {
            try storage.addWorkType(extra, toJobID: renameJobID)
        }
        #expect(throws: JobStorageError.self) {
            try storage.renameWorkType(id: extra.id, to: " ", inJobID: renameJobID)
        }
        #expect(throws: JobStorageError.self) {
            try storage.renameWorkType(id: extra.id, to: "Foreign", inJobID: renameOtherID)
        }
        let archived = try storage.archiveWorkType(id: renameTargetID, inJobID: renameJobID)
        #expect(archived.workType(id: renameTargetID)?.isArchived == true)
        #expect(try storage.load(forJobID: renameOtherID) == originalB)
        #expect(throws: JobStorageError.self) {
            try storage.archiveWorkType(id: renameTargetID, inJobID: renameJobID)
        }
        #expect(!stack.viewContext.hasChanges)
        try close(stack)
        let reopened = try await CoreDataStack.load(storeURL: url)
        stacks.append(reopened)
        let restoredA = try JobStorage(stack: reopened).load(forJobID: renameJobID)
        #expect(restoredA == archived)
        #expect(try JobStorage(stack: reopened).load(forJobID: renameOtherID) == originalB)
    }

    @Test("Job A rate changes ignore Job B history but protect Job A exact gross")
    func scopedHistoricalRateGuardSurvivesReopen() async throws {
        let url = try makeTemporaryStoreURL()
        var stacks: [CoreDataStack] = []
        defer { removeTemporaryStoreDirectory(for: url, stacks: stacks) }
        let stack = try await CoreDataStack.load(storeURL: url)
        stacks.append(stack)
        try seedScopedJobs(in: stack.viewContext)
        let zone = try #require(TimeZone(identifier: "Europe/Stockholm"))
        let start = try LocalDate(year: 2026, month: 1, day: 10).startOfDay(in: zone)
        let now = start.addingTimeInterval(10 * 86_400)
        var clockReads = 0
        let storage = JobStorage(stack: stack, now: { clockReads += 1; return now })
        let shifts = ShiftStorage(stack: stack)
        let b = try Shift(id: renameDatedRateID, jobID: renameOtherID, workTypeID: renameTargetID,
                          start: start, end: start.addingTimeInterval(3_600))
        try shifts.save(b, forJobID: b.jobID)
        let originalB = try storage.load(forJobID: b.jobID)
        let grossB = try originalB.basePay(for: b)
        let exactRate = try #require(Decimal(string: "130.004"))
        let aRate = try PayRate(id: addedRateID, amount: exactRate,
                               effectiveFrom: LocalDate(year: 2026, month: 1, day: 5))
        let updatedA = try storage.addPayRate(aRate, toWorkTypeID: renameTargetID, inJobID: renameJobID)
        #expect(clockReads == 1)
        let a = try Shift(id: renameInitialRateID, jobID: renameJobID, workTypeID: renameTargetID,
                          start: start, end: start.addingTimeInterval(3_600))
        try shifts.save(a, forJobID: a.jobID)
        let grossA = try updatedA.basePay(for: a)
        #expect(grossA == exactRate)
        let ratesBefore = storedRateStates(try stack.viewContext.fetch(
            NSFetchRequest<PayRateV7Entity>(entityName: "PayRateEntity")))
        do {
            _ = try storage.addPayRate(PayRate(id: renameTargetID, amount: 140,
                                              effectiveFrom: LocalDate(year: 2026, month: 1, day: 6)),
                                       toWorkTypeID: renameTargetID, inJobID: a.jobID)
            Issue.record("Own historical payroll was changed")
        } catch JobStorageError.historicalCompensationWouldChange(let typeID, let shiftID) {
            #expect(typeID == renameTargetID)
            #expect(shiftID == a.id)
        }
        #expect(clockReads == 2)
        #expect(!stack.viewContext.hasChanges)
        #expect(storedRateStates(try stack.viewContext.fetch(
            NSFetchRequest<PayRateV7Entity>(entityName: "PayRateEntity"))) == ratesBefore)
        let same = try storage.addPayRate(PayRate(id: renameTargetID, amount: exactRate,
                                                 effectiveFrom: LocalDate(year: 2026, month: 1, day: 7)),
                                          toWorkTypeID: renameTargetID, inJobID: a.jobID)
        #expect(try same.basePay(for: a) == grossA)
        let future = try storage.addPayRate(PayRate(id: renameJobID, amount: #require(Decimal(string: "200.004")),
                                                   effectiveFrom: LocalDate(year: 2026, month: 2, day: 1)),
                                            toWorkTypeID: renameTargetID, inJobID: a.jobID)
        #expect(clockReads == 4)
        #expect(try future.basePay(for: a) == grossA)
        #expect(try storage.load(forJobID: b.jobID) == originalB)
        try close(stack)
        let reopened = try await CoreDataStack.load(storeURL: url)
        stacks.append(reopened)
        let loaded = JobStorage(stack: reopened)
        #expect(try loaded.load(forJobID: a.jobID) == future)
        #expect(try loaded.load(forJobID: b.jobID) == originalB)
        #expect(try loaded.load(forJobID: a.jobID).basePay(for: a) == grossA)
        #expect(try loaded.load(forJobID: b.jobID).basePay(for: b) == grossB)
    }

    @Test("Archived Job rejects every scoped mutation without touching either graph", arguments: 0...3)
    func archivedJobRejectsScopedMutation(_ operation: Int) async throws {
        let url = try makeTemporaryStoreURL()
        var stacks: [CoreDataStack] = []
        defer { removeTemporaryStoreDirectory(for: url, stacks: stacks) }
        let stack = try await CoreDataStack.load(storeURL: url)
        stacks.append(stack)
        try seedScopedJobs(in: stack.viewContext)
        let aEntity = try #require(try stack.viewContext.fetch(
            NSFetchRequest<JobEntity>(entityName: "JobEntity")).first { $0.id == renameJobID })
        aEntity.isArchived = true
        try stack.viewContext.save()
        let storage = JobStorage(stack: stack)
        let a = try storage.load(forJobID: renameJobID)
        let b = try storage.load(forJobID: renameOtherID)
        do {
            switch operation {
            case 0: _ = try storage.addWorkType(try #require(a.soleWorkType), toJobID: a.id)
            case 1: _ = try storage.renameWorkType(id: renameTargetID, to: "Changed", inJobID: a.id)
            case 2: _ = try storage.archiveWorkType(id: renameTargetID, inJobID: a.id)
            default: _ = try storage.addPayRate(PayRate(id: addedRateID, amount: 140,
                                                       effectiveFrom: LocalDate(year: 2026, month: 2, day: 1)),
                                                toWorkTypeID: renameTargetID, inJobID: a.id)
            }
            Issue.record("Archived Job accepted mutation")
        } catch JobStorageError.jobArchived(let id) { #expect(id == a.id) }
        #expect(!stack.viewContext.hasChanges)
        _ = try storage.renameWorkType(id: renameTargetID, to: "Active B", inJobID: b.id)
        let updatedB = try storage.load(forJobID: b.id)
        try close(stack)
        let reopened = try await CoreDataStack.load(storeURL: url)
        stacks.append(reopened)
        #expect(try JobStorage(stack: reopened).load(forJobID: a.id) == a)
        #expect(try JobStorage(stack: reopened).load(forJobID: b.id) == updatedB)
    }

    @Test("Scoped lookup rejects missing and duplicate Job identities")
    func scopedLookupRejectsMissingAndDuplicateIDs() async throws {
        let url = try makeTemporaryStoreURL()
        var stacks: [CoreDataStack] = []
        defer { removeTemporaryStoreDirectory(for: url, stacks: stacks) }
        let stack = try await CoreDataStack.load(storeURL: url)
        stacks.append(stack)
        try seedScopedJobs(in: stack.viewContext)
        let storage = JobStorage(stack: stack)
        do {
            _ = try storage.load(forJobID: addedRateID)
            Issue.record("Missing Job accepted")
        } catch JobStorageError.jobNotFound(let id) { #expect(id == addedRateID) }
        let entity = try #require(try stack.viewContext.fetch(
            NSFetchRequest<JobEntity>(entityName: "JobEntity")).first { $0.id == renameOtherID })
        entity.id = renameJobID
        try stack.viewContext.save()
        do {
            _ = try storage.load(forJobID: renameJobID)
            Issue.record("Duplicate Job accepted")
        } catch JobStorageError.corruptedData(.duplicateJobIdentity(let id)) {
            #expect(id == renameJobID)
        }
        #expect(!stack.viewContext.hasChanges)
    }

    @Test("Scoped decoding rejects missing or foreign canonical relationship owners", arguments: 0...3)
    func scopedRelationshipCorruption(_ corruption: Int) async throws {
        let url = try makeTemporaryStoreURL()
        var stacks: [CoreDataStack] = []
        defer { removeTemporaryStoreDirectory(for: url, stacks: stacks) }
        let stack = try await CoreDataStack.load(storeURL: url)
        stacks.append(stack)
        try seedScopedJobs(in: stack.viewContext)
        let jobs = try stack.viewContext.fetch(NSFetchRequest<JobEntity>(entityName: "JobEntity"))
        let a = try #require(jobs.first { $0.id == renameJobID })
        let b = try #require(jobs.first { $0.id == renameOtherID })
        let type = try #require(a.workTypes?.allObjects.first as? WorkTypeEntity)
        let rate = try #require(type.payRates?.allObjects.first as? PayRateV7Entity)
        // Simulate an inconsistent persisted inverse without Core Data repairing it.
        if corruption < 2 {
            type.setPrimitiveValue(corruption == 0 ? nil : b, forKey: "job")
        } else {
            rate.setPrimitiveValue(corruption == 2 ? nil : b, forKey: "job")
        }
        do {
            _ = try JobStorage(stack: stack).renameWorkType(id: type.id, to: "Rejected", inJobID: a.id)
            Issue.record("Corrupted canonical owner accepted")
        } catch JobStorageError.corruptedData(let failure) {
            switch (corruption, failure) {
            case (0, .invalidWorkTypesRelationship), (2, .invalidWorkTypePayRatesRelationship): break
            case (1, .workTypeBelongsToDifferentJob(let id, let expected, let actual)):
                #expect(id == type.id)
                #expect(expected == a.id)
                #expect(actual == b.id)
            case (3, .payRateBelongsToDifferentJob(let id, let expected, let actual)):
                #expect(id == rate.id)
                #expect(expected == a.id)
                #expect(actual == b.id)
            default: Issue.record("Unexpected corruption failure: \(failure)")
            }
        }
        #expect(type.name != "Rejected")
        #expect(!stack.viewContext.hasChanges)
    }

    @Test("Empty catalog and legacy startup remain read-only")
    func emptyCatalog() async throws {
        let url = try makeTemporaryStoreURL()
        var stacks: [CoreDataStack] = []
        defer { removeTemporaryStoreDirectory(for: url, stacks: stacks) }
        let stack = try await CoreDataStack.load(storeURL: url)
        stacks.append(stack)
        let storage = JobStorage(stack: stack)
        #expect(try storage.loadCatalog().isEmpty)
        #expect(try storage.loadCatalog().isEmpty)
        #expect(try storage.load() == nil)
        #expect(!stack.viewContext.hasChanges)
    }

    @Test("Production single Job catalog preserves defaults, full Job and startup across reopen")
    func singleJobCatalogSurvivesReopen() async throws {
        let url = try makeTemporaryStoreURL()
        var stacks: [CoreDataStack] = []
        defer { removeTemporaryStoreDirectory(for: url, stacks: stacks) }
        let stack = try await CoreDataStack.load(storeURL: url)
        stacks.append(stack)
        let original = try makeRenameJob()
        let storage = JobStorage(stack: stack)
        try storage.save(original)
        let expected = [JobCatalogEntry(job: original, name: nil, isArchived: false)]
        #expect(try storage.loadCatalog() == expected)
        #expect(try storage.loadCatalog() == expected)
        #expect(try storage.load() == original)
        do {
            try storage.save(original)
            Issue.record("Second production Job was accepted")
        } catch JobStorageError.jobAlreadyExists {
            #expect(try storage.loadCatalog() == expected)
        }
        #expect(!stack.viewContext.hasChanges)
        try close(stack)
        let reopened = try await CoreDataStack.load(storeURL: url)
        stacks.append(reopened)
        #expect(try JobStorage(stack: reopened).loadCatalog() == expected)
        #expect(try JobStorage(stack: reopened).load() == original)
        #expect(!reopened.viewContext.hasChanges)
    }

    @Test("Complete catalog order, exact metadata and colliding WorkTypes survive insertion reversal and reopen",
          arguments: [false, true])
    func multipleJobCatalogSurvivesReopen(reverseInsertion: Bool) async throws {
        let url = try makeTemporaryStoreURL()
        var stacks: [CoreDataStack] = []
        defer { removeTemporaryStoreDirectory(for: url, stacks: stacks) }
        let stack = try await CoreDataStack.load(storeURL: url)
        stacks.append(stack)
        let expected = try seedCatalogJobs(reverseInsertion: reverseInsertion, in: stack.viewContext)
        let storage = JobStorage(stack: stack)
        let catalog = try storage.loadCatalog()
        #expect(catalog == expected)
        #expect(catalog.map(\.job.id) == [catalogID(4), catalogID(1), catalogID(2), catalogID(3)])
        #expect(catalog.map(\.name) == ["Archived", nil, "  AcME \n", ""])
        #expect(catalog.map(\.isArchived) == [true, false, true, false])
        #expect(Set(catalog.map(\.job.id)).count == 4)
        #expect(try storage.loadCatalog() == catalog)
        for entry in expected {
            #expect(try storage.load(forJobID: entry.job.id) == entry.job)
        }
        do {
            _ = try storage.load()
            Issue.record("Legacy startup accepted multiple Jobs")
        } catch JobStorageError.multipleJobsFound {
            #expect(try storage.loadCatalog() == expected)
        }
        do {
            try storage.save(try makeRenameJob())
            Issue.record("Production creation accepted multiple existing Jobs")
        } catch JobStorageError.multipleJobsFound {
            #expect(try storage.loadCatalog() == expected)
        }
        #expect(!stack.viewContext.hasChanges)
        try close(stack)
        let reopened = try await CoreDataStack.load(storeURL: url)
        stacks.append(reopened)
        #expect(try JobStorage(stack: reopened).loadCatalog() == expected)
        #expect(!reopened.viewContext.hasChanges)
    }

    @Test("Catalog rejects duplicate identity across the full set before decoding corrupted metadata",
          arguments: [false, true])
    func catalogRejectsDuplicateBeforeDecoding(reverseInsertion: Bool) async throws {
        let url = try makeTemporaryStoreURL()
        var stacks: [CoreDataStack] = []
        defer { removeTemporaryStoreDirectory(for: url, stacks: stacks) }
        let stack = try await CoreDataStack.load(storeURL: url)
        stacks.append(stack)
        _ = try seedCatalogJobs(reverseInsertion: reverseInsertion, in: stack.viewContext)
        let request = NSFetchRequest<JobEntity>(entityName: "JobEntity")
        let entities = try stack.viewContext.fetch(request)
        let first = try #require(entities.first { $0.id == catalogID(1) })
        let duplicate = try #require(entities.first { $0.id == catalogID(2) })
        let newest = try #require(entities.first { $0.id == catalogID(4) })
        duplicate.id = first.id
        newest.timeZoneIdentifier = "Invalid/Zone"
        try stack.viewContext.save()
        let beforeRates = storedRateStates(try stack.viewContext.fetch(
            NSFetchRequest<PayRateV7Entity>(entityName: "PayRateEntity")))
        for _ in 0..<2 {
            do {
                _ = try JobStorage(stack: stack).loadCatalog()
                Issue.record("Catalog returned entries with duplicate identity")
            } catch JobStorageError.corruptedData(.duplicateJobIdentity(let id)) {
                #expect(id == catalogID(1))
            }
        }
        #expect(!stack.viewContext.hasChanges)
        #expect(storedRateStates(try stack.viewContext.fetch(
            NSFetchRequest<PayRateV7Entity>(entityName: "PayRateEntity"))) == beforeRates)
        stack.viewContext.reset()
        let persisted = try stack.viewContext.fetch(request)
        #expect(persisted.count == 4)
        #expect(persisted.filter { $0.id == catalogID(1) }.count == 2)
        #expect(persisted.first { $0.id == catalogID(4) }?.timeZoneIdentifier == "Invalid/Zone")
    }

    @Test("One corrupted Job fails the complete catalog without repair regardless of insertion order",
          arguments: [false, true])
    func catalogRejectsCorruptedJob(reverseInsertion: Bool) async throws {
        let url = try makeTemporaryStoreURL()
        var stacks: [CoreDataStack] = []
        defer { removeTemporaryStoreDirectory(for: url, stacks: stacks) }
        let stack = try await CoreDataStack.load(storeURL: url)
        stacks.append(stack)
        let expected = try seedCatalogJobs(reverseInsertion: reverseInsertion, in: stack.viewContext)
        let request = NSFetchRequest<JobEntity>(entityName: "JobEntity")
        let corrupted = try #require(try stack.viewContext.fetch(request).first { $0.id == catalogID(2) })
        corrupted.timeZoneIdentifier = "Invalid/Zone"
        try stack.viewContext.save()
        for _ in 0..<2 {
            do {
                _ = try JobStorage(stack: stack).loadCatalog()
                Issue.record("Catalog silently skipped corrupted Job")
            } catch JobStorageError.corruptedData(.invalidTimeZoneIdentifier(let identifier)) {
                #expect(identifier == "Invalid/Zone")
            }
        }
        #expect(!stack.viewContext.hasChanges)
        stack.viewContext.reset()
        #expect(try stack.viewContext.fetch(request).count == 4)
        #expect(try stack.viewContext.fetch(request).first { $0.id == catalogID(2) }?.timeZoneIdentifier == "Invalid/Zone")
        for entry in expected where entry.job.id != catalogID(2) {
            #expect(try JobStorage(stack: stack).load(forJobID: entry.job.id) == entry.job)
        }
        #expect(!stack.viewContext.hasChanges)
    }

    private func catalogID(_ suffix: UInt8) -> UUID {
        UUID(uuid: (0x49, 0x2, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, suffix))
    }

    private func seedCatalogJobs(
        reverseInsertion: Bool, in context: NSManagedObjectContext
    ) throws -> [JobCatalogEntry] {
        let names: [String?] = [nil, "  AcME \n", "", "Archived"]
        let currencies = ["EUR", "SEK", "USD", "CAD"]
        let zones = ["Europe/Stockholm", "America/New_York", "Asia/Tokyo", "Europe/London"]
        let kinds = ["perShift", "weekly", "biweekly", "calendarMonthly"]
        let dates: [TimeInterval] = [900_000, 900_000, 800_000, 950_000]
        let anchor = try LocalDate(year: 2026, month: 1, day: 5)
        let cycles: [PayCalculationCycle] = [
            .perShift, .scheduled(.weekly(anchorDate: anchor)),
            .scheduled(.biweekly(anchorDate: anchor)), .scheduled(.calendarMonthly)
        ]
        let indexes = reverseInsertion ? [3, 2, 1, 0] : [0, 1, 2, 3]
        var expected: [JobCatalogEntry] = []
        for index in indexes {
            let id = catalogID(UInt8(index + 1))
            let rateID = catalogID(UInt8(index + 10))
            let amount = Decimal(index + 100)
            let date = Date(timeIntervalSinceReferenceDate: dates[index])
            let zone = try #require(TimeZone(identifier: zones[index]))
            let persisted = try insertPersistedJob(
                id: id, payRateID: rateID, payRateEffectiveFrom: nil, payRateAmount: amount,
                workTypeID: renameTargetID, timeZoneIdentifier: zone.identifier,
                payPeriodKind: kinds[index],
                payPeriodAnchorDate: (1...2).contains(index) ? anchor.startOfDay(in: zone) : nil,
                in: context
            )
            persisted.job.currencyCode = currencies[index]
            persisted.job.createdAt = date
            persisted.job.name = names[index]
            persisted.job.isArchived = index == 1 || index == 3
            let type = try #require(persisted.workType)
            type.name = "Type \(index)"
            type.isArchived = index == 2
            let workType = WorkType(id: renameTargetID, name: type.name, basePayBasis: .hourly,
                payRateHistory: try PayRateHistory(payRates: [
                    PayRate(id: rateID, amount: amount, effectiveFrom: nil)
                ]), isArchived: type.isArchived)
            let job = try Job(id: id, currencyCode: currencies[index], timeZoneIdentifier: zone.identifier,
                payCalculationCycle: cycles[index], workTypes: [workType], createdAt: date)
            expected.append(JobCatalogEntry(job: job, name: names[index], isArchived: persisted.job.isArchived))
        }
        try context.save()
        return expected.sorted {
            if $0.job.createdAt != $1.job.createdAt { return $0.job.createdAt > $1.job.createdAt }
            return $0.job.id.uuidString < $1.job.id.uuidString
        }
    }

    private func seedScopedJobs(in context: NSManagedObjectContext) throws {
        try insertPersistedJob(id: renameJobID, payRateID: renameInitialRateID,
                               payRateEffectiveFrom: nil, payRateAmount: 120,
                               workTypeID: renameTargetID, payPeriodKind: "perShift",
                               payPeriodAnchorDate: nil, in: context)
        try insertPersistedJob(id: renameOtherID, payRateID: renameOtherRateID,
                               payRateEffectiveFrom: nil, payRateAmount: 500,
                               workTypeBasePayKind: "fixedPerShift", legacyBasePayKind: "fixedPerShift",
                               workTypeID: renameTargetID,
                               payPeriodKind: "perShift", payPeriodAnchorDate: nil, in: context)
        try context.save()
    }

    private func makeRenameJob() throws -> Job {
        let target = WorkType(
            id: renameTargetID,
            name: "Lectures",
            basePayBasis: .hourly,
            payRateHistory: try PayRateHistory(payRates: [
                try PayRate(id: renameInitialRateID, amount: 100, effectiveFrom: nil),
                try PayRate(
                    id: renameDatedRateID,
                    amount: 125,
                    effectiveFrom: LocalDate(year: 2026, month: 2, day: 1)
                )
            ])
        )
        let other = WorkType(
            id: renameOtherID,
            name: "Exams",
            basePayBasis: .fixedPerShift,
            payRateHistory: try PayRateHistory(payRates: [
                try PayRate(id: renameOtherRateID, amount: 500, effectiveFrom: nil)
            ])
        )
        return try Job(
            id: renameJobID,
            currencyCode: "EUR",
            timeZoneIdentifier: "Europe/Stockholm",
            payCalculationCycle: .perShift,
            workTypes: [other, target],
            createdAt: Date(timeIntervalSinceReferenceDate: 800_000)
        )
    }

    private func storedRateStates(_ payRates: [PayRateV7Entity]) -> [UUID: StoredRateState] {
        Dictionary(uniqueKeysWithValues: payRates.map { payRate in
            (
                payRate.id,
                StoredRateState(
                    objectID: payRate.objectID,
                    amount: NSDecimalNumber(string: payRate.amount, locale: Locale(identifier: "en_US_POSIX")).decimalValue,
                    effectiveFrom: payRate.effectiveFrom,
                    jobID: payRate.job.id,
                    workTypeID: payRate.workType?.id
                )
            )
        })
    }

    private func makeTemporaryStoreURL() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ShiftLedgerTests", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)

        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true,
            attributes: nil
        )

        return directory.appendingPathComponent("ShiftLedger.sqlite")
    }

    private func removeTemporaryStoreDirectory(for storeURL: URL, stacks: [CoreDataStack]) {
        for stack in stacks {
            let context = stack.viewContext
            context.reset()

            guard let coordinator = context.persistentStoreCoordinator else {
                continue
            }

            for persistentStore in coordinator.persistentStores {
                do {
                    try coordinator.remove(persistentStore)
                } catch {
                    Issue.record(error)
                }
            }
        }

        do {
            try FileManager.default.removeItem(at: storeURL.deletingLastPathComponent())
        } catch {
            Issue.record(error)
        }
    }

    private func close(_ stack: CoreDataStack) throws {
        let context = stack.viewContext
        context.reset()
        guard let coordinator = context.persistentStoreCoordinator else {
            return
        }
        for persistentStore in coordinator.persistentStores {
            try coordinator.remove(persistentStore)
        }
    }

    private func makeJob(
        id: UUID,
        payRates: [PayRate],
        basePayBasis: BasePayBasis = .hourly,
        payCalculationCycle: PayCalculationCycle? = nil
    ) throws -> Job {
        let cycle = try payCalculationCycle ?? .scheduled(
            .weekly(anchorDate: LocalDate(year: 2026, month: 1, day: 1))
        )
        return try Job(
            id: id,
            currencyCode: "EUR",
            timeZoneIdentifier: "Europe/Stockholm",
            basePayBasis: basePayBasis,
            payCalculationCycle: cycle,
            payRates: payRates,
            createdAt: Date(timeIntervalSinceReferenceDate: 750_000)
        )
    }

    @discardableResult
    private func insertPersistedJob(
        id: UUID,
        payRateID: UUID,
        payRateEffectiveFrom: Date?,
        payRateAmount: Decimal = 120,
        includeInitialPayRate: Bool = true,
        additionalInitialPayRate: Bool = false,
        workTypeBasePayKind: String = "hourly",
        legacyBasePayKind: String? = "hourly",
        workTypeID: UUID? = nil,
        includeWorkType: Bool = true,
        timeZoneIdentifier: String = "Europe/Stockholm",
        payPeriodKind: String = "weekly",
        payPeriodAnchorDate: Date?,
        in context: NSManagedObjectContext
    ) throws -> (job: JobEntity, workType: WorkTypeEntity?, payRates: [PayRateV7Entity]) {
        let jobEntityDescription = try #require(
            NSEntityDescription.entity(forEntityName: "JobEntity", in: context)
        )
        let workTypeEntityDescription = try #require(
            NSEntityDescription.entity(forEntityName: "WorkTypeEntity", in: context)
        )
        let payRateEntityDescription = try #require(
            NSEntityDescription.entity(forEntityName: "PayRateEntity", in: context)
        )

        let jobEntity = JobEntity(entity: jobEntityDescription, insertInto: context)
        jobEntity.id = id
        jobEntity.currencyCode = "EUR"
        jobEntity.timeZoneIdentifier = timeZoneIdentifier
        jobEntity.basePayKind = legacyBasePayKind
        jobEntity.payPeriodKind = payPeriodKind
        jobEntity.payPeriodAnchorDate = payPeriodAnchorDate
        jobEntity.createdAt = Date(timeIntervalSinceReferenceDate: 900_000)

        let workTypeEntity: WorkTypeEntity?
        if includeWorkType {
            let entity = WorkTypeEntity(
                entity: workTypeEntityDescription,
                insertInto: context
            )
            entity.id = workTypeID ?? id
            entity.basePayKind = workTypeBasePayKind
            entity.job = jobEntity
            workTypeEntity = entity
        } else {
            workTypeEntity = nil
        }

        let payRateEntity = PayRateV7Entity(entity: payRateEntityDescription, insertInto: context)
        payRateEntity.id = payRateID
        payRateEntity.amount = String(describing: payRateAmount)
        payRateEntity.effectiveFrom = payRateEffectiveFrom
        payRateEntity.job = jobEntity
        payRateEntity.workType = workTypeEntity
        var payRateEntities = [payRateEntity]

        if includeInitialPayRate && payRateEffectiveFrom != nil {
            let initialPayRateEntity = PayRateV7Entity(entity: payRateEntityDescription, insertInto: context)
            initialPayRateEntity.id = UUID()
            initialPayRateEntity.amount = String(describing: 121)
            initialPayRateEntity.effectiveFrom = nil
            initialPayRateEntity.job = jobEntity
            initialPayRateEntity.workType = workTypeEntity
            payRateEntities.append(initialPayRateEntity)
        }

        if additionalInitialPayRate {
            let initialPayRateEntity = PayRateV7Entity(entity: payRateEntityDescription, insertInto: context)
            initialPayRateEntity.id = UUID()
            initialPayRateEntity.amount = String(describing: 121)
            initialPayRateEntity.effectiveFrom = nil
            initialPayRateEntity.job = jobEntity
            initialPayRateEntity.workType = workTypeEntity
            payRateEntities.append(initialPayRateEntity)
        }

        return (jobEntity, workTypeEntity, payRateEntities)
    }
}
