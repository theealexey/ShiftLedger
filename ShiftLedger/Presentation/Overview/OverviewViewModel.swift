import Foundation

@MainActor
final class OverviewViewModel {
    enum Failure: Error, Equatable {
        case loading
        case calculation
    }

    struct Content: Equatable {
        struct RailPeriod: Equatable {
            let period: PayCalculationPeriod
        }

        let selectedPeriod: PayCalculationPeriod?
        let showPeriodNavigation: Bool
        var railPeriods: [RailPeriod]
        let expectedBreakdown: ExpectedGrossBreakdown?
        let shiftHistoryBreakdowns: [ShiftPayBreakdown]
        let workTypeNames: [UUID: String]
        let selectedShiftID: UUID?
        let expandedShiftID: UUID?
        let canNavigatePrevious: Bool
        var canNavigateNext: Bool
    }

    enum State: Equatable {
        case idle
        case content(Content)
        case failure(Failure)
    }

    private(set) var state: State = .idle

    struct History: Equatable {
        var query = ShiftHistoryQuery()
        var visible: [ShiftPayBreakdown] = []
        var totalCount = 0
        var selectedID: UUID?
        var expandedID: UUID?
    }

    private(set) var history = History()
    enum HistoryScope {
        case active
        case archived
    }

    enum ArchiveAction {
        case archive
        case restore
        case resetToAutomatic
    }

    var historyScope: HistoryScope?
    var showsShiftHistoryOnly: Bool {
        get { historyScope != nil }
        set { historyScope = newValue ? .active : nil }
    }
    private(set) var archivedShiftIDs: Set<UUID> = []
    private(set) var archiveEligibleShiftIDs: Set<UUID> = []
    var historyTimeZone: TimeZone? { TimeZone(identifier: job.timeZoneIdentifier) }
    var historyCurrencyCode: String { job.currencyCode }
    var historyReferenceDate: Date { currentDate() }

    var historyDisplayLocale = CurrencySelectionItem.applicationDisplayLocale {
        didSet { if oldValue != historyDisplayLocale { historySearchDates = nil } }
    }
    private var historySearchDates: ShiftHistoryQuery.SearchDates?

    private var job: Job
    private let loadShifts: @MainActor (UUID) throws -> [Shift]
    private let currentDate: @MainActor () -> Date

    private var shifts: [Shift] = []
    private var selectedPeriod: PayCalculationPeriod?
    private var selectedShiftID: UUID?
    private var expandedShiftID: UUID?

    convenience init(
        job: Job,
        loadShifts: @escaping @MainActor () throws -> [Shift],
        currentDate: @escaping @MainActor () -> Date
    ) {
        self.init(job: job, loadShiftsForJob: { _ in try loadShifts() }, currentDate: currentDate)
    }

    init(
        job: Job,
        loadShiftsForJob: @escaping @MainActor (UUID) throws -> [Shift],
        currentDate: @escaping @MainActor () -> Date
    ) {
        self.job = job
        self.loadShifts = loadShiftsForJob
        self.currentDate = currentDate
    }

    func load() {
        refresh(preservingSelection: false)
    }

    func reload(at referenceDate: Date? = nil) {
        refresh(preservingSelection: true, referenceDate: referenceDate)
    }

    func archiveActions(for shift: Shift) -> [ArchiveAction] {
        let primary: ArchiveAction? = if archivedShiftIDs.contains(shift.id) {
            .restore
        } else if archiveEligibleShiftIDs.contains(shift.id) {
            .archive
        } else {
            nil
        }
        var actions = primary.map { [$0] } ?? []
        if shift.archiveDisposition != .automatic { actions.append(.resetToAutomatic) }
        return actions
    }

    func reload(selectingShiftID: UUID) {
        refresh(preservingSelection: true, selectingShiftID: selectingShiftID)
    }

    func reload(job: Job) {
        let sameJob = self.job.id == job.id
        if !sameJob { history = History() }
        self.job = job
        refresh(preservingSelection: sameJob)
    }

    func historyWorkTypes(locale: Locale) -> [ShiftHistoryQuery.WorkTypeOption] {
        guard case let .content(content) = state else { return [] }
        return ShiftHistoryQuery.workTypeOptions(
            for: job, history: scopedHistory(content), selected: history.query.workTypeIDs, locale: locale
        )
    }

