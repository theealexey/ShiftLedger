import UIKit

final class ArchivedJobsViewController: UIViewController, UITableViewDataSource, UITableViewDelegate {
    var onShowArchivedShifts: (() -> Void)?
    var onWillAppear: (() -> Void)?
    private var archivedShiftCount: Int?

    var onSelectJob: ((UUID) -> Void)?
    var onReload: (() -> Void)?
    private enum State {
        case notLoaded
        case loaded([JobSelectionItem])
        case failed
    }
    private var state: State
    private var visibleItems: [JobSelectionItem] = []
    private var searchText = ""
    private var search: ShiftHistorySearchField { searchCell.search }
    private let searchCell = ArchivedJobsSearchCell()
    private let listView = JobSelectionView()

    init() {
        state = .notLoaded
        super.init(nibName: nil, bundle: nil)
    }

    init(items: [JobSelectionItem]) {
        let archived = items.filter(\.isArchived)
        state = .loaded(archived)
        visibleItems = archived
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func loadView() { view = listView }
    override func viewDidLoad() {
        super.viewDidLoad()
        navigationItem.title = onShowArchivedShifts == nil
            ? ArchivedJobHistoryStrings.jobsTitle : String(localized: "tabs.archive")
        listView.tableView.accessibilityIdentifier = "archive.jobs.list"
        search.configureSearchOnly(label: ArchivedJobHistoryStrings.searchJobs, identifier: "archive.jobs.search")
        search.onTextChanged = { [weak self] in self?.updateSearch($0) }
        listView.tableView.keyboardDismissMode = .interactive
        listView.tableView.dataSource = self
        listView.tableView.delegate = self
    }

    private var searchRowCount: Int { onShowArchivedShifts == nil ? 0 : 1 }

    private func matching(_ items: [JobSelectionItem]) -> [JobSelectionItem] {
        let term = ShiftHistoryQuery.normalized(searchText)
        guard !term.isEmpty else { return items }
        let locale = CurrencySelectionItem.applicationDisplayLocale
        return items.filter {
            ShiftHistoryQuery.matches($0.displayName, term: term, locale: locale)
                || ShiftHistoryQuery.matches($0.id.uuidString, term: term, locale: locale)
        }
    }

    private func updateSearch(_ text: String) {
        searchText = text
        guard case .loaded(let items) = state else { return }
        let matchingItems = matching(items)
        guard matchingItems != visibleItems else { return }
        let table = listView.tableView
        let section = onShowArchivedShifts == nil ? 0 : 1
        let before = self.tableView(table, numberOfRowsInSection: section)
        visibleItems = matchingItems
        let after = self.tableView(table, numberOfRowsInSection: section)
        UIView.performWithoutAnimation {
            table.performBatchUpdates {
                table.deleteRows(at: (searchRowCount..<before).map { IndexPath(row: $0, section: section) }, with: .none)
                table.insertRows(at: (searchRowCount..<after).map { IndexPath(row: $0, section: section) }, with: .none)
            }
        }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        onWillAppear?()
    }

    func updateArchivedShiftCount(_ count: Int?) {
        guard archivedShiftCount != count else { return }
        archivedShiftCount = count
        listView.tableView.reloadData()
    }

    private func isShiftSection(_ section: Int) -> Bool {
        onShowArchivedShifts != nil && section == 0
    }

    func numberOfSections(in tableView: UITableView) -> Int {
        onShowArchivedShifts == nil ? 1 : 2
    }

    func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        guard onShowArchivedShifts != nil else { return nil }
        return isShiftSection(section)
            ? String(localized: "shiftArchive.currentJob") : ArchivedJobHistoryStrings.jobsTitle
    }

    func reload(items: [JobSelectionItem]) {
        let archived = items.filter(\.isArchived)
        state = .loaded(archived)
        visibleItems = matching(archived)
        listView.tableView.reloadData()
    }

    func showLoadFailure() {
        state = .failed
        listView.tableView.reloadData()
    }

