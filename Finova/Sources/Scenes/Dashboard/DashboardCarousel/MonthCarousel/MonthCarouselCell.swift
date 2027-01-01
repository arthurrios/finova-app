//
//  MonthCarouselCell.swift
//  FinanceApp
//
//  Created by Arthur Rios on 11/05/25.
//

import Foundation
import UIKit

protocol MonthCarouselCellDelegate: AnyObject {
    func monthCarouselCell(_ cell: MonthCarouselCell, didChangeSearchText text: String)
    func monthCarouselCellDidTapFilter(_ cell: MonthCarouselCell)
}

struct TransactionFilters: Equatable {
    var categories: Set<TransactionCategory> = []
    var types: Set<TransactionType> = []
    var modes: Set<TransactionMode> = []
    var startDay: Int? = nil
    var endDay: Int? = nil
    var totalDaysInMonth: Int = 31
    /// When true, uses global filter settings (ignores day range for cross-month consistency)
    var useGlobalFilter: Bool = true

    var isEmpty: Bool {
        let hasDayFilter = !useGlobalFilter &&
        startDay != nil && endDay != nil && !(startDay == 1 && endDay == totalDaysInMonth)
        return categories.isEmpty && types.isEmpty && modes.isEmpty && !hasDayFilter
    }

    mutating func clear() {
        categories.removeAll()
        types.removeAll()
        modes.removeAll()
        startDay = nil
        endDay = nil
        useGlobalFilter = true
    }

    /// Compares filter values only, ignoring totalDaysInMonth which varies by month
    func hasSameFilterValues(as other: TransactionFilters) -> Bool {
        return categories == other.categories &&
               types == other.types &&
               modes == other.modes &&
               startDay == other.startDay &&
               endDay == other.endDay &&
               useGlobalFilter == other.useGlobalFilter
    }

    /// Returns a copy of this filter without day range filters.
    /// Day range filters are date-specific and don't translate well across different months,
    /// so they should only apply to the month where the filter was originally set.
    func withoutDayFilter() -> TransactionFilters {
        var copy = self
        copy.startDay = nil
        copy.endDay = nil
        return copy
    }

    /// Returns true if this filter has a day range set (only applies when not using global filter)
    var hasDayFilter: Bool {
        return !useGlobalFilter && startDay != nil && endDay != nil && !(startDay == 1 && endDay == totalDaysInMonth)
    }

    /// The filters the modal opens with. The global copy never carries a day range, so opening
    /// the modal with it showed a Custom range as the whole month, and the next Apply dropped the
    /// range. The opening cell still holds its range; use it when it has one.
    static func toEdit(cellFilters: TransactionFilters, global: TransactionFilters) -> TransactionFilters {
        return cellFilters.hasDayFilter ? cellFilters : global
    }
}

/// The allocations face of a page that does not show the active ledger (what one family member gets).
struct AllocationsFace {
    /// An allocation the member may see only in part: no amounts.
    enum MemberRow: Equatable {
        case progress(key: String, name: String, percent: Int)
        case addOnly(key: String, name: String)

        var key: String {
            switch self {
            case .progress(let key, _, _), .addOnly(let key, _): return key
            }
        }
    }

    var allocations: [BudgetAllocation] = []
    var summary: UnallocatedBudgetSummary
    var memberRows: [MemberRow] = []
    /// False for a limited member: no gear, Tags or "?".
    var showsTools = true

    /// Nothing to flip to.
    var isEmpty: Bool { allocations.isEmpty && memberRows.isEmpty }
}

class MonthCarouselCell: UICollectionViewCell {
    static let reuseID = "MonthCarouselCell"

    weak var searchDelegate: MonthCarouselCellDelegate?

    // MARK: - Navigation Closures

    var onAllocationTapped: ((BudgetAllocation) -> Void)?
    var onUnallocatedSpendingTapped: ((UnallocatedCategorySpending) -> Void)?
    /// A repeating transaction without an allocation: opens a new one, already filled in.
    var onMissingAllocationTapped: ((AllocationDraft) -> Void)?
    /// A row of `AllocationsFace.memberRows`, by category key.
    var onMemberRowTapped: ((String) -> Void)?
    var onBudgetsConfigTapped: ((Int) -> Void)?
    var onBudgetHistoryTapped: ((Int) -> Void)?
    var onDefineBudgetTapped: ((Int) -> Void)?
    var onBudgetViewStateChanged: ((Int, Bool) -> Void)?  // (monthAnchor, isShowingBudgetView)
    var onManageTagsTapped: (() -> Void)?
    var onCreateTagTapped: (() -> Void)?
    /// Carries everything the explainer needs, so it never recomputes the projection the card just
    /// rendered - `(projection, balanceDay, allocations, monthAnchor)`.
    var onExplainProjectionTapped:
        ((AllocationBalanceProjection, Int, [BudgetAllocation], Int) -> Void)?

    // MARK: - Properties

    let monthCard = MonthBudgetCard()
    /// The rows the list shows, already shaped by `MonthList`: a card purchase is listed once, on its
    /// purchase day, at full value, and the bill row stands for the card on its due day. Totals never
    /// read this list (the ledger has its own fetch), so the list changes no figure.
    var transactions: [Transaction] = []
    var filteredTransactions: [Transaction] = []
    /// Every month's rows, for a search (`AllMonthsSearch.swift`). Without it a search stays in this month.
    var allMonthsSource: (() -> [Transaction])?
    private var searchIndex: SearchIndex<Transaction>?
    /// Set while there is text in the search field.
    private(set) var searchResult: SearchResult<Transaction>?
    private var tableHeightConstraint: NSLayoutConstraint?
    private var allocationsTableHeightConstraint: NSLayoutConstraint?
    private var monthCardHeightConstraint: NSLayoutConstraint?
    /// Where the search bar, the transaction list and the budget list sit. Below the card on a phone,
    /// beside it on a wide screen.
    private let listColumnGuide = UILayoutGuide()
    private let leftColumnScroll: UIScrollView = {
        let scroll = UIScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.showsVerticalScrollIndicator = false
        scroll.alwaysBounceVertical = true
        scroll.isHidden = true
        return scroll
    }()
    private let leftColumnStack: UIStackView = {
        let stack = UIStackView()
        stack.axis = .vertical
        stack.spacing = Metrics.spacing4
        stack.translatesAutoresizingMaskIntoConstraints = false
        return stack
    }()
    /// Wide screens only: the last six months of the whole-month budget under the budget card, with
    /// the way into the full Budget History screen. Hidden on a phone.
    private lazy var historyPreview: AllocationHistoryPreviewView = {
        let view = AllocationHistoryPreviewView()
        view.translatesAutoresizingMaskIntoConstraints = false
        view.isHidden = true
        view.onTap = { [weak self] in
            guard let self, self.currentMonthAnchor > 0 else { return }
            self.onBudgetHistoryTapped?(self.currentMonthAnchor)
        }
        return view
    }()
    private var compactConstraints: [NSLayoutConstraint] = []
    private var wideConstraints: [NSLayoutConstraint] = []
    /// True when the cell is wide enough for the two-column layout (never on an iPhone).
    private(set) var isWideLayout = false
    /// Short screens only (see `collapsesCardOnScroll`): the card is folded into `collapsedBar`.
    var isCardCollapsed = false
    /// True from the moment a scroll opened the card at the list's top until that finger and its
    /// fling have ended (`listDidScroll`).
    var reopenedAtTopThisScroll = false
    lazy var collapsedBar = CollapsedCardBar()
    lazy var collapseBackdrop: UIView = {
        let view = UIView()
        view.backgroundColor = Colors.gray200  // the dashboard's page colour
        view.alpha = 0
        view.isUserInteractionEnabled = false
        return view
    }()
    var searchTopToCard: NSLayoutConstraint?
    var allocationsTopToCard: NSLayoutConstraint?
    var transactionsOffsetObservation: NSKeyValueObservation?
    var allocationsOffsetObservation: NSKeyValueObservation?
    var collapseVisibilityObservation: ValueVisibilityObservation?
    let foldGestureDelegate = SimultaneousGestureDelegate()
    /// The folded bar's right edge; it ends before the closed Duo's status capsule.
    /// The month card's right edge in the phone layout, and how far it is moved in from the page
    /// margin (the closed Duo's status capsule; 0 everywhere else).
    private var monthCardPhoneTrailing: NSLayoutConstraint?
    private var cardTrailingInset: CGFloat = 0
    /// The slim bar's pins to the month card (top, sides). Built once; activated again whenever the
    /// card comes back from the wide layout's column (`applyLayoutMode`).
    lazy var collapsedBarPins: [NSLayoutConstraint] = [
        collapsedBar.topAnchor.constraint(equalTo: monthCard.topAnchor),
        collapsedBar.leadingAnchor.constraint(equalTo: monthCard.leadingAnchor),
        collapsedBarTrailing,
    ]
    lazy var collapsedBarTrailing = collapsedBar.trailingAnchor.constraint(equalTo: monthCard.trailingAnchor)
    /// True while a finger that went down on a folded page is still down. The drag that opens the
    /// card must not also pull the dashboard's refresh.
    var foldDragStartedFolded = false
    private var shortListCheckPending = false
    /// The transactions list's bottom room when no keyboard shows (the + button's clearance on the
    /// iPhone Duo, 0 elsewhere). A hiding keyboard returns the list to this, not to 0: a turn of the
    /// open Duo sends a keyboard-hide, and a 0 put the last row back under the +.
    var transactionsRestingBottomInset: CGFloat = 0
    /// The open iPhone Duo: wide, but one card at a time on the left and its own list on the right.
    private var usesOneCard: Bool {
        isWideLayout && traitCollection.userInterfaceIdiom == .phone
    }
    /// The open Duo's right column (the transactions list), in the cell's space; nil in every other
    /// layout. The dashboard centres its + button on it (Arthur: in the corner the + covered the
    /// amounts; in the middle of the list it sits between the name and the amount).
    var oneCardListColumnFrame: CGRect? {
        guard usesOneCard else { return nil }
        let frame = listColumnGuide.layoutFrame
        return frame.width > 0 ? frame : nil
    }
    /// Wide layout, both lists on the right: categories under the transactions (iPad).
    private var allocationsBelowTransactionsConstraints: [NSLayoutConstraint] = []
    /// One-card layout (open Duo): the categories list starts at the top of the right column, where
    /// the search bar is when the transactions show, and each card reaches the bottom of the column.
    private lazy var oneCardConstraints: [NSLayoutConstraint] = [
        allocationsTableHeaderView.topAnchor.constraint(
            equalTo: contentView.topAnchor, constant: Metrics.spacing4),
        monthCard.heightAnchor.constraint(
            equalTo: leftColumnScroll.frameLayoutGuide.heightAnchor, constant: -2 * Metrics.spacing4),
        budgetCard.heightAnchor.constraint(
            equalTo: leftColumnScroll.frameLayoutGuide.heightAnchor, constant: -2 * Metrics.spacing4),
    ]
    /// The history preview has a series to show; whether it also fits is checked on layout.
    private var historyPreviewHasData = false
    private var originalMonthCardHeight: CGFloat = 0  // Stored once, never changes
    private var isSearchActive: Bool = false
    var currentFilters = TransactionFilters()
    private(set) var isShowingBudgetView = false
    private var currentAllocations: [BudgetAllocation] = []
    private var currentUnallocatedSpending: [UnallocatedCategorySpending] = []
    private var currentMissing: [MissingAllocation] = []
    private(set) var currentMonthAnchor: Int = 0
    private let allocationService = BudgetAllocationService()
    private let tagService = AllocationTagService.shared

    private var tagBreakdown: AllocationTagBreakdown = .empty
    /// The tag the list and donut are filtered to, or nil. Cleared on reuse and clamped on every
    /// rebuild - a tag with no members in the newly shown month would otherwise filter the list to
    /// nothing with no chip left to clear it.
    private var selectedTagId: String?

    /// The rows the table actually shows. Precomputed rather than filtered inside the data source,
    /// which runs per row per layout pass.
    private var visibleAllocations: [BudgetAllocation] = []
    private var visibleUnallocatedSpending: [UnallocatedCategorySpending] = []
    private var visibleMissing: [MissingAllocation] = []

    /// Single source of truth for "how many rows are there", so the count badge, the table height and
    /// `numberOfRowsInSection` can never disagree.
    private var visibleRowCount: Int {
        visibleAllocations.count + visibleMissing.count + visibleUnallocatedSpending.count + memberRows.count
    }
    private var memberRows: [AllocationsFace.MemberRow] = []

    /// Set for a page that shows what a family member gets. Everything on the allocations face then
    /// comes from here, and the cell never reads the active ledger.
    private var hidesAllocationsFace = false
    var allocationsSource: ((Int) -> AllocationsFace)? {
        didSet {
            guard let face = allocationsSource?(currentMonthAnchor) else {
                // The same page goes back to the usual ledger (another space was picked).
                if oldValue != nil {
                    hidesAllocationsFace = false
                    memberRows = []
                    budgetCard.isMemberCard = false
                    allocationsTagsButton.isHidden = false
                    allocationsExplainButton.isHidden = false
                    monthCard.setFlipControlHidden(isWideLayout && !usesOneCard)
                }
                return
            }
            hidesAllocationsFace = face.isEmpty
            monthCard.setFlipControlHidden(face.isEmpty || (isWideLayout && !usesOneCard))
        }
    }

    /// Which ledger this cell renders. Injected at configure time by the dashboard, alongside
    /// `monthCard.dataContext`, so the cell reads allocations from the same scope it displays
    /// transactions for. Cells are reused, so this must be set on every configure — the default is
    /// personal, which is also the correct fallback for a cell that has not been configured yet.
    var ledgerScope: LedgerScope = .active

    /// Resolves the displayed month's ledger row on demand, for the budget card's projected
    /// balance. Deliberately pull-based rather than a stored snapshot: while the budget face is
    /// showing, the dashboard refreshes its month data but skips `monthCard.refresh(with:)`, so
    /// anything cached here — or read off `monthCard` — would be stale exactly when the
    /// projection is on screen.
    var monthDataProvider: ((Int) -> MonthBudgetCardType?)?

    /// Live ledger row for the month this cell renders, or nil if unavailable. The budget card
    /// picks which balance to project from, following the transaction face's display mode.
    private var currentMonthData: MonthBudgetCardType? {
        monthDataProvider?(currentMonthAnchor)
    }

    /// Sets the month anchor for this cell (used for budget allocation operations)
    func setMonthAnchor(_ anchor: Int) {
        currentMonthAnchor = anchor
    }

    /// The dashboard sets a page up with `setMonthAnchor`, the card refresh and the transactions, not
    /// with `configure`. After `prepareForReuse` (which resets to the phone's transaction face: budget
    /// card and allocations hidden) nothing showed them again on a wide screen, and the History card
    /// kept the previous month's chart. Call after the page's month and ledger are set.
    func showWideFacesIfNeeded() {
        guard isWideLayout else { return }
        applyCardFaces()
    }
    
    // MARK: - UI Components
    
