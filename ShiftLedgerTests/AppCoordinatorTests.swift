import CoreData
import UIKit
import Testing
@testable import ShiftLedger

@MainActor
struct AppCoordinatorTests {
    @Test func selectionArchiveCatalogFailureClearsRowsAndRetryOnlyReloads() async throws {
        let fixture = try await JobSelectionTestStore.make()
        defer { try? fixture.close() }
        let target = try fixture.insertJob(index: 1, name: "Archive target")
        let other = try fixture.insertJob(index: 2, name: "Other job")
        let id = target.id
        let otherID = other.id
        let context = fixture.stack.viewContext
        let storage = JobStorage(stack: fixture.stack)
        let catalog = try storage.loadCatalog()
        let composition = AppFlowComposition(stack: fixture.stack)
        let window = makeWindow()
        let coordinator = AppCoordinator(window: window, resolveLaunch: {
            AppLaunchResolution(composition: composition, destination: .jobSelection(catalog))
        })
        defer { tearDown(window, coordinator: coordinator) }
        coordinator.start()
        try await waitUntil { (window.rootViewController as? UINavigationController)?.topViewController is JobSelectionViewController }
        let navigation = try #require(window.rootViewController as? UINavigationController)
        let selection = try #require(navigation.topViewController as? JobSelectionViewController)
        selection.loadViewIfNeeded()
        let table = try #require(selection.view as? JobSelectionView).tableView
        #expect(selection.tableView(table, numberOfRowsInSection: 0) == 2)

        other.timeZoneIdentifier = "Invalid/Zone"
        try context.save()
        selection.onArchive?(id)
        #expect(target.isArchived)
        #expect(!other.isArchived)
        #expect(window.rootViewController === navigation)
        #expect(selection.tableView(table, numberOfRowsInSection: 0) == 0)
        #expect(selection.tableView(table, numberOfRowsInSection: 1) == 0)
        #expect(selection.tableView(table, willSelectRowAt: IndexPath(row: 0, section: 0)) == nil)
        #expect(selection.navigationItem.rightBarButtonItem?.accessibilityIdentifier == "jobSelection.retryCatalog")

        other.timeZoneIdentifier = "Europe/Stockholm"
        try context.save()
        selection.onReload?()
        #expect(selection.navigationItem.rightBarButtonItem == nil)
        #expect(selection.tableView(table, numberOfRowsInSection: 0) == 1)
        #expect(selection.tableView(table, numberOfRowsInSection: 1) == 1)
        let restored = try storage.loadCatalog()
        #expect(restored.first { $0.job.id == id }?.isArchived == true)
        #expect(restored.first { $0.job.id == otherID }?.isArchived == false)
        selection.onSelectArchivedJob?(id)
        #expect(navigation.topViewController is ArchivedJobHistoryViewController)
    }

    @Test func restoredJobRemainsActiveWhenCatalogLoadingFails() async throws {
        let fixture = try await JobSelectionTestStore.make()
        defer { try? fixture.close() }
        let target = try fixture.insertJob(index: 1, archived: true)
        let other = try fixture.insertJob(index: 2, archived: true)
        let id = target.id
        let context = fixture.stack.viewContext
        let storage = JobStorage(stack: fixture.stack)
        let catalog = try storage.loadCatalog()
        let composition = AppFlowComposition(stack: fixture.stack)
        let window = makeWindow()
        let coordinator = AppCoordinator(window: window, resolveLaunch: {
            AppLaunchResolution(composition: composition, destination: .jobSelection(catalog))
        })
        defer { tearDown(window, coordinator: coordinator) }
        coordinator.start()
        try await waitUntil { (window.rootViewController as? UINavigationController)?.topViewController is JobSelectionViewController }
        let navigation = try #require(window.rootViewController as? UINavigationController)
        let selection = try #require(navigation.topViewController as? JobSelectionViewController)
        let table = try #require(selection.view as? JobSelectionView).tableView
        #expect(selection.tableView(table, numberOfRowsInSection: 0) == 0)

        selection.onSelectArchivedJob?(id)
        let history = try #require(navigation.topViewController as? ArchivedJobHistoryViewController)
        try await waitUntil { history.viewIfLoaded?.window != nil }
        let confirmedRestore = try #require(history.onRestore)
        other.timeZoneIdentifier = "Invalid/Zone"
        try context.save()

        confirmedRestore()

        #expect(!target.isArchived)
        #expect(other.isArchived)
        #expect(navigation.topViewController === selection)
        #expect(selection.tableView(table, numberOfRowsInSection: 0) == 0)
        #expect(selection.tableView(table, numberOfRowsInSection: 1) == 0)
        #expect(selection.tableView(table, titleForFooterInSection: 0) == ArchivedJobHistoryStrings.catalogFailed)
        #expect(selection.navigationItem.rightBarButtonItem?.accessibilityIdentifier == "jobSelection.retryCatalog")

        other.timeZoneIdentifier = "Europe/Stockholm"
        try context.save()
        selection.onReload?()
        #expect(selection.navigationItem.rightBarButtonItem == nil)
        #expect(selection.tableView(table, numberOfRowsInSection: 0) == 1)
        #expect(selection.tableView(table, numberOfRowsInSection: 1) == 1)

        try storage.restoreJob(id: other.id)
        try storage.archiveJob(id: id)
        confirmedRestore()
        #expect(target.isArchived)
        #expect(!other.isArchived)
        #expect(window.rootViewController === navigation)
    }

    @Test func archiveTabKeepsMainAndRetriesOnlyCatalogAfterRestore() async throws {
        let fixture = try await JobSelectionTestStore.make()
        defer { try? fixture.close() }
        let current = try fixture.insertJob(index: 1)
        let target = try fixture.insertJob(index: 2, archived: true)
        let other = try fixture.insertJob(index: 3, archived: true)
        let context = fixture.stack.viewContext
        let storage = JobStorage(stack: fixture.stack)
        let currentJob = try storage.load(forJobID: current.id)
        let composition = AppFlowComposition(stack: fixture.stack)
        let window = makeWindow()
        let coordinator = AppCoordinator(window: window, resolveLaunch: {
            AppLaunchResolution(composition: composition, destination: .main(currentJob))
        })
        defer { tearDown(window, coordinator: coordinator) }
        coordinator.start()
        try await waitUntil { window.rootViewController is UITabBarController }
        let tabs = try #require(window.rootViewController as? UITabBarController)
        let home = try #require(tabs.selectedViewController as? UINavigationController)
        let originalHome = try #require(home.topViewController)
        let archive = try #require(tabs.viewControllers?.compactMap { $0 as? UINavigationController }
            .first { $0.viewControllers.first is ArchivedJobsViewController })
        tabs.selectedViewController = archive
        let list = try #require(archive.topViewController as? ArchivedJobsViewController)
        let table = try #require(list.view as? JobSelectionView).tableView
        #expect(list.tableView(table, numberOfRowsInSection: 1) == 3)
        let shiftEntry = list.tableView(table, cellForRowAt: IndexPath(row: 0, section: 0))
        #expect(shiftEntry.accessibilityIdentifier == "archive.shifts.entry")
        list.onSelectJob?(target.id)
        let history = try #require(archive.topViewController as? ArchivedJobHistoryViewController)
        try await waitUntil { history.viewIfLoaded?.window != nil }
        let confirm = try #require(history.onRestore)

        other.timeZoneIdentifier = "Invalid/Zone"
        confirm()
        #expect(target.isArchived)
        #expect(archive.topViewController === history)
        let failure = try #require(history.presentedViewController as? UIAlertController)
        #expect(failure.title == ArchivedJobHistoryStrings.restoreFailed)
        await withCheckedContinuation { continuation in
            history.dismiss(animated: false) { continuation.resume() }
        }
        try #require(history.presentedViewController == nil)
        try context.save()
        confirm()

        #expect(!target.isArchived)
        #expect(archive.topViewController === list)
        #expect(tabs.selectedViewController === archive)
        #expect(window.rootViewController === tabs)
        #expect(home.topViewController === originalHome)
        #expect(other.isArchived)
        #expect(list.tableView(table, numberOfRowsInSection: 1) == 3)
        let error = IndexPath(row: 1, section: 1)
        #expect(list.tableView(table, cellForRowAt: error).accessibilityIdentifier == "archive.jobs.loadFailed")
        #expect(list.tableView(table, willSelectRowAt: error) == nil)
        #expect(list.tableView(table, titleForFooterInSection: 1) == nil)
        let retry = IndexPath(row: 2, section: 1)
        #expect(list.tableView(table, willSelectRowAt: retry) == retry)
        #expect(list.tableView(table, cellForRowAt: retry).accessibilityIdentifier == "archive.jobs.retry")

