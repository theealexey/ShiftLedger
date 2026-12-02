import UIKit

final class ArchivedJobHistoryViewController: UIViewController, UITableViewDataSource {
    var onRestore: (() -> Void)?
    let content: ArchivedJobHistoryContent
    private let historyView = ArchivedJobHistoryView()
    private let currentDate: @MainActor () -> Date
    private var historyQuery: ArchivedJobHistoryQuery

    init(content: ArchivedJobHistoryContent, currentDate: @escaping @MainActor () -> Date = Date.init) throws {
        self.content = content
        self.currentDate = currentDate
        historyQuery = try ArchivedJobHistoryQuery(content: content, now: currentDate())
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func loadView() { view = historyView }

    override func viewDidLoad() {
        super.viewDidLoad()
        updateNavigationTitle()
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (self: ArchivedJobHistoryViewController, _) in
            self.updateNavigationTitle()
        }
        historyView.tableView.dataSource = self
        historyView.search.onTextChanged = { [weak self] text in
            guard let self else { return }
            var query = historyQuery.query
            query.searchText = text
            _ = apply(query)
        }
        historyView.search.onSort = { [weak self] sort in
            guard let self else { return }
            var query = historyQuery.query
            query.sort = sort
            _ = apply(query)
        }
        historyView.search.onSettings = { [weak self] in self?.showFilters() }
        historyView.search.render(historyQuery.query)
        if onRestore != nil {
            let restore = UIBarButtonItem(title: ArchivedJobHistoryStrings.restore, primaryAction: UIAction { [weak self] _ in
                self?.confirmRestore()
            })
            restore.accessibilityIdentifier = "archive.history.restore"
            navigationItem.rightBarButtonItem = restore
        }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        refreshRelativeDates()
    }

    func refreshRelativeDates() {
        guard isViewLoaded, historyQuery.refreshRelativeDates(now: currentDate()) else { return }
        historyView.tableView.reloadData()
    }

    private func apply(_ query: ShiftHistoryQuery) -> Bool {
        guard (try? historyQuery.apply(query, now: currentDate())) != nil else { return false }
        historyView.search.render(query)
        historyView.tableView.reloadData()
        return true
    }

    private func showFilters() {
        let sheet = ShiftHistoryFiltersViewController(
            query: historyQuery.query, options: content.workTypeOptions,
            timeZone: historyQuery.timeZone, currency: content.identity.currencyCode,
            locale: content.locale, now: currentDate()
        )
        var applied = false
        sheet.onApply = { [weak self] draft in
            guard let self else { return false }
            var query = historyQuery.query
            query.applyFilters(from: draft)
            applied = apply(query)
            return applied
        }
        sheet.onDismiss = { [weak self] in
            guard let self else { return }
            historyView.search.focusOptionsForAccessibility()
            if applied {
                UIAccessibility.post(notification: .announcement, argument: resultsCount)
            }
        }
        historyView.search.resignFirstResponder()
        let navigation = UINavigationController(rootViewController: sheet)
        navigation.modalPresentationStyle = .pageSheet
        navigation.sheetPresentationController?.detents = [.large()]
        navigation.presentationController?.delegate = sheet
        present(navigation, animated: true)
    }

    private var resultsCount: String {
        ShiftHistoryStrings.count(visible: historyQuery.visible.count, total: content.rows.count)
    }

    private func updateNavigationTitle() {
        title = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
            ? ArchivedJobHistoryStrings.compactTitle : ArchivedJobHistoryStrings.title
    }

    private func confirmRestore() {
        guard presentedViewController == nil, viewIfLoaded?.window != nil else { return }
        let alert = UIAlertController(title: ArchivedJobHistoryStrings.restoreTitle,
                                      message: ArchivedJobHistoryStrings.restoreMessage(content.identity.displayName),
                                      preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: JobSelectionStrings.cancel, style: .cancel))
        alert.addAction(UIAlertAction(title: ArchivedJobHistoryStrings.restore, style: .default) { [weak self, weak alert] _ in
            guard let alert else { return }
            alert.dismiss(animated: true) { [weak self] in self?.onRestore?() }
        })
        present(alert, animated: true)
    }

    func showRestoreFailure() {
        guard presentedViewController == nil, viewIfLoaded?.window != nil else { return }
        let alert = UIAlertController(title: ArchivedJobHistoryStrings.restoreFailed, message: nil, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: JobArchiveStrings.ok, style: .default))
        present(alert, animated: true)
    }

    func numberOfSections(in tableView: UITableView) -> Int { 2 }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        section == 0 ? 2 : historyQuery.visible.count
    }

    func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        section == 1 ? resultsCount : nil
    }

    func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        if section == 0 && content.showsRoundingExplanation { return PaycheckResultStrings.approximationNote }
        guard section == 1, historyQuery.visible.isEmpty else { return nil }
        if content.rows.isEmpty { return ArchivedJobHistoryStrings.emptyHistory }
        if !historyQuery.query.hasSearch { return ShiftHistoryStrings.noMatches }
        return historyQuery.query.activeGroups > 0
            ? ShiftHistoryStrings.noCombinedMatches : ShiftHistoryStrings.noSearchMatches
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        if indexPath.section == 0 {
            if indexPath.row == 0 {
                return historyView.cell(
                    title: content.identity.displayName,
                    detail: "\(content.identity.metadata)\n\(content.identity.id.uuidString)\n\(ArchivedJobHistoryStrings.readOnly)",
                    identifier: "archive.history.job.\(content.identity.id.uuidString)"
                )
            }
            return historyView.cell(title: ArchivedJobHistoryStrings.total, detail: content.totalText, identifier: "archive.history.total",
                                    accessibilityDetail: content.totalAccessibilityText)
        }
        let row = historyQuery.visible[indexPath.row]
        return historyView.cell(title: row.title, detail: row.detail, identifier: "archive.history.shift.\(row.id.uuidString)",
                                accessibilityDetail: row.accessibilityDetail)
    }

    func tableView(_ tableView: UITableView, canEditRowAt indexPath: IndexPath) -> Bool { false }
}