    private let tableHeaderView: UIStackView = {
        let stackView = UIStackView()
        stackView.axis = .horizontal
        stackView.alignment = .center
        stackView.heightAnchor.constraint(equalToConstant: Metrics.spacing11).isActive = true
        stackView.layer.cornerRadius = CornerRadius.extraLarge
        stackView.layer.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner]
        stackView.backgroundColor = Colors.gray100
        stackView.layoutMargins = UIEdgeInsets(
            top: 0, left: Metrics.spacing5, bottom: 0, right: Metrics.spacing4)
        stackView.isLayoutMarginsRelativeArrangement = true
        stackView.distribution = .equalSpacing
        stackView.translatesAutoresizingMaskIntoConstraints = false
        return stackView
    }()
    
    private let tableHeaderTitleLabel: UILabel = {
        let label = UILabel()
        label.fontStyle = Fonts.title2XS
        label.textColor = Colors.gray500
        label.text = "transactions.header.title".localized
        label.applyStyle()
        label.textAlignment = .left
        label.translatesAutoresizingMaskIntoConstraints = false
        return label
    }()
    
    private let transactionsNumberContainerView: UIStackView = {
        let stackView = UIStackView()
        stackView.axis = .horizontal
        stackView.distribution = .fillEqually
        stackView.heightAnchor.constraint(equalToConstant: 18).isActive = true
        stackView.layoutMargins = UIEdgeInsets(
            top: 0, left: Metrics.spacing2, bottom: 0, right: Metrics.spacing2)
        stackView.isLayoutMarginsRelativeArrangement = true
        stackView.backgroundColor = Colors.gray300
        stackView.clipsToBounds = true
        stackView.alignment = .center
        stackView.translatesAutoresizingMaskIntoConstraints = false
        return stackView
    }()
    
    private let transactionNumberLabel: UILabel = {
        let label = UILabel()
        label.font = Fonts.titleXS.font
        label.textColor = Colors.gray600
        label.textAlignment = .center
        label.translatesAutoresizingMaskIntoConstraints = false
        return label
    }()
    
    private lazy var searchContainerView: UIView = {
        let view = UIView()
        view.translatesAutoresizingMaskIntoConstraints = false
        return view
    }()
    
    private lazy var clearButton: UIButton = {
        let button = UIButton(type: .system)
        
        // Resize the image to be 30% smaller (70% of original size)
        if let originalImage = UIImage(named: "x") {
            let originalSize = Metrics.inputIconSize
            let scaledSize = originalSize * 0.8
            let newSize = CGSize(width: scaledSize, height: scaledSize)
            UIGraphicsBeginImageContextWithOptions(newSize, false, 0.0)
            originalImage.draw(in: CGRect(origin: .zero, size: newSize))
            let resizedImage = UIGraphicsGetImageFromCurrentImageContext()
            UIGraphicsEndImageContext()
            button.setImage(resizedImage?.withRenderingMode(.alwaysTemplate), for: .normal)
        }
        
        button.tintColor = Colors.gray600
        button.addTarget(self, action: #selector(clearButtonTapped), for: .touchUpInside)
        // Add padding for better touch target (icon size + padding on each side)
        let buttonSize = Metrics.inputIconSize + Metrics.spacing2 * 2
        button.frame = CGRect(x: 0, y: 0, width: buttonSize, height: buttonSize)
        button.imageView?.contentMode = .center
        return button
    }()
    
    lazy var searchInput: Input = {
        let input = Input(
            type: .normal,
            placeholder: "transactions.search.placeholder".localized,
            icon: UIImage(named: "search")?.withRenderingMode(.alwaysTemplate),
            iconPosition: .left
        )
        input.dynamicLayerBackgroundColor = Colors.gray100
        input.textField.addTarget(self, action: #selector(searchTextChanged), for: .editingChanged)
        input.textField.returnKeyType = .search
        input.textField.delegate = self
        input.textField.rightView = clearButton
        input.textField.rightViewMode = .never
        input.translatesAutoresizingMaskIntoConstraints = false
        return input
    }()
    
    private lazy var filterButton: UIButton = {
        let button = UIButton(type: .system)
        let image = UIImage(named: "filter")?.withRenderingMode(.alwaysTemplate)
        button.setImage(image, for: .normal)
        button.tintColor = Colors.gray600
        // P9: a small icon in the list header, next to the magnifier. Filled magenta while a filter is on.
        button.layer.cornerRadius = Metrics.spacing9 / 2
        button.accessibilityLabel = "filter.title".localized
        button.addTarget(self, action: #selector(filterButtonTapped), for: .touchUpInside)
        button.translatesAutoresizingMaskIntoConstraints = false
        return button
    }()
    
    /// P9 (Arthur): the search field hides behind this magnifier in the list header.
    private lazy var searchButton: UIButton = {
        let button = UIButton(type: .system)
        button.setImage(UIImage(named: "search")?.withRenderingMode(.alwaysTemplate), for: .normal)
        button.tintColor = Colors.gray600
        button.accessibilityLabel = "transactions.search.placeholder".localized
        button.addTarget(self, action: #selector(searchButtonTapped), for: .touchUpInside)
        button.translatesAutoresizingMaskIntoConstraints = false
        return button
    }()

    private lazy var cancelSearchButton: UIButton = {
        let button = UIButton(type: .system)
        button.setTitle("wallet.cancel".localized, for: .normal)
        button.titleLabel?.font = Fonts.buttonSM.font
        button.tintColor = Colors.mainMagenta
        button.setContentHuggingPriority(.required, for: .horizontal)
        button.setContentCompressionResistancePriority(.required, for: .horizontal)
        button.addTarget(self, action: #selector(cancelSearchTapped), for: .touchUpInside)
        button.translatesAutoresizingMaskIntoConstraints = false
        return button
    }()

    /// Open while the search field shows.
    private(set) var isSearchOpen = false
    private var searchContainerHeight: NSLayoutConstraint?
    /// The search row's right edge. On the closed Duo it ends where the folded bar ends, so the
    /// Cancel button stays clear of the status capsule when the search row moves up under it.
    private var searchContainerTrailing: NSLayoutConstraint?
    private var tableHeaderTopToSearch: NSLayoutConstraint?

    private let emptyStateView: UIView = {
        let view = UIView()
        view.backgroundColor = Colors.gray100
        view.layer.borderWidth = 1
        view.dynamicBorderColor = Colors.gray300
        view.layer.cornerRadius = CornerRadius.extraLarge
        view.layer.maskedCorners = [.layerMinXMaxYCorner, .layerMaxXMaxYCorner]
        view.isHidden = true
        view.translatesAutoresizingMaskIntoConstraints = false
        return view
    }()
    
    private let emptyStateIconImageView: UIImageView = {
        let imageView = UIImageView()
        imageView.image = UIImage(named: "iconBankSlip")
        imageView.tintColor = Colors.gray400
        imageView.contentMode = .scaleAspectFit
        imageView.translatesAutoresizingMaskIntoConstraints = false
        return imageView
    }()
    
    private let emptyStateDescriptionLabel: UILabel = {
        let label = UILabel()
        label.font = Fonts.textXS.font
        label.textColor = Colors.gray500
        label.numberOfLines = 0
        label.text = "transactions.emptyState.description".localized
        label.translatesAutoresizingMaskIntoConstraints = false
        return label
    }()
    
    lazy var transactionTableView: UITableView = {
        let tableView = UITableView()
        tableView.backgroundColor = Colors.gray100
        tableView.layer.borderWidth = 1
        tableView.dynamicBorderColor = Colors.gray300
        tableView.layer.cornerRadius = CornerRadius.extraLarge
        tableView.layer.maskedCorners = [.layerMinXMaxYCorner, .layerMaxXMaxYCorner]
        tableView.separatorStyle = .singleLine
        tableView.separatorInset = UIEdgeInsets.zero
        tableView.clipsToBounds = true
        tableView.separatorColor = Colors.gray300
        tableView.sectionHeaderTopPadding = 0
        tableView.isHidden = true  // Start hidden, show only after data is configured
        tableView.translatesAutoresizingMaskIntoConstraints = false
        
        // Set lower priority so the table gets constrained instead of the card
        tableView.setContentHuggingPriority(.defaultLow, for: .vertical)
        tableView.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        
        return tableView
    }()
    
    private(set) lazy var budgetCard: BudgetCard = {
        let card = BudgetCard()
        card.isHidden = true
        card.delegate = self
        card.translatesAutoresizingMaskIntoConstraints = false
        return card
    }()

    // MARK: - Allocations Table Components

    /// The shared "ALLOCATIONS  n" row (also on a wallet's budget face).
    private let allocationsTableHeaderView: AllocationsListHeaderView = {
        let header = AllocationsListHeaderView()
        header.isHidden = true
        return header
    }()

    /// Per-tag subtotals and the list filter. A sibling between the header and the table, not part of
    /// either: the header's 44pt height constraint is activated inline above with no stored reference,
    /// so it can never be made taller.
    private lazy var allocationTagStripView: AllocationTagStripView = {
        let view = AllocationTagStripView()
        view.delegate = self
        view.isHidden = true
        view.translatesAutoresizingMaskIntoConstraints = false
        return view
    }()

    /// Stored, deliberately unlike the header's, because it has to collapse to zero when a month has no
    /// tag arcs. `isHidden` alone leaves a view that owns a height constraint occupying its height, so
    /// the table would simply sit 44pt lower behind an empty band.
    private var tagStripHeightConstraint: NSLayoutConstraint?

    private var allocationsNumberContainerView: UIStackView { allocationsTableHeaderView.countPill }
    private var allocationsNumberLabel: UILabel { allocationsTableHeaderView.countLabel }
    private var allocationsTagsButton: UIButton { allocationsTableHeaderView.tagsButton }
    private var allocationsExplainButton: UIButton { allocationsTableHeaderView.explainButton }

    lazy var allocationsTableView: UITableView = {
        let tableView = UITableView()
        tableView.backgroundColor = Colors.gray100
        tableView.layer.borderWidth = 1
        tableView.dynamicBorderColor = Colors.gray300
        tableView.layer.cornerRadius = CornerRadius.extraLarge
        tableView.layer.maskedCorners = [.layerMinXMaxYCorner, .layerMaxXMaxYCorner]
        tableView.separatorStyle = .singleLine
        tableView.separatorInset = UIEdgeInsets.zero
        tableView.clipsToBounds = true
        tableView.separatorColor = Colors.gray300
        tableView.isHidden = true
        tableView.translatesAutoresizingMaskIntoConstraints = false
        tableView.setContentHuggingPriority(.defaultLow, for: .vertical)
        tableView.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        tableView.register(AllocationCell.self, forCellReuseIdentifier: AllocationCell.reuseIdentifier)
        return tableView
    }()

    private let allocationsEmptyStateView: UIView = {
        let view = UIView()
        view.backgroundColor = Colors.gray100
        view.layer.borderWidth = 1
        view.dynamicBorderColor = Colors.gray300
        view.layer.cornerRadius = CornerRadius.extraLarge
        view.layer.maskedCorners = [.layerMinXMaxYCorner, .layerMaxXMaxYCorner]
        view.isHidden = true
        view.translatesAutoresizingMaskIntoConstraints = false
        return view
    }()

    private let allocationsEmptyStateIconImageView: UIImageView = {
        let imageView = UIImageView()
        imageView.image = UIImage(named: "iconBankSlip")
        imageView.tintColor = Colors.gray400
        imageView.contentMode = .scaleAspectFit
        imageView.translatesAutoresizingMaskIntoConstraints = false
        return imageView
    }()

    private let allocationsEmptyStateDescriptionLabel: UILabel = {
        let label = UILabel()
        label.font = Fonts.textXS.font
        label.textColor = Colors.gray500
        label.numberOfLines = 0
        label.text = "budget.allocations.emptyState.description".localized
        label.translatesAutoresizingMaskIntoConstraints = false
        return label
    }()
    
    override init(frame: CGRect) {
        super.init(frame: frame)
        setupViews()
        setupNotificationObservers()
        setupCollapsingCard()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    private func setupNotificationObservers() {
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleAllocationDataChanged),
            name: .allocationDataChanged,
            object: nil
        )
        // Tag edits change the strip and the ring without touching a single allocation, so they need
        // their own signal - `.allocationDataChanged` is never posted for them.
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleAllocationTagsChanged),
            name: .allocationTagsChanged,
            object: nil
        )
        // The two cards observe the store themselves; this covers the rows and chips the cell owns.
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleValueVisibilityChanged),
            name: .valueVisibilityDidChange,
            object: nil
        )
    }

    @objc private func handleValueVisibilityChanged() {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in self?.handleValueVisibilityChanged() }
            return
        }
        // Fires for every cell, on- or off-screen. The old code walked `visibleCells` from the
        // dashboard instead, which is why a recycled cell could come back showing real amounts.
        allocationTagStripView.refreshValueVisibility(ValueVisibilityStore.shared.isHidden)
        allocationsTableView.reloadData()
        transactionTableView.reloadData()
    }

    @objc private func manageTagsTapped() {
        onManageTagsTapped?()
    }

    /// Hands the card's own figures to the explainer.
    ///
    /// Silent when the card has no projection - that means the month has no ledger row to project
    /// from, so the block the sheet would explain is itself hidden and there is nothing to say.
    @objc private func explainProjectionTapped() {
        guard let projection = budgetCard.projection,
            let basis = budgetCard.balanceBasis
        else { return }
        onExplainProjectionTapped?(
            projection, basis.dayOfMonth, currentAllocations, currentMonthAnchor)
    }

    @objc private func handleAllocationTagsChanged() {
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in self?.handleAllocationTagsChanged() }
            return
        }
        guard isShowingBudgetView || isWideLayout else { return }
        rebuildAllocationsUI()
    }

    // MARK: - Allocations rebuild funnel

    /// The one place the allocations side of this cell is rebuilt.
    ///
    /// Six paths used to each fetch, sort, reload, set the badge and reconfigure the card in their own
    /// near-identical block. Anything added to that work had to be added six times, and the four blocks
    /// that also flipped `isHidden` were one edit away from disagreeing about which views exist.
    ///
    /// Passing nil for any argument fetches it, so callers that already hold fresh data do not pay for
    /// a second read.
    private func rebuildAllocationsUI(
        allocations: [BudgetAllocation]? = nil,
        unallocatedSpending: [UnallocatedCategorySpending]? = nil,
        summary: UnallocatedBudgetSummary? = nil
    ) {
        if let face = allocationsSource?(currentMonthAnchor) {
            showAllocationsFace(face)
            return
        }
        let resolvedAllocations =
            allocations
            ?? allocationService.getAllocationsWithUsage(forMonth: currentMonthAnchor, in: ledgerScope)
        let resolvedSpending =
            unallocatedSpending
            ?? allocationService.getUnallocatedCategoriesWithSpending(
                forMonth: currentMonthAnchor, in: ledgerScope)
        let resolvedSummary =
            summary
            ?? allocationService.getUnallocatedSummary(forMonth: currentMonthAnchor, in: ledgerScope)

        // Sorted for the list, as before. The card is handed the same sorted array now rather than the
        // unsorted one, so the donut and the rows beneath it agree about order.
        currentAllocations = resolvedAllocations.sorted { $0.allocatedAmount > $1.allocatedAmount }
        currentUnallocatedSpending = resolvedSpending
        currentMissing = allocationService.missingAllocations(
            forMonth: currentMonthAnchor, in: ledgerScope, unallocated: resolvedSpending)

        let book = tagService.book
        tagBreakdown = AllocationTagBreakdown(
            allocations: currentAllocations,
            unallocatedSpending: currentUnallocatedSpending,
            unallocatedHeadroom: resolvedSummary.unallocatedAmount,
            totalBudget: resolvedSummary.totalBudget,
            tags: book.orderedTags,
            categoryTagIds: book.categoryTagIds)

        // A tag with no arc this month cannot be shown as selected, so it cannot be cleared either.
        if let selectedTagId, tagBreakdown.arc(id: selectedTagId) == nil {
            self.selectedTagId = nil
        }

        let hasStrip = allocationTagStripView.configure(
            breakdown: tagBreakdown,
            selectedTagId: selectedTagId,
            isValuesHidden: ValueVisibilityStore.shared.isHidden)
        tagStripHeightConstraint?.constant = hasStrip ? AllocationTagStripView.preferredHeight : 0

        // Read from the same scope as the allocations above: this cancels their card spending out of
        // the projection's base, so a mismatched scope would subtract another ledger's debt. A closed
        // month has no commitments, and keeps its own card spending and its own plan.
        let commitments = BalanceCommitmentsCache.shared.commitments(in: ledgerScope)[currentMonthAnchor]

        budgetCard.configure(
            month: monthCard.currentMonth,
            year: monthCard.currentYear,
            allocations: currentAllocations,
            unallocatedSummary: resolvedSummary,
            unallocatedSpending: currentUnallocatedSpending,
            monthAnchor: currentMonthAnchor,
            monthData: currentMonthData,
            tagBreakdown: tagBreakdown,
            deferredCardSpending: commitments?.outstandingCard
                ?? allocationService.deferredCardSpending(forMonth: currentMonthAnchor, in: ledgerScope),
            reservedPlan: commitments?.reservedPlan
        )
        budgetCard.setSelectedTag(selectedTagId)

        applyTagFilter()
    }

    /// The same card, header and rows, from `allocationsSource` only.
    private func showAllocationsFace(_ face: AllocationsFace) {
        currentAllocations = face.allocations.sorted { $0.allocatedAmount > $1.allocatedAmount }
        currentUnallocatedSpending = []
        currentMissing = []
        memberRows = face.memberRows
        tagBreakdown = .empty
        selectedTagId = nil
        tagStripHeightConstraint?.constant = 0
        allocationsTagsButton.isHidden = !face.showsTools
        allocationsExplainButton.isHidden = !face.showsTools
        budgetCard.isMemberCard = !face.showsTools
        budgetCard.configure(
            month: monthCard.currentMonth, year: monthCard.currentYear, allocations: currentAllocations,
            unallocatedSummary: face.summary, unallocatedSpending: [], monthAnchor: currentMonthAnchor,
            monthData: currentMonthData)
        budgetCard.setSelectedTag(nil)
        applyTagFilter()
    }

    /// Recomputes the visible rows from `selectedTagId` and brings the table, badge and empty state in
    /// line. Split from `rebuildAllocationsUI` so a chip tap does not refetch anything.
    private func applyTagFilter() {
        if let selectedTagId {
            visibleAllocations = currentAllocations.filter {
                tagBreakdown.segment("alloc-\($0.category.key)", belongsTo: selectedTagId)
            }
            visibleUnallocatedSpending = currentUnallocatedSpending.filter {
                tagBreakdown.segment("offplan-\($0.category.key)", belongsTo: selectedTagId)
            }
        } else {
            visibleAllocations = currentAllocations
            visibleUnallocatedSpending = currentUnallocatedSpending
        }
        // The repeating transactions of the categories shown. A category they cover in full needs no row
        // of its own, or the same money would be listed twice.
        let shownCategories = Set(visibleUnallocatedSpending.map(\.category))
        visibleMissing = currentMissing.filter { shownCategories.contains($0.draft.category) }
        visibleUnallocatedSpending.removeAll { spending in
            visibleMissing.filter { $0.draft.category == spending.category }.reduce(0) { $0 + $1.spent }
                >= spending.spentAmount
        }

        allocationsTableView.reloadData()
        // The honest reading of a number sitting beside a filtered list.
        allocationsNumberLabel.text = "\(visibleRowCount)"
        updateAllocationsTableHeight(count: visibleRowCount)
        allocationTagStripView.setSelectedTag(selectedTagId)

        // A filter that matches nothing shows the empty state with its own wording, rather than a
        // zero-row table that looks like a loading bug.
        allocationsEmptyStateDescriptionLabel.text =
            selectedTagId == nil
            ? "budget.allocations.emptyState.description".localized
            : "budget.allocations.emptyState.filtered".localized

        if isShowingBudgetView || isWideLayout {
            let hasContent = visibleRowCount > 0
            allocationsTableView.isHidden = !hasContent
            allocationsEmptyStateView.isHidden = hasContent
        }
    }

    /// Declares the set of views that belong to the allocations face exactly once. Four paths write
    /// these together, and missing one leaves a stray band floating over the transactions list.
    private func setAllocationsViewsHidden(_ hidden: Bool, hasContent: Bool) {
        allocationsTableHeaderView.isHidden = hidden
        allocationTagStripView.isHidden = hidden || (tagStripHeightConstraint?.constant ?? 0) == 0
        allocationsTableView.isHidden = hidden || !hasContent
        allocationsEmptyStateView.isHidden = hidden || hasContent
    }

    @objc private func handleAllocationDataChanged() {
        // This handler touches UIKit directly, and `.allocationDataChanged` is posted from
        // background write/sync paths too — NotificationCenter delivers on the posting thread,
        // so bounce to main before doing anything.
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in self?.handleAllocationDataChanged() }
            return
        }

        // Only refresh if the budget card is on screen (budget face, or always on a wide screen)
        guard isShowingBudgetView || isWideLayout else { return }

        rebuildAllocationsUI()
    }

    private func setupViews() {
        monthCard.translatesAutoresizingMaskIntoConstraints = false
        monthCard.flipDelegate = self
        tableHeaderView.accessibilityIdentifier = CoachMarkTarget.dashboardTransactions.rawValue
        // The history coach mark finds the first visible view with this id: the month card's icon on a
        // phone, this preview on a wide screen (where the icon hides).
        historyPreview.accessibilityIdentifier = CoachMarkTarget.dashboardHistory.rawValue
        allocationsTableHeaderView.accessibilityIdentifier = CoachMarkTarget.dashboardAllocations.rawValue
        budgetCard.delegate = self

        // Set high priority for content hugging and compression resistance
        // to prevent the card from being compressed when the table grows
        monthCard.setContentHuggingPriority(.required, for: .vertical)
        monthCard.setContentCompressionResistancePriority(.required, for: .vertical)
        
        // Set high priority for search container to prevent compression
        searchContainerView.setContentHuggingPriority(.required, for: .vertical)
        searchContainerView.setContentCompressionResistancePriority(.required, for: .vertical)
        
        // Set high priority for search input to maintain its height
        searchInput.setContentHuggingPriority(.required, for: .vertical)
        searchInput.setContentCompressionResistancePriority(.required, for: .vertical)
        
        // Set high priority for filter button to maintain its height
        filterButton.setContentHuggingPriority(.required, for: .vertical)
        filterButton.setContentCompressionResistancePriority(.required, for: .vertical)
        
        // Set high priority for table header to prevent compression
        tableHeaderView.setContentHuggingPriority(.required, for: .vertical)
        tableHeaderView.setContentCompressionResistancePriority(.required, for: .vertical)
        
        contentView.addSubview(monthCard)
        contentView.addSubview(budgetCard)
        contentView.addSubview(searchContainerView)
        searchContainerView.addSubview(searchInput)
        searchContainerView.addSubview(cancelSearchButton)
        searchContainerView.clipsToBounds = true
        searchContainerView.isHidden = true
        contentView.addSubview(transactionTableView)
        
        contentView.addSubview(tableHeaderView)
        let headerTitleGroup = UIStackView(arrangedSubviews: [tableHeaderTitleLabel, transactionsNumberContainerView])
        headerTitleGroup.axis = .horizontal
        headerTitleGroup.alignment = .center
        headerTitleGroup.spacing = Metrics.spacing2
        let headerButtons = UIStackView(arrangedSubviews: [searchButton, filterButton])
        headerButtons.accessibilityIdentifier = CoachMarkTarget.dashboardSearch.rawValue
        headerButtons.axis = .horizontal
        headerButtons.spacing = Metrics.spacing1
        tableHeaderView.addArrangedSubview(headerTitleGroup)
        tableHeaderView.addArrangedSubview(headerButtons)
        tableHeaderView.layoutMargins.right = Metrics.spacing2
        transactionsNumberContainerView.addArrangedSubview(transactionNumberLabel)
        contentView.addSubview(emptyStateView)
        emptyStateView.addSubview(emptyStateIconImageView)
        emptyStateView.addSubview(emptyStateDescriptionLabel)

        // Allocations table components
        contentView.addSubview(allocationsTableHeaderView)
        allocationsTagsButton.addTarget(
            self, action: #selector(manageTagsTapped), for: .touchUpInside)
        allocationsExplainButton.addTarget(
            self, action: #selector(explainProjectionTapped), for: .touchUpInside)
        budgetCard.onProjectionTapped = { [weak self] in self?.explainProjectionTapped() }
        contentView.addSubview(allocationTagStripView)
        contentView.addSubview(allocationsTableView)
        contentView.addSubview(allocationsEmptyStateView)
        allocationsEmptyStateView.addSubview(allocationsEmptyStateIconImageView)
        allocationsEmptyStateView.addSubview(allocationsEmptyStateDescriptionLabel)

        // Set up allocations table data source and delegate
        allocationsTableView.dataSource = self
        allocationsTableView.delegate = self

        setupConstraints()
    }
    
    private func setupConstraints() {
        contentView.addLayoutGuide(listColumnGuide)
        NSLayoutConstraint.activate([
            listColumnGuide.topAnchor.constraint(equalTo: contentView.topAnchor),
            listColumnGuide.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
        ])

        // Wide screens only: the left column scrolls and holds the month card, the budget card and
        // the history preview, stacked. Hidden (and empty) on a phone.
        contentView.addSubview(leftColumnScroll)
        leftColumnScroll.addSubview(leftColumnStack)
        NSLayoutConstraint.activate([
            leftColumnScroll.topAnchor.constraint(equalTo: contentView.topAnchor),
            leftColumnScroll.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
            leftColumnScroll.leadingAnchor.constraint(
                equalTo: contentView.leadingAnchor, constant: Metrics.spacing4),
            leftColumnScroll.widthAnchor.constraint(
                equalTo: contentView.widthAnchor, multiplier: LayoutMetrics.leadingColumnFraction,
                constant: -Metrics.spacing4),
            leftColumnStack.topAnchor.constraint(
                equalTo: leftColumnScroll.contentLayoutGuide.topAnchor, constant: Metrics.spacing4),
            leftColumnStack.leadingAnchor.constraint(equalTo: leftColumnScroll.contentLayoutGuide.leadingAnchor),
            leftColumnStack.trailingAnchor.constraint(equalTo: leftColumnScroll.contentLayoutGuide.trailingAnchor),
            leftColumnStack.bottomAnchor.constraint(
                equalTo: leftColumnScroll.contentLayoutGuide.bottomAnchor, constant: -Metrics.spacing4),
            leftColumnStack.widthAnchor.constraint(equalTo: leftColumnScroll.frameLayoutGuide.widthAnchor),
        ])

        // Phone layout: one column, the lists below the card. The exact constraints the cell always
        // had, so an iPhone renders the same as before.
        compactConstraints = makePhoneCardConstraints()

        // Wide layout (iPad, open Duo): the scrolling card column on the left, the lists on the right.
        wideConstraints = [
            listColumnGuide.leadingAnchor.constraint(
                equalTo: leftColumnScroll.trailingAnchor, constant: LayoutMetrics.columnGap),
            listColumnGuide.trailingAnchor.constraint(
                equalTo: contentView.trailingAnchor, constant: -Metrics.spacing4),
            searchContainerView.topAnchor.constraint(
                equalTo: contentView.topAnchor, constant: Metrics.spacing4),
        ]
        // Both lists on the right (iPad): the budget categories sit under the transactions, below
        // whichever of the table or its empty state is showing.
        allocationsBelowTransactionsConstraints = [
            allocationsTableHeaderView.topAnchor.constraint(
                greaterThanOrEqualTo: transactionTableView.bottomAnchor, constant: Metrics.spacing4),
            allocationsTableHeaderView.topAnchor.constraint(
                greaterThanOrEqualTo: emptyStateView.bottomAnchor, constant: Metrics.spacing4),
            {
                let pullUp = allocationsTableHeaderView.topAnchor.constraint(
                    equalTo: tableHeaderView.bottomAnchor, constant: Metrics.spacing4)
                pullUp.priority = .defaultLow
                return pullUp
            }(),
        ]
        NSLayoutConstraint.activate(compactConstraints)

        // P9: closed, the search row has no height and the list header sits where it was.
        let searchHeight = searchContainerView.heightAnchor.constraint(equalToConstant: 0)
        searchContainerHeight = searchHeight
        let headerTop = tableHeaderView.topAnchor.constraint(equalTo: searchContainerView.bottomAnchor, constant: 0)
        tableHeaderTopToSearch = headerTop
        let searchTrailing = searchContainerView.trailingAnchor.constraint(equalTo: listColumnGuide.trailingAnchor)
        searchContainerTrailing = searchTrailing
        NSLayoutConstraint.activate([
            searchContainerView.leadingAnchor.constraint(equalTo: listColumnGuide.leadingAnchor),
            searchTrailing,
            searchHeight,

            searchInput.topAnchor.constraint(equalTo: searchContainerView.topAnchor),
            searchInput.leadingAnchor.constraint(equalTo: searchContainerView.leadingAnchor),
            searchInput.heightAnchor.constraint(equalToConstant: Metrics.inputHeight),
            searchInput.trailingAnchor.constraint(
                equalTo: cancelSearchButton.leadingAnchor, constant: -Metrics.spacing3),

            cancelSearchButton.centerYAnchor.constraint(equalTo: searchInput.centerYAnchor),
            cancelSearchButton.trailingAnchor.constraint(equalTo: searchContainerView.trailingAnchor),

            searchButton.widthAnchor.constraint(equalToConstant: Metrics.spacing9),
            searchButton.heightAnchor.constraint(equalToConstant: Metrics.spacing9),
            filterButton.widthAnchor.constraint(equalToConstant: Metrics.spacing9),
            filterButton.heightAnchor.constraint(equalToConstant: Metrics.spacing9),
        ])
        
        NSLayoutConstraint.activate([
            headerTop,
            tableHeaderView.leadingAnchor.constraint(equalTo: listColumnGuide.leadingAnchor),
            tableHeaderView.trailingAnchor.constraint(equalTo: listColumnGuide.trailingAnchor),
            
            transactionTableView.topAnchor.constraint(equalTo: tableHeaderView.bottomAnchor),
            transactionTableView.leadingAnchor.constraint(equalTo: listColumnGuide.leadingAnchor),
            transactionTableView.trailingAnchor.constraint(equalTo: listColumnGuide.trailingAnchor),
            // Remove bottom constraint - we'll use height constraint only to prevent compression
            // transactionTableView.bottomAnchor.constraint(
            //   lessThanOrEqualTo: contentView.bottomAnchor, constant: -Metrics.spacing4),
            
            emptyStateView.topAnchor.constraint(equalTo: tableHeaderView.bottomAnchor),
            emptyStateView.leadingAnchor.constraint(equalTo: listColumnGuide.leadingAnchor),
            emptyStateView.trailingAnchor.constraint(equalTo: listColumnGuide.trailingAnchor),
            emptyStateView.heightAnchor.constraint(equalToConstant: Metrics.tableEmptyViewHeight),
            
            emptyStateIconImageView.leadingAnchor.constraint(
                equalTo: emptyStateView.leadingAnchor, constant: Metrics.spacing5),
            emptyStateIconImageView.centerYAnchor.constraint(equalTo: emptyStateView.centerYAnchor),
            emptyStateIconImageView.heightAnchor.constraint(equalToConstant: Metrics.spacing8),
            emptyStateIconImageView.widthAnchor.constraint(equalToConstant: Metrics.spacing8),
            
            emptyStateDescriptionLabel.leadingAnchor.constraint(
                equalTo: emptyStateIconImageView.trailingAnchor, constant: Metrics.spacing5),
            emptyStateDescriptionLabel.trailingAnchor.constraint(
                equalTo: emptyStateView.trailingAnchor, constant: -Metrics.spacing4),
            emptyStateDescriptionLabel.centerYAnchor.constraint(equalTo: emptyStateView.centerYAnchor),
        ])

        // Allocations table constraints - positioned directly below budgetCard (no search bar)
        NSLayoutConstraint.activate([
            allocationsTableHeaderView.leadingAnchor.constraint(equalTo: listColumnGuide.leadingAnchor),
            allocationsTableHeaderView.trailingAnchor.constraint(equalTo: listColumnGuide.trailingAnchor),

            // The strip sits between the header and both content views, so those two now hang off it
            // rather than off the header. At zero height it is layout-neutral.
            allocationTagStripView.topAnchor.constraint(
                equalTo: allocationsTableHeaderView.bottomAnchor),
            allocationTagStripView.leadingAnchor.constraint(equalTo: listColumnGuide.leadingAnchor),
            allocationTagStripView.trailingAnchor.constraint(equalTo: listColumnGuide.trailingAnchor),

            allocationsTableView.topAnchor.constraint(equalTo: allocationTagStripView.bottomAnchor),
            allocationsTableView.leadingAnchor.constraint(equalTo: listColumnGuide.leadingAnchor),
            allocationsTableView.trailingAnchor.constraint(equalTo: listColumnGuide.trailingAnchor),

            allocationsEmptyStateView.topAnchor.constraint(equalTo: allocationTagStripView.bottomAnchor),
            allocationsEmptyStateView.leadingAnchor.constraint(equalTo: listColumnGuide.leadingAnchor),
            allocationsEmptyStateView.trailingAnchor.constraint(equalTo: listColumnGuide.trailingAnchor),
            allocationsEmptyStateView.heightAnchor.constraint(equalToConstant: Metrics.tableEmptyViewHeight),

            allocationsEmptyStateIconImageView.leadingAnchor.constraint(
                equalTo: allocationsEmptyStateView.leadingAnchor, constant: Metrics.spacing5),
            allocationsEmptyStateIconImageView.centerYAnchor.constraint(equalTo: allocationsEmptyStateView.centerYAnchor),
            allocationsEmptyStateIconImageView.heightAnchor.constraint(equalToConstant: Metrics.spacing8),
            allocationsEmptyStateIconImageView.widthAnchor.constraint(equalToConstant: Metrics.spacing8),

            allocationsEmptyStateDescriptionLabel.leadingAnchor.constraint(
                equalTo: allocationsEmptyStateIconImageView.trailingAnchor, constant: Metrics.spacing5),
            allocationsEmptyStateDescriptionLabel.trailingAnchor.constraint(
                equalTo: allocationsEmptyStateView.trailingAnchor, constant: -Metrics.spacing4),
            allocationsEmptyStateDescriptionLabel.centerYAnchor.constraint(equalTo: allocationsEmptyStateView.centerYAnchor),
        ])

        tagStripHeightConstraint = allocationTagStripView.heightAnchor.constraint(equalToConstant: 0)
        tagStripHeightConstraint?.isActive = true
    }
    
    func configure(with model: MonthBudgetCardType, transactions: [Transaction]) {
        monthCard.configure(data: model)
        self.transactions = transactions
        self.currentMonthAnchor = model.date.monthAnchor
        
        // Reset table view to a clean state before reloading
        transactionTableView.setContentOffset(.zero, animated: false)
        transactionTableView.isUserInteractionEnabled = true
        transactionTableView.contentInset = .zero
        transactionTableView.scrollIndicatorInsets = .zero
        
        // Reset height constraint to force fresh calculation
        tableHeightConstraint?.isActive = false
        tableHeightConstraint = nil
        
        // Reload data
        transactionTableView.reloadData()
        
        // Update UI elements
        self.transactionNumberLabel.text = "\(transactions.count)"
        if transactions.isEmpty {
            transactionTableView.isHidden = true
            emptyStateView.isHidden = false
        } else {
            transactionTableView.isHidden = false
            emptyStateView.isHidden = true
        }
        
        // Force layout to get accurate card measurements first
        setNeedsLayout()
        layoutIfNeeded()

        // Set fixed height constraint based on the card's natural size
        // This must happen before calculating table height
        updateMonthCardMinHeight()

        // Now update table height with the correct available space
        updateTableHeight(txsCount: transactions.count)

        // A wide screen keeps the budget card on screen, so fill it for this month too.
        if isWideLayout { applyCardFaces() }

        // Ensure scroll state is recalculated after table view has fully laid out
        // This fixes timing issues where scroll gets locked after adding transactions
        DispatchQueue.main.async { [weak self] in
            guard let self = self, !self.getDisplayedTransactions().isEmpty else { return }
            self.updateTableHeight(txsCount: self.getDisplayedTransactions().count)
        }
    }
    
    private func updateMonthCardMinHeight() {
        guard monthCard.bounds.width > 0 else { return }
        // The open Duo stretches the card to the column's height instead.
        if usesOneCard {
            monthCardHeightConstraint?.isActive = false
            return
        }
        if let fixed = monthCardHeightConstraint, !fixed.isActive { fixed.isActive = true }

        // Calculate height only once and store it
        if originalMonthCardHeight == 0 {
            // Force the card to layout to get accurate measurements
            monthCard.setNeedsLayout()
            monthCard.layoutIfNeeded()

            let targetSize = CGSize(
                width: monthCard.bounds.width, height: UIView.layoutFittingExpandedSize.height)
            let cardHeight = monthCard.systemLayoutSizeFitting(
                targetSize,
                withHorizontalFittingPriority: .required,
                verticalFittingPriority: .fittingSizeLevel
            ).height

            guard cardHeight > 0 else { return }
            originalMonthCardHeight = cardHeight
        }

        // Create or update constraint to use the stored original height
        if monthCardHeightConstraint == nil {
            monthCardHeightConstraint = monthCard.heightAnchor.constraint(equalToConstant: originalMonthCardHeight)
            monthCardHeightConstraint?.priority = .required
            monthCardHeightConstraint?.isActive = true
        } else {
            // Always force the constraint back to original height
            monthCardHeightConstraint?.constant = originalMonthCardHeight
        }
    }
    
    func updateTableHeight(txsCount: Int) {
        let contentHeight = transactionsContentHeight(txsCount)
        
        // Calculate available space dynamically based on the cell's height
        let availableHeight = isWideLayout
            ? calculateAvailableHeightForTable()
            : roomAboveTabBar(for: transactionTableView) ?? calculateAvailableHeightForTable()
        let maxTableHeight = max(0, availableHeight)  // Ensure non-negative
        let finalHeight = min(contentHeight, maxTableHeight)
        
        if tableHeightConstraint == nil {
            tableHeightConstraint = transactionTableView.heightAnchor.constraint(
                equalToConstant: finalHeight)
            tableHeightConstraint?.priority = .required
            tableHeightConstraint?.isActive = true
        } else {
            tableHeightConstraint?.constant = finalHeight
        }
        
        applyAddButtonClearance(to: transactionTableView, contentHeight: contentHeight, height: maxTableHeight)
        transactionTableView.showsVerticalScrollIndicator = false
        
        layoutIfNeeded()
        scheduleShortListCheck()
    }

    /// After the list or the layout changed: open a folded card if the list is now short.
    private func scheduleShortListCheck() {
        guard isCardCollapsed, !shortListCheckPending else { return }
        shortListCheckPending = true
        DispatchQueue.main.async { [weak self] in
            self?.shortListCheckPending = false
            self?.unfoldIfListFits()
        }
    }
    
    /// Wide layout: the right column holds both lists, transactions on top and budget categories
    /// below, from the top of the card stack down to just above the floating + button. They share
    /// the height half and half. Each gets at least 100 pt.
    private func wideListHeights() -> (transactions: CGFloat, allocations: CGFloat) {
        let cellHeight = contentView.bounds.height > 0 ? contentView.bounds.height : bounds.height
        if usesOneCard {
            // One list at a time, from the top of the column down to the card's bottom (16 pt above
            // the page's bottom), so both columns end on one line.
            let transactions = cellHeight
                - (Metrics.spacing4 + Metrics.inputHeight + Metrics.spacing3 + Metrics.spacing11)
                - Metrics.spacing4
            let allocations = cellHeight
                - (Metrics.spacing4 + Metrics.spacing11 + (tagStripHeightConstraint?.constant ?? 0))
                - Metrics.spacing4
            return (max(100, transactions), max(100, allocations))
        }
        let fixed =
            Metrics.spacing4  // top
            + Metrics.inputHeight + Metrics.spacing3  // search
            + Metrics.spacing11  // transactions header
            + Metrics.spacing4  // gap between the lists
            + Metrics.spacing11 + (tagStripHeightConstraint?.constant ?? 0)  // categories header + chips
            + Metrics.spacing4 + 10  // bottom padding
            + (plusInRail ? 0 : Metrics.addButtonSize + Metrics.spacing6)  // the floating + button
        let shared = max(200, cellHeight - fixed)
        var half = max(100, (shared / 2).rounded(.down))
        // When the left column ends lower than the lists (the open iPhone Duo: month card and budget
        // card only), the lists grow so their bottom meets the budget card's bottom; the + button
        // then floats over the list, as on iPhone. Worked out from the last layout's frames: the
        // categories list starts at (its top - transactions height + T), so both lists at height h
        // end at cardBottom when h = (cardBottom - its top + transactions height) / 2. Never shrinks.
        // Where the card's bottom sits with the left column scrolled to the top, so scrolling that
        // column never changes the lists' height.
        let leftScroll = leftColumnScroll.contentOffset.y + leftColumnScroll.adjustedContentInset.top
        let cardBottom = budgetCard.isHidden
            ? 0 : budgetCard.convert(budgetCard.bounds, to: contentView).maxY + leftScroll
        let listTop = allocationsTableView.convert(allocationsTableView.bounds, to: contentView).minY
        if cardBottom > 0, cardBottom <= cellHeight, !transactionTableView.isHidden,
           !allocationsTableView.isHidden, listTop > 0 {
            let meetCard = (cardBottom - listTop + transactionTableView.bounds.height) / 2
            half = max(half, meetCard.rounded(.down))
        }
        return (half, half)
    }

    private func calculateAvailableHeightForTable() -> CGFloat {
        // Get the cell's available height (use contentView for collection view cells)
        let cellHeight = contentView.bounds.height > 0 ? contentView.bounds.height : bounds.height
        guard cellHeight > 0 else {
            // Fallback to default if bounds not set yet
            return Metrics.transactionsTableHeight
        }
        
        // Calculate all fixed-height components and spacing
        let topPadding = Metrics.spacing4
        // Use the constraint value if available, otherwise use bounds (but prefer constraint)
        let monthCardHeight: CGFloat
        if let constraintHeight = monthCardHeightConstraint?.constant, constraintHeight > 0 {
            monthCardHeight = constraintHeight
        } else if monthCard.bounds.height > 0 {
            monthCardHeight = monthCard.bounds.height
        } else {
            // If card height not set yet, use a conservative estimate
            // This should rarely happen, but prevents crashes
            return Metrics.transactionsTableHeight
        }
        let spacingAfterCard = Metrics.spacing4
        let searchContainerHeight = isSearchOpen ? Metrics.inputHeight : 0
        let spacingAfterSearch = isSearchOpen ? Metrics.spacing3 : 0
        let tableHeaderHeight = Metrics.spacing11
        let bottomPadding = Metrics.spacing4
        
        // Sum of all fixed components. In the wide layout the card is in the other column, so the
        // list column starts at the top and may use the whole height.
        let cardBlockHeight =
            isWideLayout ? 0 : (isCardCollapsed ? Self.collapsedBarHeight : monthCardHeight) + spacingAfterCard
        let fixedComponentsHeight =
        topPadding + cardBlockHeight + searchContainerHeight + spacingAfterSearch
        + tableHeaderHeight + bottomPadding
        
        // Available height for table is total height minus fixed components, and minus the part the
        // floating tab bar covers: the list card ends above the bar, its bottom edge in view (Arthur).
        let availableHeight = cellHeight - fixedComponentsHeight - tabBarReserve()
        if isWideLayout { return wideListHeights().transactions }
        
        // Return the available height, but ensure it's at least 0 and not more than the default max
        // Use a minimum of 100 to ensure at least one row can be shown
        // Add a small buffer (10 points) to ensure we don't compress the card
        // iPhone keeps its 250 pt cap. An iPad window in the phone layout (narrow Split View or a
        // resized window) is far taller than a phone, so there the list fills down to the bottom.
        if traitCollection.userInterfaceIdiom == .pad || isCardCollapsed || fillsListToBottom {
            return max(100, availableHeight - 10)
        }
        return max(100, min(availableHeight - 10, Metrics.transactionsTableHeight))
    }
    
    /// The open Duo in portrait: its header is short (see `AppNavigationController`), so the page has
    /// room and the list runs down to the bottom (Arthur), like an iPad window in the phone layout.
    /// Every iPhone keeps its cap.
    private var fillsListToBottom: Bool {
        (window?.cornerCapsuleWidth ?? 0) > 0
    }

    func toggleEmptyState(_ show: Bool) {
        transactionTableView.isHidden = show
        emptyStateView.isHidden = !show
    }
    
    // MARK: - Public Methods for Refresh
    
    /// Updates the transaction count and empty state without reconfiguring the month card
    func updateTransactionCount(_ count: Int) {
        transactionNumberLabel.text = "\(count)"
        toggleEmptyState(count == 0)
    }
    
    /// Updates the transactions array and reloads the table view
    func updateTransactions(_ newTransactions: [Transaction]) {
        transactions = newTransactions
        searchIndex = nil
        applyFilters()

        // Force recalculate scroll state after layout completes
        // This fixes timing issues where isScrollEnabled gets incorrectly set during batch updates
        DispatchQueue.main.async { [weak self] in
            self?.recalculateScrollState()
        }
    }

    /// Forces recalculation of scroll state for the transaction table
    /// Call this after batch updates to ensure scroll is properly enabled/disabled
    func recalculateScrollState() {
        guard !isShowingBudgetView, !getDisplayedTransactions().isEmpty else { return }

        // Force layout to get accurate measurements
        setNeedsLayout()
        layoutIfNeeded()

        let contentHeight = transactionsContentHeight(getDisplayedTransactions().count)

        let availableHeight = isWideLayout
            ? calculateAvailableHeightForTable()
            : roomAboveTabBar(for: transactionTableView) ?? calculateAvailableHeightForTable()
        let maxTableHeight = max(0, availableHeight)

        // Update height constraint
        let finalHeight = min(contentHeight, maxTableHeight)
        if let constraint = tableHeightConstraint {
            constraint.constant = finalHeight
        }

        // Recalculate scroll enabled state
        transactionTableView.isScrollEnabled = (contentHeight > maxTableHeight)
        transactionTableView.isUserInteractionEnabled = true
    }
    
    /// Clears the search input and resets all filters
    func clearSearch() {
        searchInput.text = ""
        currentFilters.clear()
        isSearchActive = false
        monthCard.clearFilteredState()
        updateClearButtonVisibility()
        applyFilters()
    }
    
    /// Returns the current displayed transactions (filtered or all)
    func getDisplayedTransactions() -> [Transaction] {
        return isSearchActive ? filteredTransactions : transactions
    }

    /// The list's sections: a search has up to two, each with its heading; a month has one without.
    var listParts: [(heading: String?, rows: [Transaction])] {
        guard let searchResult else { return [(heading: nil, rows: getDisplayedTransactions())] }
        return searchResult.parts.map { (heading: $0.heading, rows: $0.rows) }
    }

    private func transactionsContentHeight(_ count: Int) -> CGFloat {
        CGFloat(count) * 67 + CGFloat(max(0, count - 1))
            + CGFloat(searchResult?.parts.count ?? 0) * SearchHeading.height
    }
    
    // MARK: - Search Handling
    
    @objc private func searchTextChanged() {
        let searchText = (searchInput.text ?? "").searchText
        updateClearButtonVisibility()
        applyFilters()
        // Each letter makes a new list, and it starts at its top.
        transactionTableView.setContentOffset(
            CGPoint(x: 0, y: -transactionTableView.adjustedContentInset.top), animated: false)
        searchDelegate?.monthCarouselCell(self, didChangeSearchText: searchText)
    }
    
    @objc private func clearButtonTapped() {
        searchInput.text = ""
        searchInput.textField.resignFirstResponder()
        updateClearButtonVisibility()
        searchTextChanged()
    }
    
    private func updateClearButtonVisibility() {
        let hasText =
        !(searchInput.text?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        searchInput.textField.rightViewMode = hasText ? .always : .never
    }
    
    @objc private func filterButtonTapped() {
        searchDelegate?.monthCarouselCellDidTapFilter(self)
    }
    
    func applyFilters(_ filters: TransactionFilters? = nil) {
        if let filters = filters {
            currentFilters = filters
        }
        
        let searchText = (searchInput.text ?? "").searchText
        isSearchActive = !searchText.isEmpty || !currentFilters.isEmpty

        if searchText.isEmpty {
            searchIndex = nil
            searchResult = nil
            filteredTransactions = transactions.filter { passesFilters($0, days: true) }
        } else {
            let index = searchIndex ?? SearchIndex(allMonthsSource?() ?? transactions)
            searchIndex = index
            // The day range belongs to the month on screen, so a search in every month leaves it out.
            let result = index.search(searchText) { passesFilters($0, days: false) }
            searchResult = result
            filteredTransactions = result.rows
        }
        emptyStateDescriptionLabel.text =
            (searchText.isEmpty ? "transactions.emptyState.description" : "search.nothingFound").localized

        updateFilterButtonAppearance()
        updateMonthCardFilterState()
        transactionTableView.reloadData()
        updateTransactionCount(filteredTransactions.count)
        updateTableHeight(txsCount: filteredTransactions.count)
    }

    private func passesFilters(_ transaction: Transaction, days: Bool) -> Bool {
        // Category filter
        let matchesCategory: Bool
        if currentFilters.categories.isEmpty {
            matchesCategory = true
        } else if currentFilters.categories.contains(.creditCard) {
            // Credit Card filter: show individual CC transactions, not statement synthetics
            let matchesCreditCard = transaction.creditCardId != nil && transaction.isCreditCardStatement != true
            let otherCategories = currentFilters.categories.subtracting([.creditCard])
            matchesCategory = matchesCreditCard || (!otherCategories.isEmpty && otherCategories.contains(transaction.category))
        } else {
            matchesCategory = currentFilters.categories.contains(transaction.category)
        }
        
        // Type filter
        let matchesType =
        currentFilters.types.isEmpty || currentFilters.types.contains(transaction.type)
        
        // Mode filter
        let matchesMode =
        currentFilters.modes.isEmpty || currentFilters.modes.contains(transaction.mode)
        
        // Day range filter (supports inverted ranges)
        let matchesDayRange: Bool
        if days, let startDay = currentFilters.startDay, let endDay = currentFilters.endDay {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = TimeZone.current
            let transactionDay = calendar.component(.day, from: transaction.date)
            
            if startDay > endDay {
                // Inverted range: match days from startDay to end of month OR from start of month to endDay
                // Example: startDay=20, endDay=13 matches days 1-13 and 20-31
                matchesDayRange = (transactionDay >= startDay) || (transactionDay <= endDay)
            } else {
                // Normal range: match days from startDay to endDay
                matchesDayRange = transactionDay >= startDay && transactionDay <= endDay
            }
        } else {
            matchesDayRange = true  // No day filter applied
        }
        
        return matchesCategory && matchesType && matchesMode && matchesDayRange
    }
    
    private func updateMonthCardFilterState() {
        if isSearchActive {
            // Calculate sum of filtered transactions
            // Expenses are negative, income is positive
            // A search adds up only what is done: the next one of a repeat is not spent yet.
            let sum = (searchResult?.done ?? filteredTransactions).reduce(0) { result, transaction in
                if transaction.type == .expense {
                    return result - transaction.amount
                } else {
                    return result + transaction.amount
                }
            }
            monthCard.updateFilteredState(isActive: true, sum: sum, isSearch: searchResult != nil)
        } else {
            monthCard.clearFilteredState()
        }
        refreshCollapsedBar()
    }
    
    private func updateFilterButtonAppearance() {
        if currentFilters.isEmpty {
            // Inactive state - gray background with border
            filterButton.backgroundColor = .clear
            filterButton.tintColor = Colors.gray600
        } else {
            // Active state - magenta filled with white icon
            filterButton.backgroundColor = Colors.mainMagenta
            filterButton.tintColor = Colors.textOnColor
        }
    }
    
    func clearFilters() {
        currentFilters.clear()
        monthCard.clearFilteredState()
        applyFilters()
    }

    /// Sets filters without applying them immediately.
    /// Use this when you need to set filters before updateTransactions() is called,
    /// since updateTransactions() calls applyFilters() internally.
    func setFiltersWithoutApplying(_ filters: TransactionFilters) {
        currentFilters = filters
    }

    private func addBordersExceptBottom(to view: UIView, color: UIColor, width: CGFloat = 1.0) {
        view.layer.sublayers?.removeAll(where: { $0.name == "customBorder" })
        
        let bounds = view.bounds
        let cornerRadius = view.layer.cornerRadius
        
        let path = UIBezierPath()
        
        path.move(to: CGPoint(x: 0, y: bounds.height))
        
        path.addLine(to: CGPoint(x: 0, y: cornerRadius))
        
        path.addArc(
            withCenter: CGPoint(x: cornerRadius, y: cornerRadius),
            radius: cornerRadius,
            startAngle: .pi,
            endAngle: 3 * .pi / 2,
            clockwise: true)
        
        path.addLine(to: CGPoint(x: bounds.width - cornerRadius, y: 0))
        
        path.addArc(
            withCenter: CGPoint(x: bounds.width - cornerRadius, y: cornerRadius),
            radius: cornerRadius,
            startAngle: 3 * .pi / 2,
            endAngle: 0,
            clockwise: true)
        
        path.addLine(to: CGPoint(x: bounds.width, y: bounds.height))
        
        let borderLayer = CAShapeLayer()
        borderLayer.name = "customBorder"
        borderLayer.path = path.cgPath
        borderLayer.fillColor = UIColor.clear.cgColor
        borderLayer.strokeColor = color.cgColor
        borderLayer.lineWidth = width
        borderLayer.frame = bounds
        
        view.layer.addSublayer(borderLayer)
    }
    
    // MARK: - Flip Methods
    
    func flipToBudgetView(allocations: [BudgetAllocation], summary: UnallocatedBudgetSummary) {
        // A wide screen shows both faces at once and has no flip: refresh both in place (with this
        // page's own ledger; the caller's data is read for the personal ledger only).
        guard !isWideLayout || usesOneCard else {
            applyCardFaces()
            return
        }
        guard !isShowingBudgetView else { return }

        // Set state BEFORE animation to prevent icon flash
        isShowingBudgetView = true
        monthCard.setShowingBudgetView(true)
        onBudgetViewStateChanged?(currentMonthAnchor, true)

        rebuildAllocationsUI(allocations: allocations, summary: summary)
        let hasContent = visibleRowCount > 0

        // Disable transaction table interaction BEFORE animation to prevent stale taps
        transactionTableView.isUserInteractionEnabled = false

        // Use flip transition
        UIView.transition(
            with: contentView,
            duration: 0.5,
            options: [.transitionFlipFromRight, .showHideTransitionViews]
        ) {
            self.monthCard.isHidden = true
            self.budgetCard.isHidden = false
            // Hide search bar and transactions table components
            self.searchContainerView.isHidden = true
            self.tableHeaderView.isHidden = true
            self.transactionTableView.isHidden = true
            self.emptyStateView.isHidden = true
            // Show allocations table components
            self.setAllocationsViewsHidden(false, hasContent: hasContent)
        } completion: { _ in
            // Enable allocation table interaction after animation completes
            self.allocationsTableView.isUserInteractionEnabled = true
        }
    }

    func flipToTransactionView() {
        // A wide screen has no flip; the phone's flip back would hide the budget card and the
        // allocations list there.
        guard !isWideLayout || usesOneCard else {
            applyCardFaces()
            return
        }
        guard isShowingBudgetView else { return }

        // Set state BEFORE animation to prevent icon flash
        isShowingBudgetView = false
        monthCard.setShowingBudgetView(false)
        onBudgetViewStateChanged?(currentMonthAnchor, false)

        let hasTransactions = !getDisplayedTransactions().isEmpty

        // Disable allocation table interaction BEFORE animation to prevent stale taps
        allocationsTableView.isUserInteractionEnabled = false

        UIView.transition(
            with: contentView,
            duration: 0.5,
            options: [.transitionFlipFromLeft, .showHideTransitionViews]
        ) {
            self.monthCard.isHidden = false
            self.budgetCard.isHidden = true
            // Show search bar and transactions table components
            self.searchContainerView.isHidden = false
            self.tableHeaderView.isHidden = false
            self.transactionTableView.isHidden = !hasTransactions
            self.emptyStateView.isHidden = hasTransactions
            // Hide allocations table components
            self.setAllocationsViewsHidden(true, hasContent: false)
        } completion: { _ in
            // Enable transaction table interaction after animation completes
            self.transactionTableView.isUserInteractionEnabled = true
        }
    }

    /// Restores budget view state without animation (for when returning from navigation)
    func restoreBudgetViewState(allocations: [BudgetAllocation], summary: UnallocatedBudgetSummary) {
        // The dashboard remembers the phone's budget face across months and screens (coming back
        // from Budget History, the tag screens, or after an allocation change). On a wide screen there
        // is no face to restore: applying the phone's budget face here hid the month card and the
        // transactions. Refresh both in place instead, with this page's own ledger.
        guard !isWideLayout || usesOneCard else {
            applyCardFaces()
            return
        }
        guard !isShowingBudgetView else { return }

        isShowingBudgetView = true
        monthCard.setShowingBudgetView(true)

        // Reset scroll position and state before reloading
        allocationsTableView.setContentOffset(.zero, animated: false)
        allocationsTableView.contentInset = .zero
        allocationsTableView.scrollIndicatorInsets = .zero

        rebuildAllocationsUI(allocations: allocations, summary: summary)

        // Set state directly without animation
        monthCard.isHidden = true
        budgetCard.isHidden = false
        searchContainerView.isHidden = true
        tableHeaderView.isHidden = true
        transactionTableView.isHidden = true
        emptyStateView.isHidden = true
        setAllocationsViewsHidden(false, hasContent: visibleRowCount > 0)

        // Ensure correct user interaction state for budget view
        transactionTableView.isUserInteractionEnabled = false
        allocationsTableView.isUserInteractionEnabled = true
    }

    /// Refreshes budget view data while staying in budget view (for pull-to-refresh)
    func refreshBudgetView(allocations: [BudgetAllocation], summary: UnallocatedBudgetSummary) {
        guard isShowingBudgetView else { return }

        // Reset scroll position and state before reloading
        allocationsTableView.setContentOffset(.zero, animated: false)
        allocationsTableView.contentInset = .zero
        allocationsTableView.scrollIndicatorInsets = .zero

        rebuildAllocationsUI(allocations: allocations, summary: summary)

        // Ensure correct user interaction state
        transactionTableView.isUserInteractionEnabled = false
        allocationsTableView.isUserInteractionEnabled = true
    }

    private func updateAllocationsTableHeight(count: Int) {
        let rowHeight: CGFloat = 68  // AllocationCell height with new layout
        let separatorHeight = CGFloat(max(0, count - 1)) * 1.0
        let contentHeight = CGFloat(count) * rowHeight + separatorHeight

        let availableHeight = isWideLayout
            ? calculateAvailableHeightForAllocationsTable()
            : roomAboveTabBar(for: allocationsTableView) ?? calculateAvailableHeightForAllocationsTable()
        let maxTableHeight = max(0, availableHeight)
        let finalHeight = min(contentHeight, maxTableHeight)

        if allocationsTableHeightConstraint == nil {
            allocationsTableHeightConstraint = allocationsTableView.heightAnchor.constraint(
                equalToConstant: finalHeight)
            allocationsTableHeightConstraint?.priority = .required
            allocationsTableHeightConstraint?.isActive = true
        } else {
            allocationsTableHeightConstraint?.constant = finalHeight
        }

        applyAddButtonClearance(to: allocationsTableView, contentHeight: contentHeight, height: maxTableHeight)
        allocationsTableView.showsVerticalScrollIndicator = false
        scheduleShortListCheck()
    }

    /// Where a list runs down behind the floating + button (the iPhone Duo, closed or open), it gets
    /// room at its end, so its last row can scroll up above the +. An iPhone's list ends above the +,
    /// and an iPad's + sits below its lists, so they keep no extra room.
    /// With the side rail (iPad, open Duo) the + stands in the rail, beside the lists, never over them.
    private var plusInRail: Bool {
        FinovaTabBar.usesRail(windowWidth: window?.bounds.width ?? 0)
    }

    private var listRunsUnderAddButton: Bool {
        collapsesCardOnScroll || usesOneCard || fillsListToBottom
    }

    /// Room at a long list's end so its last row can scroll clear of the + (see below).
    private func addButtonClearance() -> CGFloat {
        // The list already ends above the floating tab bar (see `tabBarReserve`). Only the + button
        // can still sit over its end.
        if plusInRail { return Metrics.spacing4 }
        let underTabs = !isWideLayout && tabBarOverlap() > 0
        return underTabs
            ? Self.tabBarTuckInset
            : (listRunsUnderAddButton ? Metrics.addButtonSize + Metrics.spacing6 : 0)
    }

    private func applyAddButtonClearance(to table: UITableView, contentHeight: CGFloat, height: CGFloat) {
        let clearance = addButtonClearance()
        let scrolls = contentHeight + clearance > height
        table.isScrollEnabled = scrolls
        let bottom = scrolls ? clearance : 0
        if table === transactionTableView { transactionsRestingBottomInset = bottom }
        if table.contentInset.bottom != bottom { table.contentInset.bottom = bottom }
    }

    /// Arthur (rule A): the list card ends a few points BELOW the top edge of the bottom tabs, so the
    /// tabs cover a thin strip of it. The bar view's top edge is the top of the +; the tab pill starts
    /// `pillInset` lower. The list ends `Metrics.spacing1` below the pill's top.
    private static let pillInset = (FinovaTabBar.height - FinovaTabBar.barHeight) / 2
    private static let tuckBelowBarTop = pillInset + Metrics.spacing1
    /// Room at the list's end so its last row scrolls up to `Metrics.spacing1` above the +.
    private static let tabBarTuckInset = tuckBelowBarTop + Metrics.spacing1

    /// The height a list leaves free at the page's end (the fallback sum, before the first layout).
    /// The page already keeps `Metrics.spacing4` free below the list, so that part is taken back.
    private func tabBarReserve() -> CGFloat {
        guard !isWideLayout else { return 0 }
        let overlap = tabBarOverlap()
        return overlap > 0 ? max(0, overlap - Self.tuckBelowBarTop - Metrics.spacing4) : 0
    }

    /// The room a list has from its real top edge down to just under the top of the tab pill, read
    /// from the laid-out frames at run time, so it fits every device with bottom tabs. The height
    /// sums above only guess the layout and missed by about 10 pt, so they are the fallback before
    /// the first layout. nil where there is no floating tab bar (wide layout).
    private func roomAboveTabBar(for table: UITableView) -> CGFloat? {
        guard !isWideLayout, let window, table.window != nil,
              let bar = Self.findTabBar(in: window), !bar.isHidden, bar.alpha > 0 else { return nil }
        // A card height changed in this pass (the budget card is taller than the balance card) moves
        // the list down only at the next layout: lay the page out first, so the list's top is current.
        contentView.layoutIfNeeded()
        let barTop = bar.convert(bar.bounds, to: window).minY
        let listTop = table.convert(table.bounds, to: window).minY - pageShiftDown()
        return max(0, barTop + Self.tuckBelowBarTop - listTop)
    }

    /// How far a pull-to-refresh has moved this page down from its resting place. While the refresh
    /// runs the month pages sit about 60 pt lower, and a list measured then came out that much
    /// shorter and stayed so after the refresh (Arthur, 2026-12-13). Measures use the resting place.
    private func pageShiftDown() -> CGFloat {
        var view = superview
        while let current = view, !(current is UICollectionView) { view = current.superview }
        guard let carousel = view as? UICollectionView else { return 0 }
        let restingOffset = -(carousel.contentInset.top + carousel.safeAreaInsets.top)
        return max(0, restingOffset - carousel.contentOffset.y)
    }

    /// How far the floating tab bar reaches up over this page, in points (0 where there is none).
    private func tabBarOverlap() -> CGFloat {
        guard let window, let bar = Self.findTabBar(in: window), !bar.isHidden, bar.alpha > 0 else { return 0 }
        let barTop = bar.convert(bar.bounds, to: window).minY
        let pageBottom = contentView.convert(contentView.bounds, to: window).maxY - pageShiftDown()
        return max(0, pageBottom - barTop)
    }

    private static func findTabBar(in view: UIView) -> FinovaTabBar? {
        if let bar = view as? FinovaTabBar { return bar }
        for sub in view.subviews { if let bar = findTabBar(in: sub) { return bar } }
        return nil
    }

    private func calculateAvailableHeightForAllocationsTable() -> CGFloat {
        let cellHeight = contentView.bounds.height > 0 ? contentView.bounds.height : bounds.height
        guard cellHeight > 0 else {
            return Metrics.transactionsTableHeight
        }

        // Calculate components - NO search bar for allocations view
        let topPadding = Metrics.spacing4
        // Use budget card height (it sizes itself)
        let budgetCardHeight = budgetCard.bounds.height > 0 ? budgetCard.bounds.height : 220
        let spacingAfterCard = Metrics.spacing4
        // The chip strip sits between the header and the table, so its height is part of what the
        // table does NOT get. Omitting it makes the table 44pt too tall - and the clamp below absorbs
        // that on tall devices, so it passes casual testing and then clips rows on a small one.
        let tableHeaderHeight = Metrics.spacing11 + (tagStripHeightConstraint?.constant ?? 0)
        let bottomPadding = Metrics.spacing4

        let cardBlockHeight =
            isWideLayout ? 0 : (isCardCollapsed ? Self.collapsedBarHeight : budgetCardHeight) + spacingAfterCard
        let fixedComponentsHeight = topPadding + cardBlockHeight + tableHeaderHeight + bottomPadding

        let availableHeight = cellHeight - fixedComponentsHeight - tabBarReserve()
        if isWideLayout { return wideListHeights().allocations }
        if isCardCollapsed || fillsListToBottom { return max(100, availableHeight - 10) }

        return max(100, min(availableHeight - 10, Metrics.transactionsTableHeight + 100))
    }
    
    /// The phone layout's card constraints: the month card full width at the top, the budget card
    /// over it (the two flip), the lists below. Built fresh each time, because moving the cards into
    /// the wide column removes every constraint that touched them.
    private func makePhoneCardConstraints() -> [NSLayoutConstraint] {
        let searchTop = searchContainerView.topAnchor.constraint(
            equalTo: monthCard.bottomAnchor, constant: Metrics.spacing4)
        let allocationsTop = allocationsTableHeaderView.topAnchor.constraint(
            equalTo: budgetCard.bottomAnchor, constant: Metrics.spacing4)
        // Kept so a short screen can fold the card (`setCardCollapsed`).
        searchTopToCard = searchTop
        allocationsTopToCard = allocationsTop
        // The card's right edge moves in on the closed iPhone Duo (`keepCardButtonsInSafeArea`); the
        // lists keep the full width, so they hang off the page margin, not off the card.
        let cardTrailing = monthCard.trailingAnchor.constraint(
            equalTo: contentView.trailingAnchor, constant: -(Metrics.spacing4 + cardTrailingInset))
        monthCardPhoneTrailing = cardTrailing
        return [
            monthCard.topAnchor.constraint(equalTo: contentView.topAnchor, constant: Metrics.spacing4),
            monthCard.leadingAnchor.constraint(
                equalTo: contentView.leadingAnchor, constant: Metrics.spacing4),
            cardTrailing,
            budgetCard.topAnchor.constraint(equalTo: monthCard.topAnchor),
            budgetCard.leadingAnchor.constraint(equalTo: monthCard.leadingAnchor),
            budgetCard.trailingAnchor.constraint(equalTo: monthCard.trailingAnchor),
            listColumnGuide.leadingAnchor.constraint(equalTo: monthCard.leadingAnchor),
            listColumnGuide.trailingAnchor.constraint(
                equalTo: contentView.trailingAnchor, constant: -Metrics.spacing4),
            searchTop,
            allocationsTop,
        ]
    }

    /// Switches between the phone and the wide layout. A no-op unless the width crosses
    /// `LayoutMetrics.wideMinWidth`, which no iPhone does.
    private func applyLayoutMode(forWidth width: CGFloat) {
        guard width > 0 else { return }
        let wide = LayoutMetrics.isWide(width)
        guard wide != isWideLayout else { return }
        isWideLayout = wide
        if wide {
            NSLayoutConstraint.deactivate(compactConstraints)
            // Into the scrolling left column, in reading order.
            for card in [monthCard, budgetCard, historyPreview] as [UIView] {
                card.removeFromSuperview()
                leftColumnStack.addArrangedSubview(card)
            }
            leftColumnScroll.isHidden = false
            NSLayoutConstraint.activate(wideConstraints)
        } else {
            NSLayoutConstraint.deactivate(wideConstraints)
            NSLayoutConstraint.deactivate(allocationsBelowTransactionsConstraints)
            NSLayoutConstraint.deactivate(oneCardConstraints)
            monthCard.setFillsHeight(false)
            budgetCard.setFillsHeight(false)
            for card in [monthCard, budgetCard, historyPreview] as [UIView] {
                card.removeFromSuperview()
            }
            leftColumnScroll.isHidden = true
            // Back where the phone layout has them: the month card first, the budget card over it.
            contentView.addSubview(monthCard)
            contentView.addSubview(budgetCard)
            compactConstraints = makePhoneCardConstraints()
            NSLayoutConstraint.activate(compactConstraints)
            // The slim bar is pinned to the month card. Moving the card into the wide column removed
            // those pins, so after the Duo was opened and closed the folded bar kept an old frame: at
            // the left edge and too short. Pin it to the card again.
            NSLayoutConstraint.activate(collapsedBarPins)
        }
        applyCardFaces()
    }

    /// On the open Duo both lists reach the bottom of the page, under the + button in the corner. A
    /// clear footer lets the last row scroll up above the button. The iPad's lists already end above
    /// the button, and a phone's list does not reach it, so they get no footer.
    private func keepLastRowsClearOfAddButton() {
        let height: CGFloat = usesOneCard && !plusInRail ? Metrics.addButtonSize + Metrics.spacing4 : 0
        for table in [transactionTableView, allocationsTableView] {
            if height == 0 {
                if table.tableFooterView?.tag == Self.addButtonFooterTag { table.tableFooterView = nil }
                continue
            }
            guard table.tableFooterView == nil || table.tableFooterView?.tag == Self.addButtonFooterTag
            else { continue }
            let footer = UIView(frame: CGRect(x: 0, y: 0, width: table.bounds.width, height: height))
            footer.tag = Self.addButtonFooterTag
            footer.backgroundColor = .clear
            table.tableFooterView = footer
        }
    }

    private static let addButtonFooterTag = 0x5F00

    /// Which card faces show. A phone shows one card and flips between them. A wide screen shows the
    /// month card and the budget card together (the transactions stay on the right) and hides both
    /// flip buttons.
    private func applyCardFaces() {
        let bothCards = isWideLayout && !usesOneCard
        monthCard.setFlipControlHidden(bothCards || hidesAllocationsFace)
        budgetCard.setFlipBackHidden(bothCards)
        budgetCard.setHeaderCollapsed(bothCards)
        if isWideLayout {
            NSLayoutConstraint.deactivate(usesOneCard ? allocationsBelowTransactionsConstraints : oneCardConstraints)
            NSLayoutConstraint.activate(usesOneCard ? oneCardConstraints : allocationsBelowTransactionsConstraints)
            monthCard.setFillsHeight(usesOneCard)
            budgetCard.setFillsHeight(usesOneCard)
        }
        keepLastRowsClearOfAddButton()
        if usesOneCard {
            // The phone's fixed card height would fight the column-height one.
            monthCardHeightConstraint?.isActive = false
            applyOneCardFace()
            return
        }
        guard isWideLayout else {
            historyPreviewHasData = false
            historyPreview.isHidden = true
            budgetCard.isHidden = !isShowingBudgetView
            if !isShowingBudgetView {
                setAllocationsViewsHidden(true, hasContent: false)
            }
            return
        }
        if isShowingBudgetView {
            // Coming from a phone-width layout that was on the budget face: go back to transactions.
            isShowingBudgetView = false
            monthCard.setShowingBudgetView(false)
            onBudgetViewStateChanged?(currentMonthAnchor, false)
            searchContainerView.isHidden = false
            tableHeaderView.isHidden = false
            transactionTableView.isHidden = getDisplayedTransactions().isEmpty
            emptyStateView.isHidden = !getDisplayedTransactions().isEmpty
            transactionTableView.isUserInteractionEnabled = true
        }
        monthCard.isHidden = false
        budgetCard.isHidden = false
        allocationsTableView.isUserInteractionEnabled = true
        if currentMonthAnchor > 0 {
            rebuildAllocationsUI()
        }
        setAllocationsViewsHidden(false, hasContent: visibleRowCount > 0)
        configureHistoryPreview()
    }

    /// Open iPhone Duo: the card the user picked on the left (the month card unless flipped) and its
    /// own list on the right - the transactions with the search bar, or the budget categories. No
    /// history card: the card header keeps its history button. The flip works like a phone's.
    private func applyOneCardFace() {
        historyPreviewHasData = false
        historyPreview.isHidden = true
        let budgetFace = isShowingBudgetView
        monthCard.setShowingBudgetView(budgetFace)
        monthCard.isHidden = budgetFace
        budgetCard.isHidden = !budgetFace
        searchContainerView.isHidden = budgetFace
        tableHeaderView.isHidden = budgetFace
        transactionTableView.isHidden = budgetFace || getDisplayedTransactions().isEmpty
        emptyStateView.isHidden = budgetFace || !getDisplayedTransactions().isEmpty
        transactionTableView.isUserInteractionEnabled = !budgetFace
        allocationsTableView.isUserInteractionEnabled = budgetFace
        if budgetFace {
            if currentMonthAnchor > 0 { rebuildAllocationsUI() }
            setAllocationsViewsHidden(false, hasContent: visibleRowCount > 0)
        } else {
            setAllocationsViewsHidden(true, hasContent: false)
        }
    }

    /// Fills the history preview with the twelve months up to the month on screen (the wide left
    /// column has room for a year, a taller chart and the insight tiles). The whole-month
    /// series comes from `WholeMonthHistoryCache` (one background read per ledger, reused across month
    /// pages), so drawing a page only slices it. Hidden for a month with no recorded history yet - a
    /// future month - and when there is nothing to chart.
    private func configureHistoryPreview() {
        historyPreviewHasData = false
        historyPreview.isHidden = true
        let anchor = currentMonthAnchor
        guard anchor > 0, allocationsSource == nil else { return }
        WholeMonthHistoryCache.shared.series(for: ledgerScope) { [weak self] series in
                guard let self, self.isWideLayout, self.currentMonthAnchor == anchor else { return }
            guard let end = series.months.firstIndex(where: { $0.monthAnchor == anchor }) else { return }
            let months = BudgetHistorySeries(
                filter: series.filter, months: Array(series.months.prefix(through: end).suffix(12))
            ).trimmingLeadingEmptyMonths()
            guard !months.months.isEmpty, !months.isEmpty else { return }
            self.historyPreview.configure(
                series: months, selectedAnchor: anchor, isValuesHidden: ValueMask.isActive,
                isExpanded: true)
            self.historyPreviewHasData = true
            self.setNeedsLayout()
        }
    }

    /// The preview shows on a wide screen when it has a series. The left column scrolls, so there is
    /// no space check. The Budgets tab is the way into the history everywhere; on a wide screen this
    /// card is a second one, opening that tab on the card's month.
    private func updateHistoryPreviewFit() {
        let showsPreview = isWideLayout && !usesOneCard && historyPreviewHasData
        historyPreview.isHidden = !showsPreview
    }


    /// Keeps the cards' top-right buttons inside the window's safe area. The iPhone Duo's outer screen
    /// has its camera in the top-right corner (a right safe-area inset of 84 pt and no top inset), so
    /// the buttons move left of it and the card itself can sit right under the month bar. On iPhone
    /// and iPad there is no side inset in portrait: the inset stays 0 and nothing moves.
    ///
    /// The phone layout's card is 16 pt in from the screen edge and its buttons 24 pt in from the card
    /// edge, so they need only the part of the safe-area inset that is wider than those 40 pt. The
    /// two-column layout keeps the card in the left column, far from a right-side inset.
    func keepCardButtonsInSafeArea() {
        let rightInset = window?.safeAreaInsets.right ?? 0
        // Closed iPhone Duo (Arthur: "narrow the card"): the status capsule sits over the card's top
        // right corner, so the whole card ends before it, as the folded bar does. Every other screen
        // keeps the full-width card: an iPhone has no side inset, and the open Duo and the iPad put
        // the card in the left column.
        let cardInset = !isWideLayout && collapsesCardOnScroll ? max(0, rightInset - Metrics.spacing4) : 0
        if cardTrailingInset != cardInset {
            cardTrailingInset = cardInset
            monthCardPhoneTrailing?.constant = -(Metrics.spacing4 + cardInset)
        }
        // What is left of the inset after the card moved in: the header buttons step in by the part
        // wider than their own 40 pt of padding, and the folded bar ends before the capsule.
        let inset = isWideLayout ? 0 : max(0, rightInset - cardInset - Metrics.spacing4 - Metrics.spacing6)
        monthCard.setHeaderTrailingInset(inset)
        budgetCard.setHeaderTrailingInset(inset)
        // The folded bar is short enough to end before the capsule (the coordinator's check shot:
        // the capsule covered its right end), so the bar itself moves in, not only its contents.
        let barInset = isWideLayout ? 0 : max(0, rightInset - cardInset - Metrics.spacing4)
        if collapsedBarTrailing.constant != -barInset { collapsedBarTrailing.constant = -barInset }
        // The search row ends where the card and its folded bar end.
        let searchInset = isWideLayout ? 0 : cardInset + barInset
        if let searchContainerTrailing, searchContainerTrailing.constant != -searchInset {
            searchContainerTrailing.constant = -searchInset
        }
        collapsedBar.setTrailingInset(0)
    }

    override func layoutSubviews() {
        applyLayoutMode(forWidth: contentView.bounds.width)
        // The rail can come or go without a layout-mode change (the cell joins a window, the window
        // width changes): the list footer for the + follows it.
        if isWideLayout { keepLastRowsClearOfAddButton() }
        // Only the closed Duo folds the card. A card folded there (by a scroll, or by the search
        // keyboard) stayed folded when the Duo opened: the slim bar and its page-coloured cover sat
        // over the left column, which looked empty. On any screen that does not fold, open it.
        if isCardCollapsed && !foldsCardOnScroll {
            setCardCollapsed(false, animated: false)
        }
        super.layoutSubviews()
        // A list that became short (filter, delete, a turn, the Duo opening) opens a folded card.
        scheduleShortListCheck()
        updateHistoryPreviewFit()
        keepCardButtonsInSafeArea()

        // Always ensure the month card height is set/restored to original
        if monthCard.bounds.width > 0 {
            updateMonthCardMinHeight()
        }

        // Recalculate table height after layout to account for actual available space
        if monthCardHeightConstraint != nil && !isShowingBudgetView {
            let currentCount = isSearchActive ? filteredTransactions.count : transactions.count
            updateTableHeight(txsCount: currentCount)
        }

        // Update allocations table height when in budget view. Uses `visibleRowCount`, which is what
        // `numberOfRowsInSection` returns - this used to pass `currentAllocations.count`, dropping the
        // unallocated-spending rows, so a month with only off-plan spend never recomputed at all.
        if (isShowingBudgetView || isWideLayout) && visibleRowCount > 0 {
            updateAllocationsTableHeight(count: visibleRowCount)
        }
        
        transactionsNumberContainerView.layoutIfNeeded()
        
        let size = min(
            transactionsNumberContainerView.bounds.width, transactionsNumberContainerView.bounds.height)
        transactionsNumberContainerView.layer.cornerRadius = size / 2
        
        transactionsNumberContainerView.clipsToBounds = true

        tableHeaderView.layer.sublayers?.removeAll(where: { $0 is CAShapeLayer })
        tableHeaderView.layoutIfNeeded()
        addBordersExceptBottom(to: tableHeaderView, color: Colors.gray300)

        // Allocations table header rounded corners
        allocationsNumberContainerView.layoutIfNeeded()
        let allocationsSize = min(
            allocationsNumberContainerView.bounds.width, allocationsNumberContainerView.bounds.height)
        allocationsNumberContainerView.layer.cornerRadius = allocationsSize / 2
        allocationsNumberContainerView.clipsToBounds = true

        allocationsTableHeaderView.layer.sublayers?.removeAll(where: { $0 is CAShapeLayer })
        allocationsTableHeaderView.layoutIfNeeded()
        addBordersExceptBottom(to: allocationsTableHeaderView, color: Colors.gray300)

        // The strip draws its own side hairlines; nothing to do for it here.

        reportListColumnChange()
    }

    /// The dashboard centres its + button on this page's list column on the open Duo
    /// (`oneCardListColumnFrame`). After a fold and unfold, or a turn, the page switches to that layout
    /// after the dashboard has already placed the button, which then stayed in the bottom right corner.
    /// So a change of the column asks the dashboard to place the button again.
    private var lastReportedListColumnMidX: CGFloat?
    private func reportListColumnChange() {
        let midX = oneCardListColumnFrame?.midX
        guard midX != lastReportedListColumnMidX else { return }
        lastReportedListColumnMidX = midX
        superview(of: DashboardView.self)?.setNeedsLayout()
    }
    
    override func prepareForReuse() {
        super.prepareForReuse()
        foldDragStartedFolded = false
        setCardCollapsed(false, animated: false)
        monthCard.resetForReuse()

        // Reset height values to force recalculation for new content
        monthCardHeightConstraint?.isActive = false
        monthCardHeightConstraint = nil
        originalMonthCardHeight = 0

        // Reset alpha values
        monthCard.alpha = 1
        budgetCard.alpha = 1
        searchContainerView.alpha = 1
        tableHeaderView.alpha = 1
        transactionTableView.alpha = 1
        emptyStateView.alpha = 1
        allocationsTableHeaderView.alpha = 1
        allocationTagStripView.alpha = 1
        allocationsTableView.alpha = 1
        allocationsEmptyStateView.alpha = 1

        // Reset flip state - ensure all views are in transaction view state
        isShowingBudgetView = false
        monthCard.isHidden = false
        monthCard.setShowingBudgetView(false)  // Reset icon to pie chart
        budgetCard.isHidden = true
        searchContainerView.isHidden = false
        tableHeaderView.isHidden = false

        // Reset table height constraint to force recalculation
        tableHeightConstraint?.isActive = false
        tableHeightConstraint = nil

        // Reset allocations table
        allocationsTableHeightConstraint?.isActive = false
        allocationsTableHeightConstraint = nil
        currentAllocations = []
        currentUnallocatedSpending = []
        currentMissing = []
        memberRows = []

        // Cells are reused, so a filter left set here would apply to a different month - and if that
        // month has no such tag, to a list with no chip left to clear it. Same class of bug that
        // `currentFilters.clear()` below guards for the transaction face.
        selectedTagId = nil
        tagBreakdown = .empty
        visibleAllocations = []
        visibleUnallocatedSpending = []
        visibleMissing = []
        tagStripHeightConstraint?.constant = 0

        // Reset scroll state to default
        transactionTableView.isScrollEnabled = false
        transactionTableView.contentInset = .zero
        transactionTableView.scrollIndicatorInsets = .zero

        allocationsTableView.isScrollEnabled = false
        allocationsTableView.contentInset = .zero
        allocationsTableView.scrollIndicatorInsets = .zero

        // Reset filter and search state to prevent stale data
        currentFilters.clear()
        filteredTransactions = []
        isSearchActive = false
        searchIndex = nil
        searchResult = nil
        allMonthsSource = nil
        transactionTableView.reloadData()
        searchInput.text = ""
        if isSearchOpen { closeSearch(animated: false) }
        updateFilterButtonAppearance()

        // Reset user interaction state - transaction view is default, so enable its table
        transactionTableView.isUserInteractionEnabled = true
        allocationsTableView.isUserInteractionEnabled = false

        // Hide both table and empty state during cell setup to prevent flashing
        transactionTableView.isHidden = true
        emptyStateView.isHidden = true
        setAllocationsViewsHidden(true, hasContent: false)

        clearSearch()
    }
}

// MARK: - UITextFieldDelegate
extension MonthCarouselCell: UITextFieldDelegate {
    func textFieldShouldReturn(_ textField: UITextField) -> Bool {
        textField.resignFirstResponder()
        return true
    }
}

// MARK: - Keyboard Handling
extension MonthCarouselCell {
    func adjustTableForKeyboard(keyboardHeight: CGFloat, animationDuration: Double) {
        UIView.animate(withDuration: animationDuration, delay: 0, options: [.curveEaseInOut]) {
            if keyboardHeight > 0 {
                // Keyboard is showing - adjust content inset to make table scrollable above keyboard
                // This allows the table content to scroll above the keyboard
                self.transactionTableView.contentInset.bottom = max(keyboardHeight, self.transactionsRestingBottomInset)
                self.transactionTableView.scrollIndicatorInsets.bottom = keyboardHeight
                
                // Ensure the table can scroll by checking if content size exceeds visible area
                let contentHeight = self.transactionTableView.contentSize.height
                let visibleHeight = self.transactionTableView.bounds.height
                if contentHeight > visibleHeight - keyboardHeight {
                    // Content is scrollable, ensure we can see it
                    self.transactionTableView.isScrollEnabled = true
                }
            } else {
                // Keyboard is hiding - reset insets
                let resting = self.transactionsRestingBottomInset
                self.transactionTableView.contentInset.bottom = resting
                self.transactionTableView.scrollIndicatorInsets.bottom = 0
                
                // Recalculate scroll enabled state based on actual content
                let contentHeight = self.transactionTableView.contentSize.height
                let tableHeight = self.tableHeightConstraint?.constant ?? self.transactionTableView.bounds.height
                self.transactionTableView.isScrollEnabled = (contentHeight + resting > tableHeight)
            }
        }
    }
}

// MARK: - MonthCardFlipDelegate

extension MonthCarouselCell: MonthCardFlipDelegate {
    func didRequestFlip(isShowingBudgetView: Bool) {
        // An iPad shows both cards; its flip buttons are hidden, so this is only a safety net there.
        // The open Duo flips like a phone.
        guard !isWideLayout || usesOneCard else { return }
        if isShowingBudgetView {
            // Guard against invalid month anchor (cell not yet configured)
            guard currentMonthAnchor > 0 else {
                logWarning("MonthCarouselCell: Attempted to flip to budget view with invalid monthAnchor (0)")
                return
            }

            if let face = allocationsSource?(currentMonthAnchor) {
                flipToBudgetView(allocations: face.allocations, summary: face.summary)
                return
            }

            // Fetch real allocations and summary from the service
            let allocations = allocationService.getAllocationsWithUsage(forMonth: currentMonthAnchor, in: ledgerScope)
            let summary = allocationService.getUnallocatedSummary(forMonth: currentMonthAnchor, in: ledgerScope)
            logDebug("MonthCarouselCell: Fetched \(allocations.count) allocations for monthAnchor: \(currentMonthAnchor)")
            flipToBudgetView(allocations: allocations, summary: summary)
        } else {
            flipToTransactionView()
        }
    }
    
    func didSelectAllocationCategory(_ category: TransactionCategory) {
        // Will implement later
        print("Selected category: \(category.displayName)")
    }
    
    func didTapAllocation(_ allocation: BudgetAllocation) {
        onAllocationTapped?(allocation)
    }

    func didTapUnallocatedSpending(_ spending: UnallocatedCategorySpending) {
        onUnallocatedSpendingTapped?(spending)
    }

    func didTapBudgetsConfig(forMonth monthAnchor: Int) {
        onBudgetsConfigTapped?(monthAnchor)
    }

    func didTapDefineBudget(forMonth monthAnchor: Int) {
        onDefineBudgetTapped?(monthAnchor)
    }

    func didSelectAllocationTag(_ tagId: String?) {
        applySelectedTag(tagId)
    }
}

// MARK: - AllocationTagStripViewDelegate

extension MonthCarouselCell: AllocationTagStripViewDelegate {
    func didSelectTag(_ tagId: String?) {
        applySelectedTag(tagId)
    }

    func didTapCreateTag() {
        onCreateTagTapped?()
    }
}

extension MonthCarouselCell {
    /// One entry point for both the donut arc and the chip strip, so the two can never disagree about
    /// what is selected. Deliberately does not refetch: only the filter changed.
    private func applySelectedTag(_ tagId: String?) {
        guard selectedTagId != tagId else { return }
        selectedTagId = tagId
        budgetCard.setSelectedTag(tagId)
        applyTagFilter()
    }
}

// MARK: - UITableViewDataSource & UITableViewDelegate for Allocations

extension MonthCarouselCell: UITableViewDataSource, UITableViewDelegate {

    func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        if tableView === allocationsTableView {
            // Total count: allocated items first, then repeating transactions without an allocation,
            // then other unallocated spending. `visible*` rather than
            // `current*` so a tag filter narrows the list.
            return visibleRowCount
        }
        return 0
    }

    func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        if tableView === allocationsTableView {
            guard let cell = tableView.dequeueReusableCell(
                withIdentifier: AllocationCell.reuseIdentifier,
                for: indexPath
            ) as? AllocationCell else {
                return UITableViewCell()
            }

            let isMissing = indexPath.row >= visibleAllocations.count
                && indexPath.row < visibleAllocations.count + visibleMissing.count
            cell.accessibilityIdentifier = isMissing ? CoachMarkTarget.dashboardMissingAllocation.rawValue : nil
            if indexPath.row < visibleAllocations.count {
                // Allocated category
                let allocation = visibleAllocations[indexPath.row]
                cell.configure(with: allocation)
                cell.setTapAction { [weak self] in
                    self?.didTapAllocation(allocation)
                }
            } else if indexPath.row < visibleAllocations.count + visibleMissing.count {
                let draft = visibleMissing[indexPath.row - visibleAllocations.count].draft
                cell.configure(with: draft)
                cell.setTapAction { [weak self] in
                    self?.onMissingAllocationTapped?(draft)
                }
            } else if indexPath.row >= visibleRowCount - memberRows.count {
                let row = memberRows[indexPath.row - (visibleRowCount - memberRows.count)]
                cell.configure(with: row)
                cell.setTapAction { [weak self] in
                    self?.onMemberRowTapped?(row.key)
                }
            } else {
                // Unallocated category with spending
                let unallocatedIndex = indexPath.row - visibleAllocations.count - visibleMissing.count
                let unallocatedSpending = visibleUnallocatedSpending[unallocatedIndex]
                cell.configure(with: unallocatedSpending)
                cell.setTapAction { [weak self] in
                    guard let self = self else { return }
                    // Navigate to unallocated details screen
                    self.onUnallocatedSpendingTapped?(unallocatedSpending)
                }
            }

            return cell
        }
        return UITableViewCell()
    }

    func tableView(_ tableView: UITableView, heightForRowAt indexPath: IndexPath) -> CGFloat {
        if tableView === allocationsTableView {
            return 68  // AllocationCell with new layout
        }
        return UITableView.automaticDimension
    }
}