    @discardableResult
    func applyHistoryQuery(_ query: ShiftHistoryQuery) -> Bool {
        applyHistoryQuery(query, now: currentDate())
    }

    @discardableResult
    func refreshArchiveMembership() -> Bool {
        guard case let .content(content) = state else { return false }
        let now = currentDate()
        let previousIDs = archivedShiftIDs
        let previousEligible = archiveEligibleShiftIDs
        let previousHistory = history
        classifyHistory(content, now: now)
        if historyScope != nil, !applyHistoryQuery(history.query, now: now) {
            state = .failure(.calculation)
            return true
        }
        var updatedContent = content
        if let selected = content.selectedPeriod, case let .scheduled(period) = selected {
            guard let current = try? currentScheduledPayPeriod(at: now) else {
                state = .failure(.calculation)
                return true
            }
            updatedContent.railPeriods = scheduledRailPeriods(period, currentPayPeriod: current)
            updatedContent.canNavigateNext = period.start < current.start
            if updatedContent != content {
                publish(updatedContent)
            }
        }
        return previousIDs != archivedShiftIDs || previousEligible != archiveEligibleShiftIDs
            || previousHistory != history || updatedContent != content
    }

    private func classifyHistory(_ content: Content, now: Date) {
        let policy = historyTimeZone.flatMap { ShiftArchivePolicy(timeZone: $0, now: now) }
        archivedShiftIDs = Set(content.shiftHistoryBreakdowns.compactMap { row in
            policy?.isArchived(row.shift) == true ? row.shift.id : nil
        })
        archiveEligibleShiftIDs = Set(content.shiftHistoryBreakdowns.compactMap { row in
            row.shift.end <= now && !archivedShiftIDs.contains(row.shift.id) ? row.shift.id : nil
        })
    }

    private func scopedHistory(_ content: Content) -> [ShiftPayBreakdown] {
        switch historyScope {
        case .active: content.shiftHistoryBreakdowns.filter { !archivedShiftIDs.contains($0.shift.id) }
        case .archived: content.shiftHistoryBreakdowns.filter { archivedShiftIDs.contains($0.shift.id) }
        case nil: content.shiftHistoryBreakdowns
        }
    }

    private func applyHistoryQuery(_ query: ShiftHistoryQuery, now: Date) -> Bool {
        guard historyScope != nil, case let .content(content) = state,
              let timeZone = historyTimeZone else { return false }
        let rows = scopedHistory(content)
        if query.hasSearch, historySearchDates == nil {
            historySearchDates = .init(history: content.shiftHistoryBreakdowns, timeZone: timeZone,
                                       locale: historyDisplayLocale)
        }
        guard let visible = try? query.results(
            rows, now: now, timeZone: timeZone, workTypeNames: content.workTypeNames,
            searchDates: historySearchDates, locale: historyDisplayLocale
        ) else { return false }
        history.visible = visible
        history.query = query
        history.totalCount = rows.count
        if !history.visible.contains(where: { $0.shift.id == history.selectedID }) {
            history.selectedID = nil
            history.expandedID = nil
        }
        return true
    }

    @discardableResult
    func updateHistorySearch(_ text: String) -> Bool {
        guard text != history.query.searchText else { return false }
        var query = history.query
        query.searchText = text
        return applyHistoryQuery(query)
    }

    @discardableResult
    func updateHistoryFilters(from draft: ShiftHistoryQuery) -> Bool {
        var query = history.query
        query.applyFilters(from: draft)
        return applyHistoryQuery(query)
    }

    func tapHistoryRow(_ id: UUID) {
        guard history.visible.contains(where: { $0.shift.id == id }) else { return }
        history.selectedID = id
        history.expandedID = history.expandedID == id ? nil : id
    }

