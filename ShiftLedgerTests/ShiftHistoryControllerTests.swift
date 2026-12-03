import Testing
import UIKit
@testable import ShiftLedger

@MainActor
struct ShiftHistoryControllerTests {
    @Test func initialOpeningAfterJobReloadShowsBothShiftsAndPreservesOrder() throws {
        let fixture = try Fixture()
        fixture.rows = [fixture.older]
        fixture.controller.reload(job: fixture.job)
        #expect(!fixture.controller.isViewLoaded)

        fixture.rows.append(fixture.newer)
        fixture.controller.loadViewIfNeeded()
        #expect(try fixture.visibleIDs() == [fixture.newer.id, fixture.older.id])

        try fixture.search("desk")
        #expect(try fixture.visibleIDs() == [fixture.newer.id, fixture.older.id])
        for (sort, expected) in [
            (ShiftHistoryQuery.Sort.highest, [fixture.older.id, fixture.newer.id]),
            (.lowest, [fixture.newer.id, fixture.older.id]),
            (.oldest, [fixture.older.id, fixture.newer.id]),
            (.newest, [fixture.newer.id, fixture.older.id])
        ] {
            try fixture.sort(sort)
            #expect(try fixture.visibleIDs() == expected)
        }
        try fixture.search("Day")
        #expect(try fixture.visibleIDs() == [fixture.older.id])
    }

    @Test func editingUpdatesDateAmountAndWorkTypeInTheRenderedRow() throws {
        let fixture = try Fixture()
        let row = try fixture.row(fixture.older.id)
        let oldDate = try fixture.label("date", in: row)
        #expect(try fixture.label("expected", in: row) == "€1.00")
        row.sendActions(for: .touchUpInside)
        #expect(try fixture.label("detail.exactContribution", in: row) == "€1.004")

        let edited = try fixture.moveOlderShiftToNewWorkType()
        fixture.controller.reload(selectingShiftID: edited.id)
        #expect(try fixture.visibleIDs() == [edited.id, fixture.newer.id])
        let updated = try fixture.row(edited.id)
        #expect(try fixture.label("date", in: updated) != oldDate)
        #expect(try fixture.label("expected", in: updated) == "€1.00")
        updated.sendActions(for: .touchUpInside)
        #expect(try fixture.label("detail.workType", in: updated) == "Night Desk")
        #expect(try fixture.label("detail.exactContribution", in: updated) == "€1.003")
    }

    @Test func renameAffectsDetailsAndSearchAndDeletedShiftStaysAbsent() throws {
        let fixture = try Fixture()
        try fixture.search("Day Desk")
        #expect(try fixture.visibleIDs() == [fixture.older.id])

        fixture.controller.reload(job: try fixture.job.renamingWorkType(id: fixture.older.workTypeID, to: "Morning Desk"))
        #expect(try fixture.visibleIDs().isEmpty)
        try fixture.search("Morning")
        #expect(try fixture.visibleIDs() == [fixture.older.id])
        let row = try fixture.row(fixture.older.id)
        row.sendActions(for: .touchUpInside)
        #expect(try fixture.label("detail.workType", in: row) == "Morning Desk")

        fixture.rows.removeAll { $0.id == fixture.older.id }
        fixture.controller.reload()
        #expect(try fixture.visibleIDs().isEmpty)
        try fixture.search("")
        #expect(try fixture.visibleIDs() == [fixture.newer.id])
    }

    @Test func retryAfterLoadFailureBuildsFromTheCurrentHistory() throws {
        let fixture = try Fixture()
        #expect(try fixture.visibleIDs() == [fixture.newer.id, fixture.older.id])

        fixture.failLoads = true
        fixture.controller.reload()
        let root = try #require(fixture.controller.view)
        let retry = try #require(fixture.find("overview.error.retry", in: root) as? UIButton)
        #expect(fixture.isVisible(retry))
        fixture.rows = [fixture.newer]
        fixture.failLoads = false
        retry.sendActions(for: .touchUpInside)
        #expect(try fixture.visibleIDs() == [fixture.newer.id])
        #expect(!fixture.isVisible(retry))
    }

    @Test func staleArchiveActionCannotWriteAfterFailedReload() throws {
        let fixture = try Fixture()
        fixture.nowForArchive = fixture.newer.end
        var writes = 0
        fixture.archiveWrite = { _, _, _, _ in writes += 1 }
        let controller = fixture.controller
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = controller
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        let view = try #require(controller.view as? OverviewView)
        let action = try #require(view.onShiftArchiveAction)
        #expect(try fixture.visibleIDs().contains(fixture.older.id))
        fixture.failLoads = true
        controller.reload()
        #expect(!action(fixture.older.id, .archive))
        #expect(writes == 0)
    }

