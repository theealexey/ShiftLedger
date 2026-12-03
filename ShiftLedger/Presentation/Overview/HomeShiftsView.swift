import UIKit

final class HomeShiftsView: UIStackView, UITableViewDataSource, UITableViewDelegate {
    var onShowArchivedShifts: (() -> Void)?
    var onShowSavedShifts: (() -> Void)?
    var onEditShift: ((UUID) -> Void)?
    var onArchiveShift: ((UUID) -> Bool)?
    var onDeleteShift: ((UUID) -> Bool)?

    private let saved = HomeShiftButton(symbol: "briefcase")
    private let archive = HomeShiftButton(symbol: "archivebox")
    private let recent = UITableView(frame: .zero, style: .plain)
    private let empty = UILabel()
    private let measuringRow = HomeShiftButton()
    private var cards: [OverviewView.ShiftCard] = []
    private var rowHeights: [CGFloat] = []
    private var measuredWidth: CGFloat = 0
    private var tableHeight: NSLayoutConstraint?
    private static let rowSpacing: CGFloat = 8
    private let savedTitle = String(localized: "home.savedShifts")

    init() {
        super.init(frame: .zero)
        axis = .vertical
        spacing = 12
        let heading = UILabel()
        heading.text = String(localized: "home.latestShifts")
        heading.font = ShiftLedgerTypography.headline
        heading.adjustsFontForContentSizeCategory = true
        heading.numberOfLines = 0
        heading.textColor = ShiftLedgerColors.textPrimary
        heading.accessibilityTraits.insert(.header)
        recent.backgroundColor = .clear
        recent.separatorStyle = .none
        recent.contentInsetAdjustmentBehavior = .never
        recent.insetsContentViewsToSafeArea = false
        recent.isScrollEnabled = false
        recent.estimatedRowHeight = 0
        recent.sectionHeaderTopPadding = 0
        recent.dataSource = self
        recent.delegate = self
        recent.accessibilityIdentifier = "home.recentShifts"
        recent.register(HomeRecentShiftCell.self, forCellReuseIdentifier: HomeRecentShiftCell.reuseID)
        empty.text = OverviewStrings.noActiveShifts
        empty.accessibilityIdentifier = "home.latestShifts.empty"
        empty.font = ShiftLedgerTypography.callout
        empty.adjustsFontForContentSizeCategory = true
        empty.numberOfLines = 0
        empty.textColor = ShiftLedgerColors.textSecondary
        measuringRow.isHidden = true
        measuringRow.accessibilityElementsHidden = true
        addSubview(measuringRow)
        addArrangedSubview(saved)
        addArrangedSubview(archive)
        addArrangedSubview(heading)
        addArrangedSubview(recent)
        addArrangedSubview(empty)
        let tableHeight = recent.heightAnchor.constraint(equalToConstant: 0)
        tableHeight.priority = UILayoutPriority(999)
        tableHeight.isActive = true
        self.tableHeight = tableHeight
        recent.isHidden = true
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (view: Self, _) in
            view.measuredWidth = 0
            view.setNeedsLayout()
        }
        setCustomSpacing(20, after: archive)
        archive.update(title: OverviewStrings.archivedShifts, value: "", details: [])
        archive.accessibilityLabel = OverviewStrings.archivedShifts
        archive.accessibilityIdentifier = "home.archivedShifts"
        archive.addAction(UIAction { [weak self] _ in self?.onShowArchivedShifts?() }, for: .touchUpInside)

        saved.accessibilityIdentifier = "home.savedShifts"
        saved.addAction(UIAction { [weak self] _ in self?.onShowSavedShifts?() }, for: .touchUpInside)
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { super.init(coder: coder) }

    func render(count: Int, recent cards: [OverviewView.ShiftCard]) {
        let countText = count.formatted()
        saved.update(title: savedTitle, value: countText, details: [OverviewStrings.historyScope, OverviewStrings.openActiveShifts])
        saved.accessibilityLabel = savedTitle
        saved.accessibilityValue = countText
        saved.accessibilityHint = OverviewStrings.openActiveShifts
        empty.text = count == 0 ? OverviewStrings.noSavedShifts : OverviewStrings.noActiveShifts
        archive.isHidden = count == 0

        guard self.cards != cards else { return }
        self.cards = cards
        recent.isHidden = cards.isEmpty
        empty.isHidden = !cards.isEmpty
        measuredWidth = 0
        if bounds.width <= 0 {
            rowHeights = []
            tableHeight?.constant = 0
            recent.reloadData()
        }
        updateRowHeights()
        setNeedsLayout()
    }