    func navigateToPreviousPeriod() {
        guard
            case let .content(content) = state,
            content.canNavigatePrevious,
            let selectedPeriod
        else {
            return
        }

        do {
            switch (job.payCalculationCycle, selectedPeriod) {
            case let (.scheduled(schedule), .scheduled(payPeriod)):
                guard let currentPayPeriod = try currentScheduledPayPeriod(at: currentDate()) else {
                    state = .failure(.calculation)
                    return
                }

                let previousPeriod = try schedule.period(before: payPeriod)
                try publishScheduledContent(
                    selectedPayPeriod: previousPeriod,
                    currentPayPeriod: currentPayPeriod
                )
            case (.perShift, _):
                return
            default:
                state = .failure(.calculation)
            }
        } catch {
            state = .failure(.calculation)
        }
    }

    func navigateToNextPeriod() {
        guard
            case let .content(content) = state,
            content.canNavigateNext,
            let selectedPeriod
        else {
            return
        }

        do {
            switch (job.payCalculationCycle, selectedPeriod) {
            case let (.scheduled(schedule), .scheduled(payPeriod)):
                guard let currentPayPeriod = try currentScheduledPayPeriod(at: currentDate()) else {
                    state = .failure(.calculation)
                    return
                }

                let nextPeriod = try schedule.period(after: payPeriod)
                guard nextPeriod.start <= currentPayPeriod.start else {
                    return
                }

                try publishScheduledContent(
                    selectedPayPeriod: nextPeriod,
                    currentPayPeriod: currentPayPeriod
                )
            case (.perShift, _):
                return
            default:
                state = .failure(.calculation)
            }
        } catch {
            state = .failure(.calculation)
        }
    }

    func selectPeriod(_ period: PayCalculationPeriod) {
        guard case .content = state else { return }

        do {
            switch (job.payCalculationCycle, period) {
            case let (.scheduled, .scheduled(payPeriod)):
                guard let currentPayPeriod = try currentScheduledPayPeriod(at: currentDate()), payPeriod.start <= currentPayPeriod.start else { return }
                try publishScheduledContent(selectedPayPeriod: payPeriod, currentPayPeriod: currentPayPeriod)
            case let (.perShift, .perShift(id)):
                guard let shift = shifts.first(where: { $0.id == id }),
                      let content = try perShiftContent(for: shift) else { return }
                publish(content.replacingSelection(selectedShiftID: id, expandedShiftID: nil))
            default:
                return
            }
        } catch {
            state = .failure(.calculation)
        }
    }

    func handleShiftCardTap(with id: UUID) {
        guard
            case let .content(content) = state,
            content.shiftHistoryBreakdowns.contains(where: { $0.shift.id == id })
        else {
            return
        }

        expandedShiftID = selectedShiftID == id && expandedShiftID == id ? nil : id
        selectedShiftID = id

        do {
            switch job.payCalculationCycle {
            case .perShift:
                guard let shift = shifts.first(where: { $0.id == id }),
                      let updatedContent = try perShiftContent(for: shift) else { return }
                publish(updatedContent)
            case .scheduled:
                publish(content.replacingSelection(
                    selectedShiftID: selectedShiftID,
                    expandedShiftID: expandedShiftID
                ))
            }
        } catch {
            state = .failure(.calculation)
        }
    }

    private func refresh(
        preservingSelection: Bool,
        selectingShiftID: UUID? = nil,
        referenceDate: Date? = nil
    ) {
        let now = referenceDate ?? currentDate()
        historySearchDates = nil
        archivedShiftIDs = []
        archiveEligibleShiftIDs = []
        let loadedShifts: [Shift]
        do {
            loadedShifts = try loadShifts(job.id)
        } catch {
            state = .failure(.loading)
            return
        }

        shifts = loadedShifts.sorted { lhs, rhs in
            if lhs.start != rhs.start { return lhs.start < rhs.start }
            if lhs.end != rhs.end { return lhs.end < rhs.end }
            return lhs.id.uuidString < rhs.id.uuidString
        }
        if !preservingSelection {
            selectedShiftID = nil
            expandedShiftID = nil
        }

        do {
            if historyScope == nil, let selectingShiftID,
               let selectedShift = shifts.first(where: { $0.id == selectingShiftID }) {
                try publishContent(selectingSavedShift: selectedShift, now: now)
            } else {
                try publishRefreshedContent(preservingSelection: preservingSelection, now: now)
            }
        } catch {
            state = .failure(.calculation)
        }

        guard case let .content(content) = state else { return }
        classifyHistory(content, now: now)
        if historyScope != nil {
            if let selectingShiftID {
                history.selectedID = selectingShiftID
                history.expandedID = nil
            } else if !preservingSelection {
                history.selectedID = historyScope == .active ? content.selectedShiftID : nil
                history.expandedID = nil
            }
            var query = history.query
            query.workTypeIDs.formIntersection(job.workTypes.map(\.id))
            if !applyHistoryQuery(query, now: now) { state = .failure(.calculation) }
        }
    }

