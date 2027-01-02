package com.arthurrios.finova.domain.coachmarks

import com.arthurrios.finova.domain.coachmarks.CoachMarkAdvance.Event
import com.arthurrios.finova.domain.coachmarks.CoachMarkAdvance.Screen
import com.arthurrios.finova.domain.coachmarks.CoachMarkAdvance.TargetVisible
import com.arthurrios.finova.domain.coachmarks.CoachMarkEvent.FieldFilled
import com.arthurrios.finova.domain.coachmarks.CoachMarkGuideId as Guide
import com.arthurrios.finova.domain.coachmarks.CoachMarkTarget as Target

/**
 * The step lists. Port of CoachMarkGuides.swift. Each guide reads the facts once, at start: when the
 * result of a step already exists its save step becomes a note that points at the result, which is
 * what keeps a replay on a user with data from ever asking them to write anything.
 */
object CoachMarkGuides {
    /** The budget history's route, which a step waits for. Set here so this file needs no UI. */
    const val HISTORY_ROUTE = "history?category={category}&month={month}"

    fun steps(guide: Guide, facts: CoachMarkFacts, mode: CoachMarkRunMode): List<CoachMarkStep> {
        val steps = guideSteps(guide, facts, mode)
        // A guide the app starts by itself first asks. One from Settings was already asked for.
        if (mode != CoachMarkRunMode.Automatic || guide !in Guide.automaticChain || steps.isEmpty()) return steps
        return listOf(info(guide, "intro", null).copy(isIntro = true)) + steps
    }

    private fun guideSteps(guide: Guide, facts: CoachMarkFacts, mode: CoachMarkRunMode): List<CoachMarkStep> = when (guide) {
        Guide.FirstBudget -> firstBudget(facts)
        Guide.Allocations -> allocations(facts, mode)
        Guide.SalaryAndExpenses -> salaryAndExpenses(facts)
        Guide.FirstTransaction -> firstTransaction(facts)
        Guide.CreditCard -> creditCard(facts)
        Guide.BudgetHistory -> budgetHistory()
        Guide.DashboardTour -> dashboardTour(facts)
        Guide.Wallets -> wallets()
        Guide.AllWallets -> allWallets(facts)
        Guide.FamilyGroup -> familyGroup(facts)
        Guide.YourData -> yourData()
    }

    private fun key(guide: Guide, step: String) = "coachMarks.${guide.key}.$step"

    private fun info(
        guide: Guide,
        id: String,
        target: Target?,
        optional: Boolean = false,
        tried: CoachMarkAdvance? = null,
        skipsWhenAbsent: Boolean = false,
        skipIfVisible: Target? = null,
    ) = CoachMarkStep(
        id = id, target = target, textKey = key(guide, id), kind = CoachMarkStepKind.Info,
        skipIfVisible = skipIfVisible, isTargetOptional = optional, triedBy = tried,
        skipsWhenAbsent = skipsWhenAbsent,
    )

    private fun tap(guide: Guide, id: String, target: Target, until: CoachMarkAdvance, skipIfVisible: Target? = null) =
        CoachMarkStep(
            id = id, target = target, textKey = key(guide, id), kind = CoachMarkStepKind.Action(until),
            skipIfVisible = skipIfVisible,
        )

    private fun form(guide: Guide, id: String, target: Target, until: CoachMarkEvent) = CoachMarkStep(
        id = id, target = target, textKey = key(guide, id), kind = CoachMarkStepKind.Action(Event(until)),
        ownsKeyboard = true,
    )