    override func layoutSubviews() {
        updateRowHeights()
        super.layoutSubviews()
    }

    private func updateRowHeights() {
        guard bounds.width > 0, measuredWidth != bounds.width else { return }
        // Cap the work at the four recent rows and size them at the actual page width.
        // The outer scroll view then owns the full measured table height.
        measuredWidth = bounds.width
        rowHeights = cards.enumerated().map { index, card in
            measuringRow.update(card: card)
            let height = measuringRow.fittingHeight(width: bounds.width, traits: traitCollection)
            return height + spacing(after: index)
        }
        tableHeight?.constant = rowHeights.reduce(0, +)
        recent.reloadData()
    }

    private func spacing(after index: Int) -> CGFloat {
        index + 1 < cards.count ? Self.rowSpacing : 0
    }

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        rowHeights.count
    }

    func tableView(_ tableView: UITableView, heightForRowAt indexPath: IndexPath) -> CGFloat {
        rowHeights[indexPath.row]
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let reusable = tableView.dequeueReusableCell(withIdentifier: HomeRecentShiftCell.reuseID, for: indexPath)
        guard let cell = reusable as? HomeRecentShiftCell else { return reusable }
        let card = cards[indexPath.row]
        cell.configure(card, spacing: spacing(after: indexPath.row), onEdit: { [weak self] in
            self?.requestEdit(card.id)
        }, onArchive: { [weak self] in
            self?.requestArchive(card.id) ?? false
        }, onDelete: { [weak self] in
            self?.requestDelete(card.id) ?? false
        })
        return cell
    }

    func tableView(_ tableView: UITableView, didSelectRowAt indexPath: IndexPath) {
        tableView.deselectRow(at: indexPath, animated: false)
        guard cards.indices.contains(indexPath.row) else { return }
        requestEdit(cards[indexPath.row].id)
    }

    func tableView(
        _ tableView: UITableView,
        trailingSwipeActionsConfigurationForRowAt indexPath: IndexPath
    ) -> UISwipeActionsConfiguration? {
        guard cards.indices.contains(indexPath.row) else { return nil }
        let id = cards[indexPath.row].id
        let action = UIContextualAction(style: .destructive, title: OverviewStrings.deleteRecentShift) { [weak self] _, _, complete in
            complete(self?.requestDelete(id) ?? false)
        }
        action.image = UIImage(systemName: "trash")
        var actions = [action]
        if cards[indexPath.row].archiveActions.contains(.archive), onArchiveShift != nil {
            let archive = UIContextualAction(style: .normal, title: OverviewStrings.archiveActionTitle(.archive)) { [weak self] _, _, complete in
                complete(self?.requestArchive(id) ?? false)
            }
            archive.image = UIImage(systemName: "archivebox")
            archive.backgroundColor = .systemBlue
            actions.insert(archive, at: 0)
        }
        let configuration = UISwipeActionsConfiguration(actions: actions)
        configuration.performsFirstActionWithFullSwipe = false
        return configuration
    }

    func focusRecentShift(id: UUID, previousIndex: Int) {
        guard !isHidden, window != nil else { return }
        layoutIfNeeded()
        recent.layoutIfNeeded()
        let index = cards.firstIndex { $0.id == id } ?? min(previousIndex, cards.count - 1)
        let row = index >= 0 ? recent.cellForRow(at: IndexPath(row: index, section: 0)) : nil
        UIAccessibility.post(notification: .layoutChanged, argument: row.map { $0 as UIView } ?? saved)
    }

    private func requestEdit(_ id: UUID) {
        guard cards.contains(where: { $0.id == id }) else { return }
        onEditShift?(id)
    }

    private func requestArchive(_ id: UUID) -> Bool {
        guard cards.contains(where: { $0.id == id && $0.archiveActions.contains(.archive) }) else { return false }
        return onArchiveShift?(id) ?? false
    }

    private func requestDelete(_ id: UUID) -> Bool {
        guard cards.contains(where: { $0.id == id }) else { return false }
        return onDeleteShift?(id) ?? false
    }
}

private final class HomeRecentShiftCell: UITableViewCell {
    static let reuseID = "HomeRecentShiftCell"