        other.timeZoneIdentifier = "Europe/Stockholm"
        try context.save()
        list.tableView(table, didSelectRowAt: retry)
        #expect(list.tableView(table, numberOfRowsInSection: 1) == 2)
        let remaining = list.tableView(table, cellForRowAt: IndexPath(row: 1, section: 1))
        #expect(remaining.accessibilityIdentifier == "jobSelection.job.\(other.id.uuidString)")
        #expect(!target.isArchived)
        #expect(other.isArchived)
        #expect(try storage.load(forJobID: current.id) == currentJob)
        try storage.archiveJob(id: target.id)
        confirm()
        #expect(target.isArchived)
    }

    @Test(arguments: [false, true])
    func archivedHistoryReevaluatesThisMonthOnActivationAndReappearance(fromMain: Bool) async throws {
        let fixture = try await JobSelectionTestStore.make()
        defer { try? fixture.close() }
        let active = try fixture.insertJob(index: 1)
        let archived = try fixture.insertJob(index: 2, archived: true)
        let context = fixture.stack.viewContext
        let workType = try #require(archived.workTypes?.allObjects.first as? WorkTypeEntity)
        let rate = try #require(workType.payRates?.allObjects.first as? PayRateV7Entity)
        rate.amount = "1.004"
        let dates = ISO8601DateFormatter()
        let boundary = try #require(dates.date(from: "2026-09-30T22:00:00Z"))
        let september = boundary.addingTimeInterval(-7200)
        let ids = [UUID(), UUID()]
        let shiftEntity = try #require(NSEntityDescription.entity(forEntityName: "ShiftEntity", in: context))
        for (id, start) in zip(ids, [september, boundary]) {
            let shift = ShiftEntity(entity: shiftEntity, insertInto: context)
            shift.id = id
            shift.start = start
            shift.end = start.addingTimeInterval(3600)
            shift.job = archived
            shift.workType = workType
        }
        try context.save()
        let storage = JobStorage(stack: fixture.stack)
        let catalog = try storage.loadCatalog()
        let activeJob = try storage.load(forJobID: active.id)
        var now = boundary.addingTimeInterval(-1)
        let composition = AppFlowComposition(stack: fixture.stack, currentDate: { now })
        let window = makeWindow()
        let coordinator = AppCoordinator(window: window, resolveLaunch: {
            AppLaunchResolution(composition: composition, destination: fromMain ? .main(activeJob) : .jobSelection(catalog))
        }, makeNavigationController: { NonAnimatingNavigationController() })
        defer { tearDown(window, coordinator: coordinator) }
        coordinator.start()

        let navigation: UINavigationController
        if fromMain {
            try await waitUntil { window.rootViewController is UITabBarController }
            let tabs = try #require(window.rootViewController as? UITabBarController)
            navigation = try #require(tabs.viewControllers?.compactMap { $0 as? UINavigationController }
                .first { $0.viewControllers.first is ArchivedJobsViewController })
            tabs.selectedViewController = navigation
            let landing = try #require(navigation.topViewController as? ArchivedJobsViewController)
            landing.onSelectJob?(archived.id)
        } else {
            try await waitUntil { (window.rootViewController as? UINavigationController)?.topViewController is JobSelectionViewController }
            navigation = try #require(window.rootViewController as? UINavigationController)
            let selection = try #require(navigation.topViewController as? JobSelectionViewController)
            selection.onSelectArchivedJob?(archived.id)
        }

        let history = try #require(navigation.topViewController as? ArchivedJobHistoryViewController)
        try await waitUntil { history.viewIfLoaded?.window != nil }
        let view = try #require(history.view as? ArchivedJobHistoryView)
        let search = try #require(view.search.onTextChanged)
        search("Lectures")
        let sort = try #require(view.search.onSort)
        sort(.lowest)
        let showFilters = try #require(view.search.onSettings)
        showFilters()
        let sheetNavigation = try #require(history.presentedViewController as? UINavigationController)
        let sheet = try #require(sheetNavigation.topViewController as? ShiftHistoryFiltersViewController)
        let apply = try #require(sheet.onApply)
        let amount = try #require(Decimal(string: "1.004", locale: Locale(identifier: "en_US_POSIX")))
        let zone = try #require(TimeZone(identifier: archived.timeZoneIdentifier))
        let octoberDay = try LocalDate(date: boundary, in: zone)
        #expect(octoberDay == (try LocalDate(year: 2026, month: 10, day: 1)))
        let table = view.tableView
        let totalRow = IndexPath(row: 1, section: 0)
        let total = history.tableView(table, cellForRowAt: totalRow).accessibilityValue
        let accessories = try #require(view.search.rightView)
        let options: UIButton = try requireView("shiftHistory.searchOptions", in: accessories)

        func expectOnly(_ id: UUID, _ event: String) throws {
            try #require(history.tableView(table, numberOfRowsInSection: 1) == 1)
            let index = IndexPath(row: 0, section: 1)
            #expect(history.tableView(table, cellForRowAt: index).accessibilityIdentifier == "archive.history.shift.\(id.uuidString)", "\(event)")
            #expect(history.tableView(table, cellForRowAt: totalRow).accessibilityValue == total)
            #expect(history.content.total == amount * 2)
            #expect(view.search.text == "Lectures")
            #expect(options.accessibilityValue == ShiftHistoryStrings.optionsValue(3, sort: .lowest))
            #expect(!history.tableView(table, canEditRowAt: index))
            #expect(history.navigationItem.rightBarButtonItem?.accessibilityIdentifier == "archive.history.restore")
        }

        #expect(apply(.init(dates: .custom(octoberDay, octoberDay), workTypeIDs: [workType.id], minimum: amount, maximum: amount)))
        try expectOnly(ids[1], "custom date")
        #expect(apply(.init(dates: .thisMonth, workTypeIDs: [workType.id], minimum: amount, maximum: amount)))
        try expectOnly(ids[0], "initial month")
        await withCheckedContinuation { continuation in
            history.dismiss(animated: false) { continuation.resume() }
        }

        now = boundary
        coordinator.sceneDidBecomeActive()
        try expectOnly(ids[1], "scene activation at rollover")
        now = boundary.addingTimeInterval(-1)
        coordinator.sceneDidBecomeActive()
        try expectOnly(ids[0], "scene activation after clock rollback")

        history.beginAppearanceTransition(false, animated: false)
        history.endAppearanceTransition()
        now = boundary
        history.beginAppearanceTransition(true, animated: false)
        history.endAppearanceTransition()
        #expect(navigation.topViewController === history)
        try expectOnly(ids[1], "screen reappearance")
        #expect(!context.hasChanges)
    }

    @Test func archiveSwipeAndAccessibilityActionsFollowRowStatus() throws {
        let active = JobSelectionItem(id: UUID(), name: "Active", currencyCode: "EUR",
                                      timeZoneIdentifier: "Europe/Stockholm", isArchived: false)
        let archived = JobSelectionItem(id: UUID(), name: "Archived", currencyCode: "EUR",
                                        timeZoneIdentifier: "Europe/Stockholm", isArchived: true)
        let controller = JobSelectionViewController(items: [active])
        controller.loadViewIfNeeded()
        let table = try #require(controller.view as? JobSelectionView).tableView
        let index = IndexPath(row: 0, section: 0)
        let activeCell = controller.tableView(table, cellForRowAt: index)
        #expect(activeCell.accessibilityCustomActions?.map(\.name) == [JobArchiveStrings.title])
        let configuration = try #require(controller.tableView(table, trailingSwipeActionsConfigurationForRowAt: index))
        #expect(!configuration.performsFirstActionWithFullSwipe)
        #expect(configuration.actions.count == 1)

        controller.reload(items: [archived])
        let archivedIndex = IndexPath(row: 0, section: 1)
        let archivedCell = controller.tableView(table, cellForRowAt: archivedIndex)
        #expect(archivedCell.accessibilityCustomActions == nil)
        #expect(controller.tableView(table, trailingSwipeActionsConfigurationForRowAt: archivedIndex) == nil)
    }

    @Test(arguments: ["selection", "settings", "saveFailure", "catalogFailure"])
    func archiveUsesCurrentFlowAndRecoversWithoutReplayingMutation(scenario: String) async throws {
        let fixture = try await JobSelectionTestStore.make()
        defer { try? fixture.close() }
        let target = try fixture.insertJob(index: 1, name: "Current job")
        let other = try fixture.insertJob(index: 2)
        let context = fixture.stack.viewContext
        let storage = JobStorage(stack: fixture.stack)
        let composition = AppFlowComposition(stack: fixture.stack)
        let catalog = try storage.loadCatalog()
        let job = try storage.load(forJobID: target.id)
        let window = makeWindow()
        let coordinator = AppCoordinator(window: window, resolveLaunch: {
            AppLaunchResolution(composition: composition,
                                destination: scenario == "selection" ? .jobSelection(catalog) : .main(job))
        })
        defer { tearDown(window, coordinator: coordinator) }
        coordinator.start()

        if scenario == "selection" {
            try await waitUntil { (window.rootViewController as? UINavigationController)?.topViewController is JobSelectionViewController }
            let navigation = try #require(window.rootViewController as? UINavigationController)
            let selection = try #require(navigation.topViewController as? JobSelectionViewController)
            selection.onArchive?(target.id)
            #expect(window.rootViewController === navigation)
            #expect(target.isArchived)
            selection.onSelectArchivedJob?(target.id)
            #expect(navigation.topViewController is ArchivedJobHistoryViewController)
            return
        }

        try await waitUntil { window.rootViewController is UITabBarController }
        let tabs = try #require(window.rootViewController as? UITabBarController)
        let navigation = try #require(tabs.viewControllers?.last as? UINavigationController)
        tabs.selectedViewController = navigation
        let settings = try #require(navigation.topViewController as? SettingsViewController)
        settings.loadViewIfNeeded()
        window.layoutIfNeeded()
        let details = try #require(settings.onArchiveDetails)
        #expect(try details().name == "Current job")
        #expect(try details().isLastActive == false)
        if scenario == "catalogFailure" {
            other.timeZoneIdentifier = "Invalid/Zone"
            try context.save()
        } else if scenario == "saveFailure" {
            other.name = "Pending"
        }
        let confirm = try #require(settings.onArchiveConfirmed)
        confirm()
        if scenario == "saveFailure" {
            #expect(window.rootViewController === tabs)
            #expect(!target.isArchived)
            #expect(context.hasChanges)
            return
        }
        #expect(target.isArchived)
        let selectionNav = try #require(window.rootViewController as? UINavigationController)
        let selection = try #require(selectionNav.topViewController as? JobSelectionViewController)
        if scenario == "catalogFailure" {
            #expect(selection.navigationItem.rightBarButtonItem?.accessibilityIdentifier == "jobSelection.retryCatalog")
            other.timeZoneIdentifier = "Europe/Stockholm"
            try context.save()
            selection.onReload?()
            #expect(selection.navigationItem.rightBarButtonItem == nil)
        }
        #expect(window.rootViewController === selectionNav)
        confirm() // A stale callback cannot replace the current flow.
        #expect(window.rootViewController === selectionNav)
        #expect(!other.isArchived)
        selection.onSelectArchivedJob?(target.id)
        #expect(selectionNav.topViewController is ArchivedJobHistoryViewController)
    }

    @Test("Selecting Job B validates fresh persistence and keeps one navigation owner")
    func selectingJobInstallsScopedMainFlow() async throws {
        let fixture = try await JobSelectionTestStore.make()
        defer { try? fixture.close() }
        try fixture.insertJob(index: 1, name: "Same Name")
        let b = try fixture.insertJob(index: 2, name: "Same Name")
        let now = try makeShift(day: 25).end
        let composition = AppFlowComposition(stack: fixture.stack, currentDate: { now })
        let catalog = try JobStorage(stack: fixture.stack).loadCatalog()
        let jobA = try #require(catalog.first { $0.job.id != b.id }).job
        let jobB = try #require(catalog.first { $0.job.id == b.id }).job
        let shiftA = try makeShift(day: 20, workTypeID: try #require(jobA.soleWorkType).id, jobID: jobA.id)
        let shiftB = try makeShift(day: 20, workTypeID: try #require(jobB.soleWorkType).id, jobID: jobB.id)
        // Shift identities remain globally unique even when dates and WorkType IDs coincide.
        let distinctShiftB = try Shift(
            id: try #require(UUID(uuidString: "BB000000-0000-0000-0000-000000000001")),
            jobID: jobB.id, workTypeID: shiftB.workTypeID, start: shiftB.start, end: shiftB.end
        )
        let storage = ShiftStorage(stack: fixture.stack)
        try storage.save(shiftA, forJobID: jobA.id)
        try storage.save(distinctShiftB, forJobID: jobB.id)
        var resolutionCount = 0
        let window = makeWindow()
        let coordinator = AppCoordinator(
            window: window,
            resolveLaunch: {
                resolutionCount += 1
                return AppLaunchResolution(composition: composition, destination: .jobSelection(catalog))
            },
            makeNavigationController: { NonAnimatingNavigationController() }
        )
        defer { tearDown(window, coordinator: coordinator) }
        coordinator.start()
        try await waitUntil { (window.rootViewController as? UINavigationController)?.topViewController is JobSelectionViewController }
        let navigation = try #require(window.rootViewController as? UINavigationController)
        let selection = try #require(navigation.topViewController as? JobSelectionViewController)
        selection.loadViewIfNeeded()
        coordinator.start()
        await Task.yield()
        #expect(resolutionCount == 1)
        #expect(navigation.viewControllers.count == 1)
        selection.onSelectJob?(jobB.id)
        let home = try #require((window.rootViewController as? UITabBarController)?.selectedViewController as? UINavigationController)
        #expect(home !== navigation)
        let overview = try #require(home.topViewController as? OverviewViewController)
        overview.loadViewIfNeeded()
        #expect(home.viewControllers.count == 1)
        let hero: UILabel = try requireView("overview.expectedGross.amount", in: overview.view)
        #expect(hero.text == OverviewFormatting.heroAmount(
            200, currencyCode: jobB.currencyCode, locale: CurrencySelectionItem.applicationDisplayLocale
        ))
        let selectedCard = try homeRow(distinctShiftB.id, in: overview.view)
        #expect(selectedCard.accessibilityTraits.contains(.button))
        let initialCount: UIView = try requireView("home.savedShifts", in: overview.view)
        #expect(initialCount.accessibilityValue == "1")
        overview.onAddShift?()
        let add = try #require(home.topViewController as? AddShiftViewController)
        _ = home.popViewController(animated: false)
        #expect(home.topViewController === overview)
        overview.onAddShift?()
        let newAdd = try #require(home.topViewController as? AddShiftViewController)
        #expect(newAdd !== add)
        let addedDates = try makeShift(day: 22, workTypeID: distinctShiftB.workTypeID, jobID: jobB.id)
        newAdd.loadViewIfNeeded()
        try await selectDate(addedDates.start, in: newAdd, rowWithAccessibilityLabel: AddShiftStrings.start)
        try await selectDate(addedDates.end, in: newAdd, rowWithAccessibilityLabel: AddShiftStrings.end)
        try tapBarButtonItem(newAdd.navigationItem.rightBarButtonItem)
        let saved = try #require(try storage.loadAll(forJobID: jobB.id).first { $0.start == addedDates.start })
        #expect(saved.jobID == jobB.id)
        #expect(try storage.loadAll(forJobID: jobA.id) == [shiftA])
        #expect(home.topViewController === overview)
        let savedCount: UIView = try requireView("home.savedShifts", in: overview.view)
        #expect(savedCount.accessibilityValue == "2")
        let savedCard = try homeRow(saved.id, in: overview.view)
        try selectHomeRow(savedCard, in: overview.view)
        let edit = try #require(home.topViewController as? EditShiftViewController)
        let editedDates = try makeShift(day: 23, workTypeID: saved.workTypeID, jobID: jobB.id)
        edit.loadViewIfNeeded()
        try await selectDate(editedDates.start, in: edit, rowWithAccessibilityLabel: AddShiftStrings.start)
        try await selectDate(editedDates.end, in: edit, rowWithAccessibilityLabel: AddShiftStrings.end)
        try tapBarButtonItem(edit.navigationItem.rightBarButtonItem)
        let edited = try #require(try storage.loadAll(forJobID: jobB.id).first { $0.id == saved.id })
        #expect(edited.jobID == jobB.id)
        #expect(edited.start == editedDates.start)
        #expect(edited.end == editedDates.end)
        #expect(try storage.loadAll(forJobID: jobA.id) == [shiftA])
        #expect(home.topViewController === overview)
        let period = try jobB.payCalculationPeriod(for: distinctShiftB)
        overview.onCheckPaycheck?(period)
        let entry = try #require(home.topViewController as? ActualGrossEntryViewController)
        let actual = try ActualGross(amount: 201)
        entry.onContinue?(actual)
        let result = try #require(home.topViewController as? PaycheckResultViewController)
        let expected = try jobB.paycheckComparison(for: period, actualGross: actual, from: [distinctShiftB])
        try expectSummary(result, comparison: expected, job: jobB)
        #expect(expected.expected.expectedGross == 200)
        coordinator.start()
        await Task.yield()
        #expect(resolutionCount == 1)
        #expect(home.topViewController === result)
        #expect(!fixture.stack.viewContext.hasChanges)
    }

    @Test("Selection failure retains recoverable root without fallback", arguments: ["missing", "removed", "archived", "newlyArchived", "corrupted"])
    func invalidSelectionKeepsRoot(reason: String) async throws {
        let fixture = try await JobSelectionTestStore.make()
        defer { try? fixture.close() }
        try fixture.insertJob(index: 1)
        let second = try fixture.insertJob(index: 2)
        let secondID = second.id
        let archived = try fixture.insertJob(index: 3, archived: true)
        let catalog = try JobStorage(stack: fixture.stack).loadCatalog()
        let composition = AppFlowComposition(stack: fixture.stack)
        let window = makeWindow()
        let coordinator = AppCoordinator(window: window, resolveLaunch: {
            AppLaunchResolution(composition: composition, destination: .jobSelection(catalog))
        })
        defer { tearDown(window, coordinator: coordinator) }
        coordinator.start()
        try await waitUntil { (window.rootViewController as? UINavigationController)?.topViewController is JobSelectionViewController }
        let navigation = try #require(window.rootViewController as? UINavigationController)
        let selection = try #require(navigation.topViewController as? JobSelectionViewController)
        selection.loadViewIfNeeded()
        let id: UUID
        switch reason {
        case "missing":
            id = try #require(UUID(uuidString: "FF000000-0000-0000-0000-000000000001"))
        case "archived": id = archived.id
        case "removed":
            id = second.id
            fixture.stack.viewContext.delete(second)
            try fixture.stack.viewContext.save()
        case "newlyArchived":
            second.isArchived = true
            try fixture.stack.viewContext.save()
            id = second.id
        default:
            archived.timeZoneIdentifier = "Invalid/Zone"
            try fixture.stack.viewContext.save()
            id = second.id
        }
        selection.onSelectJob?(id)
        #expect(navigation.topViewController === selection)
        #expect(window.rootViewController === navigation)
        #expect(navigation.viewControllers.count == 1)
        let alert = try #require(selection.presentedViewController as? UIAlertController)
        #expect(alert.title == JobSelectionStrings.errorTitle)
        #expect(alert.message == JobSelectionStrings.errorMessage)
        #expect(alert.actions.map(\.title).contains(JobSelectionStrings.retry))
        #expect(!fixture.stack.viewContext.hasChanges)
        selection.dismiss(animated: false)
        try await waitUntil { selection.presentedViewController == nil }
        if reason == "corrupted" {
            archived.timeZoneIdentifier = "Europe/Stockholm"
            try fixture.stack.viewContext.save()
        }
        #expect(navigation.topViewController === selection)
        selection.onSelectJob?(try #require(catalog.first { $0.job.id != secondID && !$0.isArchived }).job.id)
        try await waitUntil {
            let home = (window.rootViewController as? UITabBarController)?.selectedViewController as? UINavigationController
            return home?.topViewController is OverviewViewController
        }
    }

    @Test("A fresh launch asks again and can choose a different Job")
    func coldLaunchDoesNotRestorePreviousSelection() async throws {
        let fixture = try await JobSelectionTestStore.make()
        defer { try? fixture.close() }
        let a = try fixture.insertJob(index: 1)
        let b = try fixture.insertJob(index: 2)
        for id in [b.id, a.id] {
            let window = makeWindow()
            let coordinator = AppCoordinator(window: window, resolveLaunch: {
                try await AppLaunchResolver(loadCoreDataStack: { fixture.stack }, arguments: []).resolve()
            })
            coordinator.start()
            try await waitUntil { (window.rootViewController as? UINavigationController)?.topViewController is JobSelectionViewController }
            let navigation = try #require(window.rootViewController as? UINavigationController)
            let selection = try #require(navigation.topViewController as? JobSelectionViewController)
            selection.onSelectJob?(id)
            let home = (window.rootViewController as? UITabBarController)?.selectedViewController as? UINavigationController
            #expect(home?.topViewController is OverviewViewController)
            tearDown(window, coordinator: coordinator)
        }
        #expect(!fixture.stack.viewContext.hasChanges)
    }
    @Test("Startup failure presents a localized retry alert")
    func startupFailurePresentsLocalizedError() async throws {
        var loaderCallCount = 0
        let resolveLaunch: @MainActor () async throws -> AppLaunchResolution = {
            loaderCallCount += 1
            throw AppCoordinatorTestError.loadFailed
        }
        let window = makeWindow()
        let coordinator = AppCoordinator(
            window: window,
            resolveLaunch: resolveLaunch
        )
        defer { tearDown(window, coordinator: coordinator) }

        coordinator.start()
        try await waitUntil {
            loaderCallCount == 1
                && window.rootViewController?.presentedViewController is UIAlertController
        }

        #expect(loaderCallCount == 1)
        let loadingViewController = try #require(window.rootViewController)
        let alert = try #require(
            loadingViewController.presentedViewController as? UIAlertController
        )
        #expect(alert.title == String(
            localized: "application.startupError.title",
            table: "Localizable"
        ))
        #expect(alert.message == String(
            localized: "application.startupError.message",
            table: "Localizable"
        ))
        #expect(alert.actions.count == 1)
        #expect(alert.actions.first?.title == String(
            localized: "application.startupError.retry",
            table: "Localizable"
        ))
    }

    @Test("Retry reruns startup and installs onboarding")
    func failedStartupCanRetrySuccessfully() async throws {
        let storeURL = try makeTemporaryStoreURL()
        let stack = try await CoreDataStack.load(storeURL: storeURL)
        defer { removeTemporaryStoreDirectory(for: storeURL, stack: stack) }

        var loaderCallCount = 0
        let resolveLaunch: @MainActor () async throws -> AppLaunchResolution = {
            loaderCallCount += 1

            if loaderCallCount == 1 {
                throw AppCoordinatorTestError.loadFailed
            }

            return AppLaunchResolution(
                composition: AppFlowComposition(stack: stack),
                destination: .onboarding
            )
        }
        let window = makeWindow()
        let coordinator = AppCoordinator(
            window: window,
            resolveLaunch: resolveLaunch
        )
        defer { tearDown(window, coordinator: coordinator) }

        coordinator.start()
        try await waitUntil {
            loaderCallCount == 1
                && window.rootViewController?.presentedViewController is UIAlertController
        }
        #expect(loaderCallCount == 1)
        let failedRoot = try #require(window.rootViewController)
        #expect(failedRoot.presentedViewController is UIAlertController)

        coordinator.start()
        try await waitUntil {
            loaderCallCount == 2
                && window.rootViewController is UINavigationController
        }

        #expect(loaderCallCount == 2)
        let navigationController = try #require(
            window.rootViewController as? UINavigationController
        )
        #expect(navigationController.viewControllers.first is JobSetupViewController)
        #expect(navigationController.presentedViewController == nil)
    }

    @Test("Cancelling suspended resolution does not install a stale root or error")
    func cancellingSuspendedResolutionDoesNotInstallRootOrError() async throws {
        var enteredContinuation: CheckedContinuation<Void, Never>?
        var cancellationObserved = false
        let resolveLaunch: @MainActor () async throws -> AppLaunchResolution = {
            enteredContinuation?.resume()
            enteredContinuation = nil

            do {
                try await Task.sleep(for: .seconds(60))
                throw AppCoordinatorTestError.unexpectedLoaderReturn
            } catch is CancellationError {
                cancellationObserved = true
                throw CancellationError()
            }
        }
        let window = makeWindow()
        let coordinator = AppCoordinator(
            window: window,
            resolveLaunch: resolveLaunch
        )
        defer { tearDown(window, coordinator: coordinator) }

        coordinator.start()
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            enteredContinuation = continuation
        }
        let existingRootViewController = try #require(window.rootViewController)

        coordinator.stop()
        try await waitUntil { cancellationObserved }

        #expect(cancellationObserved)
        #expect(window.rootViewController === existingRootViewController)
        #expect(existingRootViewController.presentedViewController == nil)
    }

    @Test("Repeated start replaces a pending initial resolution")
    func repeatedStartReplacesPendingResolution() async throws {
        let storeURL = try makeTemporaryStoreURL()
        let stack = try await CoreDataStack.load(storeURL: storeURL)
        defer { removeTemporaryStoreDirectory(for: storeURL, stack: stack) }

        var loadCallCount = 0
        var firstLoadStarted: CheckedContinuation<Void, Never>?
        var secondLoadStarted: CheckedContinuation<Void, Never>?
        let resolveLaunch: @MainActor () async throws -> AppLaunchResolution = {
            loadCallCount += 1

            if loadCallCount == 1 {
                firstLoadStarted?.resume()

                try await Task.sleep(for: .seconds(60))
                throw AppCoordinatorTestError.unexpectedLoaderReturn
            }

            secondLoadStarted?.resume()

            return AppLaunchResolution(
                composition: AppFlowComposition(stack: stack),
                destination: .onboarding
            )
        }
        let window = makeWindow()
        let coordinator = AppCoordinator(
            window: window,
            resolveLaunch: resolveLaunch
        )
        defer { tearDown(window, coordinator: coordinator) }

        coordinator.start()
        await withCheckedContinuation { continuation in
            firstLoadStarted = continuation
        }

        coordinator.start()
        await withCheckedContinuation { continuation in
            secondLoadStarted = continuation
        }
        try await waitUntil { window.rootViewController is UINavigationController }

        #expect(loadCallCount == 2)
        #expect(window.rootViewController is UINavigationController)
    }

    @Test("Repeated start preserves an active flow")
    func repeatedStartWithActiveFlowIsANoOp() async throws {
        let storeURL = try makeTemporaryStoreURL()
        let stack = try await CoreDataStack.load(storeURL: storeURL)
        defer { removeTemporaryStoreDirectory(for: storeURL, stack: stack) }

        var loadCallCount = 0
        let window = makeWindow()
        let coordinator = AppCoordinator(
            window: window,
            resolveLaunch: {
                loadCallCount += 1

                return AppLaunchResolution(
                    composition: AppFlowComposition(stack: stack),
                    destination: .onboarding
                )
            }
        )
        defer { tearDown(window, coordinator: coordinator) }

        coordinator.start()
        try await waitUntil { window.rootViewController is UINavigationController }
        let initialRoot = try #require(window.rootViewController)
        coordinator.start()
        await Task.yield()

        #expect(loadCallCount == 1)
        #expect(window.rootViewController === initialRoot)
    }

    @Test("Persisted Job opens Overview as the only root")
    func existingJobInstallsOverview() async throws {
        let storeURL = try makeTemporaryStoreURL()
        let stack = try await CoreDataStack.load(storeURL: storeURL)
        defer { removeTemporaryStoreDirectory(for: storeURL, stack: stack) }
        let job = try makeValidJob()
        try JobStorage(stack: stack).save(job)

        var loaderCallCount = 0
        let resolveLaunch: @MainActor () async throws -> AppLaunchResolution = {
            loaderCallCount += 1

            return AppLaunchResolution(
                composition: AppFlowComposition(stack: stack),
                destination: .main(job)
            )
        }
        let window = makeWindow()
        let coordinator = AppCoordinator(
            window: window,
            resolveLaunch: resolveLaunch
        )
        defer { tearDown(window, coordinator: coordinator) }

        coordinator.start()
        try await waitUntil { window.rootViewController is UITabBarController }

        #expect(loaderCallCount == 1)
        let navigationController = try #require(
            (window.rootViewController as? UITabBarController)?.selectedViewController as? UINavigationController
        )
        #expect(navigationController.viewControllers.count == 1)
        #expect(navigationController.viewControllers.first is OverviewViewController)
        #expect(navigationController.viewControllers.first is AddShiftViewController == false)
        #expect(navigationController.isNavigationBarHidden == false)
    }

    @Test func sceneActivationKeepsHistoricalPayrollAndEnablesNextPeriod() async throws {
        let storeURL = try makeTemporaryStoreURL()
        let stack = try await CoreDataStack.load(storeURL: storeURL)
        defer { removeTemporaryStoreDirectory(for: storeURL, stack: stack) }
        let job = try makeValidJob(cycle: .scheduled(.calendarMonthly))
        try JobStorage(stack: stack).save(job)
        let shift = try makeShift(day: 25)
        try ShiftStorage(stack: stack).save(shift, forJobID: job.id)

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: job.timeZoneIdentifier))
        let october = try #require(calendar.date(from: DateComponents(year: 2026, month: 10, day: 1)))
        var now = october.addingTimeInterval(-1)
        let composition = AppFlowComposition(stack: stack, currentDate: { now })
        let window = makeWindow()
        let coordinator = AppCoordinator(window: window, resolveLaunch: {
            AppLaunchResolution(composition: composition, destination: .main(job))
        })
        defer { tearDown(window, coordinator: coordinator) }
        coordinator.start()
        try await waitUntil { window.rootViewController is UITabBarController }
        let tabs = try #require(window.rootViewController as? UITabBarController)
        let home = try #require(tabs.selectedViewController as? UINavigationController)
        let overview = try #require(home.topViewController as? OverviewViewController)
        overview.loadViewIfNeeded()

        let next: UIButton = try requireView("overview.period.next", in: overview.view)
        let period: UILabel = try requireView("overview.period.label", in: overview.view)
        let gross: UILabel = try requireView("overview.expectedGross.amount", in: overview.view)
        let septemberTitle = try #require(period.text)
        let septemberGross = try #require(gross.text)
        #expect(septemberGross.contains("800"))
        #expect(!next.isEnabled)

        now = october
        coordinator.sceneDidBecomeActive()
        #expect(window.rootViewController === tabs)
        #expect(home.topViewController === overview)
        #expect(period.text == septemberTitle)
        #expect(gross.text == septemberGross)
        #expect(next.isEnabled)

        next.sendActions(for: .touchUpInside)
        #expect(period.text != septemberTitle)
        #expect(gross.text != septemberGross)
        #expect(!next.isEnabled)
    }

    @Test("Onboarding completion replaces its root with a new Main flow")
    func onboardingNavigationFlow() async throws {
        let storeURL = try makeTemporaryStoreURL()
        let stack = try await CoreDataStack.load(storeURL: storeURL)
        defer { removeTemporaryStoreDirectory(for: storeURL, stack: stack) }

        let window = makeWindow(isKeyAndVisible: false)
        let coordinator = AppCoordinator(
            window: window,
            resolveLaunch: {
                AppLaunchResolution(
                    composition: AppFlowComposition(stack: stack),
                    destination: .onboarding
                )
            },
            makeNavigationController: {
                NonAnimatingNavigationController()
            }
        )
        defer { tearDown(window, coordinator: coordinator) }

        coordinator.start()
        try await waitUntil { window.rootViewController is NonAnimatingNavigationController }

        let navigationController = try #require(
            window.rootViewController as? NonAnimatingNavigationController
        )
        let startViewController = try #require(
            navigationController.viewControllers.first as? JobSetupViewController
        )
        let draft = makeValidDraft()

        startViewController.onContinue?(draft)
        let payPeriodViewController = try #require(
            navigationController.topViewController as? PayPeriodSetupViewController
        )

        payPeriodViewController.onBack?()
        #expect(navigationController.topViewController === startViewController)

        startViewController.onContinue?(draft)
        let secondPayPeriodViewController = try #require(
            navigationController.topViewController as? PayPeriodSetupViewController
        )
        secondPayPeriodViewController.onContinue?(draft)
        let reviewViewController = try #require(
            navigationController.topViewController as? JobSetupReviewViewController
        )

        reviewViewController.onBack?()
        #expect(navigationController.topViewController === secondPayPeriodViewController)

        secondPayPeriodViewController.onContinue?(draft)
        let secondReviewViewController = try #require(
            navigationController.topViewController as? JobSetupReviewViewController
        )
        secondReviewViewController.start()

        let mainNavigationController = try #require(
            (window.rootViewController as? UITabBarController)?.selectedViewController as? NonAnimatingNavigationController
        )
        #expect(mainNavigationController !== navigationController)
        #expect(mainNavigationController.viewControllers.count == 1)
        #expect(mainNavigationController.viewControllers.first is OverviewViewController)
        #expect(mainNavigationController.navigationBar.isHidden == false)
    }

    @Test("Add Shift saves return to the same Overview and reload persisted data")
    func addShiftReturnsAndReloads() async throws {
        try await withOverview(job: makeValidJob()) { stack, navigation, overview in
            let empty: UIView = try requireView("home.latestShifts.empty", in: overview.view)
            #expect(!empty.isHidden)
            let initialCount: UIView = try requireView("home.savedShifts", in: overview.view)
            #expect(initialCount.accessibilityValue == "0")
            overview.onAddShift?()
            let addShift = try #require(navigation.topViewController as? AddShiftViewController)
            #expect(addShift.navigationController === navigation)
            let persisted = try makeShift(day: 20)
            try ShiftStorage(stack: stack).save(persisted, forJobID: persisted.jobID)

            // The callback value differs deliberately: only storage may supply the Overview data.
            addShift.onSaved?(try makeShift(day: 21))

            #expect(navigation.topViewController === overview)
            #expect(navigation.viewControllers.count == 1)
            let count: UIView = try requireView("home.savedShifts", in: overview.view)
            #expect(count.accessibilityValue == "1")
            #expect(empty.isHidden)
            let row = try homeRow(persisted.id, in: overview.view)
            #expect(row.accessibilityTraits.contains(.button))
            let period: UILabel = try requireView("overview.receipt.perShiftPeriod", in: overview.view)
            #expect(period.text == OverviewFormatting.perShiftHeading(
                persisted,
                timeZoneIdentifier: "Europe/Stockholm",
                locale: CurrencySelectionItem.applicationDisplayLocale
            )?.date)
        }
    }

    @Test("Actual Add Shift Save persists, reloads, and returns to the same Overview")
    func actualAddShiftSavePersistsReloadsAndReturnsToSameOverview() async throws {
        let job = try makeValidJob()
        let expectedShift = try makeShift(day: 20)

        try await withOverview(job: job) { stack, navigation, overview in
            overview.onAddShift?()
            let addShift = try #require(navigation.topViewController as? AddShiftViewController)
            #expect(addShift.navigationController === navigation)
            addShift.loadViewIfNeeded()

            try await selectDate(
                expectedShift.start,
                in: addShift,
                rowWithAccessibilityLabel: AddShiftStrings.start
            )
            try await selectDate(
                expectedShift.end,
                in: addShift,
                rowWithAccessibilityLabel: AddShiftStrings.end
            )
            try tapBarButtonItem(addShift.navigationItem.rightBarButtonItem)

            let persistedShifts = try ShiftStorage(stack: stack).loadAll(forJobID: job.id)
            #expect(persistedShifts.count == 1)
            let persistedShift = try #require(persistedShifts.first)
            #expect(persistedShift.start == expectedShift.start)
            #expect(persistedShift.end == expectedShift.end)
            #expect(persistedShift.unpaidBreak == nil)
            #expect(navigation.topViewController === overview)
            #expect(navigation.viewControllers.count == 1)

            let count: UIView = try requireView("home.savedShifts", in: overview.view)
            #expect(count.accessibilityValue == "1")
            let period: UILabel = try requireView("overview.receipt.perShiftPeriod", in: overview.view)
            #expect(period.text == OverviewFormatting.perShiftHeading(
                persistedShift,
                timeZoneIdentifier: job.timeZoneIdentifier,
                locale: CurrencySelectionItem.applicationDisplayLocale
            )?.date)
            let card = try homeRow(persistedShift.id, in: overview.view)
            #expect(card.accessibilityTraits.contains(.button))
        }
    }

    @Test("Выбор второго WorkType сохраняет его точный ID и возвращает в Overview")
    func multiWorkTypeSelectionPersistsExactAssignment() async throws {
        let job = try makeMultiWorkTypeJob()
        let selectedWorkType = try #require(job.workTypes.dropFirst().first)
        let expectedShift = try makeShift(day: 22, workTypeID: selectedWorkType.id, jobID: job.id)

        try await withOverview(job: job) { stack, navigation, overview in
            overview.onAddShift?()
            let addShift = try #require(navigation.topViewController as? AddShiftViewController)
            addShift.loadViewIfNeeded()

            try await selectWorkType(at: 1, in: addShift)
            try await selectDate(
                expectedShift.start,
                in: addShift,
                rowWithAccessibilityLabel: AddShiftStrings.start
            )
            try await selectDate(
                expectedShift.end,
                in: addShift,
                rowWithAccessibilityLabel: AddShiftStrings.end
            )
            try tapBarButtonItem(addShift.navigationItem.rightBarButtonItem)

            let persistedShifts = try ShiftStorage(stack: stack).loadAll(forJobID: job.id)
            let persistedShift = try #require(persistedShifts.first)
            #expect(persistedShifts.count == 1)
            #expect(persistedShift.workTypeID == selectedWorkType.id)
            #expect(persistedShift.start == expectedShift.start)
            #expect(persistedShift.end == expectedShift.end)
            #expect(navigation.topViewController === overview)
            #expect(navigation.viewControllers.count == 1)
        }
    }

    @Test("Добавление WorkType обновляет текущий Job и сразу передаёт оба вида работы в Add Shift")
    func addWorkTypePersistsAndUpdatesAddShift() async throws {
        let originalJob = try makeValidJob()

        try await withOverview(job: originalJob) { stack, navigation, overview in
            let settingsStack = try #require(navigation.tabBarController?.viewControllers?.last as? UINavigationController)
            let settings = try #require(settingsStack.topViewController as? SettingsViewController)
            settings.onManageWorkTypes?()
            let workTypes = try #require(
                settingsStack.topViewController as? WorkTypesViewController
            )
            workTypes.loadViewIfNeeded()
            #expect(workTypes.tableView(workTypes.tableView, numberOfRowsInSection: 0) == 1)
            try tapBarButtonItem(workTypes.navigationItem.rightBarButtonItem)
            let addWorkType = try #require(
                settingsStack.topViewController as? AddWorkTypeViewController
            )
            addWorkType.loadViewIfNeeded()
            let name: UITextField = try requireView("addWorkType.name", in: addWorkType.view)
            let fixed: UIControl = try requireView(
                "addWorkType.basis.fixedPerShift",
                in: addWorkType.view
            )
            let amount: UITextField = try requireView("addWorkType.amount", in: addWorkType.view)
            name.text = "  Exams  "
            name.sendActions(for: .editingChanged)
            fixed.sendActions(for: .touchUpInside)
            amount.text = "500"
            amount.sendActions(for: .editingChanged)

            try tapBarButtonItem(addWorkType.navigationItem.rightBarButtonItem)

            let persistedJob = try #require(try JobStorage(stack: stack).load())
            #expect(persistedJob.workTypes.count == 2)
            #expect(persistedJob.workType(id: testWorkTypeID) == originalJob.soleWorkType)
            let added = try #require(persistedJob.workTypes.first(where: { $0.name == "Exams" }))
            #expect(added.basePayBasis == .fixedPerShift)
            #expect(added.payRates.count == 1)
            #expect(added.payRates.first?.amount == Decimal(500))
            #expect(added.payRates.first?.effectiveFrom == nil)
            #expect(settingsStack.topViewController === workTypes)
            #expect(settingsStack.viewControllers.count == 2)
            #expect(workTypes.tableView(workTypes.tableView, numberOfRowsInSection: 0) == 2)
            let displayedNames = (0..<2).compactMap { row in
                let cell = workTypes.tableView(
                    workTypes.tableView,
                    cellForRowAt: IndexPath(row: row, section: 0)
                )
                return (cell.contentConfiguration as? UIListContentConfiguration)?.text
            }
            #expect(Set(displayedNames) == Set(["Lectures", "Exams"]))
            _ = settingsStack.popViewController(animated: false)
            #expect(settingsStack.topViewController === settings)
            #expect(navigation.viewControllers.count == 1)

            overview.onAddShift?()
            let addShift = try #require(navigation.topViewController as? AddShiftViewController)
            addShift.loadViewIfNeeded()
            let workTypeRow: UIControl = try requireView("addShift.workType", in: addShift.view)
            #expect(workTypeRow.accessibilityValue == AddShiftStrings.select)
            #expect(workTypeRow.accessibilityTraits.contains(.button))
            workTypeRow.sendActions(for: .touchUpInside)
            let pickerNavigation = try #require(
                addShift.presentedViewController as? UINavigationController
            )
            let picker = try #require(
                pickerNavigation.topViewController as? WorkTypeSelectionViewController
            )
            picker.loadViewIfNeeded()
            let names = (0..<picker.tableView(picker.tableView, numberOfRowsInSection: 0)).compactMap {
                picker.tableView(
                    picker.tableView,
                    cellForRowAt: IndexPath(row: $0, section: 0)
                ).textLabel?.text
            }
            #expect(Set(names) == Set(["Lectures", "Exams"]))
        }
    }

    @Test("Change Pay Rate saves through real composition and returns to the same Work Types")
    func changePayRatePersistsThroughRealAssembly() async throws {
        let originalJob = try makeMultiWorkTypeJob()
        let target = try #require(originalJob.workTypes.first)
        let other = try #require(originalJob.workTypes.last)
        let zone = try #require(TimeZone(identifier: originalJob.timeZoneIdentifier))
        let effectiveDate = try LocalDate(year: 2026, month: 6, day: 1)

        try await withOverview(job: originalJob) { stack, navigation, overview in
            let settingsStack = try #require(navigation.tabBarController?.viewControllers?.last as? UINavigationController)
            let settings = try #require(settingsStack.topViewController as? SettingsViewController)
            settings.onManageWorkTypes?()
            let workTypes = try #require(settingsStack.topViewController as? WorkTypesViewController)
            workTypes.onChangePayRate?(target)
            let change = try #require(settingsStack.topViewController as? ChangePayRateViewController)
            change.loadViewIfNeeded()
            let amount: UITextField = try requireView("changePayRate.amount", in: change.view)
            let picker: UIDatePicker = try requireView("changePayRate.effectiveDate", in: change.view)
            amount.text = "175"
            amount.sendActions(for: .editingChanged)
            picker.date = try effectiveDate.startOfDay(in: zone)
            picker.sendActions(for: .valueChanged)
            try tapBarButtonItem(change.navigationItem.rightBarButtonItem)

            #expect(settingsStack.topViewController === workTypes)
            #expect(settingsStack.viewControllers.count == 2)
            #expect(settingsStack.viewControllers[0] === settings)
            let persisted = try #require(try JobStorage(stack: stack).load())
            let updated = try #require(persisted.workType(id: target.id))
            #expect(updated.payRates.count == target.payRates.count + 1)
            #expect(updated.payRates.dropLast() == target.payRates[...])
            #expect(updated.payRates.last?.amount == 175)
            #expect(updated.payRates.last?.effectiveFrom == effectiveDate)
            #expect(persisted.workType(id: other.id) == other)
            _ = settingsStack.popViewController(animated: false)
            #expect(settingsStack.topViewController === settings)
        }
    }

    @Test("Rename Work Type persists only its name and immediately updates Work Types and Add Shift")
    func renameWorkTypePersistsAndUpdatesAddShift() async throws {
        let originalJob = try makeMultiWorkTypeJob()
        let original = try #require(originalJob.workTypes.first)

        try await withOverview(job: originalJob) { stack, navigation, overview in
            let settingsStack = try #require(navigation.tabBarController?.viewControllers?.last as? UINavigationController)
            let settings = try #require(settingsStack.topViewController as? SettingsViewController)
            settings.onManageWorkTypes?()
            let workTypes = try #require(settingsStack.topViewController as? WorkTypesViewController)
            workTypes.loadViewIfNeeded()
            workTypes.onRenameWorkType?(original)
            let rename = try #require(settingsStack.topViewController as? RenameWorkTypeViewController)
            rename.loadViewIfNeeded()
            let field: UITextField = try requireView("renameWorkType.name", in: rename.view)
            #expect(field.text == "Lectures")
            field.text = "  Senior   Lectures  "
            field.sendActions(for: .editingChanged)
            try tapBarButtonItem(rename.navigationItem.rightBarButtonItem)

            #expect(settingsStack.topViewController === workTypes)
            #expect(settingsStack.viewControllers.count == 2)
            #expect(settingsStack.viewControllers[0] === settings)
            let row = workTypes.tableView(workTypes.tableView, cellForRowAt: IndexPath(row: 0, section: 0))
            #expect((row.contentConfiguration as? UIListContentConfiguration)?.text == "Senior   Lectures")
            let persisted = try #require(try JobStorage(stack: stack).load())
            let renamed = try #require(persisted.workType(id: original.id))
            #expect(persisted.workTypes.count == originalJob.workTypes.count)
            #expect(renamed.id == original.id)
            #expect(renamed.name == "Senior   Lectures")
            #expect(renamed.basePayBasis == original.basePayBasis)
            #expect(renamed.payRates == original.payRates)
            #expect(persisted.workTypes[1] == originalJob.workTypes[1])

            _ = settingsStack.popViewController(animated: false)
            #expect(settingsStack.topViewController === settings)
            overview.onAddShift?()
            let addShift = try #require(navigation.topViewController as? AddShiftViewController)
            addShift.loadViewIfNeeded()
            let workTypeRow: UIControl = try requireView("addShift.workType", in: addShift.view)
            workTypeRow.sendActions(for: .touchUpInside)
            let pickerNavigation = try #require(addShift.presentedViewController as? UINavigationController)
            let picker = try #require(pickerNavigation.topViewController as? WorkTypeSelectionViewController)
            picker.loadViewIfNeeded()
            let names = (0..<picker.tableView(picker.tableView, numberOfRowsInSection: 0)).compactMap { index in
                picker.tableView(
                    picker.tableView,
                    cellForRowAt: IndexPath(row: index, section: 0)
                ).textLabel?.text
            }
            #expect(names == ["Senior   Lectures", "Exams"])
        }
    }

    @Test("Редактирование Shift сохраняет exact WorkType и время через реальный persistence path")
    func editShiftPersistsAndReturnsToSameOverview() async throws {
        let job = try makeMultiWorkTypeJob()
        let firstWorkType = try #require(job.workTypes.first)
        let secondWorkType = try #require(job.workTypes.dropFirst().first)
        let original = try makeShift(day: 20, workTypeID: firstWorkType.id, jobID: job.id)
        let edited = try makeShift(day: 23, workTypeID: secondWorkType.id, jobID: job.id)

        try await withOverview(job: job) { stack, navigation, overview in
            try ShiftStorage(stack: stack).save(original, forJobID: original.jobID)
            overview.reload(selectingShiftID: original.id)
            let originalOverview = overview
            let initialCount: UIView = try requireView("home.savedShifts", in: overview.view)
            #expect(initialCount.accessibilityValue == "1")
            let initialRow = try homeRow(original.id, in: overview.view)
            let initialLabel = initialRow.accessibilityLabel
            try selectHomeRow(initialRow, in: overview.view)
            let editShift = try #require(
                navigation.topViewController as? EditShiftViewController
            )
            editShift.loadViewIfNeeded()
            let workTypeRow: UIControl = try requireView("editShift.workType", in: editShift.view)
            #expect(workTypeRow.accessibilityValue == firstWorkType.name)

            try await selectWorkType(at: 1, in: editShift)
            try await selectDate(
                edited.start,
                in: editShift,
                rowWithAccessibilityLabel: AddShiftStrings.start
            )
            try await selectDate(
                edited.end,
                in: editShift,
                rowWithAccessibilityLabel: AddShiftStrings.end
            )
            try tapBarButtonItem(editShift.navigationItem.rightBarButtonItem)

            let persistedShifts = try ShiftStorage(stack: stack).loadAll(forJobID: job.id)
            let persisted = try #require(persistedShifts.first)
            #expect(persistedShifts.count == 1)
            #expect(persisted.id == original.id)
            #expect(persisted.workTypeID == secondWorkType.id)
            #expect(persisted.start == edited.start)
            #expect(persisted.end == edited.end)
            #expect(navigation.topViewController === originalOverview)
            #expect(navigation.viewControllers.count == 1)
            #expect(navigation.viewControllers.first === originalOverview)

            let count: UIView = try requireView("home.savedShifts", in: overview.view)
            #expect(count.accessibilityValue == "1")
            let row = try homeRow(original.id, in: overview.view)
            #expect(row.accessibilityLabel != initialLabel)
            let period: UILabel = try requireView("overview.receipt.perShiftPeriod", in: overview.view)
            #expect(period.text == OverviewFormatting.perShiftHeading(
                persisted, timeZoneIdentifier: job.timeZoneIdentifier,
                locale: CurrencySelectionItem.applicationDisplayLocale
            )?.date)
            let expectedGross: UILabel = try requireView(
                "overview.expectedGross.amount",
                in: overview.view
            )
            #expect(expectedGross.text == OverviewFormatting.heroAmount(
                Decimal(500),
                currencyCode: job.currencyCode,
                locale: CurrencySelectionItem.applicationDisplayLocale
            ))
        }
    }

    @Test("Check Paycheck uses supplied period, Job currency and persisted Domain comparison")
    func checkPaycheckUsesDomainOutput() async throws {
        let job = try makeValidJob()
        try await withOverview(job: job) { stack, navigation, overview in
            let shift = try makeShift(day: 20)
            try ShiftStorage(stack: stack).save(shift, forJobID: shift.jobID)
            let period = try job.payCalculationPeriod(for: shift)
            overview.onCheckPaycheck?(period)
            let entry = try #require(navigation.topViewController as? ActualGrossEntryViewController)
            entry.loadViewIfNeeded()
            let currency: UILabel = try requireView("actualGrossEntry.currency", in: entry.view)
            #expect(currency.text == job.currencyCode)
            let actual = try ActualGross(amount: 750)
            entry.onContinue?(actual)
            let result = try #require(navigation.topViewController as? PaycheckResultViewController)
            let comparison = try job.paycheckComparison(for: period, actualGross: actual, from: [shift])
            try expectSummary(result, comparison: comparison, job: job)
        }
    }

    @Test("Comparison loads shifts persisted after Overview rendered")
    func comparisonReadsFreshPersistence() async throws {
        let job = try makeValidJob(cycle: .scheduled(.calendarMonthly))
        try await withOverview(job: job) { stack, navigation, overview in
            let first = try makeShift(day: 20)
            let second = try makeShift(day: 21)
            let storage = ShiftStorage(stack: stack)
            try storage.save(first, forJobID: first.jobID)
            overview.reload()
            let period = try job.payCalculationPeriod(for: first)
            try storage.save(second, forJobID: second.jobID)
            overview.onCheckPaycheck?(period)
            let entry = try #require(navigation.topViewController as? ActualGrossEntryViewController)
            let actual = try ActualGross(amount: 1_500)
            entry.onContinue?(actual)
            let result = try #require(navigation.topViewController as? PaycheckResultViewController)
            let comparison = try job.paycheckComparison(for: period, actualGross: actual, from: [first, second])
            #expect(comparison.expected.expectedGross == 1_600)
            try expectSummary(result, comparison: comparison, job: job)
        }
    }

    @Test("Scheduled zero-shift comparison presents summary and empty breakdown")
    func scheduledZeroShiftFlow() async throws {
        let job = try makeValidJob(cycle: .scheduled(.calendarMonthly))
        try await withOverview(job: job) { _, navigation, overview in
            let period = try job.payCalculationPeriod(for: makeShift(day: 20))
            overview.onCheckPaycheck?(period)
            let entry = try #require(navigation.topViewController as? ActualGrossEntryViewController)
            let actual = try ActualGross(amount: 50)
            entry.onContinue?(actual)
            let result = try #require(navigation.topViewController as? PaycheckResultViewController)
            let comparison = try job.paycheckComparison(for: period, actualGross: actual, from: [])
            #expect(comparison.expected.expectedGross == .zero)
            #expect(comparison.expected.shiftBreakdowns.isEmpty)
            try expectSummary(result, comparison: comparison, job: job)
            let empty: UILabel = try requireView("paycheckResult.breakdown.empty", in: result.view)
            #expect(empty.isHidden == false)
            #expect(empty.text == PaycheckResultStrings.breakdownEmpty)
        }
    }

    @Test("Result Done returns to the original Overview without replacing it")
    func resultDoneReturnsToSameOverview() async throws {
        let job = try makeValidJob(cycle: .scheduled(.calendarMonthly))
        try await withOverview(job: job) { _, navigation, overview in
            let period = try job.payCalculationPeriod(for: makeShift(day: 20))
            overview.onCheckPaycheck?(period)
            let entry = try #require(navigation.topViewController as? ActualGrossEntryViewController)
            entry.onContinue?(try ActualGross(amount: .zero))
            let result = try #require(navigation.topViewController as? PaycheckResultViewController)
            result.onDone?()
            #expect(navigation.topViewController === overview)
            #expect(navigation.viewControllers.count == 1)
        }
    }

    @Test("Missing persisted Job produces one localized comparison alert and retains input")
    func comparisonFailureStaysOnEntry() async throws {
        let job = try makeValidJob()
        try await withOverview(job: job) { stack, navigation, overview in
            let period = try job.payCalculationPeriod(for: makeShift(day: 20))
            overview.onCheckPaycheck?(period)
            let entry = try #require(navigation.topViewController as? ActualGrossEntryViewController)
            entry.loadViewIfNeeded()
            let input: UITextField = try requireView("actualGrossEntry.amount.input", in: entry.view)
            input.text = "750"
            input.sendActions(for: .editingChanged)
            let jobs = try stack.viewContext.fetch(NSFetchRequest<JobEntity>(entityName: "JobEntity"))
            for entity in jobs { stack.viewContext.delete(entity) }
            try stack.viewContext.save()
            let actual = try ActualGross(amount: 750)
            entry.onContinue?(actual)
            let alert = try #require(entry.presentedViewController as? UIAlertController)
            entry.onContinue?(actual)
            #expect(entry.presentedViewController === alert)
            #expect(navigation.topViewController === entry)
            #expect(input.text == "750")
            #expect(alert.title == String(localized: "application.paycheckComparisonError.title", table: "Localizable"))
            #expect(alert.message == String(localized: "application.paycheckComparisonError.message", table: "Localizable"))
            #expect(alert.actions.count == 1)
            #expect(alert.actions.first?.title == String(localized: "common.cancel", table: "Localizable"))
        }
    }


    @Test("Home delete cancels, preserves pending data on failure, and reloads both views after retry")
    func homeDeleteConfirmationFailureAndRetry() async throws {
        let job = try makeValidJob()
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        try await withOverview(job: job, in: scene) { stack, navigation, overview in
            try await waitForHomeDeleteUI { overview.view.window != nil }
            let storage = ShiftStorage(stack: stack)
            let shifts = try (11...15).map { try makeShift(day: $0) }
            for shift in shifts {
                try storage.save(shift, forJobID: job.id)
            }
            let oldest = try #require(shifts.first)
            let newest = try #require(shifts.last)
            let replacement = shifts[3]
            overview.reload(selectingShiftID: newest.id)
            let tabs = try #require(navigation.tabBarController)
            let shiftsNavigation = try #require(tabs.viewControllers?[1] as? UINavigationController)
            let history = try #require(shiftsNavigation.topViewController as? OverviewViewController)
            history.loadViewIfNeeded()
            let deletedID = "overview.shift.\(newest.id.uuidString)"
            let _: UIView = try requireView(deletedID, in: history.view)
            let count: UIView = try requireView("home.savedShifts", in: overview.view)
            let hero: UILabel = try requireView("overview.expectedGross.amount", in: overview.view)
            let originalGross = hero.text
            #expect(count.accessibilityValue == "5")

            @MainActor
            func openConfirmation() throws {
                let row = try homeRow(newest.id, in: overview.view)
                let action = try #require(row.accessibilityCustomActions?.first)
                #expect(action.name == EditShiftStrings.delete)
                try #require(action.actionHandler?(action) == true)
                #expect(action.actionHandler?(action) == false)
                let alert = try #require(overview.presentedViewController as? UIAlertController)
                #expect(alert.title == EditShiftStrings.deleteConfirmationTitle)
                #expect(alert.actions.map { $0.style } == [.cancel, .destructive])
            }

            try openConfirmation()
            overview.resolveRecentShiftDeletion(confirmed: false)
            try await waitForHomeDeleteUI { overview.presentedViewController == nil }
            #expect(try storage.loadAll(forJobID: job.id) == shifts)
            #expect(count.accessibilityValue == "5")
            #expect(hero.text == originalGross)

            let entity = try #require(try stack.viewContext.fetch(NSFetchRequest<JobEntity>(entityName: "JobEntity")).first)
            entity.name = "Pending metadata"
            try openConfirmation()
            overview.resolveRecentShiftDeletion(confirmed: true)
            try await waitForHomeDeleteUI {
                (overview.presentedViewController as? UIAlertController)?.title == EditShiftStrings.deleteErrorTitle
            }
            #expect(stack.viewContext.hasChanges)
            #expect(entity.name == "Pending metadata")
            #expect(try storage.loadAll(forJobID: job.id) == shifts)
            #expect(count.accessibilityValue == "5")
            #expect(hero.text == originalGross)
            overview.dismiss(animated: false)
            stack.viewContext.rollback()
            try await waitForHomeDeleteUI { overview.presentedViewController == nil }

            try openConfirmation()
            overview.resolveRecentShiftDeletion(confirmed: true)
            overview.resolveRecentShiftDeletion(confirmed: true)
            try await waitForHomeDeleteUI { count.accessibilityValue == "4" }
            #expect(navigation.topViewController === overview)
            #expect(navigation.viewControllers.count == 1)
            #expect(tabs.selectedViewController === navigation)
            #expect(try storage.loadAll(forJobID: job.id) == Array(shifts.dropLast()))
            #expect(try homeRow(oldest.id, in: overview.view).accessibilityTraits.contains(.button))
            #expect(try homeRow(replacement.id, in: overview.view).accessibilityTraits.contains(.button))
            #expect(!history.view.subviews.flatMap(allSubviews).contains { $0.accessibilityIdentifier == deletedID })
            let period: UILabel = try requireView("overview.receipt.perShiftPeriod", in: overview.view)
            #expect(period.text == OverviewFormatting.perShiftHeading(
                replacement, timeZoneIdentifier: job.timeZoneIdentifier,
                locale: CurrencySelectionItem.applicationDisplayLocale
            )?.date)
        }
    }

    private func allSubviews(_ view: UIView) -> [UIView] {
        [view] + view.subviews.flatMap(allSubviews)
    }

    private func waitForHomeDeleteUI(_ condition: @escaping @MainActor () -> Bool) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(5))
        while !condition(), clock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        if !condition() { throw AppCoordinatorTestError.timedOut }
    }

    private func withOverview(
        job: Job,
        in scene: UIWindowScene? = nil,
        body: @MainActor (CoreDataStack, NonAnimatingNavigationController, OverviewViewController) async throws -> Void
    ) async throws {
        let storeURL = try makeTemporaryStoreURL()
        let stack = try await CoreDataStack.load(storeURL: storeURL)
        defer { removeTemporaryStoreDirectory(for: storeURL, stack: stack) }
        try JobStorage(stack: stack).save(job)
        let window: UIWindow
        if let scene {
            window = UIWindow(windowScene: scene)
            window.rootViewController = UIViewController()
            window.makeKeyAndVisible()
        } else {
            window = makeWindow()
        }
        let now = try makeShift(day: 25).end
        let coordinator = AppCoordinator(
            window: window,
            resolveLaunch: {
                AppLaunchResolution(
                    composition: AppFlowComposition(stack: stack, currentDate: { now }),
                    destination: .main(job)
                )
            },
            makeNavigationController: { NonAnimatingNavigationController() }
        )
        defer { tearDown(window, coordinator: coordinator) }
        coordinator.start()
        try await waitUntil { window.rootViewController is UITabBarController }
        let navigation = try #require((window.rootViewController as? UITabBarController)?.selectedViewController as? NonAnimatingNavigationController)
        let overview = try #require(navigation.topViewController as? OverviewViewController)
        overview.loadViewIfNeeded()
        try await body(stack, navigation, overview)
    }

    private func selectDate(
        _ date: Date,
        in addShift: AddShiftViewController,
        rowWithAccessibilityLabel accessibilityLabel: String
    ) async throws {
        let row = try requireControl(
            accessibilityLabel: accessibilityLabel,
            in: addShift.view
        )
        row.sendActions(for: .touchUpInside)

        let pickerNavigationController = try #require(
            addShift.presentedViewController as? UINavigationController
        )
        let pickerViewController = try #require(
            pickerNavigationController.topViewController as? ShiftDateTimePickerViewController
        )
        pickerViewController.loadViewIfNeeded()
        let picker: UIDatePicker = try requireFirstDescendant(of: UIDatePicker.self, in: pickerViewController.view)
        picker.date = date
        try tapBarButtonItem(pickerViewController.navigationItem.rightBarButtonItem)
        try await waitUntil { addShift.presentedViewController == nil }
    }

    private func selectWorkType(
        at row: Int,
        in addShift: AddShiftViewController
    ) async throws {
        let workTypeRow = try requireControl(
            accessibilityLabel: AddShiftStrings.workType,
            in: addShift.view
        )
        workTypeRow.sendActions(for: .touchUpInside)

        let pickerNavigationController = try #require(
            addShift.presentedViewController as? UINavigationController
        )
        let picker = try #require(
            pickerNavigationController.topViewController as? WorkTypeSelectionViewController
        )
        picker.loadViewIfNeeded()
        picker.tableView(picker.tableView, didSelectRowAt: IndexPath(row: row, section: 0))
        try await waitUntil { addShift.presentedViewController == nil }
    }

    private func selectDate(
        _ date: Date,
        in editShift: EditShiftViewController,
        rowWithAccessibilityLabel accessibilityLabel: String
    ) async throws {
        let row = try requireControl(
            accessibilityLabel: accessibilityLabel,
            in: editShift.view
        )
        row.sendActions(for: .touchUpInside)

        let pickerNavigationController = try #require(
            editShift.presentedViewController as? UINavigationController
        )
        let pickerViewController = try #require(
            pickerNavigationController.topViewController as? ShiftDateTimePickerViewController
        )
        pickerViewController.loadViewIfNeeded()
        let picker: UIDatePicker = try requireFirstDescendant(
            of: UIDatePicker.self,
            in: pickerViewController.view
        )
        picker.date = date
        try tapBarButtonItem(pickerViewController.navigationItem.rightBarButtonItem)
        try await waitUntil { editShift.presentedViewController == nil }
    }

    private func selectWorkType(
        at row: Int,
        in editShift: EditShiftViewController
    ) async throws {
        let workTypeRow = try requireControl(
            accessibilityLabel: AddShiftStrings.workType,
            in: editShift.view
        )
        workTypeRow.sendActions(for: .touchUpInside)

        let pickerNavigationController = try #require(
            editShift.presentedViewController as? UINavigationController
        )
        let picker = try #require(
            pickerNavigationController.topViewController as? WorkTypeSelectionViewController
        )
        picker.loadViewIfNeeded()
        picker.tableView(picker.tableView, didSelectRowAt: IndexPath(row: row, section: 0))
        try await waitUntil { editShift.presentedViewController == nil }
    }

    private func tapBarButtonItem(_ item: UIBarButtonItem?) throws {
        let item = try #require(item)
        let target = try #require(item.target as? NSObject)
        let action = try #require(item.action)
        _ = target.perform(action)
    }

    private func expectSummary(
        _ result: PaycheckResultViewController,
        comparison: PaycheckComparison,
        job: Job
    ) throws {
        result.loadViewIfNeeded()
        let model = PaycheckResultFormatting.renderModel(
            comparison: comparison,
            currencyCode: job.currencyCode,
            timeZoneIdentifier: job.timeZoneIdentifier,
            workTypes: job.workTypes,
            locale: CurrencySelectionItem.applicationDisplayLocale
        )
        for (identifier, text) in [
            ("paycheckResult.expected.value", model.expected),
            ("paycheckResult.actual.value", model.actual),
            ("paycheckResult.difference.value", model.difference)
        ] {
            let label: UILabel = try requireView(identifier, in: result.view)
            #expect(label.text == text)
        }
    }


    private func homeRow(_ id: UUID, in root: UIView) throws -> UITableViewCell {
        let table = try homeRecentTable(in: root)
        let identifier = "home.recentShift.\(id.uuidString)"
        let cells = (0..<table.numberOfRows(inSection: 0)).compactMap {
            table.cellForRow(at: IndexPath(row: $0, section: 0))
        }
        return try #require(cells.first { $0.accessibilityIdentifier == identifier })
    }

    private func homeRecentTable(in root: UIView) throws -> UITableView {
        if root.bounds.width == 0 { root.frame.size = CGSize(width: 390, height: 844) }
        root.layoutIfNeeded()
        let table: UITableView = try requireView("home.recentShifts", in: root)
        table.layoutIfNeeded()
        return table
    }

    private func selectHomeRow(_ row: UITableViewCell, in root: UIView) throws {
        let table = try homeRecentTable(in: root)
        let indexPath = try #require(table.indexPath(for: row))
        table.delegate?.tableView?(table, didSelectRowAt: indexPath)
    }

    private func requireView<View: UIView>(_ identifier: String, in root: UIView) throws -> View {
        func find(in view: UIView) -> View? {
            if view.accessibilityIdentifier == identifier { return view as? View }
            for child in view.subviews {
                if let found = find(in: child) { return found }
            }
            return nil
        }
        return try #require(find(in: root))
    }

    private func requireControl(accessibilityLabel: String, in root: UIView) throws -> UIControl {
        func find(in view: UIView) -> UIControl? {
            if let control = view as? UIControl,
               control.accessibilityLabel == accessibilityLabel {
                return control
            }
            for child in view.subviews {
                if let found = find(in: child) {
                    return found
                }
            }
            return nil
        }

        return try #require(find(in: root))
    }

    private func requireFirstDescendant<View: UIView>(
        of type: View.Type,
        in root: UIView
    ) throws -> View {
        func find(in view: UIView) -> View? {
            if let match = view as? View {
                return match
            }
            for child in view.subviews {
                if let found = find(in: child) {
                    return found
                }
            }
            return nil
        }

        return try #require(find(in: root))
    }

    private func makeShift(day: Int, workTypeID: UUID = testWorkTypeID, jobID: UUID = testWorkTypeID) throws -> Shift {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Europe/Stockholm"))
        let start = try #require(calendar.date(from: DateComponents(year: 2026, month: 9, day: day, hour: 8)))
        return try Shift(
            id: try #require(UUID(uuidString: String(format: "B0000000-0000-0000-0000-%012d", day))),
            jobID: jobID,
            workTypeID: workTypeID,
            start: start,
            end: start.addingTimeInterval(8 * 3_600)
        )
    }

    private func makeWindow(isKeyAndVisible: Bool = true) -> UIWindow {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = UIViewController()
        if isKeyAndVisible {
            window.makeKeyAndVisible()
        }
        return window
    }

    private func tearDown(_ window: UIWindow, coordinator: AppCoordinator) {
        coordinator.stop()
        window.isHidden = true
        window.rootViewController = nil
    }

    private func makeTemporaryStoreURL() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ShiftLedgerStartupTests", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory.appendingPathComponent("ShiftLedger.sqlite")
    }

    private func waitUntil(
        _ condition: @escaping @MainActor () -> Bool
    ) async throws {
        for _ in 0..<100 {
            if condition() {
                return
            }

            await Task.yield()
        }

        throw AppCoordinatorTestError.timedOut
    }

    private func makeValidDraft() -> JobSetupDraft {
        JobSetupDraft(
            basePayAmountText: "100",
            currencyCode: "USD",
            timeZoneIdentifier: "Europe/Stockholm",
            basePayBasis: .hourly,
            payCalculationCycleKind: .perShift,
            payPeriodAnchorDate: nil,
            workTypeNameText: "Lectures"
        )
    }

    private func makeValidJob(cycle: PayCalculationCycle = .perShift) throws -> Job {
        try Job(
            id: testWorkTypeID,
            currencyCode: "USD",
            timeZoneIdentifier: "Europe/Stockholm",
            basePayBasis: .hourly,
            workTypeName: "Lectures",
            payCalculationCycle: cycle,
            payRates: [try PayRate(amount: 100, effectiveFrom: nil)],
            createdAt: Date(timeIntervalSinceReferenceDate: 1_000)
        )
    }

    private func makeMultiWorkTypeJob() throws -> Job {
        let first = WorkType(
            id: UUID(uuid: (0x61, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 2)),
            name: "Lectures",
            basePayBasis: .hourly,
            payRateHistory: try PayRateHistory(
                payRates: [
                    try PayRate(
                        id: UUID(uuid: (0x61, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 4)),
                        amount: 100,
                        effectiveFrom: nil
                    )
                ]
            )
        )
        let second = WorkType(
            id: UUID(uuid: (0x61, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 3)),
            name: "Exams",
            basePayBasis: .fixedPerShift,
            payRateHistory: try PayRateHistory(
                payRates: [
                    try PayRate(
                        id: UUID(uuid: (0x61, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 5)),
                        amount: 500,
                        effectiveFrom: nil
                    )
                ]
            )
        )
        return try Job(
            id: UUID(uuid: (0x61, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1)),
            currencyCode: "USD",
            timeZoneIdentifier: "Europe/Stockholm",
            payCalculationCycle: .perShift,
            workTypes: [first, second],
            createdAt: Date(timeIntervalSinceReferenceDate: 1_000)
        )
    }

    private func removeTemporaryStoreDirectory(for storeURL: URL, stack: CoreDataStack) {
        let context = stack.viewContext
        context.reset()
        if let coordinator = context.persistentStoreCoordinator {
            for store in coordinator.persistentStores {
                try? coordinator.remove(store)
            }
        }
        try? FileManager.default.removeItem(at: storeURL.deletingLastPathComponent())
    }
}

private final class NonAnimatingNavigationController: UINavigationController {
    override func popToViewController(_ viewController: UIViewController, animated: Bool) -> [UIViewController]? {
        super.popToViewController(viewController, animated: false)
    }

    override func pushViewController(
        _ viewController: UIViewController,
        animated: Bool
    ) {
        super.pushViewController(viewController, animated: false)
    }

    override func popViewController(animated: Bool) -> UIViewController? {
        super.popViewController(animated: false)
    }

    override func setViewControllers(
        _ viewControllers: [UIViewController],
        animated: Bool
    ) {
        super.setViewControllers(viewControllers, animated: false)
    }
}

private enum AppCoordinatorTestError: Error {
    case loadFailed
    case unexpectedLoaderReturn
    case timedOut
}