    func presentLoadError() {
        guard presentedViewController == nil else { return }
        let alert = UIAlertController(title: ArchivedJobHistoryStrings.errorTitle, message: ArchivedJobHistoryStrings.errorMessage, preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: JobSelectionStrings.cancel, style: .cancel))
        alert.addAction(UIAlertAction(title: JobSelectionStrings.retry, style: .default) { [weak self] _ in self?.onReload?() })
        present(alert, animated: true)
    }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        if isShiftSection(section) { return 1 }
        let resultCount = switch state {
        case .notLoaded: 0
        case .loaded(let items): items.isEmpty ? 0 : max(1, visibleItems.count)
        case .failed: 2
        }
        return searchRowCount + resultCount
    }
    func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        if !isShiftSection(section), case .loaded(let items) = state, items.isEmpty { return ArchivedJobHistoryStrings.emptyJobs }
        return nil
    }
    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        if isShiftSection(indexPath.section) {
            let cell = UITableViewCell()
            var content = UIListContentConfiguration.cell()
            content.text = OverviewStrings.archivedShifts
            content.textProperties.font = .preferredFont(forTextStyle: .body)
            content.textProperties.numberOfLines = 0
            content.secondaryText = archivedShiftCount?.formatted()
            content.image = UIImage(systemName: "archivebox")
            cell.contentConfiguration = content
            cell.accessoryType = .disclosureIndicator
            cell.isAccessibilityElement = true
            cell.accessibilityIdentifier = "archive.shifts.entry"
            cell.accessibilityLabel = OverviewStrings.archivedShifts
            cell.accessibilityValue = content.secondaryText
            cell.accessibilityTraits.insert(.button)
            return cell
        }
        let resultIndex = indexPath.row - searchRowCount
        if resultIndex < 0 { return searchCell }
        if case .loaded = state, visibleItems.indices.contains(resultIndex) {
            return listView.cell(for: visibleItems[resultIndex])
        }
        let isFailure: Bool = if case .failed = state { true } else { false }
        let isRetry = isFailure && resultIndex == 1
        let text = if isRetry {
            JobSelectionStrings.retry
        } else if isFailure {
            String(localized: "archive.jobs.loadFailed", table: "Localizable")
        } else {
            ArchivedJobHistoryStrings.noMatchingJobs
        }
        let cell = UITableViewCell(style: .default, reuseIdentifier: nil)
        var content = UIListContentConfiguration.cell()
        content.text = text
        content.textProperties.font = .preferredFont(forTextStyle: .body)
        content.textProperties.numberOfLines = 0
        content.textProperties.color = isRetry ? listView.tintColor : .label
        cell.contentConfiguration = content
        cell.selectionStyle = isRetry ? .default : .none
        cell.isAccessibilityElement = true
        cell.accessibilityLabel = text
        cell.accessibilityIdentifier = if isRetry {
            "archive.jobs.retry"
        } else if isFailure {
            "archive.jobs.loadFailed"
        } else {
            "archive.jobs.noMatches"
        }
        cell.accessibilityTraits = isRetry ? .button : .staticText
        return cell
    }
    func tableView(_ tableView: UITableView, willSelectRowAt indexPath: IndexPath) -> IndexPath? {
        if isShiftSection(indexPath.section) { return indexPath }
        let resultIndex = indexPath.row - searchRowCount
        guard resultIndex >= 0 else { return nil }
        return switch state {
        case .notLoaded: nil
        case .loaded: visibleItems.indices.contains(resultIndex) ? indexPath : nil
        case .failed: resultIndex == 1 ? indexPath : nil
        }
    }
    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        if isShiftSection(indexPath.section) {
            search.resignFirstResponder()
            onShowArchivedShifts?()
            return
        }
        let resultIndex = indexPath.row - searchRowCount
        guard resultIndex >= 0 else { return }
        switch state {
        case .notLoaded: break
        case .loaded:
            guard visibleItems.indices.contains(resultIndex) else { return }
            search.resignFirstResponder()
            onSelectJob?(visibleItems[resultIndex].id)
        case .failed:
            guard resultIndex == 1 else { return }
            onReload?()
        }
    }
}

private final class ArchivedJobsSearchCell: UITableViewCell {
    let search = ShiftHistorySearchField()

    init() {
        super.init(style: .default, reuseIdentifier: nil)
        selectionStyle = .none
        isAccessibilityElement = false
        search.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(search)
        NSLayoutConstraint.activate([
            search.leadingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.leadingAnchor),
            search.trailingAnchor.constraint(equalTo: contentView.layoutMarginsGuide.trailingAnchor),
            search.topAnchor.constraint(equalTo: contentView.topAnchor, constant: 8),
            search.bottomAnchor.constraint(equalTo: contentView.bottomAnchor, constant: -8)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }
}
