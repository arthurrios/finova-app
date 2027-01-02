package com.arthurrios.finova.domain.coachmarks

/**
 * The guides the app can run. [key] is what [CoachMarkState] persists, so renaming one would forget
 * every user's progress on it. Port of CoachMarkModels.swift.
 */
enum class CoachMarkGuideId(val key: String) {
    SalaryAndExpenses("salaryAndExpenses"),
    FirstBudget("firstBudget"),
    Allocations("allocations"),
    FirstTransaction("firstTransaction"),
    CreditCard("creditCard"),
    BudgetHistory("budgetHistory"),
    DashboardTour("dashboardTour"),
    Wallets("wallets"),
    AllWallets("allWallets"),
    FamilyGroup("familyGroup"),
    YourData("yourData");

    val titleKey: String get() = "coachMarks.guide.$key.title"
    val subtitleKey: String get() = "coachMarks.guide.$key.subtitle"

    companion object {
        /**
         * The setup chain a new user is walked through, in order. Income comes first because the
         * budget form suggests it; everything else is Settings-only.
         */
        val automaticChain = listOf(SalaryAndExpenses, FirstBudget, Allocations)

        /**
         * The guides that fit the space on screen. Someone who sees only a part of a group has no
         * budget, cards or history there, so those guides would point at screens they can't open.
         */
        fun available(facts: CoachMarkFacts): List<CoachMarkGuideId> = when {
            facts.group != CoachMarkGroupFact.Limited -> entries
            facts.canAddInGroup -> listOf(FamilyGroup, FirstTransaction)
            else -> listOf(FamilyGroup)
        }

        fun fromKey(key: String?): CoachMarkGuideId? = entries.firstOrNull { it.key == key }
    }
}

/**
 * Controls a step can point at. A screen marks its control with `Modifier.coachMarkTarget`, which is
 * the only coupling between a screen and the engine: a control that is gone simply fails to resolve.
 */
enum class CoachMarkTarget {
    DashboardDefineBudget, DashboardBudgetToggle, DashboardFlipBack, DashboardHistory, DashboardConfig,
    DashboardAdd, DashboardAvatar, DashboardNotifications, DashboardMonthSelector, DashboardMonthCard,
    DashboardTransactions, DashboardAllocations,

    /** A repeating expense with no allocation, in the list of the budget side. */
    DashboardMissingAllocation,

    /** The name of the space (Personal or a group) in the header. */
    DashboardSpace,
    DashboardBudgetsTab, DashboardWallets,

    /** The chip that switches between "All wallets" and each wallet. Only with a wallet besides the main account. */
    DashboardAccounts,
    DashboardHideValues, DashboardSearch, DashboardTags,

    WalletsList, WalletsTotal, WalletsTransfer, WalletsNew, WalletsRename, WalletsIncome, WalletsLinked,

    SpacesList, SpacesCreate, SpacesInfo,
    GroupCreateForm, GroupCreateName, GroupCreateCopy, GroupCreateSave, GroupPeople,

    ProfileSettings, SettingsSync, SettingsBackups, SettingsImport,

    BudgetsForm, BudgetsList, BudgetsBack,

    AllocationSheet, TransactionSheet, TransactionMode,

    ProfileCreditCards, CreditCardsAdd, CreditCardsList, AddCardForm,

    TransactionTitle, TransactionCategory, TransactionAmount, TransactionDate, TransactionDateRule,
    TransactionRepeat, TransactionWallet, TransactionType, TransactionSave,

    AllocationCategory, AllocationAmount, AllocationRecurring, AllocationSave,

    AddCardName, AddCardAccount, AddCardLastFour, AddCardBrand, AddCardClosingDay, AddCardDueDay, AddCardLimit, AddCardSave,

    BudgetHistoryChart,

    /** The same chart, marked only while there are months ahead to show. */
    BudgetHistoryProjected,
    BudgetHistoryForecastCard, BudgetHistoryFilter, BudgetHistoryRange, BudgetHistorySavings,
}

/** Things only the user can make happen. Screens post these the moment the action really succeeded. */
sealed interface CoachMarkEvent {
    data object BudgetSaved : CoachMarkEvent
    data object AllocationSaved : CoachMarkEvent
    data object TransactionSaved : CoachMarkEvent
    data object TransactionModeRecurring : CoachMarkEvent