    /**
     * One step per field, each moving on when the field is filled or with Next. Saving stays the
     * user's own act: only a real save ends the form. Leaving the form goes back to [returnTo].
     */
    private fun formSteps(
        guide: Guide,
        fields: List<Pair<String, Target>>,
        waitsForNext: Set<Target> = emptySet(),
        save: Target,
        until: CoachMarkEvent,
        area: Target,
        returnTo: String = "add",
    ): List<CoachMarkStep> = fields.map { (id, target) ->
        CoachMarkStep(
            id = id, target = target, textKey = key(guide, id), kind = CoachMarkStepKind.Info,
            returnTo = returnTo, ownsKeyboard = true,
            triedBy = if (target in waitsForNext) null else Event(FieldFilled(target)),
            touchArea = area,
        )
    } + CoachMarkStep(
        id = "save", target = save, textKey = key(guide, "save"),
        kind = CoachMarkStepKind.Action(Event(until)), returnTo = returnTo, ownsKeyboard = true,
        touchArea = area,
    )

    private fun transactionForm(guide: Guide, repeats: Boolean = false, wallet: Boolean = false) = formSteps(
        guide,
        fields = listOfNotNull(
            "title" to Target.TransactionTitle, "category" to Target.TransactionCategory,
            ("wallet" to Target.TransactionWallet).takeIf { wallet }, "amount" to Target.TransactionAmount, "date" to Target.TransactionDate,
            "dateRule" to Target.TransactionDateRule,
            ("repeat" to Target.TransactionRepeat).takeIf { repeats }, "type" to Target.TransactionType,
        ),
        // Both are filled in already.
        waitsForNext = setOf(Target.TransactionRepeat, Target.TransactionWallet),
        save = Target.TransactionSave,
        until = CoachMarkEvent.TransactionSaved,
        area = Target.TransactionSheet,
    ).map { it.copy(skipsWhenAbsent = it.target == Target.TransactionWallet) }

    /** The `+` button adds a transaction only on the card's month face. */
    private fun monthFace(guide: Guide) = tap(
        guide, "monthFace", Target.DashboardFlipBack,
        until = TargetVisible(Target.DashboardBudgetToggle),
        skipIfVisible = Target.DashboardBudgetToggle,
    ).copy(isOnlyIfNeeded = true)

    private fun firstBudget(facts: CoachMarkFacts): List<CoachMarkStep> {
        val guide = Guide.FirstBudget
        val backToDashboard = tap(guide, "back", Target.BudgetsBack, until = TargetVisible(Target.DashboardAdd))
            .copy(claimsEvent = CoachMarkEvent.BudgetSaved, neutralTextKey = key(guide, "existingBack"))
        if (!facts.hasBudgetThisMonth) {
            return listOf(
                tap(guide, "define", Target.DashboardDefineBudget, until = TargetVisible(Target.BudgetsForm)),
                form(
                    guide, if (facts.hasIncomeThisMonth) "formWithIncome" else "form", Target.BudgetsForm,
                    until = CoachMarkEvent.BudgetSaved,
                ),
                backToDashboard,
            )
        }
        return listOf(
            info(guide, "existingCard", Target.DashboardMonthCard),
            tap(guide, "existingConfig", Target.DashboardConfig, until = TargetVisible(Target.BudgetsForm)),
            info(guide, "existingForm", Target.BudgetsForm),
            info(guide, "existingList", Target.BudgetsList, optional = true),
            // Nothing was saved in this branch, so its way back must not say so.
            tap(guide, "existingBack", Target.BudgetsBack, until = TargetVisible(Target.DashboardAdd)),
        )
    }