    private let cardView = HomeShiftButton()
    private var bottom: NSLayoutConstraint?
    private var onEdit: (() -> Void)?

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        backgroundColor = .clear
        contentView.backgroundColor = .clear
        selectionStyle = .none
        cardView.isAccessibilityElement = false
        cardView.accessibilityElementsHidden = true
        cardView.isUserInteractionEnabled = false
        cardView.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(cardView)
        let bottom = cardView.bottomAnchor.constraint(equalTo: contentView.bottomAnchor)
        self.bottom = bottom
        NSLayoutConstraint.activate([
            cardView.topAnchor.constraint(equalTo: contentView.topAnchor),
            cardView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            cardView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            bottom
        ])
        isAccessibilityElement = true
        accessibilityTraits = .button
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    func configure(_ card: OverviewView.ShiftCard, spacing: CGFloat,
                   onEdit: @escaping () -> Void, onArchive: @escaping () -> Bool, onDelete: @escaping () -> Bool) {
        cardView.update(card: card)
        bottom?.constant = -spacing
        accessibilityIdentifier = "home.recentShift.\(card.id.uuidString)"
        accessibilityLabel = cardView.accessibilityLabel
        self.onEdit = onEdit
        let identifier = accessibilityIdentifier
        var actions: [UIAccessibilityCustomAction] = []
        if card.archiveActions.contains(.archive) {
            actions.append(UIAccessibilityCustomAction(name: OverviewStrings.archiveActionTitle(.archive)) { [weak self] _ in
                guard let self, self.accessibilityIdentifier == identifier else { return false }
                return onArchive()
            })
        }
        actions.append(UIAccessibilityCustomAction(name: EditShiftStrings.delete) { [weak self] _ in
            guard let self, self.accessibilityIdentifier == identifier else { return false }
            return onDelete()
        })
        accessibilityCustomActions = actions
    }

    override func accessibilityActivate() -> Bool {
        guard let onEdit else { return false }
        onEdit()
        return true
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        onEdit = nil
        accessibilityIdentifier = nil
        accessibilityLabel = nil
        accessibilityCustomActions = nil
    }

    override func setHighlighted(_ highlighted: Bool, animated: Bool) {
        super.setHighlighted(highlighted, animated: animated)
        cardView.isHighlighted = highlighted
    }
}

private final class HomeShiftButton: UIButton {
    private static let horizontalPadding: CGFloat = 16
    private static let verticalPadding: CGFloat = 12
    private static let minimumHeight: CGFloat = 44
    private static let accessorySpacing: CGFloat = 10
    private static let chevronWidth: CGFloat = 12
    private static let symbolWidth: CGFloat = 24

    private let symbol: String?
    private let titleText = UILabel()
    private let valueText = UILabel()
    private let headline = UIStackView()
    private let textStack = UIStackView()