    /** A form field now holds a value. Says nothing about whether it is valid. */
    data class FieldFilled(val target: CoachMarkTarget) : CoachMarkEvent
    /** Save did not take the form. [target] is the first field that is missing or wrong, null for one no guide points at. */
    data class SaveRefused(val target: CoachMarkTarget?) : CoachMarkEvent
    data object CreditCardSaved : CoachMarkEvent
    data object GroupCreated : CoachMarkEvent
    data object DashboardMonthChanged : CoachMarkEvent
    data object DashboardDayChanged : CoachMarkEvent
    data object HistoryMonthPicked : CoachMarkEvent
    data object HistoryProjectedMonthPicked : CoachMarkEvent
    data object HistoryFilterChanged : CoachMarkEvent
    data object HistoryRangeChanged : CoachMarkEvent
    data object HistorySavingsChanged : CoachMarkEvent
}

sealed interface CoachMarkAdvance {
    data class Event(val event: CoachMarkEvent) : CoachMarkAdvance
    data class TargetVisible(val target: CoachMarkTarget) : CoachMarkAdvance

    /** The route on top. For a screen with no target of its own. */
    data class Screen(val route: String) : CoachMarkAdvance
}

sealed interface CoachMarkStepKind {
    /** Explains something. Moves on with Next; the target stays live so the user can try it. */
    data object Info : CoachMarkStepKind

    /** The user does it. Only [until] moves it on. */
    data class Action(val until: CoachMarkAdvance) : CoachMarkStepKind
}

data class CoachMarkStep(
    val id: String,
    /** null shows a centred card with no hole. */
    val target: CoachMarkTarget?,
    val textKey: String,
    val kind: CoachMarkStepKind,
    /** The state this step would produce already holds, so it is passed without being shown. */
    val skipIfVisible: CoachMarkTarget? = null,
    /** Puts the screen right when it isn't: the counter leaves it out until it is really shown. */
    val isOnlyIfNeeded: Boolean = false,
    /** Where to go back to if the target goes away unfinished, such as a sheet closed unsaved. */
    val returnTo: String? = null,
    /** The step is a form, so its keyboard belongs to it and must not hide the mark. */
    val ownsKeyboard: Boolean = false,
    /** Show the text centred if the target is missing, rather than skipping the step. */
    val isTargetOptional: Boolean = false,
    /** On a note: the user doing what it describes moves it on too, without the button. */
    val triedBy: CoachMarkAdvance? = null,
    /** On a note: the target only exists for some data, so a screen without it passes at once. */
    val skipsWhenAbsent: Boolean = false,
    /** The target is shown but takes no touches, for a list where a tap would leave the guide. */
    val isLookOnly: Boolean = false,
    /** The card that opens an automatic guide and asks before anything starts. It is not counted. */
    val isIntro: Boolean = false,
    /** The text says this save happened. Shown only if it really fired in this run; else [neutralTextKey]. */
    val claimsEvent: CoachMarkEvent? = null,
    val neutralTextKey: String? = null,
    /**
     * The whole form around the target. Its touches reach the app too, so a field left empty can
     * still be filled on a later step, such as when Save refuses it.
     */
    val touchArea: CoachMarkTarget? = null,
) {
    val isAction: Boolean get() = kind is CoachMarkStepKind.Action
}

/** How this login stands with family groups. */
enum class CoachMarkGroupFact {
    None,

    /** In at least one group, and not looking at one they see only a part of. */
    Member,

    /** The space on screen is a group they see only a part of. */
    Limited,
}

/** What the ledger says right now. Gating and step lists are pure functions of this. */
data class CoachMarkFacts(
    val hasAnyBudget: Boolean = false,
    val hasBudgetThisMonth: Boolean = false,
    val hasAnyAllocation: Boolean = false,
    val hasAllocationThisMonth: Boolean = false,
    val hasRecurringTransaction: Boolean = false,
    val hasAnyTransaction: Boolean = false,
    val hasCreditCard: Boolean = false,
    val hasIncomeThisMonth: Boolean = false,
    /** At least one wallet besides the main account, so there is an "All wallets" to show. */
    val hasOtherWallets: Boolean = false,
    /** A wallet in the main currency besides the main account, so a new card asks for its wallet. */
    val choosesCardWallet: Boolean = false,
    val group: CoachMarkGroupFact = CoachMarkGroupFact.None,
    /** The plan lets this login own a group. Anyone may join one. */
    val canCreateGroup: Boolean = false,
    /** Only read in a group this person sees a part of. */
    val canAddInGroup: Boolean = false,
) {
    val hasAnyData: Boolean
        get() = hasAnyBudget || hasAnyAllocation || hasAnyTransaction || hasCreditCard
}