    private fun allocations(facts: CoachMarkFacts, mode: CoachMarkRunMode): List<CoachMarkStep> {
        val guide = Guide.Allocations
        val budgetFace = tap(
            guide, "budgetFace", Target.DashboardBudgetToggle,
            until = TargetVisible(Target.DashboardFlipBack),
            skipIfVisible = Target.DashboardFlipBack,
        )
        val steps = mutableListOf(budgetFace)
        if (facts.hasAllocationThisMonth) {
            steps += info(guide, "existingList", Target.DashboardAllocations, optional = true)
            steps += info(guide, "existingMissing", Target.DashboardMissingAllocation, skipsWhenAbsent = true)
            steps += info(guide, "existingAdd", Target.DashboardAdd)
            steps += info(guide, "existingTags", Target.DashboardTags, skipsWhenAbsent = true)
        } else {
            steps += tap(guide, "add", Target.DashboardAdd, until = TargetVisible(Target.AllocationSheet))
            steps += formSteps(
                guide,
                fields = listOf(
                    "category" to Target.AllocationCategory, "amount" to Target.AllocationAmount,
                    "recurring" to Target.AllocationRecurring,
                ),
                // Turning this on opens more options, which moving on would hide.
                waitsForNext = setOf(Target.AllocationRecurring),
                save = Target.AllocationSave,
                until = CoachMarkEvent.AllocationSaved,
                area = Target.AllocationSheet,
            )
            steps += info(guide, "note", Target.DashboardAllocations, optional = true)
        }
        // The chain ends here, so this is where a new user learns the guides have not gone away.
        if (mode == CoachMarkRunMode.Automatic) steps += info(guide, "allSet", null)
        return steps
    }

    private fun salaryAndExpenses(facts: CoachMarkFacts): List<CoachMarkStep> {
        val guide = Guide.SalaryAndExpenses
        val steps = mutableListOf(monthFace(guide))
        if (facts.hasRecurringTransaction) {
            steps += info(guide, "existingList", Target.DashboardTransactions, optional = true)
            steps += info(guide, "existingAdd", Target.DashboardAdd)
        } else {
            steps += tap(guide, "add", Target.DashboardAdd, until = TargetVisible(Target.TransactionSheet))
            steps += tap(guide, "mode", Target.TransactionMode, until = Event(CoachMarkEvent.TransactionModeRecurring))
            steps += transactionForm(guide, repeats = true)
            steps += info(guide, "note", Target.DashboardAdd)
        }
        return steps
    }

    private fun firstTransaction(facts: CoachMarkFacts): List<CoachMarkStep> {
        val guide = Guide.FirstTransaction
        if (!facts.hasAnyTransaction) {
            return listOf(
                monthFace(guide),
                tap(guide, "add", Target.DashboardAdd, until = TargetVisible(Target.TransactionSheet)),
            ) + transactionForm(guide, wallet = true) + info(guide, "note", Target.DashboardTransactions, optional = true)
        }
        return listOf(
            monthFace(guide),
            info(guide, "existingList", Target.DashboardTransactions, optional = true),
            info(guide, "existingAdd", Target.DashboardAdd),
        )
    }

    private fun creditCard(facts: CoachMarkFacts): List<CoachMarkStep> {
        val guide = Guide.CreditCard
        val steps = mutableListOf(
            tap(guide, "avatar", Target.DashboardAvatar, until = TargetVisible(Target.ProfileCreditCards)),
            tap(guide, "row", Target.ProfileCreditCards, until = TargetVisible(Target.CreditCardsAdd)),
        )
        if (facts.hasCreditCard) {
            steps += info(guide, "existingList", Target.CreditCardsList)
        } else {
            steps += tap(guide, "add", Target.CreditCardsAdd, until = TargetVisible(Target.AddCardForm))
            steps += formSteps(
                guide,
                fields = listOf(
                    "name" to Target.AddCardName, "account" to Target.AddCardAccount, "lastFour" to Target.AddCardLastFour,
                    "brand" to Target.AddCardBrand, "closingDay" to Target.AddCardClosingDay,
                    "dueDay" to Target.AddCardDueDay, "limit" to Target.AddCardLimit,
                ),
                // With one possible wallet it is filled in already.
                waitsForNext = setOf(Target.AddCardAccount),
                save = Target.AddCardSave,
                until = CoachMarkEvent.CreditCardSaved,
                area = Target.AddCardForm,
            ).map { step ->
                // With more it starts empty and has to be chosen: the step waits for that.
                if (step.target != Target.AddCardAccount || !facts.choosesCardWallet) step
                else step.copy(kind = CoachMarkStepKind.Action(Event(FieldFilled(Target.AddCardAccount))))
            }
            steps += info(guide, "note", Target.CreditCardsList, optional = true)
                .copy(claimsEvent = CoachMarkEvent.CreditCardSaved, neutralTextKey = key(guide, "noteNeutral"))
        }
        return steps
    }

