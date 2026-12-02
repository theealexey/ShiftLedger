import UIKit

struct ArchivedJobHistoryContent: Equatable {
    struct Row: Equatable {
        let id: UUID
        let title: String
        let detail: String
        let contribution: Decimal
        let accessibilityDetail: String
    }
    let identity: JobSelectionItem
    let total: Decimal
    let totalText: String
    let totalAccessibilityText: String
    let showsRoundingExplanation: Bool
    let rows: [Row]
    let breakdowns: [ShiftPayBreakdown]
    let workTypeOptions: [ShiftHistoryQuery.WorkTypeOption]
    let locale: Locale
}

final class ArchivedJobHistoryView: UIView {
    let search = ShiftHistorySearchField()
    let tableView = UITableView(frame: .zero, style: .insetGrouped)

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .systemGroupedBackground
        tableView.translatesAutoresizingMaskIntoConstraints = false
        tableView.rowHeight = UITableView.automaticDimension
        tableView.estimatedRowHeight = 180
        tableView.allowsSelection = false
        tableView.accessibilityIdentifier = "archive.history.list"
        tableView.keyboardDismissMode = .interactive
        search.translatesAutoresizingMaskIntoConstraints = false
        addSubview(search)
        addSubview(tableView)
        NSLayoutConstraint.activate([
            search.topAnchor.constraint(equalTo: safeAreaLayoutGuide.topAnchor, constant: 8),
            search.leadingAnchor.constraint(equalTo: layoutMarginsGuide.leadingAnchor),
            search.trailingAnchor.constraint(equalTo: layoutMarginsGuide.trailingAnchor),
            tableView.topAnchor.constraint(equalTo: search.bottomAnchor, constant: 8),
            tableView.leadingAnchor.constraint(equalTo: leadingAnchor),
            tableView.trailingAnchor.constraint(equalTo: trailingAnchor),
            tableView.bottomAnchor.constraint(equalTo: keyboardLayoutGuide.topAnchor)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    func cell(title: String, detail: String, identifier: String, accessibilityDetail: String? = nil) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: "History")
            ?? UITableViewCell(style: .subtitle, reuseIdentifier: "History")
        var content = UIListContentConfiguration.subtitleCell()
        content.text = title
        content.secondaryText = detail
        content.textProperties.font = .preferredFont(forTextStyle: .body)
        content.secondaryTextProperties.font = .preferredFont(forTextStyle: .subheadline)
        content.textProperties.numberOfLines = 0
        content.secondaryTextProperties.numberOfLines = 0
        content.directionalLayoutMargins.leading = 16
        content.directionalLayoutMargins.trailing = 16
        cell.contentConfiguration = content
        cell.selectionStyle = .none
        cell.accessibilityIdentifier = identifier
        cell.isAccessibilityElement = true
        cell.accessibilityLabel = title
        cell.accessibilityValue = accessibilityDetail ?? detail
        cell.accessibilityTraits = .staticText
        return cell
    }
}
