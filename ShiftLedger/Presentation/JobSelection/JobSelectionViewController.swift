import UIKit

final class JobSelectionViewController: UIViewController, UITableViewDataSource, UITableViewDelegate {
    var onSelectJob: ((UUID) -> Void)?
    var onSelectArchivedJob: ((UUID) -> Void)?
    var onReload: (() -> Void)?
    var onArchive: ((UUID) -> Void)?
    private var catalogFailureMessage: String?
    private var items: [JobSelectionItem]
    private let selectionView = JobSelectionView(supportsSwipeActions: true)

    init(items: [JobSelectionItem]) {
        self.items = items
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func loadView() { view = selectionView }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = JobSelectionStrings.title
        selectionView.tableView.dataSource = self
        selectionView.tableView.delegate = self
    }

    func reload(items: [JobSelectionItem]) {
        self.items = items
        catalogFailureMessage = nil
        navigationItem.rightBarButtonItem = nil
        selectionView.tableView.reloadData()
    }

    func focusJob(_ id: UUID) {
        guard let row = items.filter({ !$0.isArchived }).firstIndex(where: { $0.id == id }) else { return }
        let table = selectionView.tableView
        let path = IndexPath(row: row, section: 0)
        table.scrollToRow(at: path, at: .none, animated: false)
        UIAccessibility.post(notification: .layoutChanged, argument: table.cellForRow(at: path))
    }

    func showArchiveCatalogFailure(message: String = JobArchiveStrings.catalogFailed) {
        loadViewIfNeeded()
        items = []
        catalogFailureMessage = message
        selectionView.tableView.reloadData()
        let retry = UIBarButtonItem(title: JobSelectionStrings.retry, primaryAction: UIAction { [weak self] _ in
            self?.onReload?()
        })
        retry.accessibilityIdentifier = "jobSelection.retryCatalog"
        navigationItem.rightBarButtonItem = retry
    }

    func presentSelectionError() {
        guard presentedViewController == nil else { return }
        let alert = UIAlertController(
            title: JobSelectionStrings.errorTitle,
            message: JobSelectionStrings.errorMessage,
            preferredStyle: .alert
        )
        alert.addAction(UIAlertAction(title: JobSelectionStrings.cancel, style: .cancel))
        alert.addAction(UIAlertAction(title: JobSelectionStrings.retry, style: .default) { [weak self] _ in
            self?.onReload?()
        })
        present(alert, animated: true)
    }

    func numberOfSections(in tableView: UITableView) -> Int { 2 }

    func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        section == 0 ? JobSelectionStrings.active : JobSelectionStrings.archived
    }

    func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        guard section == 0 else { return nil }
        if let catalogFailureMessage { return catalogFailureMessage }
        return rows(in: 0).isEmpty ? JobSelectionStrings.noActive : nil
    }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        rows(in: section).count
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let item = rows(in: indexPath.section)[indexPath.row]
        let cell = selectionView.cell(for: item)
        cell.accessibilityCustomActions = item.isArchived ? nil : [
            UIAccessibilityCustomAction(name: JobArchiveStrings.title) { [weak self] _ in
                self?.requestArchive(id: item.id) ?? false
            }
        ]
        return cell
    }

    func tableView(
        _ tableView: UITableView, trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath
    ) -> UISwipeActionsConfiguration? {
        guard let item = item(at: indexPath), !item.isArchived else { return nil }
        let id = item.id
        let action = UIContextualAction(style: .normal, title: JobArchiveStrings.swipeTitle) { [weak self] _, _, complete in
            complete(self?.requestArchive(id: id) ?? false)
        }
        action.image = UIImage(systemName: "archivebox")
        action.backgroundColor = .systemBlue
        let configuration = UISwipeActionsConfiguration(actions: [action])
        configuration.performsFirstActionWithFullSwipe = false
        return configuration
    }

    private func requestArchive(id: UUID) -> Bool {
        guard let item = items.first(where: { $0.id == id && !$0.isArchived }),
              onArchive != nil else { return false }
        return presentJobArchivePrompt(name: item.displayName, isLastActive: items.lazy.filter { !$0.isArchived }.prefix(2).count == 1) {
            [weak self] in self?.onArchive?(id)
        }
    }

    func tableView(_ tableView: UITableView, willSelectRowAt indexPath: IndexPath) -> IndexPath? {
        item(at: indexPath) == nil ? nil : indexPath
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: true)
        guard let item = item(at: indexPath) else { return }
        if item.isArchived {
            onSelectArchivedJob?(item.id)
        } else {
            onSelectJob?(item.id)
        }
    }

    private func rows(in section: Int) -> [JobSelectionItem] {
        guard section == 0 || section == 1 else { return [] }
        return items.filter { $0.isArchived == (section == 1) }
    }

    private func item(at indexPath: IndexPath) -> JobSelectionItem? {
        let rows = rows(in: indexPath.section)
        guard rows.indices.contains(indexPath.row) else { return nil }
        return rows[indexPath.row]
    }
}
