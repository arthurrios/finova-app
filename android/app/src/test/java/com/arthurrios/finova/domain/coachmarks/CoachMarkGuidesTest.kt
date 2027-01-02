package com.arthurrios.finova.domain.coachmarks

import com.arthurrios.finova.domain.coachmarks.CoachMarkRunMode.Automatic
import com.arthurrios.finova.domain.coachmarks.CoachMarkRunMode.Replay
import com.arthurrios.finova.domain.coachmarks.CoachMarkTarget as Target
import com.arthurrios.finova.ui.coachmarks.CoachMarkStrings
import java.io.File
import javax.xml.parsers.DocumentBuilderFactory
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class CoachMarkGuidesTest {
    private val nothing = CoachMarkFacts()
    private val withBudget = CoachMarkFacts(hasAnyBudget = true)
    private val everything = CoachMarkFacts(
        hasAnyBudget = true, hasBudgetThisMonth = true, hasAnyAllocation = true, hasAllocationThisMonth = true,
        hasRecurringTransaction = true, hasAnyTransaction = true, hasCreditCard = true, hasOtherWallets = true,
    )
    private val saveEvents = listOf(
        CoachMarkEvent.BudgetSaved, CoachMarkEvent.AllocationSaved, CoachMarkEvent.TransactionSaved, CoachMarkEvent.CreditCardSaved,
    )

    private fun steps(guide: CoachMarkGuideId, facts: CoachMarkFacts = nothing, mode: CoachMarkRunMode = Replay) =
        CoachMarkGuides.steps(guide, facts, mode)

    private fun ids(guide: CoachMarkGuideId, facts: CoachMarkFacts = nothing) = steps(guide, facts).map { it.id }

    private fun writesData(step: CoachMarkStep) =
        saveEvents.any { step.kind == CoachMarkStepKind.Action(CoachMarkAdvance.Event(it)) }

    private fun session(guide: CoachMarkGuideId, facts: CoachMarkFacts = nothing) =
        CoachMarkSession(guide, Replay, steps(guide, facts))

    private fun CoachMarkSession.at(id: String): CoachMarkSession {
        var session = this
        while (session.step.id != id) session = session.advanced()!!
        return session
    }

    // Replay -----------------------------------------------------------------------------------

    @Test fun everyFormStepKeepsItsWholeFormReachable() {
        // Save refuses an empty field, so the user must be able to reach every field on the Save step.
        val forms = mapOf(
            CoachMarkGuideId.SalaryAndExpenses to Target.TransactionSheet,
            CoachMarkGuideId.FirstTransaction to Target.TransactionSheet,
            CoachMarkGuideId.Allocations to Target.AllocationSheet,
            CoachMarkGuideId.CreditCard to Target.AddCardForm,
        )
        for ((guide, form) in forms) {
            val formSteps = steps(guide, withBudget).filter { it.returnTo == "add" }
            assertTrue(guide.name, formSteps.any { it.id == "save" })
            formSteps.forEach { assertEquals("${guide.name}.${it.id}", form, it.touchArea) }
        }
    }

    @Test fun withExistingDataAGuideShowsNotesOnlyAndNeverOpensAForm() {
        CoachMarkGuideId.entries.forEach { guide ->
            val list = steps(guide, everything)
            assertFalse("$guide asks to save", list.any(::writesData))
            assertFalse("$guide opens a form", list.any { it.ownsKeyboard })
            assertTrue(list.isNotEmpty())
        }
    }

    @Test fun replayOnANewUserAsksForTheRealAction() {
        assertTrue(steps(CoachMarkGuideId.FirstBudget).any(::writesData))
    }

    @Test fun allSetCardOnlyEndsTheAutomaticChain() {
        assertNull(CoachMarkGuides.steps(CoachMarkGuideId.Allocations, nothing, Automatic).last().target)
        assertNotNull(CoachMarkGuides.steps(CoachMarkGuideId.Allocations, nothing, Replay).last().target)
    }

    // Step lists -------------------------------------------------------------------------------

    @Test fun salaryGuideWalksEveryFieldThenTheSave() {
        assertEquals(
            listOf("monthFace", "add", "mode", "title", "category", "amount", "date", "dateRule", "repeat", "type", "save", "note"),
            ids(CoachMarkGuideId.SalaryAndExpenses),
        )
    }

    @Test fun transactionGuideWalksEveryField() {
        assertEquals(
            listOf("monthFace", "add", "title", "category", "wallet", "amount", "date", "dateRule", "type", "save", "note"),
            ids(CoachMarkGuideId.FirstTransaction),
        )
    }

    @Test fun categoryAndCardFormsWalkEveryField() {
        assertEquals(
            listOf("budgetFace", "add", "category", "amount", "recurring", "save", "note"),
            ids(CoachMarkGuideId.Allocations, withBudget),
        )
        assertEquals(
            listOf("avatar", "row", "add", "name", "account", "lastFour", "brand", "closingDay", "dueDay", "limit", "save", "note"),
            ids(CoachMarkGuideId.CreditCard),
        )
    }

    /** Filled in with one wallet, so Next goes on. With more it starts empty and only choosing goes on. */
    @Test fun theCardsWalletStepWaitsOnlyWhenThereIsAChoice() {
        fun step(facts: CoachMarkFacts) = steps(CoachMarkGuideId.CreditCard, facts).first { it.id == "account" }
        assertEquals(CoachMarkStepKind.Info, step(CoachMarkFacts()).kind)
        assertEquals(
            CoachMarkStepKind.Action(CoachMarkAdvance.Event(CoachMarkEvent.FieldFilled(Target.AddCardAccount))),
            step(CoachMarkFacts(hasOtherWallets = true, choosesCardWallet = true)).kind,
        )
    }

    @Test fun budgetGuide() {
        assertEquals(listOf("define", "form", "back"), ids(CoachMarkGuideId.FirstBudget))
        assertEquals(
            listOf("existingCard", "existingConfig", "existingForm", "existingList", "existingBack"),
            ids(CoachMarkGuideId.FirstBudget, everything),
        )
    }

    @Test fun budgetFormNamesTheSuggestionOnlyWhenThereIsIncome() {
        fun key(facts: CoachMarkFacts) = steps(CoachMarkGuideId.FirstBudget, facts).first { it.target == Target.BudgetsForm }.textKey
        assertEquals("coachMarks.firstBudget.form", key(nothing))
        assertEquals("coachMarks.firstBudget.formWithIncome", key(CoachMarkFacts(hasIncomeThisMonth = true)))
    }

    @Test fun budgetHistoryGuideHasEightStepsAndNoNoteHoldsItUp() {
        val list = steps(CoachMarkGuideId.BudgetHistory)
        assertEquals(listOf("open", "chart", "filter", "range", "savings", "projected", "projectedCard", "note"), list.map { it.id })
        assertTrue(list.drop(1).dropLast(1).all { it.skipsWhenAbsent })
        assertNull(list.last().target)
    }

    @Test fun tourCoversTheDashboard() {
        assertEquals(
            listOf("monthFace", "months", "card", "hide", "budgetToggle", "monthFace", "transactions", "search", "add", "switcher", "space", "notifications", "budgets", "wallets", "avatar"),
            ids(CoachMarkGuideId.DashboardTour, CoachMarkFacts(hasOtherWallets = true)),
        )
        // With the main account alone there is no switcher, so the counter never promises it.
        assertFalse("switcher" in ids(CoachMarkGuideId.DashboardTour))
    }

    @Test fun repeatStepWaitsForNextSoItsOptionsStayInView() {
        assertNull(steps(CoachMarkGuideId.Allocations, withBudget).first { it.id == "recurring" }.triedBy)
    }

    @Test fun everyFormStepIsOnItsOwnField() {
        val wholeForms = listOf(Target.AllocationSheet, Target.TransactionSheet, Target.AddCardForm)
        CoachMarkGuideId.entries.forEach { guide ->
            steps(guide, withBudget).filter { it.returnTo != null }.forEach { step ->
                assertFalse(step.id, step.target == null || step.target in wholeForms)
            }
        }
    }

    @Test fun onlyFormStepsOwnTheKeyboard() {
        CoachMarkGuideId.entries.forEach { guide ->
            steps(guide, mode = Automatic).filter { it.ownsKeyboard }.forEach { step ->
                assertTrue("$guide.${step.id}", writesData(step) || step.returnTo != null)
            }
        }
    }

    // Groups, wallets and data ----------------------------------------------------------------------

    private val member = CoachMarkFacts(group = CoachMarkGroupFact.Member)
    private val limited = CoachMarkFacts(group = CoachMarkGroupFact.Limited, canAddInGroup = true)
    private val owner = CoachMarkFacts(canCreateGroup = true)

    @Test fun familyGuideFitsHowThePersonStandsWithGroups() {
        val guide = CoachMarkGuideId.FamilyGroup
        assertEquals(listOf("open", "createPlan"), ids(guide))
        assertEquals(listOf("open", "create", "name", "copy", "save", "people"), ids(guide, owner))
        assertEquals(listOf("open", "spaces", "info", "people"), ids(guide, member))
        assertEquals(listOf("monthFace", "memberCard", "memberLimits", "monthFace", "memberAdd", "memberMoney", "memberSpace"), ids(guide, limited))
        assertEquals(listOf("monthFace", "memberCard", "memberLimits", "monthFace", "memberSpace"), ids(guide, limited.copy(canAddInGroup = false)))
    }

    @Test fun allWalletsShowsTheViewOrHowToGetIt() {
        val guide = CoachMarkGuideId.AllWallets
        assertEquals(listOf("open", "new"), ids(guide))
        val list = steps(guide, CoachMarkFacts(hasOtherWallets = true))
        assertEquals(listOf("monthFace", "switcher", "card", "transactions", "budget", "add", "count", "views"), list.map { it.id })
        // The chip's menu is a window the guide does not follow, so a touch there would lead nowhere.
        assertTrue(list.filter { it.target == Target.DashboardAccounts }.all { it.isLookOnly })
    }

    /** Most people have only the main account, so nothing about wallets may hold these guides up. */
    @Test fun stepsAboutWalletsPassWhenThereIsOnlyTheMainAccount() {
        mapOf(
            CoachMarkGuideId.DashboardTour to listOf("hide", "search", "switcher"),
            CoachMarkGuideId.FirstTransaction to listOf("wallet"),
            CoachMarkGuideId.Wallets to listOf("rename", "total", "income", "transfer", "linked"),
        ).forEach { (guide, names) ->
            names.forEach { name -> assertTrue("$guide.$name", steps(guide, CoachMarkFacts(hasOtherWallets = guide == CoachMarkGuideId.DashboardTour)).first { it.id == name }.skipsWhenAbsent) }
        }
        assertEquals("existingTags", ids(CoachMarkGuideId.Allocations, everything).last())
    }

    @Test fun onlyARealGroupEndsTheCreateForm() {
        val save = session(CoachMarkGuideId.FamilyGroup, owner).at("save")
        assertTrue(save.isSatisfied(by = CoachMarkEvent.GroupCreated))
        assertEquals("open", save.wentBack(save.step.returnTo!!).step.id)
    }

    @Test fun someoneWithAPartOfAGroupOnlySeesGuidesThatFit() {
        assertEquals(CoachMarkGuideId.entries, CoachMarkGuideId.available(member))
        assertEquals(listOf(CoachMarkGuideId.FamilyGroup, CoachMarkGuideId.FirstTransaction), CoachMarkGuideId.available(limited))
        assertEquals(listOf(CoachMarkGuideId.FamilyGroup), CoachMarkGuideId.available(limited.copy(canAddInGroup = false)))
    }

    @Test fun walletAndDataGuides() {
        assertEquals(listOf("open", "list", "rename", "total", "income", "transfer", "new", "linked"), ids(CoachMarkGuideId.Wallets))
        assertEquals(listOf("avatar", "settings", "sync", "backups", "import"), ids(CoachMarkGuideId.YourData))
    }

    @Test fun aListWhereATapWouldLeaveTheGuideIsOnlyToLookAt() {
        assertTrue(steps(CoachMarkGuideId.Wallets).first { it.id == "list" }.isLookOnly)
        assertTrue(steps(CoachMarkGuideId.FamilyGroup, member).first { it.id == "spaces" }.isLookOnly)
        // A step that waits for a tap must take it.
        (allFacts.flatMap { facts -> CoachMarkGuideId.entries.flatMap { steps(it, facts) } }).filter { it.isAction }
            .forEach { assertFalse(it.textKey, it.isLookOnly) }
    }

    // Moving through a session -----------------------------------------------------------------

    @Test fun everySaveStepAdvancesOnlyOnItsEvent() {
        val form = session(CoachMarkGuideId.FirstBudget).advanced()!!
        assertEquals("form", form.step.id)
        assertFalse(form.isSatisfied(by = CoachMarkEvent.TransactionSaved))
        assertTrue(form.isSatisfied(by = CoachMarkEvent.BudgetSaved))
    }

    @Test fun fillingAFieldMovesItsStepOnButOnlyASaveEndsTheForm() {
        val base = session(CoachMarkGuideId.FirstTransaction)
        val title = base.at("title")
        assertTrue(title.isTried(by = CoachMarkEvent.FieldFilled(Target.TransactionTitle)))
        assertFalse(title.isTried(by = CoachMarkEvent.FieldFilled(Target.TransactionAmount)))
        val save = base.at("save")
        assertTrue(save.step.isAction)
        assertTrue(save.isSatisfied(by = CoachMarkEvent.TransactionSaved))
    }

    @Test fun closingASheetUnsavedReturnsToTheButtonThatOpenedIt() {
        val field = session(CoachMarkGuideId.Allocations, withBudget).at("category")
        assertEquals("add", field.wentBack(field.step.returnTo!!).step.id)
    }

    @Test fun advancingPastTheLastStepFinishes() {
        var session = session(CoachMarkGuideId.BudgetHistory)
        while (!session.isLastStep) session = session.advanced()!!
        assertNull(session.advanced())
    }

    @Test fun counterLeavesOutStepsThatWereSkipped() {
        val total = steps(CoachMarkGuideId.DashboardTour).size
        val skipped = session(CoachMarkGuideId.DashboardTour).skipped()!!
        assertEquals(1, skipped.shownPosition)
        // The second "turn the card back" counts only when it is really needed.
        assertEquals(total - 2, skipped.shownTotal)
        assertEquals(2, skipped.advanced()!!.shownPosition)
    }

    @Test fun tourNotesMoveOnWhenTheUserTriesThem() {
        val months = session(CoachMarkGuideId.DashboardTour).skipped()!!
        assertEquals("months", months.step.id)
        assertTrue(months.isTried(by = CoachMarkEvent.DashboardMonthChanged))
        assertFalse(months.isTried(by = CoachMarkEvent.DashboardDayChanged))
        assertFalse(months.isSatisfied(by = CoachMarkEvent.DashboardMonthChanged))
    }

    // Text -------------------------------------------------------------------------------------

    private val allFacts = listOf(nothing, CoachMarkFacts(hasIncomeThisMonth = true), withBudget, everything, owner, member, limited)

    private fun allStepKeys() = CoachMarkGuideId.entries.flatMap { guide ->
        allFacts.flatMap { facts ->
            CoachMarkRunMode.entries.flatMap { mode -> CoachMarkGuides.steps(guide, facts, mode).flatMap { listOfNotNull(it.textKey, it.neutralTextKey) } }
        }
    }.toSet()

    private fun strings(folder: String): Map<String, String> {
        val document = DocumentBuilderFactory.newInstance().newDocumentBuilder().parse(File("src/main/res/$folder/strings.xml"))
        val nodes = document.getElementsByTagName("string")
        return (0 until nodes.length).associate { index ->
            val node = nodes.item(index)
            node.attributes.getNamedItem("name").nodeValue to node.textContent
        }
    }

    private fun resourceName(key: String) =
        Regex("([a-z0-9])([A-Z])").replace(key) { "${it.groupValues[1]}_${it.groupValues[2].lowercase()}" }.replace('.', '_').lowercase()

    @Test fun everyStepHasTextInBothLanguages() {
        val keys = allStepKeys() + CoachMarkGuideId.entries.flatMap { listOf(it.titleKey, it.subtitleKey) } +
            listOf("next", "done", "stop", "start", "notNow", "gotIt").map { "coachMarks.button.$it" } +
            "coachMarks.badge.yourTurn"
        keys.forEach { key -> assertNotNull(key, CoachMarkStrings.resource(key)) }
        listOf("title", "message", "thisGuide", "allGuides", "cancel").forEach { id ->
            listOf("values", "values-pt-rBR").forEach { folder -> assertNotNull("$folder: stop.$id", strings(folder)[resourceName("coachMarks.stop.$id")]) }
        }
        listOf("values", "values-pt-rBR").forEach { folder ->
            val strings = strings(folder)
            keys.forEach { key -> assertNotNull("$folder: $key", strings[resourceName(key)]) }
        }
    }

    @Test fun noGuideMentionsWhatThisVersionDoesNotHave() {
        // A group's place is always Google Drive on Android.
        val forbidden = listOf("icloud", "csv", "excel", "open finance", "iphone")
        listOf("values", "values-pt-rBR").forEach { folder ->
            val strings = strings(folder)
            allStepKeys().forEach { key ->
                val text = strings.getValue(resourceName(key)).lowercase()
                forbidden.forEach { word -> assertFalse("$key says $word", word in text) }
            }
        }
    }

    @Test fun theDateRuleMentionsWeekendsAndNotHolidays() {
        listOf("values", "values-pt-rBR").forEach { folder ->
            val text = strings(folder).getValue("coach_marks_first_transaction_date_rule").lowercase()
            assertFalse(text, "holiday" in text || "feriado" in text)
        }
    }

    // Intro, your turn, and saves the run really made (iOS 26f8e9a5, 85f8f602) -------------------

    private val allModes = CoachMarkRunMode.entries

    /** Every guide, in every mode, for an empty ledger, one with income, and a full one. */
    private fun everyStepList(): List<Pair<String, List<CoachMarkStep>>> = CoachMarkGuideId.entries.flatMap { guide ->
        listOf("empty" to nothing, "income" to CoachMarkFacts(hasIncomeThisMonth = true), "existing" to everything).flatMap { (name, facts) ->
            allModes.map { mode -> "$guide.$name.$mode" to CoachMarkGuides.steps(guide, facts, mode) }
        }
    }

    @Test fun everyAutomaticGuideOpensWithAnIntroThatAsksFirst() {
        CoachMarkGuideId.automaticChain.forEach { guide ->
            val list = CoachMarkGuides.steps(guide, withBudget, Automatic)
            val intro = list.first()
            assertTrue("$guide", intro.isIntro)
            assertNull(intro.target)
            assertEquals("coachMarks.${guide.key}.intro", intro.textKey)
            assertEquals(1, list.count { it.isIntro })
        }
    }

    @Test fun aGuideFromSettingsHasNoIntro() {
        CoachMarkGuideId.entries.forEach { guide -> assertFalse("$guide", steps(guide).any { it.isIntro }) }
    }

    @Test fun theIntroIsNotCountedAsAStep() {
        val list = CoachMarkGuides.steps(CoachMarkGuideId.FirstBudget, nothing, Automatic)
        val session = CoachMarkSession(CoachMarkGuideId.FirstBudget, Automatic, list).advanced()!!
        assertEquals(1, session.shownPosition)
        assertEquals(list.size - 1, session.shownTotal)
    }

    @Test fun everyStepThatWaitsForATapSaysHowToContinue() {
        mapOf("values" to "to continue.", "values-pt-rBR" to "para continuar.").forEach { (folder, ending) ->
            val strings = strings(folder)
            everyStepList().forEach { (name, list) ->
                list.filter { it.isAction }.forEach { step ->
                    assertTrue("$folder $name: ${step.textKey}", strings.getValue(resourceName(step.textKey)).endsWith(ending))
                }
            }
        }
    }

    /** Only a step that waits for the user may say what to do "to continue". A note has Next. */
    @Test fun aNoteNeverSaysTheUserMustActToContinue() {
        mapOf("values" to "to continue", "values-pt-rBR" to "para continuar").forEach { (folder, phrase) ->
            val strings = strings(folder)
            everyStepList().forEach { (name, list) ->
                list.filter { !it.isAction }.forEach { step ->
                    assertFalse("$folder $name: ${step.textKey}", phrase in strings.getValue(resourceName(step.textKey)).lowercase())
                }
            }
        }
    }

    private val claims = mapOf(
        "values" to Regex("""\b(is|was|been) (saved|added)\b|\byour \w+ is here\b""", RegexOption.IGNORE_CASE),
        "values-pt-rBR" to Regex("""\b(salv[oa]s?|adicionad[oa]s?)\b""", RegexOption.IGNORE_CASE),
    )

    /** A guide may only say something was saved or added after the user really saved it in this run. */
    @Test fun noStepClaimsASaveThatThisRunDidNotMake() {
        claims.forEach { (folder, claim) ->
            val strings = strings(folder)
            everyStepList().forEach { (name, list) ->
                var didSave = false
                list.forEach { step ->
                    if (claim.containsMatchIn(strings.getValue(resourceName(step.textKey)))) {
                        assertTrue("$folder $name: ${step.textKey} claims a save", didSave)
                    }
                    if (writesData(step)) didSave = true
                }
            }
        }
    }

    @Test fun everyTextThatClaimsASaveIsGuardedAtRuntime() {
        val strings = strings("values")
        val claim = claims.getValue("values")
        everyStepList().forEach { (name, list) ->
            list.filter { claim.containsMatchIn(strings.getValue(resourceName(it.textKey))) }.forEach { step ->
                assertNotNull("$name: ${step.textKey}", step.claimsEvent)
                val neutral = step.neutralTextKey
                assertNotNull("$name: ${step.textKey}", neutral)
                assertFalse(claim.containsMatchIn(strings.getValue(resourceName(neutral!!))))
            }
        }
    }

    @Test fun aSavedTextShowsOnlyIfTheSaveFiredInThisRun() {
        listOf(
            Triple(CoachMarkGuideId.FirstBudget, CoachMarkEvent.BudgetSaved, "coachMarks.firstBudget.back" to "coachMarks.firstBudget.existingBack"),
            Triple(CoachMarkGuideId.CreditCard, CoachMarkEvent.CreditCardSaved, "coachMarks.creditCard.note" to "coachMarks.creditCard.noteNeutral"),
        ).forEach { (guide, event, keys) ->
            val (claimKey, neutralKey) = keys
            val list = steps(guide)
            // Moved past the save by any route other than the save itself.
            var skipped = CoachMarkSession(guide, Replay, list)
            while (skipped.step.textKey != claimKey) skipped = skipped.advanced()!!
            assertEquals("$guide", neutralKey, skipped.shownTextKey)
            // The real save fired on the save step.
            var saved = CoachMarkSession(guide, Replay, list)
            while (!saved.isSatisfied(by = event)) saved = saved.advanced()!!
            saved = saved.recorded(event)
            while (saved.step.textKey != claimKey) saved = saved.advanced()!!
            assertEquals("$guide", claimKey, saved.shownTextKey)
        }
    }

    @Test fun theExistingBudgetBranchHasItsOwnWayBack() {
        val existing = CoachMarkFacts(hasAnyBudget = true, hasBudgetThisMonth = true)
        allModes.forEach { mode ->
            val list = CoachMarkGuides.steps(CoachMarkGuideId.FirstBudget, existing, mode)
            assertEquals("coachMarks.firstBudget.existingBack", list.last().textKey)
            assertFalse(list.any { it.textKey == "coachMarks.firstBudget.back" })
        }
    }
}