// MARK: - Collapsing card (short screens)

/// On a short screen (the iPhone Duo's outer one, 466 x 678 pt) the card leaves room for only two
/// rows of the list. Arthur's rule: when the list scrolls up, the card folds into a slim bar with
/// just the balance (the total budget on the budget face) and the list takes nearly the whole page;
/// back at the top of the list the card opens again. The search stays at the top of the list.
///
/// Phones of normal height never meet the rule, so they look exactly as before. That includes the
/// iPhone SE (667 pt tall but 375 pt wide) - only a short AND wide screen (the Duo's outer one)
/// folds, because the SE keeps the layout people know.
extension MonthCarouselCell {
    static let collapsedBarHeight: CGFloat = 52

    var collapsesCardOnScroll: Bool {
        guard traitCollection.userInterfaceIdiom == .phone, !isWideLayout,
              let size = window?.bounds.size
        else { return false }
        return size.height < 700 && size.width >= 420
    }

    /// P8 (Arthur, all wallets): on every iPhone in the phone layout the card folds into the slim bar
    /// when the list scrolls up, as the closed Duo always did. `collapsesCardOnScroll` still marks the
    /// closed Duo alone, for its capsule and + button room.
    var foldsCardOnScroll: Bool {
        traitCollection.userInterfaceIdiom == .phone && !isWideLayout && window != nil
    }

