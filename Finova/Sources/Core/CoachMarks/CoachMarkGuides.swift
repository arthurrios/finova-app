//
//  CoachMarkGuides.swift
//  Finova
//

import Foundation

/// The step lists. Each guide reads the facts once, at start: when the result of a step already
/// exists its save step becomes a note that points at the result, which is what keeps a replay on a
/// user with data from ever asking them to write anything.
enum CoachMarkGuides {

    static func steps(
        for guide: CoachMarkGuideID, facts: CoachMarkFacts, mode: CoachMarkRunMode
    ) -> [CoachMarkStep] {
        let steps = guideSteps(for: guide, facts: facts, mode: mode)
        // A guide the app starts by itself first asks. One from Settings was already asked for.
        guard mode == .automatic, CoachMarkGuideID.automaticChain.contains(guide), !steps.isEmpty
        else { return steps }
        return [intro(guide)] + steps
    }

    private static func guideSteps(
        for guide: CoachMarkGuideID, facts: CoachMarkFacts, mode: CoachMarkRunMode
    ) -> [CoachMarkStep] {
        switch guide {
        case .firstBudget: return firstBudget(facts)
        case .allocations: return allocations(facts, mode: mode)
        case .salaryAndExpenses: return salaryAndExpenses(facts)
        case .firstTransaction: return firstTransaction(facts)
        case .creditCard: return creditCard(facts)
        case .budgetHistory: return budgetHistory()
        case .dashboardTour: return dashboardTour()
        case .wallets: return wallets()
        case .allWallets: return allWallets(facts)
        case .familyGroup: return familyGroup(facts)
        case .yourData: return yourData()
        }
    }

    // MARK: - Shared steps

    private static func key(_ guide: CoachMarkGuideID, _ step: String) -> String {
        "coachMarks.\(guide.rawValue).\(step)"
    }

    private static func info(
        _ guide: CoachMarkGuideID, _ id: String, _ target: CoachMarkTarget?, optional: Bool = false,
        tried: CoachMarkStep.Advance? = nil, skipsWhenAbsent: Bool = false,
        skipIfVisible: CoachMarkTarget? = nil
    ) -> CoachMarkStep {
        CoachMarkStep(
            id: id, target: target, textKey: key(guide, id), kind: .info,
            skipIfVisible: skipIfVisible, isTargetOptional: optional, triedBy: tried,
            skipsWhenAbsent: skipsWhenAbsent)
    }

    private static func intro(_ guide: CoachMarkGuideID) -> CoachMarkStep {
        var step = info(guide, "intro", nil)
        step.isIntro = true
        return step
    }

    private static func lookOnly(_ step: CoachMarkStep) -> CoachMarkStep {
        var step = step
        step.isLookOnly = true
        return step
    }

    private static func tap(
        _ guide: CoachMarkGuideID, _ id: String, _ target: CoachMarkTarget,
        until advance: CoachMarkStep.Advance, skipIfVisible: CoachMarkTarget? = nil
    ) -> CoachMarkStep {
        CoachMarkStep(
            id: id, target: target, textKey: key(guide, id), kind: .action(until: advance),
            skipIfVisible: skipIfVisible)
    }

    private static func form(
        _ guide: CoachMarkGuideID, _ id: String, _ target: CoachMarkTarget,
        until event: CoachMarkEvent
    ) -> CoachMarkStep {
        CoachMarkStep(
            id: id, target: target, textKey: key(guide, id), kind: .action(until: .event(event)),
            ownsKeyboard: true)
    }

    /// One step per field, each moving on when the field is filled or with Next. Saving stays the
    /// user's own act: only a real save ends the form. Leaving the form goes back to `opener`.
    private static func formSteps(
        _ guide: CoachMarkGuideID, fields: [(id: String, target: CoachMarkTarget)],
        waitsForNext: Set<CoachMarkTarget> = [], save: CoachMarkTarget, until event: CoachMarkEvent,
        area: CoachMarkTarget, returnTo opener: String = "add"
    ) -> [CoachMarkStep] {
        let steps = fields.map { field in
            var step = CoachMarkStep(
                id: field.id, target: field.target, textKey: key(guide, field.id), kind: .info,
                returnTo: opener, ownsKeyboard: true,
                triedBy: waitsForNext.contains(field.target) ? nil : .event(.fieldFilled(field.target)))
            step.touchArea = area
            return step
        }
        // Save refuses an empty field, and Next lets the user pass one: every field stays reachable.
        var saveStep = CoachMarkStep(
            id: "save", target: save, textKey: key(guide, "save"),
            kind: .action(until: .event(event)), returnTo: opener, ownsKeyboard: true)
        saveStep.touchArea = area
        return steps + [saveStep]
    }

