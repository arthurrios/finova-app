//
//  IconPickerViewController.swift
//  Finova
//
//  The one icon picker of categories and tags (2.0): the Lucide icon groups, with a search field. Both edit screens open this same sheet, so they cannot drift apart.
//

import UIKit

final class IconPickerViewController: UIViewController, UICollectionViewDelegate, UISearchResultsUpdating {

    /// One cell. `defaultGlyph` is the tag's "no icon chosen" choice (stored as nil).
    enum Item: Hashable {
        case defaultGlyph
        case asset(String)

        /// What the category or tag stores for this choice.
        var storedValue: String? {
            switch self {
            case .defaultGlyph: return nil
            case .asset(let name): return name
            }
        }
    }

    struct Section: Hashable {
        let id: String
        let title: String
        let items: [Item]
    }

    private let selected: String?
    private let tint: UIColor
    private let offersDefaultGlyph: Bool
    private let onPick: (String?) -> Void
    private var dataSource: UICollectionViewDiffableDataSource<String, Item>!
    private lazy var collectionView = UICollectionView(frame: .zero, collectionViewLayout: makeLayout())
    private let emptyLabel = UILabel()

    /// - Parameters:
    ///   - selected: the stored icon value now chosen (an asset name, or nil).
    ///   - tint: the category or tag colour; the chosen icon is drawn in it.
    ///   - offersDefaultGlyph: tags only: adds the "default icon" cell first.
    init(selected: String?, tint: UIColor, offersDefaultGlyph: Bool, onPick: @escaping (String?) -> Void) {
        self.selected = selected
        self.tint = tint
        self.offersDefaultGlyph = offersDefaultGlyph
        self.onPick = onPick
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// The sheet to present, in its own navigation bar (title, search, close).
    static func sheet(selected: String?, tint: UIColor, offersDefaultGlyph: Bool,
                      onPick: @escaping (String?) -> Void) -> UINavigationController {
        let picker = IconPickerViewController(
            selected: selected, tint: tint, offersDefaultGlyph: offersDefaultGlyph, onPick: onPick)
        let navigation = UINavigationController(rootViewController: picker)
        navigation.modalPresentationStyle = .pageSheet
        if let sheet = navigation.sheetPresentationController {
            sheet.detents = [.large(), .medium()]
            sheet.prefersGrabberVisible = true
        }
        return navigation
    }

    // MARK: - Content

    /// Sections for the typed search text. Empty text: every icon, with the tag default first.
    static func sections(search: String, offersDefaultGlyph: Bool) -> [Section] {
        let groups = CategoryIconLibrary.search(search)
        let isSearching = !search.trimmingCharacters(in: .whitespaces).isEmpty
        return groups.enumerated().compactMap { index, group in
            var items: [Item] = index == 0 && offersDefaultGlyph && !isSearching ? [.defaultGlyph] : []
            items += group.icons.map(\.asset).filter { UIImage(named: $0) != nil }.map(Item.asset)
            return items.isEmpty ? nil : Section(id: group.id, title: group.title, items: items)
        }
    }

    // MARK: - Lifecycle

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = Colors.sheetSurface
        title = "icons.picker.title".localized
        navigationItem.rightBarButtonItem = UIBarButtonItem(
            systemItem: .close, primaryAction: UIAction { [weak self] _ in self?.close() })

        let search = UISearchController(searchResultsController: nil)
        search.searchResultsUpdater = self
        search.obscuresBackgroundDuringPresentation = false
        search.hidesNavigationBarDuringPresentation = false
        search.searchBar.placeholder = "icons.picker.search".localized
        navigationItem.searchController = search
        navigationItem.hidesSearchBarWhenScrolling = false

        collectionView.backgroundColor = .clear
        collectionView.delegate = self
        collectionView.keyboardDismissMode = .onDrag
        collectionView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(collectionView)

        emptyLabel.text = "icons.picker.empty".localized
        emptyLabel.font = Fonts.textSM.font
        emptyLabel.textColor = Colors.gray500
        emptyLabel.textAlignment = .center
        emptyLabel.isHidden = true
        emptyLabel.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(emptyLabel)

        NSLayoutConstraint.activate([
            collectionView.topAnchor.constraint(equalTo: view.topAnchor),
            // Side safe area: the closed iPhone Duo's status column holds the sheet's bar buttons.
            collectionView.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
            collectionView.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
            collectionView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            emptyLabel.centerXAnchor.constraint(equalTo: view.safeAreaLayoutGuide.centerXAnchor),
            emptyLabel.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: Metrics.spacing10),
        ])