    /// Arthur: a short list needs no more room. True when the shown list's rows all fit under the
    /// full (open) card. Then a drag or a scroll does not fold the card.
    var listFitsUnderFullCard: Bool {
        let budget = isShowingBudgetView
        let active = budget ? allocationsTableView : transactionTableView
        guard !active.isHidden, active.window != nil else { return true }
        let content: CGFloat
        if budget {
            content = active.contentSize.height
        } else {
            content = transactionsContentHeight(getDisplayedTransactions().count)
        }
        guard let room = roomAboveTabBar(for: active) else { return false }
        // A folded card moves the list up by the card's height less the bar's.
        let card: UIView = budget ? budgetCard : monthCard
        let shift = isCardCollapsed ? max(0, card.bounds.height - Self.collapsedBarHeight) : 0
        return content + addButtonClearance() <= room - shift
    }

    /// True when a drag or a scroll may fold the card now.
    var canFoldCard: Bool { foldsCardOnScroll && !listFitsUnderFullCard }

    /// A card folded over a list that has become short (a search filter, a delete, a turn) opens.
    /// An open search keeps its fold: the field and the results sit above the keyboard.
    func unfoldIfListFits() {
        guard isCardCollapsed, !isSearchOpen, listFitsUnderFullCard else { return }
        let active = isShowingBudgetView ? allocationsTableView : transactionTableView
        active.setContentOffset(CGPoint(x: 0, y: -active.adjustedContentInset.top), animated: false)
        setCardCollapsed(false, animated: window != nil)
    }