    private static func transactionForm(
        _ guide: CoachMarkGuideID, repeats: Bool = false, wallet: Bool = false
    ) -> [CoachMarkStep] {
        formSteps(
            guide,
            fields: [
                ("title", .transactionTitle), ("category", .transactionCategory),
            ] + (wallet ? [("wallet", .transactionWallet)] : []) + [
                ("amount", .transactionAmount), ("date", .transactionDate),
                ("dateRule", .transactionDateRule),
            ] + (repeats ? [("repeat", .transactionRepeat)] : []) + [("type", .transactionType)],
            // Both open with something already chosen.
            waitsForNext: [.transactionRepeat, .transactionWallet],
            save: .transactionSave, until: .transactionSaved, area: .transactionSheet
        ).map { step in
            // There only with a wallet besides the main account.
            var step = step
            step.skipsWhenAbsent = step.target == .transactionWallet
            return step
        }
    }

    /// The `+` button adds a transaction only on the card's month face, so any guide that needs that
    /// meaning first brings the card back to it.
    private static func monthFace(_ guide: CoachMarkGuideID) -> CoachMarkStep {
        tap(
            guide, "monthFace", .dashboardFlipBack, until: .targetVisible(.dashboardBudgetToggle),
            skipIfVisible: .dashboardBudgetToggle)
    }

    // MARK: - Guides

    private static func firstBudget(_ facts: CoachMarkFacts) -> [CoachMarkStep] {
        let guide = CoachMarkGuideID.firstBudget
        var backToDashboard = tap(guide, "back", .budgetsBack, until: .targetVisible(.dashboardAdd))
        backToDashboard.claimsEvent = .budgetSaved
        backToDashboard.neutralTextKey = key(guide, "existingBack")

        guard facts.hasBudgetThisMonth else {
            return [
                tap(guide, "define", .dashboardDefineBudget, until: .targetVisible(.budgetsForm)),
                form(
                    guide, facts.hasIncomeThisMonth ? "formWithIncome" : "form", .budgetsForm,
                    until: .budgetSaved),
                backToDashboard,
            ]
        }
        return [
            info(guide, "existingCard", .dashboardMonthCard),
            tap(guide, "existingConfig", .dashboardConfig, until: .targetVisible(.budgetsForm)),
            info(guide, "existingForm", .budgetsForm),
            info(guide, "existingList", .budgetsList, optional: true),
            // Nothing was saved in this branch, so its way back must not say so.
            tap(guide, "existingBack", .budgetsBack, until: .targetVisible(.dashboardAdd)),
        ]
    }

    private static func allocations(
        _ facts: CoachMarkFacts, mode: CoachMarkRunMode
    ) -> [CoachMarkStep] {
        let guide = CoachMarkGuideID.allocations
        let budgetFace = tap(
            guide, "budgetFace", .dashboardBudgetToggle, until: .targetVisible(.dashboardFlipBack),
            skipIfVisible: .dashboardFlipBack)

        var steps = [budgetFace]
        if facts.hasAllocationThisMonth {
            steps += [
                info(guide, "existingList", .dashboardAllocations, optional: true),
                info(guide, "existingMissing", .dashboardMissingAllocation, skipsWhenAbsent: true),
                info(guide, "existingAdd", .dashboardAdd),
                info(guide, "existingTags", .dashboardTags, skipsWhenAbsent: true),
            ]
        } else {
            steps += [
                tap(guide, "add", .dashboardAdd, until: .targetVisible(.allocationSheet)),
            ]
            steps += formSteps(
                guide,
                fields: [
                    ("category", .allocationCategory), ("amount", .allocationAmount),
                    ("recurring", .allocationRecurring),
                ],
                // Turning this on opens more options, which moving on would hide.
                waitsForNext: [.allocationRecurring],
                save: .allocationSave, until: .allocationSaved, area: .allocationSheet)
            steps.append(info(guide, "note", .dashboardAllocations, optional: true))
        }
        // The chain ends here, so this is where a new user learns the guides have not gone away.
        if mode == .automatic {
            steps.append(info(guide, "allSet", nil))
        }
        return steps
    }

    private static func salaryAndExpenses(_ facts: CoachMarkFacts) -> [CoachMarkStep] {
        let guide = CoachMarkGuideID.salaryAndExpenses
        var steps = [monthFace(guide)]

        if facts.hasRecurringTransaction {
            steps += [
                info(guide, "existingList", .dashboardTransactions, optional: true),
                info(guide, "existingAdd", .dashboardAdd),
            ]
        } else {
            steps += [
                tap(guide, "add", .dashboardAdd, until: .targetVisible(.transactionSheet)),
                tap(guide, "mode", .transactionMode, until: .event(.transactionModeRecurring)),
            ]
            steps += transactionForm(guide, repeats: true)
            steps.append(info(guide, "note", .dashboardAdd))
        }
        return steps
    }