    private fun budgetHistory(): List<CoachMarkStep> {
        val guide = Guide.BudgetHistory
        return listOf(
            tap(guide, "open", Target.DashboardHistory, until = Screen(HISTORY_ROUTE)),
            info(guide, "chart", Target.BudgetHistoryChart, tried = Event(CoachMarkEvent.HistoryMonthPicked), skipsWhenAbsent = true),
            info(guide, "filter", Target.BudgetHistoryFilter, tried = Event(CoachMarkEvent.HistoryFilterChanged), skipsWhenAbsent = true),
            info(guide, "range", Target.BudgetHistoryRange, tried = Event(CoachMarkEvent.HistoryRangeChanged), skipsWhenAbsent = true),
            // Before the projected months: opening one replaces the savings card.
            info(guide, "savings", Target.BudgetHistorySavings, tried = Event(CoachMarkEvent.HistorySavingsChanged), skipsWhenAbsent = true),
            info(
                guide, "projected", Target.BudgetHistoryProjected,
                tried = Event(CoachMarkEvent.HistoryProjectedMonthPicked),
                skipsWhenAbsent = true, skipIfVisible = Target.BudgetHistoryForecastCard,
            ),
            info(guide, "projectedCard", Target.BudgetHistoryForecastCard, skipsWhenAbsent = true),
            info(guide, "note", null),
        )
    }

    private fun dashboardTour(facts: CoachMarkFacts): List<CoachMarkStep> {
        val guide = Guide.DashboardTour
        return listOfNotNull(
            monthFace(guide),
            info(guide, "months", Target.DashboardMonthSelector, tried = Event(CoachMarkEvent.DashboardMonthChanged)),
            info(guide, "card", Target.DashboardMonthCard, tried = Event(CoachMarkEvent.DashboardDayChanged)),
            info(guide, "hide", Target.DashboardHideValues, skipsWhenAbsent = true),
            info(guide, "budgetToggle", Target.DashboardBudgetToggle, tried = TargetVisible(Target.DashboardFlipBack)),
            monthFace(guide),
            info(guide, "transactions", Target.DashboardTransactions, optional = true),
            info(guide, "search", Target.DashboardSearch, skipsWhenAbsent = true).copy(isLookOnly = true),
            info(guide, "add", Target.DashboardAdd),
            // Its menu is a window of its own, which the guide does not follow.
            info(guide, "switcher", Target.DashboardAccounts, skipsWhenAbsent = true).copy(isLookOnly = true).takeIf { facts.hasOtherWallets },
            info(guide, "space", Target.DashboardSpace),
            info(guide, "notifications", Target.DashboardNotifications),
            info(guide, "budgets", Target.DashboardBudgetsTab),
            info(guide, "wallets", Target.DashboardWallets),
            info(guide, "avatar", Target.DashboardAvatar),
        )
    }

    private fun wallets(): List<CoachMarkStep> {
        val guide = Guide.Wallets
        return listOf(
            tap(guide, "open", Target.DashboardWallets, until = TargetVisible(Target.WalletsList)),
            // A tap on a balance opens that account, which would end the guide here.
            info(guide, "list", Target.WalletsList).copy(isLookOnly = true),
            info(guide, "rename", Target.WalletsRename, skipsWhenAbsent = true),
            info(guide, "total", Target.WalletsTotal, skipsWhenAbsent = true),
            info(guide, "income", Target.WalletsIncome, skipsWhenAbsent = true),
            info(guide, "transfer", Target.WalletsTransfer, skipsWhenAbsent = true).copy(isLookOnly = true),
            info(guide, "new", Target.WalletsNew),
            info(guide, "linked", Target.WalletsLinked, skipsWhenAbsent = true).copy(isLookOnly = true),
        )
    }

