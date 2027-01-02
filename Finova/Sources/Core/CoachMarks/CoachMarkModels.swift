//
//  CoachMarkModels.swift
//  Finova
//

import Foundation

/// The guides the app can run. The raw value is what `CoachMarkState` persists, so renaming a case
/// would forget every user's progress on it.
enum CoachMarkGuideID: String, Codable, CaseIterable {
    case salaryAndExpenses
    case firstBudget
    case allocations
    case firstTransaction
    case creditCard
    case budgetHistory
    case dashboardTour
    case wallets
    case allWallets
    case familyGroup
    case yourData

    /// The setup chain a new user is walked through, in order. Each one ends where the next begins.
    /// Income comes first because the budget form suggests it: a budget equal to what comes in gives
    /// the user a real limit to split across categories.
    /// Everything else is Settings-only: a card or a tour is not setup every user needs.
    static let automaticChain: [CoachMarkGuideID] = [.salaryAndExpenses, .firstBudget, .allocations]

    /// The guides that fit the space on screen. Someone who sees only a part of a group has no budget,
    /// cards or history there, so those guides would point at screens they can't open.
    static func available(for facts: CoachMarkFacts) -> [CoachMarkGuideID] {
        guard facts.group == .limited else { return allCases }
        return facts.canAddInGroup ? [.familyGroup, .firstTransaction] : [.familyGroup]
    }

    var titleKey: String { "coachMarks.guide.\(rawValue).title" }
    var subtitleKey: String { "coachMarks.guide.\(rawValue).subtitle" }
}

/// Views a step can point at. The raw value is set as the view's `accessibilityIdentifier`, which is
/// the only coupling between a scene and this engine: a scene names its control and knows nothing
/// else, and a control that is gone simply fails to resolve.
enum CoachMarkTarget: String {
    case dashboardDefineBudget = "coachMark.dashboard.defineBudget"
    case dashboardBudgetToggle = "coachMark.dashboard.budgetToggle"
    case dashboardFlipBack = "coachMark.dashboard.flipBack"
    case dashboardHistory = "coachMark.dashboard.history"
    case dashboardConfig = "coachMark.dashboard.config"
    case dashboardAdd = "coachMark.dashboard.add"
    case dashboardAvatar = "coachMark.dashboard.avatar"
    case dashboardNotifications = "coachMark.dashboard.notifications"
    case dashboardMonthSelector = "coachMark.dashboard.monthSelector"
    case dashboardMonthCard = "coachMark.dashboard.monthCard"
    case dashboardTransactions = "coachMark.dashboard.transactions"
    case dashboardAllocations = "coachMark.dashboard.allocations"
    /// A repeating expense with no allocation, in the list of the budget side.
    case dashboardMissingAllocation = "coachMark.dashboard.missingAllocation"
    /// The name of the space (Personal or a group) in the header.
    case dashboardSpace = "coachMark.dashboard.space"
    case dashboardWallets = "coachMark.dashboard.wallets"
    /// The chip that switches between "All wallets" and each wallet. Only with a wallet besides the main account.
    case dashboardAccounts = "coachMark.dashboard.accounts"
    case dashboardHideValues = "coachMark.dashboard.hideValues"
    case dashboardSearch = "coachMark.dashboard.search"
    case dashboardTags = "coachMark.dashboard.tags"

    case walletsList = "coachMark.wallets.list"
    case walletsTotal = "coachMark.wallets.total"
    case walletsTransfer = "coachMark.wallets.transfer"
    case walletsNew = "coachMark.wallets.new"
    case walletsRename = "coachMark.wallets.rename"
    case walletsIncome = "coachMark.wallets.income"
    case walletsLinked = "coachMark.wallets.linked"

    case spacesList = "coachMark.spaces.list"
    case spacesCreate = "coachMark.spaces.create"
    case spacesInfo = "coachMark.spaces.info"
    case groupCreateForm = "coachMark.groupCreate.form"
    case groupCreateName = "coachMark.groupCreate.name"
    case groupCreatePlace = "coachMark.groupCreate.place"
    case groupCreateCopy = "coachMark.groupCreate.copy"
    case groupCreateSave = "coachMark.groupCreate.save"
    case groupPeople = "coachMark.group.people"

    case profileSettings = "coachMark.profile.settings"
    case settingsSync = "coachMark.settings.sync"
    case settingsBackups = "coachMark.settings.backups"
    case settingsImport = "coachMark.settings.import"

