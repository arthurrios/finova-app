package com.arthurrios.finova.domain.groups

import com.arthurrios.finova.domain.sync.SyncJson
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.time.LocalDate
import java.time.ZoneId
import kotlin.random.Random

/** What a limited family member may see, spend and change (twin of iOS `FamilyAccessTests`). Made-up people and amounts. */
class FamilyAccessTest {
    private val day = LocalDate.of(2027, 1, 5)
    private val zone = ZoneId.of("America/Sao_Paulo")

    private fun person(id: String, preset: FamilyPreset?, owner: Boolean = false, change: (FamilyAccess) -> FamilyAccess = { it }) =
        FamilyPerson(id, id, owner, preset?.let { change(FamilyAccess.of(it)) })

    private fun entry(id: String, key: String?, amount: Long, by: String, income: Boolean = false, visibility: Map<String, Boolean> = emptyMap()) =
        FamilyEntry(id, id, key, amount, income, by, day, visibility)

    private fun own(amount: Long) = FamilyShare.OwnLimit(amount)

    private val ana = person("ana", FamilyPreset.TEEN) {
        it.withShare(own(20_000), "market").withShare(own(12_000), "school").withShare(own(5_000), "fun").withShare(FamilyShare.Progress, "savings")
    }

    private val ledger = FamilyLedger(
        balance = 420_000, forecast = 344_000,
        allocations = listOf(
            FamilyAllocation("market", "Market", 100_000), FamilyAllocation("school", "School", 12_000), FamilyAllocation("fun", "Fun", 10_000),
            FamilyAllocation("savings", "Family savings", 50_000), FamilyAllocation("housing", "Housing", 120_000),
        ),
        entries = listOf(
            entry("snacks", "market", 7_800, "ana"), entry("fruit", "market", 5_000, "ana"), entry("supplies", "school", 8_500, "ana"),
            entry("ice cream", "fun", 2_000, "ana"), entry("weekly shopping", "market", 21_000, "mom"), entry("rent", "housing", 120_000, "dad"),
            entry("saved", "savings", 20_000, "dad"), entry("salary", null, 300_000, "dad", income = true),
        ),
    )

    @Test fun aTeenSeesOwnLimitsAndOwnExpensesOnly() {
        val view = FamilyMemberView.make(ana, ledger)
        assertEquals(listOf("Market", "School", "Fun"), view.limits.map { it.name })
        assertEquals(listOf(12_800L, 8_500L, 2_000L), view.limits.map { it.used })
        assertEquals(37_000L, view.totalLimit)
        assertEquals(13_700L, view.totalLeft)
        assertEquals(listOf("snacks", "fruit", "supplies", "ice cream"), view.entries.map { it.id })
        assertEquals(listOf(FamilyMemberView.Progress("savings", "Family savings", 40)), view.progress)
        assertNull(view.balance)
        assertNull(view.forecast)
    }

    /** Two groups that differ only in hidden data look exactly the same to the member. */
    @Test fun hiddenDataNeverChangesWhatTheMemberGets() {
        val before = FamilyMemberView.make(ana, ledger)
        val random = Random(7)
        repeat(300) { round ->
            val keys = listOf("market", "school", "fun", "housing", "secret$round", null)
            val other = ledger.copy(
                balance = random.nextLong(-1_000_000, 9_000_000), forecast = random.nextLong(-1_000_000, 9_000_000),
                allocations = ledger.allocations.filter { it.key != "housing" }
                    .map { if (it.key == "savings") it else it.copy(amount = random.nextLong(1, 9_000_000)) } + FamilyAllocation("secret$round", "Secret", round + 1L),
                entries = ledger.entries.filter { it.id !in setOf("rent", "salary", "weekly shopping") } + List(random.nextInt(7)) { i ->
                    entry("x$i", keys.random(random), random.nextLong(1, 500_000), listOf("dad", "mom", "leo")[i % 3], i % 4 == 0, mapOf("ana" to false, "leo" to true))
                },
            )
            assertEquals(before, FamilyMemberView.make(ana, other))
        }
        val text = SyncJson.write(before.json(zone))
        for (secret in listOf("420000", "344000", "100000", "50000", "120000", "300000", "rent", "Housing", "weekly", "mom", "dad")) {
            assertFalse("$secret reached the member", text.contains(secret))
        }
        assertEquals(before, FamilyMemberView.read(SyncJson.parse(text) as Map<*, *>, zone))
    }

