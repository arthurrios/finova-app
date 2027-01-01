package com.arthurrios.finova.domain.groups

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** Alerts of a limited person: only the kinds that fit what they see, each thing once (twin of iOS `FamilyAlertsTests`). */
class FamilyAlertsTest {
    private fun teen(amount: Long = 10_000) = FamilyAccess.of(FamilyPreset.TEEN).withShare(FamilyShare.OwnLimit(amount), "market")
    private fun view(used: Long, limit: Long = 10_000) = FamilyMemberView(limits = listOf(FamilyMemberView.Limit("market", "", limit, used)))
    private fun check(access: FamilyAccess, view: FamilyMemberView, old: FamilyAlertState?, month: String = "2027-01") =
        FamilyAlertRules.check(access, view, month, old).let { (news, state) -> assertEquals(state, FamilyAlertState.read(state.text)); news to state }

    @Test fun onlyKindsThatFitWhatThePersonSeesAreOffered() {
        for (preset in listOf(FamilyPreset.PARTNER, FamilyPreset.TEEN, FamilyPreset.HELPER)) assertEquals(emptyList<Any>(), FamilyAccess.of(preset).availableAlerts)
        val own = listOf(FamilyAlert.LIMIT, FamilyAlert.CHANGES)
        assertEquals(own, teen().availableAlerts)
        assertEquals(own, FamilyAccess.of(FamilyPreset.CHILD).withSimpleLimit(5_000).availableAlerts)
        assertEquals(own + FamilyAlert.ALLOCATION + FamilyAlert.ACTIVITY, teen().withShare(FamilyShare.Progress, "savings").withOthersExpenses(true).availableAlerts)
        val partner = FamilyAccess.of(FamilyPreset.PARTNER).withIncome(false)
        assertEquals(listOf(FamilyAlert.ALLOCATION, FamilyAlert.ACTIVITY, FamilyAlert.BALANCE), partner.availableAlerts)
        assertFalse("on by default, but no longer theirs to see", partner.withBalance(false).gets(FamilyAlert.BALANCE))
    }

    @Test fun theOwnersChoiceIsKeptInTheSavedText() {
        val one = teen().withAlert(FamilyAlert.LIMIT, false)
        assertTrue(teen().gets(FamilyAlert.LIMIT) && one.gets(FamilyAlert.CHANGES) && !one.gets(FamilyAlert.LIMIT) && !one.isCustom)
        assertEquals(one, FamilyAccess.read(one.text))
        val none = one.withAlerts(false)
        assertFalse(none.getsAlerts || none.gets(FamilyAlert.CHANGES))
        assertEquals(none, FamilyAccess.read(none.text))
        assertEquals(teen(), none.withAlerts(true))
        assertTrue(FamilyAccess.read(teen().withAlertNames(listOf("limit", "later")).text)!!.gets(FamilyAlert.LIMIT))
    }

    @Test fun aLimitIsToldAt80PercentAndWhenUsedUpOnce() {
        var state: FamilyAlertState? = check(teen(), view(0), null).second
        fun step(used: Long, month: String = "2027-01") = check(teen(), view(used), state, month).also { state = it.second }.first
        fun left(amount: Long) = listOf(FamilyAlertNews.Limit("market", amount))
        assertEquals(emptyList<Any>(), step(7_999))
        assertEquals(left(2_000), step(8_000))
        assertEquals(emptyList<Any>(), step(9_000))
        assertEquals(left(0), step(10_000))
        assertEquals(emptyList<Any>(), step(12_000))
        assertEquals(emptyList<Any>(), step(1_000))
        assertEquals(left(-1_000), step(11_000))
        assertEquals("a new month", left(1_000), step(9_000, "2027-02"))
    }

    @Test fun nothingIsToldTheFirstTimeOrWhenOff() {
        assertEquals(emptyList<Any>(), check(teen(), view(10_000), null).first)
        val (news, state) = check(teen().withAlerts(false), view(10_000), FamilyAlertState("2027-01"))
        assertEquals(emptyList<Any>(), news)
        assertEquals("turned on later: no old news", emptyList<Any>(), check(teen(), view(10_000), state).first)
    }

    @Test fun changedLimitsAreTold() {
        val old = check(teen(), view(0), null).second
        assertEquals(listOf(FamilyAlertNews.Changed("market", 20_000)), check(teen(20_000), view(0, 20_000), old).first)
        val none = FamilyAccess.of(FamilyPreset.TEEN)
        assertEquals(listOf(FamilyAlertNews.Changed("market", null)), check(none, FamilyMemberView(), old).first)
        assertEquals(emptyList<Any>(), check(none.withAlerts(false), FamilyMemberView(), old).first)
    }

    @Test fun allocationsAndBalance() {
        val access = FamilyAccess.of(FamilyPreset.TEEN).withShare(FamilyShare.Progress, "savings").withBalance(true)
        fun view(percent: Int, forecast: Long) = FamilyMemberView(progress = listOf(FamilyMemberView.Progress("savings", "", percent)), forecast = forecast)
        val old = check(access, view(70, 5), null).second
        val near = FamilyAlertNews.Allocation("savings", false)
        assertEquals("the balance is off at first", listOf(near), check(access, view(90, -5), old).first)
        assertEquals(listOf(near, FamilyAlertNews.Balance), check(access.withAlert(FamilyAlert.BALANCE, true), view(90, -5), old).first)
    }

    @Test fun theSentences() {
        val name = FamilyAlertRules.categoryName(GroupActivityText.en) { if (it == "c1") "Pets" else null }
        fun lines(vararg news: FamilyAlertNews) = FamilyAlertRules.lines(news.toList(), "Dad", "USD", GroupActivityText.en, name)
        assertEquals(listOf("You have $20.00 left in Groceries."), lines(FamilyAlertNews.Limit("groceries", 2_000)))
        assertEquals(listOf("You are $1.00 over your limit for this month."), lines(FamilyAlertNews.Limit(null, -100)))
        assertEquals(listOf("Dad set your limit in Pets to $5.00."), lines(FamilyAlertNews.Changed("c1", 500)))
        assertEquals(listOf("Dad changed 2 of your limits."), lines(FamilyAlertNews.Changed("c1", 500), FamilyAlertNews.Changed(null, 1)))
    }
}