    @Test(arguments: [false, true])
    func archiveWriteFailureAndCommittedReloadFailureStayDistinct(_ commits: Bool) throws {
        let fixture = try Fixture()
        fixture.nowForArchive = fixture.newer.end
        var attempted = 0
        fixture.archiveWrite = { action, shiftID, jobID, now in
            attempted += 1
            #expect(action == .archive)
            #expect(shiftID == fixture.older.id)
            #expect(jobID == fixture.job.id)
            #expect(now == fixture.newer.end)
            if !commits { throw ArchiveFixtureError.write }
            fixture.rows = try fixture.rows.map { shift in
                guard shift.id == shiftID else { return shift }
                return try Shift(id: shift.id, jobID: shift.jobID, workTypeID: shift.workTypeID,
                                 start: shift.start, end: shift.end, archiveDisposition: .forceArchived)
            }
            fixture.failLoads = true
        }
        let controller = fixture.controller
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = controller
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        try fixture.search("Desk")
        try fixture.sort(.oldest)
        let query = fixture.viewModel.history.query
        guard case let .content(before) = fixture.viewModel.state else {
            Issue.record("Expected loaded content before archive")
            return
        }
        let row = try fixture.row(fixture.older.id)
        row.sendActions(for: .touchUpInside)
        let view = try #require(controller.view as? OverviewView)
        let action = try #require(view.onShiftArchiveAction)
        #expect(action(fixture.older.id, .archive) == commits)
        #expect(attempted == 1)
        let alert = try #require(controller.presentedViewController as? UIAlertController)
        #expect(alert.title == (commits ? OverviewStrings.archiveReloadTitle : OverviewStrings.archiveWriteErrorTitle))
        #expect(alert.actions.contains { $0.title == OverviewStrings.retry } == commits)
        if !commits {
            let edit = try #require(fixture.find("overview.shift.\(fixture.older.id.uuidString).edit", in: row))
            #expect(fixture.isVisible(edit))
        } else {
            let failedLoadCount = fixture.loadCount
            fixture.failLoads = false
            controller.dismiss(animated: false)
            let retry = try #require(view.onRetryTapped)
            retry()
            #expect(fixture.loadCount == failedLoadCount + 1)
            #expect(attempted == 1)
            #expect(fixture.viewModel.history.query == query)
            guard case let .content(after) = fixture.viewModel.state else {
                Issue.record("Retry did not recover content")
                return
            }
            #expect(after.selectedPeriod == before.selectedPeriod)
            #expect(after.selectedShiftID == before.selectedShiftID)
            #expect(after.shiftHistoryBreakdowns.first { $0.shift.id == fixture.older.id }?.shift.archiveDisposition == .forceArchived)
            #expect(try fixture.visibleIDs() == [fixture.newer.id])
        }
    }