    func setupCollapsingCard() {
        collapsedBar.translatesAutoresizingMaskIntoConstraints = false
        collapseBackdrop.translatesAutoresizingMaskIntoConstraints = false
        contentView.addSubview(collapseBackdrop)
        contentView.addSubview(collapsedBar)
        NSLayoutConstraint.activate(collapsedBarPins + [
            collapsedBar.heightAnchor.constraint(equalToConstant: Self.collapsedBarHeight),

            // From the cell's top, so the folded card is fully covered (the bar's round corners
            // sit on the page colour, not on the card).
            collapseBackdrop.topAnchor.constraint(equalTo: contentView.topAnchor),
            collapseBackdrop.leadingAnchor.constraint(equalTo: contentView.leadingAnchor),
            collapseBackdrop.trailingAnchor.constraint(equalTo: contentView.trailingAnchor),
            collapseBackdrop.bottomAnchor.constraint(equalTo: contentView.bottomAnchor),
        ])
        collapsedBar.addTarget(self, action: #selector(collapsedBarTapped), for: .touchUpInside)

        // Arthur: scrolling the whole screen folds the card too, not only scrolling the list. A drag
        // up anywhere on the page folds it; a drag down on the bar opens it. The pan runs alongside
        // the carousel's sideways paging and the day slider and acts only on a mostly vertical drag.
        let foldPan = UIPanGestureRecognizer(target: self, action: #selector(pageDragged(_:)))
        foldPan.delegate = foldGestureDelegate
        foldPan.cancelsTouchesInView = false
        contentView.addGestureRecognizer(foldPan)

        transactionsOffsetObservation = transactionTableView.observe(\.contentOffset, options: [.new]) {
            [weak self] table, _ in
            DispatchQueue.main.async { self?.listDidScroll(table) }
        }
        allocationsOffsetObservation = allocationsTableView.observe(\.contentOffset, options: [.new]) {
            [weak self] table, _ in
            DispatchQueue.main.async { self?.listDidScroll(table) }
        }
        collapseVisibilityObservation = ValueVisibilityStore.shared.observe { [weak self] _ in
            self?.refreshCollapsedBar()
        }
    }

    private func listDidScroll(_ table: UITableView) {
        guard foldsCardOnScroll, table.isScrollEnabled else { return }
        // Only the list on the face that shows.
        let active = isShowingBudgetView ? allocationsTableView : transactionTableView
        guard table === active, !table.isHidden else { return }
        let y = table.contentOffset.y + table.adjustedContentInset.top
        // Only a finger (or its fling) moves the card. Folding the card itself also changes the
        // list's offset; without this check a fold from a page drag, with the list at its top,
        // would open the card again at once.
        guard table.isTracking || table.isDecelerating else {
            reopenedAtTopThisScroll = false
            return
        }
        // P9: an empty search closes when the list scrolls.
        if isSearchOpen, table.isTracking, (searchInput.text ?? "").isEmpty {
            closeSearch(animated: true)
        }
        if !isCardCollapsed, y > 24, !reopenedAtTopThisScroll, !listFitsUnderFullCard {
            setCardCollapsed(true, animated: true)
        } else if isCardCollapsed, y <= 0, !isSearchOpen {
            // Arthur: back at the top, the card opens again. A fling that reached the top kept
            // running after the card opened; the open card changed the list's size, the fling carried
            // the list past the fold line, and the same fling folded the card again. So the fling
            // stops at the top, and this scroll may not fold the card again.
            reopenedAtTopThisScroll = true
            table.setContentOffset(CGPoint(x: 0, y: -table.adjustedContentInset.top), animated: false)
            setCardCollapsed(false, animated: true)
        }
    }


    /// Arthur: on the closed Duo, folding or opening the card must never start a pull-to-refresh.
    /// True while the card is folded, and until the finger lifts after a drag that opened it.
    var blocksPullToRefresh: Bool {
        foldsCardOnScroll && (isCardCollapsed || foldDragStartedFolded)
    }

    /// Tells the dashboard to look again at `blocksPullToRefresh`.
    func reportPullToRefreshBlock() {
        dashboardView?.updatePullToRefreshAvailability()
    }

    /// The dashboard this page is in, if any.
    var dashboardView: DashboardView? {
        var view = superview
        while let current = view, !(current is DashboardView) { view = current.superview }
        return view as? DashboardView
    }

    @objc private func pageDragged(_ pan: UIPanGestureRecognizer) {
        if pan.state == .began {
            foldDragStartedFolded = foldsCardOnScroll && isCardCollapsed
        }
        defer {
            // When the finger lifts, after this drag's own fold or open, so the card state is final.
            if [.ended, .cancelled, .failed].contains(pan.state), foldDragStartedFolded {
                foldDragStartedFolded = false
                reportPullToRefreshBlock()
            }
        }
        guard foldsCardOnScroll, pan.state == .ended || pan.state == .changed else { return }
        let move = pan.translation(in: contentView)
        guard abs(move.y) > 40, abs(move.y) > abs(move.x) * 1.5 else { return }
        if move.y < 0, !isCardCollapsed, !listFitsUnderFullCard {
            setCardCollapsed(true, animated: true)
        } else if move.y > 0, isCardCollapsed {
            // Down on the list only opens the card once the list is back at its top.
            let active = isShowingBudgetView ? allocationsTableView : transactionTableView
            let atTop = active.contentOffset.y + active.adjustedContentInset.top <= 0
            if atTop || collapsedBar.frame.contains(pan.location(in: contentView)) {
                setCardCollapsed(false, animated: true)
            }
        }
    }

    @objc private func collapsedBarTapped() {
        let active = isShowingBudgetView ? allocationsTableView : transactionTableView
        active.setContentOffset(CGPoint(x: 0, y: -active.adjustedContentInset.top), animated: false)
        setCardCollapsed(false, animated: true)
    }

    func setCardCollapsed(_ collapsed: Bool, animated: Bool) {
        let collapsed = collapsed && foldsCardOnScroll
        guard collapsed != isCardCollapsed || !animated else {
            return
        }
        isCardCollapsed = collapsed
        refreshCollapsedBar()
        reportPullToRefreshBlock()
        if collapsed {
            // Above the cards: the page colour, the lists, then the bar.
            contentView.bringSubviewToFront(collapseBackdrop)
            for view in [searchContainerView, tableHeaderView, transactionTableView, emptyStateView,
                         allocationsTableHeaderView, allocationTagStripView, allocationsTableView,
                         allocationsEmptyStateView] as [UIView] {
                contentView.bringSubviewToFront(view)
            }
            contentView.bringSubviewToFront(collapsedBar)
        }
        let shiftMonth = collapsed ? Self.collapsedBarHeight - monthCard.bounds.height : 0
        let shiftBudget = collapsed ? Self.collapsedBarHeight - budgetCard.bounds.height : 0
        let changes = { [self] in
            searchTopToCard?.constant = Metrics.spacing4 + shiftMonth
            allocationsTopToCard?.constant = Metrics.spacing4 + shiftBudget
            collapsedBar.alpha = collapsed ? 1 : 0
            collapseBackdrop.alpha = collapsed ? 1 : 0
            monthCard.accessibilityElementsHidden = collapsed
            budgetCard.accessibilityElementsHidden = collapsed
            let txCount = getDisplayedTransactions().count
            updateTableHeight(txsCount: txCount)
            if visibleRowCount > 0 { updateAllocationsTableHeight(count: visibleRowCount) }
            contentView.layoutIfNeeded()
        }
        if animated {
            UIView.animate(withDuration: 0.28, delay: 0, options: [.curveEaseInOut, .beginFromCurrentState],
                           animations: changes)
        } else {
            UIView.performWithoutAnimation(changes)
        }
    }

    func refreshCollapsedBar() {
        if isShowingBudgetView {
            let total = budgetCard.collapsedTotal ?? 0
            collapsedBar.configure(caption: "budget.total.label".localized, value: total)
        } else {
            let summary = monthCard.collapsedSummary
            collapsedBar.configure(caption: summary.caption, value: summary.value)
        }
    }
}

/// The slim bar a folded card becomes: its caption on the left, the number on the right, on the
/// card's own dark colour. A tap opens the card again. VoiceOver reads the caption and the full
/// number (or "hidden" while values are hidden).
final class CollapsedCardBar: UIControl {
    private let captionLabel: UILabel = {
        let label = UILabel()
        label.font = Fonts.textSM.font
        label.textColor = Colors.gray500
        label.lineBreakMode = .byTruncatingTail
        label.translatesAutoresizingMaskIntoConstraints = false
        return label
    }()

    private let valueLabel: UILabel = {
        let label = UILabel()
        label.font = Fonts.titleSM.font
        label.textColor = Colors.textOnColor
        label.textAlignment = .right
        label.setContentCompressionResistancePriority(.required, for: .horizontal)
        label.translatesAutoresizingMaskIntoConstraints = false
        return label
    }()

    private let chevron: UIImageView = {
        let view = UIImageView(
            image: UIImage(
                systemName: "chevron.down", withConfiguration: UIImage.SymbolConfiguration(pointSize: 12, weight: .semibold)))
        view.tintColor = Colors.gray400
        view.translatesAutoresizingMaskIntoConstraints = false
        view.setContentHuggingPriority(.required, for: .horizontal)
        return view
    }()

    private lazy var chevronTrailing = chevron.trailingAnchor.constraint(
        equalTo: trailingAnchor, constant: -Metrics.spacing5)

    /// Keeps the number and the arrow clear of the closed Duo's status capsule, the same way the
    /// card header's buttons do.
    func setTrailingInset(_ inset: CGFloat) {
        chevronTrailing.constant = -Metrics.spacing5 - inset
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = Colors.inverseSurface
        layer.cornerRadius = CornerRadius.extraLarge
        layer.cornerCurve = .continuous
        alpha = 0
        isAccessibilityElement = true
        accessibilityTraits = .button
        accessibilityHint = "dashboard.collapsedCard.a11yHint".localized
        [captionLabel, valueLabel, chevron].forEach(addSubview)
        NSLayoutConstraint.activate([
            captionLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Metrics.spacing5),
            captionLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            valueLabel.leadingAnchor.constraint(
                greaterThanOrEqualTo: captionLabel.trailingAnchor, constant: Metrics.spacing3),
            valueLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            chevron.leadingAnchor.constraint(equalTo: valueLabel.trailingAnchor, constant: Metrics.spacing3),
            chevronTrailing,
            chevron.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// `currencyCode`: a wallet's own currency (US$, €). Nil is the main currency.
    func configure(caption: String, value: Int, currencyCode: String? = nil, isApproximate: Bool = false) {
        let text = (isApproximate && !ValueMask.isActive ? "≈ " : "") + value.maskedCurrencyString(in: currencyCode)
        captionLabel.text = caption
        valueLabel.text = text
        accessibilityLabel = caption + ", " + text
    }
}

/// Lets a gesture run together with every other one (the carousel's paging, the table's scroll,
/// the day slider), so watching for a vertical drag never takes a touch away from them.
final class SimultaneousGestureDelegate: NSObject, UIGestureRecognizerDelegate {
    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer
    ) -> Bool { true }
}

// MARK: - P9: search behind a magnifier

extension MonthCarouselCell {
    @objc fileprivate func searchButtonTapped() {
        isSearchOpen ? closeSearch(animated: true) : openSearch()
    }

    @objc fileprivate func cancelSearchTapped() { closeSearch(animated: true) }

    /// Opens the field above the list header with the keyboard. On a phone the card folds, so the
    /// field and the results sit near the top, above the keyboard.
    func openSearch(animated: Bool = true, focuses: Bool = true) {
        guard !isSearchOpen else { return }
        isSearchOpen = true
        searchButton.tintColor = Colors.mainMagenta
        searchContainerView.isHidden = false
        searchContainerHeight?.constant = Metrics.inputHeight
        tableHeaderTopToSearch?.constant = Metrics.spacing3
        setCardCollapsed(true, animated: animated)
        // Guide section 6: on the closed Duo the header folds up too (greeting and month row), so
        // the field and the results sit at the top and stay visible above the keyboard.
        if foldsCardOnScroll { dashboardView?.setPageHeaderHiddenForSearch(true, animated: animated) }
        let txCount = getDisplayedTransactions().count
        updateTableHeight(txsCount: txCount)
        if animated {
            UIView.animate(withDuration: 0.25, delay: 0, options: [.curveEaseInOut, .beginFromCurrentState]) {
                self.contentView.layoutIfNeeded()
            }
        } else {
            contentView.layoutIfNeeded()
        }
        if focuses { searchInput.textField.becomeFirstResponder() }
    }

    /// A search as it is on screen, to show it again after the pages are read anew.
    struct KeptSearch {
        let month: Int
        let text: String
        let offset: CGPoint
        let hasKeyboard: Bool
    }

    var keptSearch: KeptSearch? {
        guard isSearchOpen, let text = searchInput.text, !text.searchText.isEmpty else { return nil }
        return KeptSearch(
            month: currentMonthAnchor, text: text, offset: transactionTableView.contentOffset,
            hasKeyboard: searchInput.textField.isFirstResponder)
    }

    func restore(_ search: KeptSearch) {
        openSearch(animated: false, focuses: search.hasKeyboard)
        searchInput.text = search.text
        searchTextChanged()
        transactionTableView.layoutIfNeeded()
        let end = transactionTableView.contentSize.height + transactionTableView.adjustedContentInset.bottom
            - transactionTableView.bounds.height
        transactionTableView.setContentOffset(
            CGPoint(x: 0, y: max(-transactionTableView.adjustedContentInset.top, min(search.offset.y, end))),
            animated: false)
    }

    /// Closes the field and clears its text. Filters stay on.
    func closeSearch(animated: Bool) {
        guard isSearchOpen else { return }
        isSearchOpen = false
        searchButton.tintColor = Colors.gray600
        let hadText = !(searchInput.text ?? "").isEmpty
        searchInput.text = ""
        searchInput.textField.resignFirstResponder()
        updateClearButtonVisibility()
        if hadText { searchTextChanged() }
        searchContainerHeight?.constant = 0
        tableHeaderTopToSearch?.constant = 0
        dashboardView?.setPageHeaderHiddenForSearch(false, animated: animated && window != nil)
        let atTop = transactionTableView.contentOffset.y + transactionTableView.adjustedContentInset.top <= 0
        if atTop { setCardCollapsed(false, animated: animated) }
        let txCount = getDisplayedTransactions().count
        updateTableHeight(txsCount: txCount)
        let done: (Bool) -> Void = { _ in if !self.isSearchOpen { self.searchContainerView.isHidden = true } }
        if animated, window != nil {
            UIView.animate(withDuration: 0.25, delay: 0, options: [.curveEaseInOut, .beginFromCurrentState],
                           animations: { self.contentView.layoutIfNeeded() }, completion: done)
        } else {
            contentView.layoutIfNeeded()
            done(true)
        }
    }
}

// MARK: - Search in every month

/// The heading of one part of a search: "Coming up" or "Until today".
enum SearchHeading {
    static let height: CGFloat = 32

    static func view(_ text: String) -> UIView {
        let view = UIView()
        view.backgroundColor = Colors.gray100
        let label = UILabel()
        label.font = Fonts.titleXS.font
        label.textColor = Colors.gray600
        label.text = text
        label.accessibilityTraits = .header
        label.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: Metrics.spacing5),
            label.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -Metrics.spacing5),
            label.centerYAnchor.constraint(equalTo: view.centerYAnchor),
        ])
        return view
    }
}

