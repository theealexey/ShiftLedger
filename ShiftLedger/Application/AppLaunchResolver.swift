import Foundation
#if DEBUG
import CoreData
#endif

@MainActor
enum AppLaunchDestination: Equatable {
    case onboarding
    case main(Job)
    case jobSelection([JobCatalogEntry])
}

@MainActor
struct AppLaunchResolution {
    let composition: AppFlowComposition
    let destination: AppLaunchDestination
}

@MainActor
final class AppLaunchResolver {
    private let loadCoreDataStack: @MainActor () async throws -> CoreDataStack
    private let arguments: [String]

    init(
        loadCoreDataStack: @escaping @MainActor () async throws -> CoreDataStack = {
            try await CoreDataStack.load()
        },
        arguments: [String] = ProcessInfo.processInfo.arguments
    ) {
        self.loadCoreDataStack = loadCoreDataStack
        self.arguments = arguments
    }

    func resolve() async throws -> AppLaunchResolution {
        try prepareLaunchStateForUITesting()

        let stack = try await loadCoreDataStack()
        try Task.checkCancellation()

        let catalog = try loadInitialCatalog(from: stack)
        try Task.checkCancellation()
        let activeJobs = catalog.filter { !$0.isArchived }
        let destination: AppLaunchDestination
        if catalog.isEmpty {
            destination = .onboarding
        } else if activeJobs.count == 1, let entry = activeJobs.first {
            destination = .main(entry.job)
        } else {
            destination = .jobSelection(catalog)
        }

        return AppLaunchResolution(
            composition: AppFlowComposition(stack: stack),
            destination: destination
        )
    }

    private func prepareLaunchStateForUITesting() throws {
#if DEBUG
        if arguments.contains("-ui-testing-reset-store") {
            try CoreDataStack.resetPersistentStoreForUITesting()
        }
#endif
    }

    private func loadInitialCatalog(from stack: CoreDataStack) throws -> [JobCatalogEntry] {
        let jobStorage = JobStorage(stack: stack)
        let catalog = try jobStorage.loadCatalog()

#if DEBUG
        if arguments.contains("-ui-testing-seed-job-archive"), catalog.isEmpty,
           ProcessInfo.processInfo.environment["SHIFTLEDGER_UI_TEST_STORE"] == "1" {
            try seedJobArchiveFixture(in: stack, count: arguments.contains("-ui-testing-single-active-job") ? 1 : 2)
            return try jobStorage.loadCatalog()
        }
        if arguments.contains("-ui-testing-seed-job"), catalog.isEmpty {
            let job = try Job(
                currencyCode: "SEK",
                timeZoneIdentifier: "Europe/Stockholm",
                basePayBasis: .hourly,
                payCalculationCycle: .perShift,
                payRates: [
                    try PayRate(
                        amount: 100,
                        effectiveFrom: nil
                    )
                ],
                createdAt: Date(timeIntervalSinceReferenceDate: 0)
            )
            try jobStorage.save(job)
            return try jobStorage.loadCatalog()
        }
#endif

        return catalog
    }

#if DEBUG
    // The production Job creation path creates one Job. UI tests seed the existing
    // multi-Job catalog directly in the explicitly isolated test store.
    private func seedJobArchiveFixture(in stack: CoreDataStack, count: Int) throws {
        let context = stack.viewContext
        let historyDetails = arguments.contains("-ui-testing-archive-history-details")
        var jobs: [(UUID, WorkTypeEntity)] = []
        for index in 0..<count {
            let job = JobEntity(context: context)
            job.id = UUID()
            job.name = index == 0 && count > 1 ? "Primary Job with a long catalog name" : nil
            job.currencyCode = "EUR"
            job.timeZoneIdentifier = "Europe/Stockholm"
            job.payPeriodKind = "perShift"
            job.createdAt = Date(timeIntervalSinceReferenceDate: Double(index))
            let type = WorkTypeEntity(context: context)
            type.id = UUID()
            type.name = "Lectures"
            type.basePayKind = "fixedPerShift"
            type.job = job
            let rate = PayRateV7Entity(context: context)
            rate.id = UUID()
            rate.amount = "100.004"
            rate.job = job
            rate.workType = type
            jobs.append((job.id, type))
        }
        try context.save()
        let shifts = ShiftStorage(stack: stack)
        for (jobID, workType) in jobs {
            for day in 0..<2 {
                let overnight = historyDetails && day == 1
                let start = Date(timeIntervalSince1970: 1_791_446_400 + Double(day) * 86_400
                                 + (overnight ? 13 * 3600 : 0))
                let unpaidBreak = overnight
                    ? UnpaidBreak(start: start.addingTimeInterval(5400), end: start.addingTimeInterval(7200))
                    : nil
                try shifts.save(Shift(jobID: jobID, workTypeID: workType.id, start: start,
                                      end: start.addingTimeInterval(overnight ? 10_800 : 3600),
                                      unpaidBreak: unpaidBreak), forJobID: jobID)
            }
        }
        if historyDetails {
            for (_, workType) in jobs { workType.isArchived = true }
            try context.save()
        }
        if arguments.contains("-ui-testing-all-jobs-archived") {
            let request = NSFetchRequest<JobEntity>(entityName: "JobEntity")
            for job in try context.fetch(request) { job.isArchived = true }
            try context.save()
        }
    }
#endif
}