    @Test fun whoSeesEverythingAndWhoSeesNothing() {
        assertEquals(FamilyMemberView(isSettingUp = true), FamilyMemberView.make(person("ana", null), ledger))
        for (full in listOf(person("dad", null, owner = true), person("mom", FamilyPreset.PARTNER))) {
            val view = FamilyMemberView.make(full, ledger)
            assertEquals(ledger.entries, view.entries)
            assertEquals(420_000L, view.balance)
        }
    }

    /** One switch off takes away that one thing, and leaves the rest of a Partner's view as it was. */
    @Test fun eachPartnerSwitchTakesAwayOnlyItsOwnPart() {
        fun view(change: (FamilyAccess) -> FamilyAccess) = FamilyMemberView.make(person("mom", FamilyPreset.PARTNER, change = change), ledger)
        val noBalance = view { it.withBalance(false) }
        assertNull(noBalance.balance)
        assertEquals(ledger.entries, noBalance.entries)
        assertEquals(ledger.allocations.map { it.amount }, noBalance.whole.map { it.limit })
        assertEquals(33_800L, noBalance.whole.first().used)
        val noIncome = view { it.withIncome(false) }
        assertEquals(ledger.entries.filter { !it.isIncome }, noIncome.entries)
        assertEquals(420_000L, noIncome.balance)
        val noOthers = view { it.withOthersExpenses(false) }
        assertEquals(listOf("weekly shopping", "salary"), noOthers.entries.map { it.id })
        val hidden = view { it.withBalance(false).withShare(FamilyShare.Hidden, "housing") }
        assertFalse(hidden.whole.any { it.key == "housing" })
        assertFalse(hidden.entries.any { it.id == "rent" })
    }

    @Test fun detailsDivideTheAllocationOnlyForWhoSeesEverything() {
        fun detail(access: FamilyAccess?, isOwner: Boolean = false): FamilyAllocationDetail? {
            val owner = FamilyPerson("owner", "Owner", true)
            val member = FamilyPerson("member", "Member", access = access)
            val small = FamilyLedger(
                9_999, 9_999, listOf(FamilyAllocation("market", "Market", 1_000)),
                listOf(entry("a", "market", 130, "member"), entry("b", "market", 480, "owner"), entry("c", "fun", 7, "member")),
            )
            val who = if (isOwner) owner else member
            return FamilyAllocationDetail.make("market", who, listOf(owner, member), FamilyMemberView.make(who, small), small.allocations)
        }
        val teen = FamilyAccess.of(FamilyPreset.TEEN)
        val owner = detail(teen.withShare(own(200), "market"), isOwner = true)
        assertEquals(FamilyAllocationDetail.Amounts.Group(1_000, 610), owner?.amounts)
        assertEquals(listOf(FamilyAllocationDetail.Part("member", 200, 130), FamilyAllocationDetail.Part(null, 800, 480)), owner?.parts)
        assertEquals(emptyList<Any>(), detail(teen, isOwner = true)?.parts)
        assertNull(detail(teen))
        assertNull(detail(null))
        for ((share, amounts) in listOf(
            own(200) to FamilyAllocationDetail.Amounts.Own(200, 130), FamilyShare.Progress to FamilyAllocationDetail.Amounts.Percent(60),
            FamilyShare.AddOnly to FamilyAllocationDetail.Amounts.Spent(130),
        )) {
            val found = detail(teen.withShare(share, "market"))
            assertEquals(amounts, found?.amounts)
            assertEquals(emptyList<Any>(), found?.parts)
            assertEquals(listOf("a"), found?.entries?.map { it.id })
        }
        val partner = detail(FamilyAccess.of(FamilyPreset.PARTNER).withBalance(false))
        assertEquals(FamilyAllocationDetail.Amounts.Group(1_000, 610), partner?.amounts)
        assertEquals(emptyList<Any>(), partner?.parts)
    }