    private func publishRefreshedContent(preservingSelection: Bool, now: Date) throws {
        switch job.payCalculationCycle {
        case .scheduled:
            guard let currentPayPeriod = try currentScheduledPayPeriod(at: now) else {
                state = .failure(.calculation)
                return
            }

            let selectedPayPeriod: PayPeriod
            if preservingSelection,
               case let .scheduled(payPeriod)? = selectedPeriod {
                selectedPayPeriod = payPeriod
            } else {
                selectedPayPeriod = currentPayPeriod
            }

            try publishScheduledContent(
                selectedPayPeriod: selectedPayPeriod,
                currentPayPeriod: currentPayPeriod
            )
        case .perShift:
            let selectedShift: Shift?
            if preservingSelection,
               case let .perShift(shiftID)? = selectedPeriod,
               let preservedShift = shifts.first(where: { $0.id == shiftID }) {
                selectedShift = preservedShift
            } else {
                selectedShift = shifts.last
            }

            guard let content = try perShiftContent(for: selectedShift) else {
                state = .failure(.calculation)
                return
            }

            publish(content)
        }
    }

    private func publishContent(selectingSavedShift shift: Shift, now: Date) throws {
        selectedShiftID = shift.id
        expandedShiftID = nil
        switch job.payCalculationCycle {
        case .scheduled:
            guard let currentPayPeriod = try currentScheduledPayPeriod(at: now),
                  case let .scheduled(savedPayPeriod) = try job.payCalculationPeriod(for: shift),
                  savedPayPeriod.start <= currentPayPeriod.start
            else {
                try publishRefreshedContent(preservingSelection: true, now: now)
                return
            }

            try publishScheduledContent(
                selectedPayPeriod: savedPayPeriod,
                currentPayPeriod: currentPayPeriod
            )
        case .perShift:
            guard let content = try perShiftContent(for: shift) else {
                state = .failure(.calculation)
                return
            }

            publish(content)
        }
    }

    private func currentScheduledPayPeriod(at now: Date) throws -> PayPeriod? {
        guard case let .scheduled(payPeriod)? = try job.payCalculationPeriod(
            containing: now
        ) else {
            return nil
        }

        return payPeriod
    }

    private var workTypeNames: [UUID: String] {
        Dictionary(uniqueKeysWithValues: job.workTypes.map { ($0.id, $0.name ?? AddShiftStrings.unnamedWorkType) })
    }

    private func publishScheduledContent(
        selectedPayPeriod: PayPeriod,
        currentPayPeriod: PayPeriod
    ) throws {
        let period = PayCalculationPeriod.scheduled(selectedPayPeriod)
        let breakdown = try job.expectedGrossBreakdown(for: period, from: shifts)
        let shiftHistoryBreakdowns = try allShiftHistoryBreakdowns()

        let selection = selection(in: shiftHistoryBreakdowns)
        publish(Content(
            selectedPeriod: period,
            showPeriodNavigation: true,
            railPeriods: scheduledRailPeriods(selectedPayPeriod, currentPayPeriod: currentPayPeriod),
            expectedBreakdown: breakdown,
            shiftHistoryBreakdowns: shiftHistoryBreakdowns,
            workTypeNames: workTypeNames,
            selectedShiftID: selection.selectedShiftID,
            expandedShiftID: selection.expandedShiftID,
            canNavigatePrevious: true,
            canNavigateNext: selectedPayPeriod.start < currentPayPeriod.start
        ))
    }

