//
//  CreditCardsView.swift
//  Finova
//

import UIKit

final class CreditCardsView: UIView, KeepsScrollAreaFullWidth {
    weak var delegate: CreditCardsViewDelegate?

    /// Sits between the title and the add button. The card list is rebuilt rather than reloaded, so
    /// the toggle hook re-runs whatever last populated it.
    private var currentCards: [CreditCard] = []

    private lazy var hideValuesButton: HideValuesButton = {
        let button = HideValuesButton(style: .onHeader)
        button.onToggle = { [weak self] _ in self?.refreshValueVisibility() }
        return button
    }()

    // MARK: - Header
    private let headerContainerView: UIView = {
        let view = UIView()
        view.backgroundColor = Colors.gray100
        view.translatesAutoresizingMaskIntoConstraints = false
        view.setHeaderHeight(reduction: 12)
        return view
    }()

    private let headerItemsView: UIView = {
        let view = UIView()
        view.directionalLayoutMargins = NSDirectionalEdgeInsets(
            top: Metrics.spacing4, leading: Metrics.spacing5,
            bottom: Metrics.spacing5, trailing: Metrics.spacing5)
        view.translatesAutoresizingMaskIntoConstraints = false
        return view
    }()

    private let backButton: UIButton = {
        let button = UIButton(type: .system)
        button.setImage(UIImage(named: "chevronLeft")?.withRenderingMode(.alwaysTemplate), for: .normal)
        button.imageView?.contentMode = .scaleAspectFit
        button.translatesAutoresizingMaskIntoConstraints = false
        if #available(iOS 26.0, *) { button.tintColor = Colors.gray700 }
        else { button.tintColor = Colors.gray500 }
        return button
    }()

    private lazy var backButtonGlassContainer: UIView = {
        let container = UIView()
        container.translatesAutoresizingMaskIntoConstraints = false
        return container
    }()

    private let headerTitleLabel: UILabel = {
        let label = UILabel()
        label.fontStyle = Fonts.titleSM
        label.text = "creditCards.header.title".localized
        label.applyStyle()
        label.textColor = Colors.gray700
        label.textAlignment = .left
        label.translatesAutoresizingMaskIntoConstraints = false
        return label
    }()

    private let addButton: UIButton = {
        let button = UIButton(type: .system)
        button.setImage(UIImage(systemName: "plus")?.withRenderingMode(.alwaysTemplate), for: .normal)
        button.tintColor = Colors.mainMagenta
        button.translatesAutoresizingMaskIntoConstraints = false
        return button
    }()

    // MARK: - Content
    private let scrollView: UIScrollView = {
        let sv = UIScrollView()
        sv.showsVerticalScrollIndicator = false
        sv.translatesAutoresizingMaskIntoConstraints = false
        return sv
    }()

    let contentStackView: UIStackView = {
        let stack = UIStackView()
        stack.axis = .vertical
        stack.spacing = Metrics.spacing4
        stack.translatesAutoresizingMaskIntoConstraints = false
        return stack
    }()

    // MARK: - Empty State
    private let emptyStateView: UIView = {
        let view = UIView()
        view.translatesAutoresizingMaskIntoConstraints = false
        return view
    }()

    private let emptyTitleLabel: UILabel = {
        let label = UILabel()
        label.text = "creditCards.empty.title".localized
        label.font = Fonts.titleMD.font
        label.textColor = Colors.gray500
        label.textAlignment = .center
        label.translatesAutoresizingMaskIntoConstraints = false
        return label
    }()

    private let emptySubtitleLabel: UILabel = {
        let label = UILabel()
        label.text = "creditCards.empty.subtitle".localized
        label.font = Fonts.textSM.font
        label.textColor = Colors.gray500
        label.textAlignment = .center
        label.translatesAutoresizingMaskIntoConstraints = false
        return label
    }()