    init(symbol: String? = nil) {
        self.symbol = symbol
        super.init(frame: .zero)
        backgroundColor = ShiftLedgerColors.surfacePrimary
        layer.cornerCurve = .continuous
        layer.cornerRadius = 16
        isAccessibilityElement = true
        accessibilityTraits = .button

        configure(titleText, font: ShiftLedgerTypography.headline, color: ShiftLedgerColors.textPrimary)
        configure(valueText, font: ShiftLedgerTypography.headline, color: ShiftLedgerColors.textPrimary)
        valueText.textAlignment = .right
        headline.spacing = 8
        headline.alignment = .firstBaseline
        headline.addArrangedSubview(titleText)
        headline.addArrangedSubview(valueText)
        valueText.setContentHuggingPriority(.required, for: .horizontal)

        textStack.axis = .vertical
        textStack.spacing = 4
        textStack.addArrangedSubview(headline)
        let row = UIStackView()
        row.spacing = Self.accessorySpacing
        row.alignment = .center
        row.isUserInteractionEnabled = false
        row.accessibilityElementsHidden = true
        if let symbol {
            row.addArrangedSubview(icon(symbol, size: Self.symbolWidth, color: ShiftLedgerColors.accentPrimary))
        }
        row.addArrangedSubview(textStack)
        row.addArrangedSubview(icon("chevron.forward", size: Self.chevronWidth, color: ShiftLedgerColors.textSecondary))
        addSubview(row)
        row.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Self.horizontalPadding),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Self.horizontalPadding),
            row.topAnchor.constraint(equalTo: topAnchor, constant: Self.verticalPadding),
            row.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -Self.verticalPadding),
            heightAnchor.constraint(greaterThanOrEqualToConstant: Self.minimumHeight)
        ])
        registerForTraitChanges([UITraitPreferredContentSizeCategory.self]) { (button: Self, _) in
            button.updateFonts(button.traitCollection)
            button.setNeedsLayout()
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override var isHighlighted: Bool {
        didSet { alpha = isHighlighted ? 0.7 : 1 }
    }

    override func layoutSubviews() {
        configureHeadline(for: bounds.width, traits: traitCollection)
        super.layoutSubviews()
    }

    private func configureHeadline(for width: CGFloat, traits: UITraitCollection) {
        let preferredWidth = titleText.intrinsicContentSize.width
            + valueText.intrinsicContentSize.width + headline.spacing
        let leadingAccessory = symbol == nil ? 0 : Self.symbolWidth + Self.accessorySpacing
        let textWidth = width - 2 * Self.horizontalPadding - Self.chevronWidth
            - Self.accessorySpacing - leadingAccessory
        let vertical = traits.preferredContentSizeCategory.isAccessibilityCategory
            || (textWidth > 0 && preferredWidth > textWidth)
        let axis: NSLayoutConstraint.Axis = vertical ? .vertical : .horizontal
        if headline.axis != axis {
            headline.axis = axis
            headline.alignment = vertical ? .fill : .firstBaseline
        }
    }

    func fittingHeight(width: CGFloat, traits: UITraitCollection) -> CGFloat {
        updateFonts(traits)
        configureHeadline(for: width, traits: traits)
        let size = systemLayoutSizeFitting(CGSize(width: width, height: 0),
                                           withHorizontalFittingPriority: .required,
                                           verticalFittingPriority: .fittingSizeLevel)
        let scale = max(traits.displayScale, 1)
        return ceil(max(Self.minimumHeight, size.height) * scale) / scale
    }

    private func updateFonts(_ traits: UITraitCollection) {
        let font = UIFont.preferredFont(forTextStyle: .headline, compatibleWith: traits)
        titleText.font = font
        valueText.font = font
        for case let label as UILabel in textStack.arrangedSubviews {
            label.font = UIFont.preferredFont(forTextStyle: .caption1, compatibleWith: traits)
        }
    }

    func update(card: OverviewView.ShiftCard) {
        let endpoints = card.endpoints
        let details: [String]
        if let endDate = endpoints.endDate {
            details = [endpoints.startTime, "→ \(endDate) · \(endpoints.endTime)"]
        } else {
            details = [card.timeRange]
        }
        var metadata = ["\(card.paidDuration) · \(PaycheckResultStrings.paidTime)"]
        if let unpaidBreak = card.unpaidBreak {
            metadata.append("\(AddShiftStrings.unpaidBreak): \(unpaidBreak)")
        }
        let title = endpoints.startDate ?? card.frontDate
        update(title: title, value: card.expectedAmount, details: details + metadata)
        let amount = "\(PaycheckResultStrings.shiftExpected): \(card.expectedAmountAccessibilityText ?? card.expectedAmount)"
        let spokenDetails = details.map { $0.hasPrefix("→ ") ? String($0.dropFirst(2)) : $0 }
        accessibilityLabel = ([title] + spokenDetails + [amount] + metadata).joined(separator: ", ")
    }

    func update(title: String, value: String, details: [String]) {
        titleText.text = title
        valueText.text = value
        textStack.arrangedSubviews.dropFirst().forEach { $0.removeFromSuperview() }
        for detail in details {
            let label = UILabel()
            configure(label, font: ShiftLedgerTypography.caption, color: ShiftLedgerColors.textSecondary)
            label.text = detail
            textStack.addArrangedSubview(label)
        }
        setNeedsLayout()
    }

    private func configure(_ label: UILabel, font: UIFont, color: UIColor) {
        label.font = font
        label.adjustsFontForContentSizeCategory = true
        label.textColor = color
        label.numberOfLines = 0
        label.lineBreakMode = .byWordWrapping
    }

    private func icon(_ symbol: String, size: CGFloat, color: UIColor) -> UIImageView {
        let image = UIImageView(image: UIImage(systemName: symbol))
        image.tintColor = color
        image.contentMode = .scaleAspectFit
        NSLayoutConstraint.activate([
            image.widthAnchor.constraint(equalToConstant: size),
            image.heightAnchor.constraint(equalToConstant: size)
        ])
        return image
    }
}
