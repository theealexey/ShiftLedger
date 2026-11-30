import UIKit

final class ArchivedJobHistoryViewController: UIViewController, UITableViewDataSource {
    var onRestore: (() -> Void)?
    let content: ArchivedJobHistoryContent
    private let historyView = ArchivedJobHistoryView()

    init(content: ArchivedJobHistoryContent) {
        self.content = content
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
        if onRestore != nil {
            let restore = UIBarButtonItem(title: ArchivedJobHistoryStrings.restore, primaryAction: UIAction { [weak self] _ in
                self?.confirmRestore()
            })
            restore.accessibilityIdentifier = "archive.history.restore"
            navigationItem.rightBarButtonItem = restore
        }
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
        section == 0 ? 2 : content.rows.count
    }

    func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        section == 1 ? "\(ArchivedJobHistoryStrings.count) · \(content.rows.count)" : nil
    }

    func tableView(_ tableView: UITableView, titleForFooterInSection section: Int) -> String? {
        if section == 0 && content.showsRoundingExplanation { return PaycheckResultStrings.approximationNote }
        return section == 1 && content.rows.isEmpty ? ArchivedJobHistoryStrings.emptyHistory : nil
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
        let row = content.rows[indexPath.row]
        return historyView.cell(title: row.title, detail: row.detail, identifier: "archive.history.shift.\(row.id.uuidString)",
                                accessibilityDetail: row.accessibilityDetail)
    }

    func tableView(_ tableView: UITableView, canEditRowAt indexPath: IndexPath) -> Bool { false }
}