    @Test func archiveActionsFitAt320PointsAndAccessibilityXXXL() throws {
        let fixture = try Fixture()
        fixture.nowForArchive = fixture.newer.end
        fixture.archiveWrite = { _, _, _, _ in }
        fixture.rows = [try Shift(id: fixture.older.id, jobID: fixture.job.id, workTypeID: fixture.older.workTypeID,
                                  start: fixture.older.start, end: fixture.older.end, archiveDisposition: .forceArchived)]
        fixture.controller.historyScope = .archived
        fixture.controller.traitOverrides.preferredContentSizeCategory = .accessibilityExtraExtraExtraLarge
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 320, height: 720))
        window.rootViewController = fixture.controller
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        let row = try fixture.row(fixture.older.id)
        row.sendActions(for: .touchUpInside)
        window.layoutIfNeeded()
        fixture.controller.view.layoutIfNeeded()
        let id = try #require(row.accessibilityIdentifier)
        let buttons = try ["edit", "restore", "archiveOptions"].map { suffix in
            try #require(fixture.find("\(id).\(suffix)", in: row) as? UIButton)
        }
        #expect(window.bounds.width == 320)
        #expect(row.traitCollection.preferredContentSizeCategory == .accessibilityExtraExtraExtraLarge)
        #expect(row.bounds.width > 0 && row.bounds.width <= 320)
        let language = Bundle.main.preferredLocalizations.first ?? "unknown"
        #expect(language.hasPrefix("ru") || language.hasPrefix("en"))
        #expect(buttons[2].menu != nil && buttons[2].showsMenuAsPrimaryAction)
        let image = UIGraphicsImageRenderer(bounds: row.bounds).image { context in
            row.layer.render(in: context.cgContext)
        }
        let png = try #require(image.pngData())
        Attachment<[UInt8]>.record(Array(png), named: "SL575-320-\(language).png")
        let frames = buttons.map { $0.convert($0.bounds, to: row) }
        #expect(frames.allSatisfy { $0.height >= 44 && $0.width >= 44 && row.bounds.contains($0) })
        #expect(frames[0].maxY <= frames[1].minY && frames[1].maxY <= frames[2].minY)
    }

    private enum ArchiveFixtureError: Error { case write }

    @MainActor
    private final class Fixture {
        let job: Job
        let older: Shift
        let newer: Shift
        var rows: [Shift]
        var failLoads = false
        var loadCount = 0
        var nowForArchive: Date?
        var archiveWrite: ((OverviewViewModel.ArchiveAction, UUID, UUID, Date) throws -> Void)?
        private enum FixtureError: Error { case load }
        private let now = Date(timeIntervalSince1970: 1_800_000_000)

        lazy var viewModel = OverviewViewModel(
            job: job, loadShifts: { [unowned self] in
                loadCount += 1
                if failLoads { throw FixtureError.load }
                return rows
            }, currentDate: { [unowned self] in nowForArchive ?? now }
        )

        lazy var controller: OverviewViewController = {
            let controller = OverviewViewController(viewModel: viewModel, currencyCode: job.currencyCode,
                                                    timeZoneIdentifier: job.timeZoneIdentifier,
                                                    displayLocale: Locale(identifier: "en_US"), changeShiftArchive: archiveWrite)
            controller.showsShiftHistoryOnly = true
            return controller
        }()

        init() throws {
            let locale = Locale(identifier: "en_US_POSIX")
            let high = try #require(Decimal(string: "1.004", locale: locale))
            let low = try #require(Decimal(string: "1.003", locale: locale))
            let day = WorkType(id: UUID(), name: "Day Desk", basePayBasis: .fixedPerShift,
                               payRateHistory: try PayRateHistory(payRates: [PayRate(amount: high, effectiveFrom: nil)]))
            let night = WorkType(id: UUID(), name: "Night Desk", basePayBasis: .fixedPerShift,
                                 payRateHistory: try PayRateHistory(payRates: [PayRate(amount: low, effectiveFrom: nil)]))
            job = try Job(currencyCode: "EUR", timeZoneIdentifier: "Europe/Stockholm",
                          payCalculationCycle: .perShift, workTypes: [day, night])
            older = try Shift(jobID: job.id, workTypeID: day.id, start: now, end: now.addingTimeInterval(3600))
            let next = now.addingTimeInterval(86400)
            newer = try Shift(jobID: job.id, workTypeID: night.id, start: next, end: next.addingTimeInterval(3600))
            rows = [older, newer]
        }

        func moveOlderShiftToNewWorkType() throws -> Shift {
            let start = newer.start.addingTimeInterval(86400)
            let edited = try Shift(id: older.id, jobID: job.id, workTypeID: newer.workTypeID,
                                   start: start, end: start.addingTimeInterval(3600))
            rows = [edited, newer]
            return edited
        }

        func search(_ text: String) throws {
            let field = try #require(find("shiftHistory.search", in: controller.view) as? UISearchTextField)
            field.text = text
            field.sendActions(for: .editingChanged)
        }

        func sort(_ order: ShiftHistoryQuery.Sort) throws {
            let view = try #require(controller.view as? OverviewView)
            let action = try #require(view.onHistorySort)
            action(order)
        }

        func visibleIDs() throws -> [UUID] {
            let ledger = try #require(findLedger(in: controller.view))
            return try (ledger.accessibilityElements ?? []).compactMap { element in
                guard let row = element as? OverviewShiftLedgerRowView else { return nil }
                let identifier = try #require(row.accessibilityIdentifier)
                return try #require(UUID(uuidString: String(identifier.dropFirst("overview.shift.".count))))
            }
        }

        func row(_ id: UUID) throws -> OverviewShiftLedgerRowView {
            try #require(find("overview.shift.\(id.uuidString)", in: controller.view) as? OverviewShiftLedgerRowView)
        }

        func label(_ suffix: String, in row: UIView) throws -> String {
            let id = try #require(row.accessibilityIdentifier)
            let label = try #require(find("\(id).\(suffix)", in: row) as? UILabel)
            return try #require(label.text)
        }

        func find(_ id: String, in root: UIView) -> UIView? {
            if root.accessibilityIdentifier == id { return root }
            return root.subviews.lazy.compactMap { self.find(id, in: $0) }.first
        }

        func isVisible(_ view: UIView) -> Bool {
            if view.isHidden { return false }
            guard let parent = view.superview else { return true }
            return isVisible(parent)
        }

        private func findLedger(in root: UIView) -> OverviewShiftLedgerView? {
            if let ledger = root as? OverviewShiftLedgerView { return ledger }
            return root.subviews.lazy.compactMap { self.findLedger(in: $0) }.first
        }
    }
}