    private static func firstTransaction(_ facts: CoachMarkFacts) -> [CoachMarkStep] {
        let guide = CoachMarkGuideID.firstTransaction
        guard facts.hasAnyTransaction else {
            return [
                monthFace(guide),
                tap(guide, "add", .dashboardAdd, until: .targetVisible(.transactionSheet)),
            ] + transactionForm(guide, wallet: true) + [
                info(guide, "note", .dashboardTransactions, optional: true),
            ]
        }
        return [
            monthFace(guide),
            info(guide, "existingList", .dashboardTransactions, optional: true),
            info(guide, "existingAdd", .dashboardAdd),
        ]
    }

    private static func creditCard(_ facts: CoachMarkFacts) -> [CoachMarkStep] {
        let guide = CoachMarkGuideID.creditCard
        var steps = [
            tap(guide, "avatar", .dashboardAvatar, until: .targetVisible(.profileCreditCards)),
            tap(guide, "row", .profileCreditCards, until: .targetVisible(.creditCardsAdd)),
        ]
        if facts.hasCreditCard {
            steps.append(info(guide, "existingList", .creditCardsList))
        } else {
            steps += [
                tap(guide, "add", .creditCardsAdd, until: .targetVisible(.addCardForm)),
            ]
            steps += formSteps(
                guide,
                fields: [
                    ("name", .addCardName), ("account", .addCardAccount), ("lastFour", .addCardLastFour), ("brand", .addCardBrand),
                    ("closingDay", .addCardClosingDay), ("dueDay", .addCardDueDay),
                    ("limit", .addCardLimit),
                ],
                save: .addCardSave, until: .creditCardSaved, area: .addCardForm
            ).map { step in
                // Someone who sees only a part of a group has no wallet to choose.
                var step = step
                step.skipsWhenAbsent = step.target == .addCardAccount
                return step
            }
            var note = info(guide, "note", .creditCardsList, optional: true)
            note.claimsEvent = .creditCardSaved
            note.neutralTextKey = key(guide, "noteNeutral")
            steps.append(note)
        }
        return steps
    }

    private static func budgetHistory() -> [CoachMarkStep] {
        let guide = CoachMarkGuideID.budgetHistory
        return [
            // The history now lives in the Budgets tab, embedded: its chart showing is the way in.
            tap(guide, "open", .dashboardHistory, until: .targetVisible(.budgetHistoryChart)),
            lookOnly(info(guide, "switcher", .budgetsAccounts, skipsWhenAbsent: true)),
            info(guide, "chart", .budgetHistoryChart, tried: .event(.historyMonthPicked), skipsWhenAbsent: true),
            info(guide, "filter", .budgetHistoryFilter, tried: .event(.historyFilterChanged), skipsWhenAbsent: true),
            info(guide, "range", .budgetHistoryRange, tried: .event(.historyRangeChanged), skipsWhenAbsent: true),
            // Before the projected months: opening one replaces the savings card.
            info(guide, "savings", .budgetHistorySavings, tried: .event(.historySavingsChanged), skipsWhenAbsent: true),
            info(
                guide, "projected", .budgetHistoryProjected, tried: .event(.historyProjectedMonthPicked),
                skipsWhenAbsent: true, skipIfVisible: .budgetHistoryForecastCard),
            info(guide, "projectedCard", .budgetHistoryForecastCard, skipsWhenAbsent: true),
            info(guide, "note", nil),
        ]
    }

    private static func dashboardTour() -> [CoachMarkStep] {
        let guide = CoachMarkGuideID.dashboardTour
        return [
            monthFace(guide),
            info(guide, "months", .dashboardMonthSelector, tried: .event(.dashboardMonthChanged)),
            info(guide, "card", .dashboardMonthCard, tried: .event(.dashboardDayChanged)),
            info(guide, "hide", .dashboardHideValues, skipsWhenAbsent: true),
            info(guide, "budgetToggle", .dashboardBudgetToggle, tried: .targetVisible(.dashboardFlipBack)),
            monthFace(guide),
            info(guide, "transactions", .dashboardTransactions, optional: true),
            lookOnly(info(guide, "search", .dashboardSearch, skipsWhenAbsent: true)),
            info(guide, "add", .dashboardAdd),
            // Its list is a system menu, which opens under the guide.
            lookOnly(info(guide, "switcher", .dashboardAccounts, skipsWhenAbsent: true)),
            info(guide, "space", .dashboardSpace),
            info(guide, "notifications", .dashboardNotifications),
            info(guide, "budgets", .dashboardHistory),
            info(guide, "wallets", .dashboardWallets),
            info(guide, "avatar", .dashboardAvatar),
        ]
    }