    case budgetsForm = "coachMark.budgets.form"
    case budgetsList = "coachMark.budgets.list"
    case budgetsBack = "coachMark.budgets.back"

    case allocationSheet = "coachMark.allocation.sheet"

    case transactionSheet = "coachMark.transaction.sheet"
    case transactionMode = "coachMark.transaction.mode"

    case profileCreditCards = "coachMark.profile.creditCards"
    case creditCardsAdd = "coachMark.creditCards.add"
    case creditCardsList = "coachMark.creditCards.list"
    case addCardForm = "coachMark.addCard.form"

    case transactionTitle = "coachMark.transaction.title"
    case transactionCategory = "coachMark.transaction.category"
    case transactionWallet = "coachMark.transaction.wallet"
    case transactionAmount = "coachMark.transaction.amount"
    case transactionDate = "coachMark.transaction.date"
    case transactionDateRule = "coachMark.transaction.dateRule"
    case transactionRepeat = "coachMark.transaction.repeat"
    case transactionType = "coachMark.transaction.type"
    case transactionSave = "coachMark.transaction.save"

    case allocationCategory = "coachMark.allocation.category"
    case allocationAmount = "coachMark.allocation.amount"
    case allocationRecurring = "coachMark.allocation.recurring"
    case allocationSave = "coachMark.allocation.save"

    case addCardName = "coachMark.addCard.name"
    case addCardAccount = "coachMark.addCard.account"
    case addCardLastFour = "coachMark.addCard.lastFour"
    case addCardBrand = "coachMark.addCard.brand"
    case addCardClosingDay = "coachMark.addCard.closingDay"
    case addCardDueDay = "coachMark.addCard.dueDay"
    case addCardLimit = "coachMark.addCard.limit"
    case addCardSave = "coachMark.addCard.save"

    /// The same chip, in the Budgets tab.
    case budgetsAccounts = "coachMark.budgets.accounts"

    case budgetHistoryChart = "coachMark.budgetHistory.chart"
    /// The same chart, present only while there are months ahead to show.
    case budgetHistoryProjected = "coachMark.budgetHistory.projected"
    case budgetHistoryForecastCard = "coachMark.budgetHistory.forecastCard"
    case budgetHistoryFilter = "coachMark.budgetHistory.filter"
    case budgetHistoryRange = "coachMark.budgetHistory.range"
    case budgetHistorySavings = "coachMark.budgetHistory.savings"
}

/// Things only the user can make happen. Scenes post these through `CoachMarkCenter.post` at the
/// moment the action really succeeded, so a mark never moves on because of a tap alone.
enum CoachMarkEvent: Equatable {
    case budgetSaved
    case allocationSaved
    case transactionSaved
    case transactionModeRecurring
    /// A form field now holds a value. Says nothing about whether it is valid.
    case fieldFilled(CoachMarkTarget)
    case creditCardSaved
    case groupCreated
    case dashboardMonthChanged
    case dashboardDayChanged
    case historyMonthPicked
    case historyProjectedMonthPicked
    case historyFilterChanged
    case historyRangeChanged
    case historySavingsChanged
}

struct CoachMarkStep: Equatable {
    enum Kind: Equatable {
        /// Explains something. Moves on with the bubble's Next button, and the target stays live so
        /// the user can try what the text describes. See `triedBy` and `screenChange`.
        case info
        /// The user does it. Only the target takes touches until the condition is met.
        case action(until: Advance)
    }

    enum Advance: Equatable {
        case event(CoachMarkEvent)
        case targetVisible(CoachMarkTarget)
        /// The top view controller's class name. For a screen with no identifier of its own.
        case screen(String)
    }