    // MARK: - Init
    override init(frame: CGRect) {
        super.init(frame: .zero)
        setupView()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    // MARK: - Setup
    private func setupView() {
        backgroundColor = Colors.gray200

        addSubview(scrollView)
        addSubview(headerContainerView)
        headerContainerView.addSubview(headerItemsView)
        headerItemsView.addSubview(backButtonGlassContainer)
        backButtonGlassContainer.addSubview(backButton)
        setupBackButtonGlassEffect()
        headerItemsView.addSubview(headerTitleLabel)
        headerItemsView.addSubview(hideValuesButton)
        headerItemsView.addSubview(addButton)

        scrollView.addSubview(contentStackView)

        // Empty state
        emptyStateView.addSubview(emptyTitleLabel)
        emptyStateView.addSubview(emptySubtitleLabel)

        NSLayoutConstraint.activate([
            emptyTitleLabel.centerXAnchor.constraint(equalTo: emptyStateView.centerXAnchor),
            emptyTitleLabel.topAnchor.constraint(equalTo: emptyStateView.topAnchor, constant: Metrics.spacing12),
            emptySubtitleLabel.centerXAnchor.constraint(equalTo: emptyStateView.centerXAnchor),
            emptySubtitleLabel.topAnchor.constraint(equalTo: emptyTitleLabel.bottomAnchor, constant: Metrics.spacing2),
            emptySubtitleLabel.bottomAnchor.constraint(equalTo: emptyStateView.bottomAnchor),
        ])

        contentStackView.addArrangedSubview(emptyStateView)

        setupConstraints()
        setupActions()
    }

    private func setupConstraints() {
        NSLayoutConstraint.activate([
            // Below the header, not under it: the header used to sit inside the scroll view pinned to
            // the screen, and the list pinned to the header, so a list longer than the screen could not
            // scroll at all. At rest the cards sit exactly where they did.
            scrollView.topAnchor.constraint(equalTo: headerContainerView.bottomAnchor),
            scrollView.leadingAnchor.constraint(equalTo: leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: bottomAnchor),

            headerContainerView.topAnchor.constraint(equalTo: topAnchor),
            headerContainerView.leadingAnchor.constraint(equalTo: leadingAnchor),
            headerContainerView.trailingAnchor.constraint(equalTo: trailingAnchor),

            headerItemsView.topAnchor.constraint(equalTo: safeAreaLayoutGuide.topAnchor),
            headerItemsView.leadingAnchor.constraint(equalTo: headerContainerView.leadingAnchor),
            headerItemsView.trailingAnchor.constraint(equalTo: headerContainerView.trailingAnchor),
            headerItemsView.bottomAnchor.constraint(equalTo: headerContainerView.bottomAnchor),

            backButtonGlassContainer.topAnchor.constraint(equalTo: headerItemsView.layoutMarginsGuide.topAnchor),
            backButtonGlassContainer.leadingAnchor.constraint(equalTo: headerItemsView.layoutMarginsGuide.leadingAnchor),
            backButtonGlassContainer.widthAnchor.constraint(equalToConstant: 36),
            backButtonGlassContainer.heightAnchor.constraint(equalToConstant: 36),

            backButton.topAnchor.constraint(equalTo: backButtonGlassContainer.topAnchor),
            backButton.leadingAnchor.constraint(equalTo: backButtonGlassContainer.leadingAnchor),
            backButton.trailingAnchor.constraint(equalTo: backButtonGlassContainer.trailingAnchor),
            backButton.bottomAnchor.constraint(equalTo: backButtonGlassContainer.bottomAnchor),

            headerTitleLabel.leadingAnchor.constraint(equalTo: backButtonGlassContainer.trailingAnchor, constant: Metrics.spacing4),
            headerTitleLabel.centerYAnchor.constraint(equalTo: backButtonGlassContainer.centerYAnchor),
            headerTitleLabel.trailingAnchor.constraint(
                lessThanOrEqualTo: hideValuesButton.leadingAnchor, constant: -Metrics.spacing3),

            hideValuesButton.trailingAnchor.constraint(
                equalTo: addButton.leadingAnchor, constant: -Metrics.spacing2),
            hideValuesButton.centerYAnchor.constraint(
                equalTo: backButtonGlassContainer.centerYAnchor),

            addButton.trailingAnchor.constraint(equalTo: headerItemsView.layoutMarginsGuide.trailingAnchor),
            addButton.centerYAnchor.constraint(equalTo: backButtonGlassContainer.centerYAnchor),
            addButton.widthAnchor.constraint(equalToConstant: 36),
            addButton.heightAnchor.constraint(equalToConstant: 36),

            contentStackView.topAnchor.constraint(
              equalTo: scrollView.contentLayoutGuide.topAnchor, constant: Metrics.spacing4),
            contentStackView.leadingAnchor.constraint(equalTo: scrollView.leadingAnchor, constant: Metrics.spacing4),
            contentStackView.trailingAnchor.constraint(equalTo: scrollView.trailingAnchor, constant: -Metrics.spacing4),
            contentStackView.bottomAnchor.constraint(equalTo: scrollView.bottomAnchor, constant: -Metrics.spacing4),
            contentStackView.widthAnchor.constraint(equalTo: scrollView.widthAnchor, constant: -2 * Metrics.spacing4)
              .withPriority(UILayoutPriority(999)),
            // The scroll area stays full width (the page colour reaches the
            // edge) and only the content keeps clear of a side safe area (the closed Duo's status capsule).
            contentStackView.leadingAnchor.constraint(
              greaterThanOrEqualTo: safeAreaLayoutGuide.leadingAnchor, constant: Metrics.spacing4),
            contentStackView.trailingAnchor.constraint(
              lessThanOrEqualTo: safeAreaLayoutGuide.trailingAnchor, constant: -Metrics.spacing4),
        ])
        backButtonGlassContainer.keepClearOfWindowControls()
    }

    private func setupBackButtonGlassEffect() {
        backButtonGlassContainer.applyClearGlass(cornerRadius: 18)
    }

    private func setupActions() {
        addButton.accessibilityIdentifier = CoachMarkTarget.creditCardsAdd.rawValue
        contentStackView.accessibilityIdentifier = CoachMarkTarget.creditCardsList.rawValue
        backButton.addTarget(self, action: #selector(backTapped), for: .touchUpInside)
        let backTapGesture = UITapGestureRecognizer(target: self, action: #selector(backTapped))
        backButtonGlassContainer.addGestureRecognizer(backTapGesture)
        addButton.addTarget(self, action: #selector(addTapped), for: .touchUpInside)
    }

    @objc private func backTapped() { delegate?.didTapBack() }
    @objc private func addTapped() { delegate?.didTapAdd() }

    // MARK: - Public

    /// Family groups: a lock on the + when this member may not add cards in the group.
    func setAddLocked(_ locked: Bool) {
        GroupLockedAction.setLockBadge(on: addButton, locked: locked)
    }

    func showEmptyState(_ show: Bool) {
        emptyStateView.isHidden = !show
    }

    func reloadCards(_ cards: [CreditCard]) {
        currentCards = cards
        contentStackView.arrangedSubviews.forEach { view in
            if view !== emptyStateView {
                contentStackView.removeArrangedSubview(view)
                view.removeFromSuperview()
            }
        }

        showEmptyState(cards.isEmpty)

        for card in cards {
            let cell = CreditCardCell()
            cell.configure(with: card)
            cell.onTap = { [weak self] in self?.delegate?.didTapCard(card) }
            cell.onDelete = { [weak self] in self?.delegate?.didTapDeleteCard(card) }
            contentStackView.addArrangedSubview(cell)
        }
    }

    /// The credit limit sits inside a composed info string, so the cells are rebuilt rather than
    /// having a single label patched.
    private func refreshValueVisibility() {
        reloadCards(currentCards)
    }
}