enum class CoachMarkRunMode {
    /** Started by the app for a new user. Finishing or skipping is remembered. */
    Automatic,

    /** Started from Settings. Only finishing it is remembered, as the guide's check mark. */
    Replay,
}

/** One run through one guide. Immutable: every move returns the next session. */
data class CoachMarkSession(
    val guide: CoachMarkGuideId,
    val mode: CoachMarkRunMode,
    val steps: List<CoachMarkStep>,
    val index: Int = 0,
    /** The places of steps passed without being shown. The counter on the card must not include them. */
    val skippedSteps: Set<Int> = emptySet(),
    /** The events that really moved this run on. A text may only claim a save that is in here. */
    val firedEvents: List<CoachMarkEvent> = emptyList(),
    /** On a field Save refused: the place of the step it came from, where the run goes on once it is filled. */
    val comesFrom: Int? = null,
) {
    val step: CoachMarkStep get() = steps[index]
    val isLastStep: Boolean get() = index == steps.lastIndex

    /** The intro card asks first. It is not one of the steps the counter talks about. */
    private val introCount: Int get() = steps.takeWhile { it.isIntro }.size
    val shownPosition: Int get() = index + 1 - skippedSteps.count { it < index } - introCount
    val shownTotal: Int get() = steps.size - skippedSteps.size - introCount - steps.drop(index + 1).count { it.isOnlyIfNeeded }

    fun recorded(event: CoachMarkEvent): CoachMarkSession =
        if (event in firedEvents) this else copy(firedEvents = firedEvents + event)

    /** The text to show for the current step: a claim only when this run made it true. */
    val shownTextKey: String
        get() {
            val claim = step.claimsEvent ?: return step.textKey
            return if (claim in firedEvents) step.textKey else step.neutralTextKey ?: step.textKey
        }

    /** The next session, or null when there was no next step: the guide is finished. */
    fun advanced(): CoachMarkSession? = when {
        comesFrom != null -> copy(index = comesFrom, comesFrom = null)
        isLastStep -> null
        else -> copy(index = index + 1)
    }

    /** Passes a step whose result already holds. Null when it was the last one. */
    fun skipped(): CoachMarkSession? = copy(skippedSteps = skippedSteps + index).advanced()

    fun isSatisfied(by: CoachMarkEvent): Boolean =
        step.kind == CoachMarkStepKind.Action(CoachMarkAdvance.Event(by))

    fun isTried(by: CoachMarkEvent): Boolean = step.triedBy == CoachMarkAdvance.Event(by) ||
        // A field that came filled in waits for Next, but not once Save has refused it.
        (comesFrom != null && by is CoachMarkEvent.FieldFilled && by.target == step.target)

    fun wentBack(to: String): CoachMarkSession {
        val target = steps.indexOfFirst { it.id == to }
        return if (target >= 0) copy(index = target, comesFrom = null) else this
    }

    /**
     * Back to the field Save refused, if this run already passed it: never ahead. The same session when it
     * is on that field already, and null when there is nowhere to go.
     */
    fun refused(target: CoachMarkTarget?): CoachMarkSession? {
        val form = step.touchArea ?: return null
        val from = comesFrom ?: index
        val field = steps.take(from).indexOfLast { it.target == target && it.touchArea == form }
        return if (field < 0) null else copy(index = field, skippedSteps = skippedSteps - field, comesFrom = from)
    }

    /** On Save, refused for a field this guide has no step for: its card must not lie over that field. */
    fun hidesWhenRefused(target: CoachMarkTarget?): Boolean =
        step.isAction && step.touchArea != null && steps.none { it.target == target && it.touchArea == step.touchArea }
}