    @Test fun theCardHasABalanceOnlyForWhoMaySeeIt() {
        val group = ledger.copy(dayBalances = listOf(1, 2, 420_000))
        val nobody = person("nina", FamilyPreset.HELPER)
        fun card(who: FamilyPerson) = FamilyCard.make(who, FamilyMemberView.make(who, group), group.allocations)
        for ((who, kind, headline) in listOf(
            Triple(person("dad", null, owner = true), FamilyCard.Kind.BALANCE, 420_000L), Triple(person("mom", FamilyPreset.PARTNER), FamilyCard.Kind.BALANCE, 420_000L),
            Triple(person("mom", FamilyPreset.PARTNER) { it.withBalance(false) }, FamilyCard.Kind.GROUP_LIMIT, 292_000L - 184_300),
            Triple(ana, FamilyCard.Kind.OWN_LIMIT, 13_700L), Triple(person("leo", FamilyPreset.CHILD) { it.withSimpleLimit(5_000) }, FamilyCard.Kind.OWN_LIMIT, 5_000L),
            Triple(nobody, FamilyCard.Kind.SPENT, 0L),
        )) {
            val card = card(who)
            assertEquals(who.id, kind, card.kind)
            assertEquals(who.id, headline, card.headline)
            if (kind != FamilyCard.Kind.BALANCE) assertEquals(listOf(null, null, emptyList<Long>()), listOf(card.balance, card.forecast, card.dayBalances))
        }
        for (who in listOf(ana, nobody)) assertEquals(420_000L, card(who.copy(access = who.access!!.withBalance(true))).balance)
    }

    @Test fun childAndHelper() {
        val leo = person("leo", FamilyPreset.CHILD) { it.withSimpleLimit(5_000) }
        val view = FamilyMemberView.make(leo, ledger.copy(entries = ledger.entries + entry("toy", "fun", 1_500, "leo") + entry("candy", null, 500, "leo")))
        assertEquals(listOf(FamilyMemberView.Limit(null, "", 5_000, 2_000)), view.limits)
        assertEquals(listOf("toy", "candy"), view.entries.map { it.id })
        val helper = FamilyMemberView.make(person("nina", FamilyPreset.HELPER) { it.withShare(FamilyShare.AddOnly, "market") }, ledger)
        assertEquals(listOf(FamilyMemberView.Place("market", "Market")), helper.addOnly)
        assertTrue(helper.limits.isEmpty() && helper.progress.isEmpty() && helper.entries.isEmpty())
        assertEquals(FamilySpendCheck.NoLimit, FamilySpendCheck.make(100, "market", helper))
    }

    @Test fun oneTransactionsOwnSettingWinsOverItsAllocation() {
        fun with(id: String, shown: Boolean) = ledger.copy(entries = ledger.entries.map { if (it.id == id) it.copy(visibility = mapOf("ana" to shown)) else it })
        val view = FamilyMemberView.make(ana, with("rent", true))
        assertEquals(emptyMap<String, Boolean>(), view.entries.first { it.id == "rent" }.visibility)
        assertEquals(4, FamilyMemberView.make(ana, with("snacks", false)).entries.size)
        val open = ana.copy(access = ana.access!!.withOthersExpenses(true))
        assertEquals(listOf("snacks", "fruit", "supplies", "ice cream", "weekly shopping"), FamilyMemberView.make(open, ledger).entries.map { it.id })
    }

    @Test fun progressIsRoundedAndHonestAtTheEnds() {
        for ((used, amount, percent) in listOf(
            Triple(0L, 1_000L, 0), Triple(1L, 1_000L, 10), Triple(449L, 1_000L, 40), Triple(999L, 1_000L, 90), Triple(1_000L, 1_000L, 100), Triple(5_000L, 1_000L, 100), Triple(5L, 0L, 100),
        )) assertEquals(percent, FamilyMemberView.roundedPercent(used, amount))
    }