    private static func wallets() -> [CoachMarkStep] {
        let guide = CoachMarkGuideID.wallets
        return [
            tap(guide, "open", .dashboardWallets, until: .targetVisible(.walletsList)),
            // A tap on a balance goes to Home on that account, which would end the guide here.
            lookOnly(info(guide, "list", .walletsList)),
            info(guide, "rename", .walletsRename, skipsWhenAbsent: true),
            info(guide, "total", .walletsTotal, skipsWhenAbsent: true),
            info(guide, "income", .walletsIncome, skipsWhenAbsent: true),
            lookOnly(info(guide, "transfer", .walletsTransfer, skipsWhenAbsent: true)),
            info(guide, "new", .walletsNew),
            lookOnly(info(guide, "linked", .walletsLinked, skipsWhenAbsent: true)),
        ]
    }

    /// Runs with "All wallets" on the dashboard: see `CoachMarkNavigating`. With the main account alone
    /// there is nothing to add up, so it shows how to get there.
    private static func allWallets(_ facts: CoachMarkFacts) -> [CoachMarkStep] {
        let guide = CoachMarkGuideID.allWallets
        guard facts.hasOtherWallets else {
            return [
                tap(guide, "open", .dashboardWallets, until: .targetVisible(.walletsList)),
                info(guide, "new", .walletsNew),
            ]
        }
        // The chip's list is a system menu, which opens under the guide: only to look at.
        return [
            monthFace(guide),
            lookOnly(info(guide, "switcher", .dashboardAccounts)),
            info(guide, "card", .dashboardMonthCard),
            info(guide, "transactions", .dashboardTransactions, optional: true),
            info(guide, "budget", .dashboardConfig),
            info(guide, "add", .dashboardAdd),
            lookOnly(info(guide, "count", .dashboardAccounts)),
            lookOnly(info(guide, "views", .dashboardAccounts)),
        ]
    }

    private static func familyGroup(_ facts: CoachMarkFacts) -> [CoachMarkStep] {
        let guide = CoachMarkGuideID.familyGroup
        let open = tap(guide, "open", .dashboardSpace, until: .targetVisible(.spacesList))
        /// Inside the spaces sheet: closing it goes back to the name that opens it.
        func inSheet(_ step: CoachMarkStep) -> CoachMarkStep {
            var step = step
            step.returnTo = open.id
            return step
        }

        switch facts.group {
        case .limited:
            return [
                monthFace(guide),
                info(guide, "memberCard", .dashboardMonthCard),
                info(guide, "memberLimits", .dashboardBudgetToggle, tried: .targetVisible(.dashboardFlipBack)),
                monthFace(guide),
            ] + (facts.canAddInGroup
                ? [info(guide, "memberAdd", .dashboardAdd), info(guide, "memberMoney", .dashboardAdd)] : [])
                + [info(guide, "memberSpace", .dashboardSpace)]
        case .member:
            return [
                open,
                inSheet(lookOnly(info(guide, "spaces", .spacesList))),
                inSheet(tap(guide, "info", .spacesInfo, until: .targetVisible(.groupPeople))),
                info(guide, "people", .groupPeople),
            ]
        case .none where facts.canCreateGroup:
            return [
                open,
                inSheet(tap(guide, "create", .spacesCreate, until: .targetVisible(.groupCreateName))),
            ] + formSteps(
                guide,
                fields: [
                    ("name", .groupCreateName), ("place", .groupCreatePlace), ("copy", .groupCreateCopy),
                ],
                // Both open or switch something the user should see before moving on.
                waitsForNext: [.groupCreatePlace, .groupCreateCopy],
                save: .groupCreateSave, until: .groupCreated, area: .groupCreateForm, returnTo: open.id
            ).map { step in
                // No choice of place on some builds.
                var step = step
                step.skipsWhenAbsent = step.target == .groupCreatePlace
                return step
            } + [info(guide, "note", .dashboardSpace)]
        case .none:
            return [open, inSheet(lookOnly(info(guide, "createPlan", .spacesCreate)))]
        }
    }

    private static func yourData() -> [CoachMarkStep] {
        let guide = CoachMarkGuideID.yourData
        return [
            tap(guide, "avatar", .dashboardAvatar, until: .targetVisible(.profileSettings)),
            tap(guide, "settings", .profileSettings, until: .targetVisible(.settingsSync)),
            info(guide, "sync", .settingsSync),
            info(guide, "backups", .settingsBackups),
            info(guide, "import", .settingsImport, skipsWhenAbsent: true),
        ]
    }
}