    private func perShiftContent(
        for selectedShift: Shift?
    ) throws -> Content? {
        guard let selectedShift else {
            return Content(
                selectedPeriod: nil,
                showPeriodNavigation: false,
                railPeriods: [],
                expectedBreakdown: nil,
                shiftHistoryBreakdowns: [],
                workTypeNames: [:],
                selectedShiftID: nil,
                expandedShiftID: nil,
                canNavigatePrevious: false,
                canNavigateNext: false
            )
        }

        guard shifts.contains(where: { $0.id == selectedShift.id }) else {
            return nil
        }

        let period = try job.payCalculationPeriod(for: selectedShift)
        let breakdown = try job.expectedGrossBreakdown(for: period, from: shifts)
        let shiftHistoryBreakdowns = try allShiftHistoryBreakdowns()

        return Content(
            selectedPeriod: period,
            showPeriodNavigation: false,
            railPeriods: [],
            expectedBreakdown: breakdown,
            shiftHistoryBreakdowns: shiftHistoryBreakdowns,
            workTypeNames: workTypeNames,
            selectedShiftID: selectedShift.id,
            expandedShiftID: selectedShiftID == selectedShift.id && expandedShiftID == selectedShift.id
                ? selectedShift.id : nil,
            canNavigatePrevious: false,
            canNavigateNext: false
        )
    }

    private func scheduledRailPeriods(
        _ selected: PayPeriod,
        currentPayPeriod: PayPeriod
    ) -> [Content.RailPeriod] {
        guard case let .scheduled(schedule) = job.payCalculationCycle else { return [] }
        var periods: [Content.RailPeriod] = []
        if let previous = try? schedule.period(before: selected) {
            periods.append(.init(period: .scheduled(previous)))
        }
        periods.append(.init(period: .scheduled(selected)))
        if selected.start < currentPayPeriod.start,
           let next = try? schedule.period(after: selected),
           next.start <= currentPayPeriod.start {
            periods.append(.init(period: .scheduled(next)))
        }
        return periods
    }

    private func publish(_ content: Content) {
        selectedPeriod = content.selectedPeriod
        selectedShiftID = content.selectedShiftID
        expandedShiftID = content.expandedShiftID
        state = .content(content)
    }

    private func allShiftHistoryBreakdowns() throws -> [ShiftPayBreakdown] {
        try shifts
            .map { shift in
                let period = try job.payCalculationPeriod(for: shift)
                guard let breakdown = try job.expectedGrossBreakdown(
                    for: period,
                    from: [shift]
                ).shiftBreakdowns.first else {
                    throw Failure.calculation
                }
                return breakdown
            }
            .sorted { lhs, rhs in
                if lhs.shift.start != rhs.shift.start {
                    return lhs.shift.start < rhs.shift.start
                }
                if lhs.shift.end != rhs.shift.end {
                    return lhs.shift.end < rhs.shift.end
                }
                return lhs.shift.id.uuidString < rhs.shift.id.uuidString
            }
    }

    private func selection(
        in shiftHistoryBreakdowns: [ShiftPayBreakdown]
    ) -> (selectedShiftID: UUID?, expandedShiftID: UUID?) {
        guard
            let selectedShiftID,
            shiftHistoryBreakdowns.contains(where: { $0.shift.id == selectedShiftID })
        else {
            self.selectedShiftID = nil
            expandedShiftID = nil
            return (nil, nil)
        }

        guard expandedShiftID == selectedShiftID else {
            expandedShiftID = nil
            return (selectedShiftID, nil)
        }

        return (selectedShiftID, expandedShiftID)
    }
}

private extension OverviewViewModel.Content {
    func replacingSelection(selectedShiftID: UUID?, expandedShiftID: UUID?) -> Self {
        Self(
            selectedPeriod: selectedPeriod,
            showPeriodNavigation: showPeriodNavigation,
            railPeriods: railPeriods,
            expectedBreakdown: expectedBreakdown,
            shiftHistoryBreakdowns: shiftHistoryBreakdowns,
            workTypeNames: workTypeNames,
            selectedShiftID: selectedShiftID,
            expandedShiftID: expandedShiftID,
            canNavigatePrevious: canNavigatePrevious,
            canNavigateNext: canNavigateNext
        )
    }
}