    @Test fun spendCheck() {
        val view = FamilyMemberView.make(ana, ledger)
        assertEquals(FamilySpendCheck.Fits(4_200), FamilySpendCheck.make(3_000, "market", view))
        assertEquals(FamilySpendCheck.Over(1_800), FamilySpendCheck.make(9_000, "market", view))
        assertEquals(FamilySpendCheck.NoLimit, FamilySpendCheck.make(9_000, "housing", view))
        assertEquals(FamilySpendCheck.NoLimit, FamilySpendCheck.make(9_000, null, view))
        assertEquals(FamilySpendCheck.Fits(7_000), FamilySpendCheck.make(8_000, "market", view, replacing = 7_800))
        assertEquals(FamilySpendCheck.Over(600), FamilySpendCheck.make(100, "fun", FamilyMemberView(limits = listOf(FamilyMemberView.Limit("fun", "Fun", 1_000, 1_500)))))
    }

    @Test fun changingWhatOthersSeeIsLostWithFullSight() {
        assertFalse(FamilyAccess.of(FamilyPreset.TEEN).withChangeAccess(true).canChangeAccess)
        val partner = FamilyAccess.of(FamilyPreset.PARTNER).withChangeAccess(true)
        assertTrue(partner.mayChangeAccess)
        assertFalse(partner.withIncome(false).mayChangeAccess)
    }

    @Test fun limitsGivenOutStayInsideTheAllocation() {
        val leo = person("leo", FamilyPreset.TEEN) { it.withShare(own(15_000), "market") }
        assertEquals(35_000L, FamilyAccessRules.givenOut("market", listOf(ana, leo)))
        assertEquals(85_000L, FamilyAccessRules.largestLimit(ana, ledger.allocations[0], listOf(ana, leo)))
        assertNull(FamilyAccess.of(FamilyPreset.TEEN).totalLimit)
    }

    // The saved text

    /** A build that does not know the word "independent" must read a limited person, not lose the choice. */
    @Test fun anIndependentIsSavedAsALimitedPerson() {
        val access = FamilyAccess.of(FamilyPreset.INDEPENDENT).withCard("card-1", true)
        assertTrue(access.text.contains("\"preset\":\"teen\""))
        val back = FamilyAccess.read(access.text)!!
        assertEquals(access, back)
        assertEquals(FamilyPreset.INDEPENDENT, back.preset)
        assertTrue(back.usesCard("card-1") && !back.usesCard("card-2") && !back.seesEverything && !back.isCustom)
    }

    /** The text an iPhone writes (`JSONEncoder`, sorted keys), read and written again without a change. */
    @Test fun theTextIsTheIphones() {
        val iphone = """{"canAdd":true,"canChangeAccess":false,"canInvite":false,"edits":"own","preset":"teen","seesBalance":false,"seesIncome":false,""" +
            """"seesOthersExpenses":false,"shares":{"market":{"ownLimit":{"_0":20000}},"savings":{"progress":{}}}}"""
        val read = FamilyAccess.read(iphone)!!
        assertEquals(own(20_000), read.share("market"))
        assertEquals(FamilyShare.Progress, read.share("savings"))
        assertEquals(iphone, read.text)
    }

    @Test fun anUnreadableTextIsNeverTakenForSomeoneWhoSeesEverything() {
        assertFalse(FamilyAccess.isLimited(null))
        assertFalse(FamilyAccess.isLimited(FamilyAccess.of(FamilyPreset.PARTNER).text))
        for (text in listOf("{", """{"preset":"later"}""", FamilyAccess.of(FamilyPreset.CHILD).text)) assertTrue(FamilyAccess.isLimited(text))
    }

    @Test fun todaysSwitchesSayTheSame() {
        val teen = FamilyAccess.of(FamilyPreset.TEEN).permissions
        assertTrue(teen.allows(GroupDataAction.CREATE, GroupDataKind.TRANSACTIONS) && teen.allows(GroupDataAction.EDIT_OWN, GroupDataKind.TRANSACTIONS))
        assertFalse(teen.allows(GroupDataAction.EDIT_ALL, GroupDataKind.TRANSACTIONS) || teen.allows(GroupDataAction.CREATE, GroupDataKind.BUDGETS))
        assertNotNull(FamilyAccess.of(FamilyPreset.PARTNER).permissions.takeIf { it.canInvite && it.allows(GroupDataAction.DELETE_ALL, GroupDataKind.BUDGETS) })
    }
}