/// Keeps a search on screen when the month pages are read anew: after a change, and on the way back
/// from a transaction's details.
final class CarouselSearchKeeper {
    private var kept: MonthCarouselCell.KeptSearch?

    /// `reloadData()` that puts the search of the month on screen back.
    func reload(_ carousel: UICollectionView, selected: Int) {
        if let cell = cell(carousel, selected) { kept = cell.keptSearch ?? kept }
        // A search holds the pages still; they start anew without one.
        carousel.isScrollEnabled = true
        carousel.reloadData()
        guard kept != nil, carousel.window != nil else { return }
        carousel.layoutIfNeeded()
        restore(carousel, selected: selected)
    }

    /// Puts a kept search back, once its page is on screen.
    func restore(_ carousel: UICollectionView, selected: Int) {
        guard let search = kept, carousel.window != nil, let cell = cell(carousel, selected) else { return }
        kept = nil
        if cell.currentMonthAnchor == search.month { cell.restore(search) }
    }

    /// Another month was chosen: its page starts without a search.
    func monthChanged(_ carousel: UICollectionView, selected: Int, month: Int?) {
        if kept?.month != month { kept = nil }
        for case let cell as MonthCarouselCell in carousel.visibleCells
        where cell.tag != selected && cell.keptSearch != nil {
            cell.closeSearch(animated: false)
        }
    }

    private func cell(_ carousel: UICollectionView, _ selected: Int) -> MonthCarouselCell? {
        carousel.visibleCells.lazy.compactMap { $0 as? MonthCarouselCell }.first { $0.tag == selected }
    }
}