        configureDataSource()
        apply(search: "")
        scrollToSelection()
    }

    private func makeLayout() -> UICollectionViewLayout {
        UICollectionViewCompositionalLayout { _, environment in
            let side: CGFloat = 48
            let width = environment.container.effectiveContentSize.width - 2 * Metrics.spacing5
            let columns = max(5, Int(width / (side + 8)))
            let item = NSCollectionLayoutItem(layoutSize: .init(
                widthDimension: .fractionalWidth(1 / CGFloat(columns)), heightDimension: .absolute(side)))
            let group = NSCollectionLayoutGroup.horizontal(
                layoutSize: .init(widthDimension: .fractionalWidth(1), heightDimension: .absolute(side)),
                repeatingSubitem: item, count: columns)
            let section = NSCollectionLayoutSection(group: group)
            section.interGroupSpacing = 6
            section.contentInsets = .init(top: Metrics.spacing2, leading: Metrics.spacing5,
                                          bottom: Metrics.spacing5, trailing: Metrics.spacing5)
            let header = NSCollectionLayoutBoundarySupplementaryItem(
                layoutSize: .init(widthDimension: .fractionalWidth(1), heightDimension: .estimated(28)),
                elementKind: UICollectionView.elementKindSectionHeader, alignment: .top)
            header.contentInsets = .init(top: 0, leading: Metrics.spacing5, bottom: 0, trailing: Metrics.spacing5)
            section.boundarySupplementaryItems = [header]
            return section
        }
    }

    private var sectionTitles: [String: String] = [:]

    private func configureDataSource() {
        let cell = UICollectionView.CellRegistration<UICollectionViewCell, Item> { [weak self] cell, _, item in
            self?.configure(cell, item: item)
        }
        let header = UICollectionView.SupplementaryRegistration<UICollectionViewListCell>(
            elementKind: UICollectionView.elementKindSectionHeader) { [weak self] view, _, indexPath in
            guard let self else { return }
            let id = self.dataSource.snapshot().sectionIdentifiers[indexPath.section]
            var content = UIListContentConfiguration.groupedHeader()
            content.text = self.sectionTitles[id]
            content.textProperties.font = Fonts.textXS.font
            content.textProperties.color = Colors.gray500
            content.directionalLayoutMargins = .zero
            view.contentConfiguration = content
            view.backgroundConfiguration = .clear()
        }
        dataSource = UICollectionViewDiffableDataSource(collectionView: collectionView) { collectionView, indexPath, item in
            collectionView.dequeueConfiguredReusableCell(using: cell, for: indexPath, item: item)
        }
        dataSource.supplementaryViewProvider = { collectionView, _, indexPath in
            collectionView.dequeueConfiguredReusableSupplementary(using: header, for: indexPath)
        }
    }

    private func configure(_ cell: UICollectionViewCell, item: Item) {
        let imageView: UIImageView
        if let existing = cell.contentView.subviews.first as? UIImageView {
            imageView = existing
        } else {
            imageView = UIImageView()
            imageView.contentMode = .scaleAspectFit
            imageView.translatesAutoresizingMaskIntoConstraints = false
            cell.contentView.addSubview(imageView)
            NSLayoutConstraint.activate([
                imageView.centerXAnchor.constraint(equalTo: cell.contentView.centerXAnchor),
                imageView.centerYAnchor.constraint(equalTo: cell.contentView.centerYAnchor),
                imageView.widthAnchor.constraint(equalToConstant: 24),
                imageView.heightAnchor.constraint(equalToConstant: 24),
            ])
        }
        switch item {
        case .defaultGlyph:
            imageView.image = UIImage(systemName: AllocationTag.defaultSymbolName)
            cell.accessibilityLabel = "icons.picker.default".localized
        case .asset:
            imageView.image = CategoryIconImage.image(item.storedValue)
            cell.accessibilityLabel = accessibilityName(item)
        }
        let isOn = item.storedValue == selected
        imageView.tintColor = tint
        cell.contentView.backgroundColor = isOn ? tint.withAlphaComponent(0.14) : Colors.surface
        cell.contentView.layer.cornerRadius = CornerRadius.large
        cell.contentView.layer.borderWidth = isOn ? 2 : 0
        cell.contentView.layer.borderColor = tint.cgColor
        cell.isAccessibilityElement = true
        cell.accessibilityTraits = isOn ? [.button, .selected] : .button
    }

    private func accessibilityName(_ item: Item) -> String {
        switch item {
        case .defaultGlyph: return "icons.picker.default".localized
        case .asset(let name): return CategoryIconLibrary.name(of: name) ?? name
        }
    }

    private func apply(search: String) {
        let sections = Self.sections(search: search, offersDefaultGlyph: offersDefaultGlyph)
        sectionTitles = Dictionary(uniqueKeysWithValues: sections.map { ($0.id, $0.title) })
        var snapshot = NSDiffableDataSourceSnapshot<String, Item>()
        for section in sections {
            snapshot.appendSections([section.id])
            snapshot.appendItems(section.items, toSection: section.id)
        }
        dataSource.apply(snapshot, animatingDifferences: false)
        emptyLabel.isHidden = !sections.isEmpty
    }

    private func scrollToSelection() {
        guard let selected, let indexPath = dataSource.indexPath(for: .asset(selected)),
              indexPath.section > 0 else { return }
        view.layoutIfNeeded()
        collectionView.scrollToItem(at: indexPath, at: .centeredVertically, animated: false)
    }

    // MARK: - Actions

    func updateSearchResults(for searchController: UISearchController) {
        apply(search: searchController.searchBar.text ?? "")
    }

    func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
        guard let item = dataSource.itemIdentifier(for: indexPath) else { return }
        UISelectionFeedbackGenerator().selectionChanged()
        onPick(item.storedValue)
        close()
    }

    /// Dismisses the whole sheet. A plain `dismiss` while the search field is active would only
    /// close the search.
    private func close() {
        let sheet = navigationController ?? self
        (sheet.presentingViewController ?? sheet).dismiss(animated: true)
    }
}

