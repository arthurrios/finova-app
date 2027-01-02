package com.arthurrios.finova.ui.coachmarks

import com.arthurrios.finova.domain.coachmarks.CoachMarkAdvance
import com.arthurrios.finova.domain.coachmarks.CoachMarkEvent
import com.arthurrios.finova.domain.coachmarks.CoachMarkStepKind
import com.arthurrios.finova.domain.coachmarks.CoachMarkFacts
import com.arthurrios.finova.domain.coachmarks.CoachMarkGroupFact
import com.arthurrios.finova.domain.coachmarks.CoachMarkGuideId
import com.arthurrios.finova.domain.coachmarks.CoachMarkGuides
import com.arthurrios.finova.domain.coachmarks.CoachMarkPreferences
import com.arthurrios.finova.domain.coachmarks.CoachMarkRunMode
import com.arthurrios.finova.domain.coachmarks.CoachMarkSession
import com.arthurrios.finova.domain.coachmarks.CoachMarkState
import com.arthurrios.finova.domain.coachmarks.CoachMarkStateStore
import com.arthurrios.finova.domain.coachmarks.CoachMarkTarget
import com.arthurrios.finova.ui.coachmarks.CoachMarkCenter.Companion.missingTargetResponse
import com.arthurrios.finova.ui.coachmarks.CoachMarkCenter.Companion.screenChange
import com.arthurrios.finova.ui.coachmarks.CoachMarkCenter.Ending
import com.arthurrios.finova.ui.coachmarks.CoachMarkCenter.MissingTargetResponse
import com.arthurrios.finova.ui.coachmarks.CoachMarkCenter.ScreenChange
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class CoachMarkCenterTest {
    private fun steps(guide: CoachMarkGuideId, facts: CoachMarkFacts = CoachMarkFacts()) =
        CoachMarkGuides.steps(guide, facts, CoachMarkRunMode.Replay)

    private fun card() = steps(CoachMarkGuideId.CreditCard)
    private fun tour() = steps(CoachMarkGuideId.DashboardTour)

    // Missing targets --------------------------------------------------------------------------

    @Test fun anOptionalNoteStaysUpForAsLongAsItsTargetIsMissing() {
        val note = card().last()
        assertTrue(note.isTargetOptional)
        // Any other answer here hides a card that the next tick brings back: the flicker.
        listOf(0L, 600L, 5_000L, 60_000L).forEach { lost ->
            assertEquals(MissingTargetResponse.Show, missingTargetResponse(note, true, lost, lost + 3_000))
        }
    }

    @Test fun anOptionalNoteWaitsThenShowsWithoutGoingThroughHidden() {
        val note = card().last()
        fun response(waited: Long) = missingTargetResponse(note, false, 0, waited)
        assertEquals(MissingTargetResponse.Wait, response(100))
        assertEquals(MissingTargetResponse.StepAside, response(1_000))
        assertEquals(MissingTargetResponse.Show, response(3_000))
        assertEquals(MissingTargetResponse.Show, response(30_000))
    }

    @Test fun stepsThatNeedTheirTargetStillGiveUpOnIt() {
        val form = card().first { it.target == CoachMarkTarget.AddCardSave }
        val required = tour().first { it.target == CoachMarkTarget.DashboardMonthCard }
        assertEquals(MissingTargetResponse.Wait, missingTargetResponse(form, true, 100, 1_000))
        assertEquals(MissingTargetResponse.StepAside, missingTargetResponse(form, true, 1_000, 1_000))
        assertEquals(MissingTargetResponse.Abandon, missingTargetResponse(form, false, 0, 8_000))
        assertEquals(MissingTargetResponse.StepAside, missingTargetResponse(required, true, 1_000, 1_000))
        assertEquals(MissingTargetResponse.Skip, missingTargetResponse(required, false, 0, 3_000))
    }

    @Test fun aStepWithNoTargetOnThisScreenPassesAtOnce() {
        val range = steps(CoachMarkGuideId.BudgetHistory).first { it.id == "range" }
        assertEquals(MissingTargetResponse.Skip, missingTargetResponse(range, false, 0, 500))
    }

    // Recording --------------------------------------------------------------------------------

    private fun history(mode: CoachMarkRunMode) = CoachMarkSession(CoachMarkGuideId.BudgetHistory, mode, steps(CoachMarkGuideId.BudgetHistory))

    @Test fun finishingAGuideIsRememberedHoweverItStarted() {
        CoachMarkRunMode.entries.forEach { mode ->
            val state = CoachMarkCenter.recording(Ending.Completed, history(mode), CoachMarkState())
            assertTrue(CoachMarkGuideId.BudgetHistory in state.completed)
        }
    }

    @Test fun leavingAReplayEarlyRecordsNothing() {
        listOf(Ending.Skipped, Ending.SkippedAll, Ending.Abandoned).forEach { ending ->
            assertEquals(CoachMarkState(), CoachMarkCenter.recording(ending, history(CoachMarkRunMode.Replay), CoachMarkState()))
        }
    }

    @Test fun automaticSkipsAreRememberedAndBeingCutOffIsNot() {
        val session = history(CoachMarkRunMode.Automatic)
        assertTrue(CoachMarkGuideId.BudgetHistory in CoachMarkCenter.recording(Ending.Skipped, session, CoachMarkState()).skipped)
        assertTrue(CoachMarkCenter.recording(Ending.SkippedAll, session, CoachMarkState()).isAutoDisabled)
        assertEquals(CoachMarkState(), CoachMarkCenter.recording(Ending.Abandoned, session, CoachMarkState()))
    }

    // Screen changes ---------------------------------------------------------------------------

    @Test fun aNoteWaitsWhileItsTargetOpensAnotherScreen() {
        val note = tour().first { it.id == "add" }
        val (home, sheet) = Any() to Any()
        fun change(top: Any, left: Boolean) = screenChange(note, home, top, left)
        assertEquals(ScreenChange.Same, change(home, false))
        assertEquals(ScreenChange.Left, change(sheet, false))
        assertEquals(ScreenChange.Left, change(sheet, true))
        assertEquals(ScreenChange.CameBack, change(home, true))
    }

    @Test fun anActionStepDoesNotTreatItsOwnScreenChangeAsTrying() {
        val action = steps(CoachMarkGuideId.FirstBudget).first()
        assertEquals(ScreenChange.Same, screenChange(action, Any(), Any(), false))
    }

    @Test fun aFormStepTreatsTheSheetClosingAsLostNotAsTrying() {
        val field = steps(CoachMarkGuideId.SalaryAndExpenses).first { it.id == "title" }
        assertEquals("add", field.returnTo)
        assertEquals(ScreenChange.Same, screenChange(field, Any(), Any(), false))
        assertEquals(MissingTargetResponse.StepAside, missingTargetResponse(field, true, 1_000, 1_000))
    }

    // Card content -----------------------------------------------------------------------------

    @Test fun oneStopButtonThatAsksOnlyInAnAutomaticGuide() {
        val list = tour()
        val automatic = CoachMarkSession(CoachMarkGuideId.DashboardTour, CoachMarkRunMode.Automatic, list)
        val replay = CoachMarkSession(CoachMarkGuideId.DashboardTour, CoachMarkRunMode.Replay, list)
        assertEquals("coachMarks.button.stop", CoachMarkCenter.content(automatic).stopKey)
        assertEquals("coachMarks.button.stop", CoachMarkCenter.content(replay).stopKey)
        assertEquals(CoachMarkCenter.StopEffect.Ask, CoachMarkCenter.stopEffect(automatic))
        assertEquals(CoachMarkCenter.StopEffect.End, CoachMarkCenter.stopEffect(replay))
    }

    @Test fun anActionStepHasNoNextAndTheLastNoteHasOnlyDone() {
        val action = CoachMarkCenter.content(CoachMarkSession(CoachMarkGuideId.FirstBudget, CoachMarkRunMode.Automatic, steps(CoachMarkGuideId.FirstBudget)))
        assertNull(action.nextKey)
        val list = tour()
        val last = CoachMarkCenter.content(CoachMarkSession(CoachMarkGuideId.DashboardTour, CoachMarkRunMode.Automatic, list, index = list.lastIndex))
        assertEquals("coachMarks.button.done", last.nextKey)
        assertNull(last.stopKey)
    }

    @Test fun everyCardHasOneStopButtonExceptTheLast() {
        CoachMarkRunMode.entries.forEach { mode ->
            var session = CoachMarkSession(CoachMarkGuideId.DashboardTour, mode, tour())
            assertEquals("coachMarks.button.stop", CoachMarkCenter.content(session).stopKey)
            while (true) session = session.advanced() ?: break
            session = CoachMarkSession(CoachMarkGuideId.DashboardTour, mode, tour(), index = tour().lastIndex)
            assertNull(CoachMarkCenter.content(session).stopKey)
        }
    }

    @Test fun theIntroAsksStartOrNotNow() {
        CoachMarkGuideId.automaticChain.forEach { guide ->
            val list = CoachMarkGuides.steps(guide, CoachMarkFacts(hasAnyBudget = true), CoachMarkRunMode.Automatic)
            val content = CoachMarkCenter.content(CoachMarkSession(guide, CoachMarkRunMode.Automatic, list))
            assertTrue(content.isIntro)
            assertEquals("coachMarks.button.start", content.nextKey)
            assertEquals("coachMarks.button.notNow", content.stopKey)
            assertNull(content.yourTurnKey)
        }
    }

    @Test fun onlyAStepThatWaitsForTheUserSaysYourTurnAndPulses() {
        CoachMarkGuideId.entries.forEach { guide ->
            CoachMarkRunMode.entries.forEach { mode ->
                var session: CoachMarkSession? = CoachMarkSession(guide, mode, CoachMarkGuides.steps(guide, CoachMarkFacts(), mode))
                while (session != null) {
                    val content = CoachMarkCenter.content(session)
                    assertEquals("$guide.${session.step.id}", session.step.isAction, content.yourTurnKey != null)
                    assertEquals(session.step.isAction, content.pulsing)
                    session = session.advanced()
                }
            }
        }
    }

    @Test fun stopAsksOnlyInAnAutomaticGuidePastItsIntro() {
        val automatic = CoachMarkGuides.steps(CoachMarkGuideId.SalaryAndExpenses, CoachMarkFacts(), CoachMarkRunMode.Automatic)
        val session = CoachMarkSession(CoachMarkGuideId.SalaryAndExpenses, CoachMarkRunMode.Automatic, automatic)
        assertEquals(CoachMarkCenter.StopEffect.End, CoachMarkCenter.stopEffect(session))
        assertEquals(CoachMarkCenter.StopEffect.Ask, CoachMarkCenter.stopEffect(session.advanced()!!))
        val replay = steps(CoachMarkGuideId.SalaryAndExpenses)
        assertEquals(CoachMarkCenter.StopEffect.End, CoachMarkCenter.stopEffect(CoachMarkSession(CoachMarkGuideId.SalaryAndExpenses, CoachMarkRunMode.Replay, replay)))
    }

    @Test fun stoppingOneGuideNeverStartsTheNextOneRightAway() {
        assertEquals(CoachMarkCenter.ChainEffect.Next, CoachMarkCenter.chainEffect(Ending.Completed))
        assertEquals(CoachMarkCenter.ChainEffect.WaitForRelaunch, CoachMarkCenter.chainEffect(Ending.Skipped))
        assertEquals(CoachMarkCenter.ChainEffect.None, CoachMarkCenter.chainEffect(Ending.SkippedAll))
        assertEquals(CoachMarkCenter.ChainEffect.None, CoachMarkCenter.chainEffect(Ending.Abandoned))
    }

    // The engine, against a stage made of plain values -----------------------------------------

    private class Memory : CoachMarkPreferences {
        val values = mutableMapOf<String, String>()
        override fun getString(key: String) = values[key]
        override fun putString(key: String, value: String) { values[key] = value }
        override fun remove(key: String) { values.remove(key) }
    }

    private class FakeStage : CoachMarkStage {
        val dashboard = Any()
        val visible = mutableMapOf<CoachMarkTarget, MarkRect>()
        val scrolled = mutableListOf<CoachMarkTarget>()
        val filled = mutableSetOf<CoachMarkTarget>()
        override fun isFilled(target: CoachMarkTarget) = target in filled
        var top: Any = dashboard
        var route: String? = "dashboard"
        override var isAppActive = true
        override val topScreen get() = top
        override val topRoute get() = route
        override val isDashboardOnTop get() = top === dashboard
        override var keyboardTop: Float? = null
        override var isLoadingScreen = false
        override val overlayHost get() = top
        override fun find(target: CoachMarkTarget) = visible[target]
        override fun scrollIntoView(target: CoachMarkTarget) { scrolled += target }
        override fun prepareDashboardForGuide() = Unit
    }

    private val rect = MarkRect(10f, 10f, 60f, 60f)

    private inner class Rig(facts: CoachMarkFacts = CoachMarkFacts()) {
        var time = 1_000L
        val stage = FakeStage()
        val store = CoachMarkStateStore(Memory())
        var inGroup = false
        val center = CoachMarkCenter(store, { facts }, { "user" }, CoroutineScope(Dispatchers.Unconfined), { time }, { inGroup }).also { it.stage = stage }

        /** Enough ticks to pass the settle, land a mark and note which screen it landed on. */
        fun land() = repeat(4) { step(100) }

        fun step(millis: Long) {
            time += millis
            center.tick()
        }

        val stepId get() = center.session.value?.step?.id

        fun replay(guide: CoachMarkGuideId) = center.startReplay(guide)
    }

    @Test fun stopThisGuideWaitsForTheNextLaunchBeforeTheNextGuide() = runBlocking {
        val rig = Rig()
        rig.center.startAutomaticGuideIfDue()
        assertEquals("intro", rig.stepId)
        rig.center.nextTapped() // Start
        rig.center.stopTapped()
        assertTrue(rig.center.stopQuestion.value)
        rig.center.cancelStop() // Cancel keeps the guide.
        assertNotNull(rig.center.session.value)
        rig.center.stopTapped()
        rig.center.stopThisGuide()
        assertNull(rig.center.session.value)
        assertFalse(rig.center.stopQuestion.value)
        rig.center.startAutomaticGuideIfDue()
        assertNull(rig.center.session.value)

        // The next launch: a new center over the same saved state starts the next guide.
        val relaunch = CoachMarkCenter(rig.store, { CoachMarkFacts() }, { "user" }, CoroutineScope(Dispatchers.Unconfined), { rig.time })
            .also { it.stage = rig.stage }
        relaunch.startAutomaticGuideIfDue()
        assertNotNull(relaunch.session.value)
        assertTrue(relaunch.session.value!!.guide != CoachMarkGuideId.SalaryAndExpenses)
    }

    @Test fun notNowOnTheIntroEndsAtOnce() = runBlocking {
        val rig = Rig()
        rig.center.startAutomaticGuideIfDue()
        rig.center.stopTapped()
        assertFalse(rig.center.stopQuestion.value)
        assertNull(rig.center.session.value)
    }

    @Test fun eventsWithNoGuideRunningDoNothing() {
        val rig = Rig()
        rig.center.post(CoachMarkEvent.BudgetSaved)
        assertNull(rig.center.session.value)
    }

    @Test fun aNewUserStartsTheChainAndAnExistingUserDoesNot() = runBlocking {
        val fresh = Rig()
        fresh.center.startAutomaticGuideIfDue()
        assertEquals(CoachMarkGuideId.SalaryAndExpenses, fresh.center.session.value?.guide)
        assertEquals(1, fresh.store.load("user").autoStarts[CoachMarkGuideId.SalaryAndExpenses])

        val existing = Rig(CoachMarkFacts(hasAnyTransaction = true))
        existing.center.startAutomaticGuideIfDue()
        assertNull(existing.center.session.value)
        assertEquals(false, existing.store.load("user").isEnrolled)
    }

    @Test fun theSetupWaitsForPersonalAndDecidesNothingInAGroup() = runBlocking {
        val rig = Rig()
        rig.inGroup = true
        rig.center.startAutomaticGuideIfDue()
        assertNull(rig.center.session.value)
        assertNull(rig.store.load("user").isEnrolled)
        rig.inGroup = false
        rig.center.startAutomaticGuideIfDue()
        assertEquals(CoachMarkGuideId.SalaryAndExpenses, rig.center.session.value?.guide)
    }

    @Test fun theReminderStaysOutOfAGroup() = runBlocking {
        val rig = Rig()
        rig.store.save(CoachMarkState(isEnrolled = true, isAutoDisabled = true), "user")
        rig.center.refreshReminder()
        assertNotNull(rig.center.reminder.value)
        rig.inGroup = true
        rig.center.refreshReminder()
        assertNull(rig.center.reminder.value)
    }

    @Test fun aLookOnlyListTakesNoTouchesAndAButtonDoes() {
        val rig = Rig()
        rig.replay(CoachMarkGuideId.Wallets)
        rig.stage.visible[CoachMarkTarget.DashboardWallets] = rect
        rig.land()
        assertEquals("open", rig.stepId)
        assertEquals(true, rig.center.presentation.value?.isHoleTouchable)
        rig.stage.top = Any() // The Wallets tab.
        rig.stage.visible[CoachMarkTarget.WalletsList] = rect
        rig.land()
        assertEquals("list", rig.stepId)
        assertEquals(false, rig.center.presentation.value?.isHoleTouchable)
    }

    @Test fun goingBackToTheDashboardEndsAGuideWhoseScreenIsClosed() {
        fun onPeople(): Rig {
            val rig = Rig(CoachMarkFacts(group = CoachMarkGroupFact.Member))
            rig.replay(CoachMarkGuideId.FamilyGroup)
            rig.stage.visible[CoachMarkTarget.DashboardSpace] = rect
            rig.land()
            rig.stage.top = Any() // The spaces sheet.
            rig.stage.visible[CoachMarkTarget.SpacesList] = rect
            rig.land()
            assertEquals("spaces", rig.stepId)
            return rig
        }
        val rig = onPeople()
        rig.center.nextTapped()
        rig.stage.visible[CoachMarkTarget.SpacesInfo] = rect
        rig.land()
        assertEquals("info", rig.stepId)
        rig.stage.top = Any() // The group's screen.
        rig.stage.visible[CoachMarkTarget.GroupPeople] = rect
        rig.land()
        assertEquals("people", rig.stepId)
        rig.step(100) // Notes the screen it landed on.
        rig.stage.top = rig.stage.dashboard
        rig.land()
        // The last note was read, so it counts as finished.
        assertNull(rig.center.session.value)
        assertTrue(CoachMarkGuideId.FamilyGroup in rig.store.load("user").completed)

        val wallets = Rig()
        wallets.replay(CoachMarkGuideId.Wallets)
        wallets.stage.top = Any()
        wallets.stage.visible[CoachMarkTarget.WalletsList] = rect
        wallets.land()
        assertEquals("list", wallets.stepId)
        wallets.step(100)
        wallets.stage.top = wallets.stage.dashboard
        wallets.land()
        assertNull(wallets.center.session.value)
        assertFalse(CoachMarkGuideId.Wallets in wallets.store.load("user").completed)
    }

    @Test fun noGuideStartsWhileAnotherActivityIsUp() = runBlocking {
        val rig = Rig()
        rig.stage.isAppActive = false
        rig.center.startAutomaticGuideIfDue()
        assertNull(rig.center.session.value)
    }

    @Test fun aStepAlreadySatisfiedPassesWithoutCountingOnTheCard() {
        val rig = Rig()
        rig.replay(CoachMarkGuideId.FirstTransaction)
        rig.stage.visible[CoachMarkTarget.DashboardBudgetToggle] = rect
        rig.stage.visible[CoachMarkTarget.DashboardAdd] = rect
        rig.step(0)
        assertEquals("add", rig.stepId)
        assertEquals(1, rig.center.session.value?.shownPosition)
    }

    /** The card was read for long, then the tab opens a screen whose list takes a moment. */
    @Test fun aTapAfterALongReadWaitsForTheNextScreen() {
        for (guide in listOf(CoachMarkGuideId.Wallets, CoachMarkGuideId.AllWallets, CoachMarkGuideId.CreditCard, CoachMarkGuideId.YourData)) {
            val rig = Rig()
            rig.replay(guide)
            val first = rig.center.session.value!!.step
            rig.stage.visible[first.target!!] = rect
            rig.land()
            assertNotNull("$guide", rig.center.presentation.value)
            rig.step(20_000)

            // The tap: the control goes, and what it opens is not drawn yet.
            rig.stage.visible.clear()
            rig.stage.top = Any()
            rig.stage.route = "next"
            repeat(30) { rig.step(100) }
            assertEquals("$guide", first.id, rig.stepId)

            val opened = ((first.kind as CoachMarkStepKind.Action).until as CoachMarkAdvance.TargetVisible).target
            rig.stage.visible[opened] = rect
            rig.step(100)
            assertEquals("$guide", rig.center.session.value!!.steps[1].id, rig.stepId)
        }
    }

    @Test fun aGuideStillEndsWhenItsNextScreenNeverComes() {
        val rig = Rig()
        rig.replay(CoachMarkGuideId.Wallets)
        rig.stage.visible[CoachMarkTarget.DashboardWallets] = rect
        rig.land()
        rig.stage.visible.clear()
        repeat(100) { rig.step(100) }
        assertNull(rig.center.session.value)
    }

    @Test fun theTourKeepsItsTotalWhenTheCardWasNeverTurned() {
        val rig = Rig()
        rig.replay(CoachMarkGuideId.DashboardTour)
        CoachMarkTarget.entries.filter { it != CoachMarkTarget.DashboardFlipBack }.forEach { rig.stage.visible[it] = rect }
        val seen = mutableListOf<String>()
        while (rig.center.session.value != null) {
            rig.land()
            rig.center.session.value!!.let { seen += "${it.shownPosition}/${it.shownTotal}" }
            rig.center.nextTapped()
        }
        assertEquals((1..seen.size).map { "$it/${seen.size}" }, seen)
    }

    @Test fun aMarkLandsOnlyOnceTheTargetHoldsStill() {
        val rig = Rig()
        rig.replay(CoachMarkGuideId.DashboardTour)
        rig.stage.visible[CoachMarkTarget.DashboardFlipBack] = rect
        rig.step(10)
        assertNull(rig.center.presentation.value)
        rig.stage.visible[CoachMarkTarget.DashboardFlipBack] = rect.offset(0f, 5f)
        rig.step(100)
        assertNull(rig.center.presentation.value)
        rig.step(130)
        assertNotNull(rig.center.presentation.value)
        assertEquals(listOf(CoachMarkTarget.DashboardFlipBack), rig.stage.scrolled)
    }

    @Test fun tryingANoteMovesItOnAfterThePause() {
        val rig = Rig()
        rig.replay(CoachMarkGuideId.DashboardTour)
        rig.stage.visible[CoachMarkTarget.DashboardBudgetToggle] = rect
        rig.stage.visible[CoachMarkTarget.DashboardMonthSelector] = rect
        rig.step(0)
        rig.land()
        assertEquals("months", rig.stepId)
        rig.center.post(CoachMarkEvent.DashboardMonthChanged)
        rig.step(CoachMarkCenter.TRIED_PAUSE - 1)
        assertEquals("months", rig.stepId)
        rig.step(1)
        assertEquals("card", rig.stepId)
    }

    @Test fun tryingANoteThatOpensAScreenHidesItAndItMovesOnOnTheWayBack() {
        val rig = Rig(CoachMarkFacts(hasAnyTransaction = true))
        rig.replay(CoachMarkGuideId.FirstTransaction)
        rig.stage.visible[CoachMarkTarget.DashboardBudgetToggle] = rect
        rig.stage.visible[CoachMarkTarget.DashboardAdd] = rect
        rig.step(0)
        rig.center.nextTapped() // "existingList" has no target here; pass it.
        assertEquals("existingAdd", rig.stepId)
        rig.land()
        assertNotNull(rig.center.presentation.value)

        rig.stage.top = Any()
        rig.stage.route = null
        rig.step(33)
        assertNull(rig.center.presentation.value)
        assertEquals("existingAdd", rig.stepId)
        rig.step(60_000)
        assertEquals("existingAdd", rig.stepId)

        rig.stage.top = rig.stage.dashboard
        rig.step(33)
        assertNull(rig.center.session.value)
    }

    @Test fun closingAFormUnfinishedGoesBackToTheStepThatOpenedIt() {
        val rig = Rig()
        rig.replay(CoachMarkGuideId.FirstTransaction)
        rig.stage.visible[CoachMarkTarget.DashboardBudgetToggle] = rect
        rig.stage.visible[CoachMarkTarget.TransactionSheet] = rect
        rig.step(0)
        rig.step(0)
        assertEquals("title", rig.stepId)
        rig.stage.visible[CoachMarkTarget.TransactionTitle] = rect
        rig.land()

        // The sheet closes.
        rig.stage.visible.remove(CoachMarkTarget.TransactionTitle)
        rig.stage.visible.remove(CoachMarkTarget.TransactionSheet)
        rig.step(100)
        assertEquals("title", rig.stepId)
        rig.step(500)
        rig.step(100)
        assertEquals("add", rig.stepId)
    }

    @Test fun onlyTheRealSaveEndsAForm() {
        val rig = Rig()
        rig.replay(CoachMarkGuideId.FirstBudget)
        rig.stage.visible[CoachMarkTarget.DashboardDefineBudget] = rect
        rig.land()
        rig.stage.visible[CoachMarkTarget.BudgetsForm] = rect
        rig.step(33)
        assertEquals("form", rig.stepId)
        rig.land()
        rig.center.nextTapped()
        assertEquals("form", rig.stepId)
        rig.center.post(CoachMarkEvent.BudgetSaved)
        assertEquals("back", rig.stepId)
    }

    /** Opens the form and goes through every field with Next, to Save. */
    private fun atSave(guide: CoachMarkGuideId, opens: List<CoachMarkTarget>, absent: Set<CoachMarkTarget> = emptySet()): Rig {
        val rig = Rig()
        rig.replay(guide)
        val fields = CoachMarkTarget.entries.filter { it !in absent }
        opens.forEach { rig.stage.visible[it] = rect; rig.step(33); rig.land() }
        rig.stage.top = Any()
        fields.forEach { rig.stage.visible[it] = rect }
        repeat(20) { if (rig.stepId != "save") { rig.center.post(CoachMarkEvent.TransactionModeRecurring); rig.center.nextTapped(); rig.land() } }
        assertEquals("save", rig.stepId)
        return rig
    }

    @Test fun aRefusedSaveGoesToItsFieldAndThenStraightBackToSave() {
        val rig = atSave(CoachMarkGuideId.CreditCard, listOf(CoachMarkTarget.ProfileCreditCards, CoachMarkTarget.CreditCardsAdd, CoachMarkTarget.AddCardForm))
        val saving = rig.center.presentation.value!!.content
        rig.center.nextTapped()
        assertEquals("save", rig.stepId)
        // Two things are missing: each Save leads to the next one.
        for ((field, id) in listOf(CoachMarkTarget.AddCardLastFour to "lastFour", CoachMarkTarget.AddCardDueDay to "dueDay")) {
            rig.stage.scrolled.clear()
            rig.center.post(CoachMarkEvent.SaveRefused(field))
            assertEquals(id, rig.stepId)
            rig.land()
            assertEquals("the field comes into view", listOf(field), rig.stage.scrolled)
            val card = rig.center.presentation.value!!.content
            assertTrue(card.position < saving.position)
            assertEquals(saving.total, card.total)
            rig.center.post(CoachMarkEvent.FieldFilled(field))
            rig.step(CoachMarkCenter.TRIED_PAUSE)
            assertEquals("not through the fields between", "save", rig.stepId)
            rig.land()
            assertEquals(saving, rig.center.presentation.value!!.content)
        }
        rig.center.post(CoachMarkEvent.CreditCardSaved)
        assertEquals("note", rig.stepId)
    }

    @Test fun aRefusedSaveLeadsToTheTypeAndNextAlsoGoesBackToSave() {
        val rig = atSave(
            CoachMarkGuideId.SalaryAndExpenses,
            listOf(CoachMarkTarget.DashboardBudgetToggle, CoachMarkTarget.TransactionSheet, CoachMarkTarget.TransactionMode),
        )
        rig.center.post(CoachMarkEvent.SaveRefused(CoachMarkTarget.TransactionType))
        assertEquals("type", rig.stepId)
        rig.land()
        rig.center.nextTapped()
        assertEquals("save", rig.stepId)
        // A field with no step here, such as the card to pay with: Save goes on with its card put away.
        for (field in listOf(null, CoachMarkTarget.TransactionWallet)) {
            rig.center.post(CoachMarkEvent.SaveRefused(CoachMarkTarget.TransactionType))
            rig.center.nextTapped()
            rig.land()
            assertNotNull(rig.center.presentation.value)
            rig.center.post(CoachMarkEvent.SaveRefused(field))
            rig.land()
            assertEquals("save", rig.stepId)
            assertNull(rig.center.presentation.value)
        }
        rig.center.post(CoachMarkEvent.TransactionSaved)
        assertEquals("note", rig.stepId)
    }

    @Test fun aSaveTappedEarlyGoesBackOnlyToAFieldAlreadyPassed() {
        val rig = Rig()
        rig.replay(CoachMarkGuideId.CreditCard)
        listOf(CoachMarkTarget.ProfileCreditCards, CoachMarkTarget.CreditCardsAdd, CoachMarkTarget.AddCardForm).forEach { rig.stage.visible[it] = rect; rig.step(33); rig.land() }
        // No wallet field: its step is passed without being shown.
        CoachMarkTarget.entries.filter { it != CoachMarkTarget.AddCardAccount }.forEach { rig.stage.visible[it] = rect }
        repeat(60) { if (rig.stepId != "brand") { rig.land(); if (rig.center.presentation.value?.isBetweenSteps == false) rig.center.nextTapped() } }
        rig.land()
        assertEquals("brand", rig.stepId)
        val brand = rig.center.presentation.value!!.content.position
        rig.center.post(CoachMarkEvent.SaveRefused(CoachMarkTarget.AddCardDueDay))
        assertEquals("never ahead", "brand", rig.stepId)

        rig.center.post(CoachMarkEvent.SaveRefused(CoachMarkTarget.AddCardName))
        rig.land()
        assertEquals("name", rig.stepId)
        assertEquals("its own number, whatever was skipped after it", brand - 2, rig.center.presentation.value!!.content.position)
        // Filled, and refused again before it moves on: it stays. Another field is now the first wrong one.
        rig.center.post(CoachMarkEvent.FieldFilled(CoachMarkTarget.AddCardName))
        rig.center.post(CoachMarkEvent.SaveRefused(CoachMarkTarget.AddCardName))
        rig.step(CoachMarkCenter.TRIED_PAUSE)
        assertEquals("name", rig.stepId)
        rig.center.post(CoachMarkEvent.SaveRefused(CoachMarkTarget.AddCardLastFour))
        assertEquals("lastFour", rig.stepId)
        rig.land()
        rig.center.nextTapped()
        assertEquals("brand", rig.stepId)
    }

    @Test fun aRefusedWalletMovesOnOnceItIsChosen() {
        val rig = atSave(CoachMarkGuideId.FirstTransaction, listOf(CoachMarkTarget.DashboardBudgetToggle, CoachMarkTarget.TransactionSheet))
        rig.center.post(CoachMarkEvent.SaveRefused(CoachMarkTarget.TransactionWallet))
        rig.land()
        assertEquals("wallet", rig.stepId)
        rig.center.post(CoachMarkEvent.FieldFilled(CoachMarkTarget.TransactionWallet))
        rig.step(CoachMarkCenter.TRIED_PAUSE)
        assertEquals("save", rig.stepId)
    }

    @Test fun aKeyboardThatIsNotTheStepsHidesTheMarkAndAFormsDoesNot() {
        val rig = Rig()
        rig.replay(CoachMarkGuideId.DashboardTour)
        rig.stage.visible[CoachMarkTarget.DashboardFlipBack] = rect
        rig.land()
        assertNotNull(rig.center.presentation.value)
        rig.stage.keyboardTop = 500f
        rig.step(33)
        assertNull(rig.center.presentation.value)
        rig.stage.keyboardTop = null
        rig.land()
        assertNotNull(rig.center.presentation.value)
    }

    @Test fun puttingTheKeyboardAwayOnAFilledFieldMovesItsStepOn() {
        val rig = Rig()
        rig.replay(CoachMarkGuideId.FirstTransaction)
        rig.stage.visible[CoachMarkTarget.DashboardBudgetToggle] = rect
        rig.stage.visible[CoachMarkTarget.TransactionSheet] = rect
        rig.step(0)
        rig.step(0)
        rig.stage.visible[CoachMarkTarget.TransactionTitle] = rect
        rig.land()
        rig.stage.keyboardTop = 500f
        rig.step(33)

        rig.stage.keyboardTop = null
        rig.step(33)
        rig.step(CoachMarkCenter.TRIED_PAUSE)
        assertEquals("an empty field stays", "title", rig.stepId)

        rig.stage.keyboardTop = 500f
        rig.step(33)
        rig.stage.filled += CoachMarkTarget.TransactionTitle
        rig.stage.keyboardTop = null
        rig.step(33)
        rig.step(CoachMarkCenter.TRIED_PAUSE)
        assertEquals("category", rig.stepId)
    }

    @Test fun aLoadingScreenSkipsNothing() {
        val rig = Rig()
        rig.replay(CoachMarkGuideId.BudgetHistory)
        rig.stage.visible[CoachMarkTarget.DashboardHistory] = rect
        rig.land()
        rig.stage.route = CoachMarkGuides.HISTORY_ROUTE
        rig.stage.isLoadingScreen = true
        rig.step(33)
        assertEquals("chart", rig.stepId)
        rig.step(10_000)
        rig.step(10_000)
        assertEquals("chart", rig.stepId)
        rig.stage.isLoadingScreen = false
        rig.step(500)
        assertEquals("filter", rig.stepId)
    }

    @Test fun turningOffAllGuidesEndsItAndTheReminderTakesOver() = runBlocking {
        val rig = Rig()
        rig.center.startAutomaticGuideIfDue()
        rig.center.nextTapped() // Start, on the intro.
        rig.center.stopTapped()
        assertTrue(rig.center.stopQuestion.value)
        rig.center.stopAllGuides()
        assertNull(rig.center.session.value)
        assertTrue(rig.store.load("user").isAutoDisabled)
        rig.center.refreshReminder()
        assertEquals(CoachMarkGuideId.SalaryAndExpenses, rig.center.reminder.value)
    }

    @Test fun closingTheReminderHidesItForThreeDays() = runBlocking {
        val rig = Rig()
        rig.center.startAutomaticGuideIfDue()
        rig.center.nextTapped()
        rig.center.stopTapped()
        rig.center.stopAllGuides()
        rig.center.refreshReminder()
        rig.center.dismissReminder()
        assertNull(rig.center.reminder.value)
        rig.center.refreshReminder()
        assertNull(rig.center.reminder.value)
        rig.time += 3 * 86_400_000L
        rig.center.refreshReminder()
        assertNotNull(rig.center.reminder.value)
    }

    @Test fun aRunningGuideRemindsOfNothing() = runBlocking {
        val rig = Rig()
        rig.center.startAutomaticGuideIfDue()
        rig.center.refreshReminder()
        assertNull(rig.center.reminder.value)
    }

    @Test fun aFinishedReplayShowsItsCheckAndALeftOneDoesNot() = runBlocking {
        val rig = Rig()
        rig.replay(CoachMarkGuideId.BudgetHistory)
        rig.center.stopTapped() // From Settings, Stop ends at once.
        assertFalse(CoachMarkGuideId.BudgetHistory in rig.center.doneGuides())

        rig.replay(CoachMarkGuideId.BudgetHistory)
        rig.stage.visible[CoachMarkTarget.DashboardHistory] = rect
        rig.land()
        rig.stage.route = CoachMarkGuides.HISTORY_ROUTE
        repeat(8) { rig.step(500) }
        assertEquals("note", rig.stepId)
        rig.land()
        rig.center.nextTapped()
        assertTrue(CoachMarkGuideId.BudgetHistory in rig.center.doneGuides())
    }
}