    /**
     * Runs with "All wallets" on the dashboard, which the dashboard shows while this guide is on. With
     * the main account alone there is nothing to add up, so it shows how to get there.
     */
    private fun allWallets(facts: CoachMarkFacts): List<CoachMarkStep> {
        val guide = Guide.AllWallets
        if (!facts.hasOtherWallets) {
            return listOf(
                tap(guide, "open", Target.DashboardWallets, until = TargetVisible(Target.WalletsList)),
                info(guide, "new", Target.WalletsNew),
            )
        }
        // The chip's menu is a window of its own, which the guide does not follow: only to look at.
        fun chip(id: String) = info(guide, id, Target.DashboardAccounts).copy(isLookOnly = true)
        return listOf(
            monthFace(guide),
            chip("switcher"),
            info(guide, "card", Target.DashboardMonthCard),
            info(guide, "transactions", Target.DashboardTransactions, optional = true),
            info(guide, "budget", Target.DashboardConfig),
            info(guide, "add", Target.DashboardAdd),
            chip("count"),
            chip("views"),
        )
    }

    private fun familyGroup(facts: CoachMarkFacts): List<CoachMarkStep> {
        val guide = Guide.FamilyGroup
        val open = tap(guide, "open", Target.DashboardSpace, until = TargetVisible(Target.SpacesList))
        // Inside the spaces sheet: closing it goes back to the name that opens it.
        fun inSheet(step: CoachMarkStep) = step.copy(returnTo = open.id)
        val people = info(guide, "people", Target.GroupPeople)

        return when {
            facts.group == CoachMarkGroupFact.Limited -> listOfNotNull(
                monthFace(guide),
                info(guide, "memberCard", Target.DashboardMonthCard),
                info(guide, "memberLimits", Target.DashboardBudgetToggle, tried = TargetVisible(Target.DashboardFlipBack)),
                monthFace(guide),
                info(guide, "memberAdd", Target.DashboardAdd).takeIf { facts.canAddInGroup },
                info(guide, "memberMoney", Target.DashboardAdd).takeIf { facts.canAddInGroup },
                info(guide, "memberSpace", Target.DashboardSpace),
            )
            facts.group == CoachMarkGroupFact.Member -> listOf(
                open,
                inSheet(info(guide, "spaces", Target.SpacesList).copy(isLookOnly = true)),
                inSheet(tap(guide, "info", Target.SpacesInfo, until = TargetVisible(Target.GroupPeople))),
                people,
            )
            // No step for the place: on Android a group always lives in Google Drive. Creating one
            // opens its screen, so the last note is there and not on the dashboard as on iOS.
            facts.canCreateGroup -> listOf(
                open,
                inSheet(tap(guide, "create", Target.SpacesCreate, until = TargetVisible(Target.GroupCreateName))),
            ) + formSteps(
                guide,
                fields = listOf("name" to Target.GroupCreateName, "copy" to Target.GroupCreateCopy),
                // A switch: what it does should be seen before moving on.
                waitsForNext = setOf(Target.GroupCreateCopy),
                save = Target.GroupCreateSave,
                until = CoachMarkEvent.GroupCreated,
                area = Target.GroupCreateForm,
                returnTo = open.id,
            ) + people
            else -> listOf(open, inSheet(info(guide, "createPlan", Target.SpacesCreate).copy(isLookOnly = true)))
        }
    }

    private fun yourData(): List<CoachMarkStep> {
        val guide = Guide.YourData
        return listOf(
            tap(guide, "avatar", Target.DashboardAvatar, until = TargetVisible(Target.ProfileSettings)),
            // Backups, not sync: a login that can't sync has no sync row.
            tap(guide, "settings", Target.ProfileSettings, until = TargetVisible(Target.SettingsBackups)),
            info(guide, "sync", Target.SettingsSync, skipsWhenAbsent = true),
            info(guide, "backups", Target.SettingsBackups),
            info(guide, "import", Target.SettingsImport, skipsWhenAbsent = true),
        )
    }
}