/// The "Icon" row of the category and tag edit screens: the chosen icon in its colour, a label and
/// a chevron. Tapping it opens `IconPickerViewController`.
final class IconChoiceButton: UIControl {
    private let iconBox = UIView()
    private let iconView = UIImageView()
    private let label = UILabel()
    private let chevron = UIImageView(image: UIImage(systemName: "chevron.right"))

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = Colors.surface
        layer.cornerRadius = CornerRadius.extraLarge
        iconBox.layer.cornerRadius = CornerRadius.large
        iconBox.isUserInteractionEnabled = false
        iconView.contentMode = .scaleAspectFit
        label.text = "icons.picker.choose".localized
        label.font = Fonts.textSM.font
        label.textColor = Colors.gray700
        chevron.tintColor = Colors.gray400
        chevron.contentMode = .scaleAspectFit
        for view in [iconBox, iconView, label, chevron] {
            view.translatesAutoresizingMaskIntoConstraints = false
            view.isUserInteractionEnabled = false
        }
        addSubview(iconBox)
        iconBox.addSubview(iconView)
        addSubview(label)
        addSubview(chevron)
        NSLayoutConstraint.activate([
            heightAnchor.constraint(greaterThanOrEqualToConstant: 56),
            iconBox.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Metrics.spacing3),
            iconBox.centerYAnchor.constraint(equalTo: centerYAnchor),
            iconBox.widthAnchor.constraint(equalToConstant: 40),
            iconBox.heightAnchor.constraint(equalToConstant: 40),
            iconView.centerXAnchor.constraint(equalTo: iconBox.centerXAnchor),
            iconView.centerYAnchor.constraint(equalTo: iconBox.centerYAnchor),
            iconView.widthAnchor.constraint(equalToConstant: 24),
            iconView.heightAnchor.constraint(equalToConstant: 24),
            label.leadingAnchor.constraint(equalTo: iconBox.trailingAnchor, constant: Metrics.spacing3),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
            chevron.leadingAnchor.constraint(greaterThanOrEqualTo: label.trailingAnchor, constant: Metrics.spacing2),
            chevron.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Metrics.spacing4),
            chevron.centerYAnchor.constraint(equalTo: centerYAnchor),
            chevron.widthAnchor.constraint(equalToConstant: 12),
        ])
        isAccessibilityElement = true
        accessibilityTraits = .button
        accessibilityLabel = "icons.picker.choose".localized
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// Shows a stored icon value (nil: the tag default glyph) in the given colour.
    func show(_ stored: String?, tint: UIColor) {
        iconView.image = stored == nil
            ? UIImage(systemName: AllocationTag.defaultSymbolName) : CategoryIconImage.image(stored)
        iconView.tintColor = tint
        iconBox.backgroundColor = tint.withAlphaComponent(0.14)
    }

    override var isHighlighted: Bool {
        didSet { alpha = isHighlighted ? 0.6 : 1 }
    }
}