    let id: String
    /// nil shows a centred card with no hole.
    var target: CoachMarkTarget?
    let textKey: String
    let kind: Kind
    /// The state this step would produce already holds, so it is passed without being shown. The
    /// dashboard card has two faces and a guide can start on either.
    var skipIfVisible: CoachMarkTarget?
    /// Where to go back to if the target goes away unfinished, such as a sheet closed without saving.
    var returnTo: String?
    /// The step is a form, so its keyboard belongs to it and must not hide the mark.
    var ownsKeyboard = false
    /// The target is a whole sheet or form. It already stands out from what is behind it, so it gets
    /// no ring and no dim layer: only the message card, which must then stay off it.
    var isPlain = false
    /// Show the text centred if the target is missing, rather than skipping the step.
    var isTargetOptional = false
    /// On a note: the user doing what it describes moves it on too, without the button.
    var triedBy: Advance?
    /// On a note: the target only exists for some data, so a screen without it passes the step at
    /// once rather than leaving the user looking at nothing.
    var skipsWhenAbsent = false
    /// The target is shown but takes no touches, for a list where a tap would leave the guide.
    var isLookOnly = false
    /// The card that opens an automatic guide and asks before anything starts. It is not counted.
    var isIntro = false
    /// The text says this save happened. Shown only if it really fired in this run; else `neutralTextKey`.
    var claimsEvent: CoachMarkEvent?
    var neutralTextKey: String?
    /// The whole form around the target. Its touches reach the app too, so a field left empty can
    /// still be filled on a later step, such as when Save refuses it.
    var touchArea: CoachMarkTarget?

    var isAction: Bool {
        if case .action = kind { return true }
        return false
    }
}

/// How this login stands with family groups.
enum CoachMarkGroupFact: Equatable {
    case none
    /// In at least one group, and not looking at one they see only a part of.
    case member
    /// The space on screen is a group they see only a part of.
    case limited
}

/// What the ledger says right now. Gating and step lists are pure functions of this.
struct CoachMarkFacts: Equatable {
    var hasAnyBudget = false
    var hasBudgetThisMonth = false
    var hasAnyAllocation = false
    var hasAllocationThisMonth = false
    var hasRecurringTransaction = false
    var hasAnyTransaction = false
    var hasCreditCard = false
    var hasIncomeThisMonth = false
    /// At least one wallet besides the main account, so there is an "All wallets" to show.
    var hasOtherWallets = false
    var group = CoachMarkGroupFact.none
    /// The plan lets this login own a group. Anyone may join one.
    var canCreateGroup = false
    /// Only read in a group this person sees a part of.
    var canAddInGroup = false

    var hasAnyData: Bool {
        hasAnyBudget || hasAnyAllocation || hasAnyTransaction || hasCreditCard
    }
}

enum CoachMarkRunMode: Equatable {
    /// Started by the app for a new user. Finishing or skipping is remembered.
    case automatic
    /// Started from Settings. Only finishing it is remembered, as the guide's checkmark.
    case replay
}

/// One run through one guide. No UIKit, so every transition can be tested directly.
struct CoachMarkSession: Equatable {
    let guide: CoachMarkGuideID
    let mode: CoachMarkRunMode
    let steps: [CoachMarkStep]
    private(set) var index = 0
    /// Steps passed without being shown. The counter on the card must not include them.
    private(set) var skippedStepCount = 0
    /// The events that really moved this run on. A text may only claim a save that is in here.
    private(set) var firedEvents: [CoachMarkEvent] = []

    init(guide: CoachMarkGuideID, mode: CoachMarkRunMode, steps: [CoachMarkStep]) {
        self.guide = guide
        self.mode = mode
        self.steps = steps
    }

    var step: CoachMarkStep { steps[index] }
    var isLastStep: Bool { index == steps.count - 1 }
    /// The intro card asks first. It is not one of the steps the counter talks about.
    private var introCount: Int { steps.prefix { $0.isIntro }.count }
    var shownPosition: Int { index + 1 - skippedStepCount - introCount }
    var shownTotal: Int { steps.count - skippedStepCount - introCount }

    /// Passes a step whose result already holds. Returns false when it was the last one.
    mutating func skipStep() -> Bool {
        skippedStepCount += 1
        return advance()
    }

    /// Returns false when there was no next step, which means the guide is finished.
    mutating func advance() -> Bool {
        guard index + 1 < steps.count else { return false }
        index += 1
        return true
    }

    mutating func record(_ event: CoachMarkEvent) {
        if !firedEvents.contains(event) { firedEvents.append(event) }
    }

    /// The text to show for the current step: a claim only when this run made it true.
    var shownTextKey: String {
        guard let claim = step.claimsEvent, !firedEvents.contains(claim) else { return step.textKey }
        return step.neutralTextKey ?? step.textKey
    }

    func isSatisfied(by event: CoachMarkEvent) -> Bool {
        step.kind == .action(until: .event(event))
    }

    func isTried(by event: CoachMarkEvent) -> Bool {
        step.triedBy == .event(event)
    }

    mutating func goBack(to stepID: String) {
        guard let target = steps.firstIndex(where: { $0.id == stepID }) else { return }
        index = target
    }
}
