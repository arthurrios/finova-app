package com.arthurrios.finova.ui.family

import com.arthurrios.finova.domain.allocation.BudgetAllocation
import com.arthurrios.finova.domain.groups.FamilyAccess
import com.arthurrios.finova.domain.groups.FamilyAllocation
import com.arthurrios.finova.domain.groups.FamilyCard
import com.arthurrios.finova.domain.groups.FamilyEntry
import com.arthurrios.finova.domain.groups.FamilyGroup
import com.arthurrios.finova.domain.groups.FamilyLedger
import com.arthurrios.finova.domain.groups.FamilyMemberView
import com.arthurrios.finova.domain.groups.FamilyPerson
import com.arthurrios.finova.domain.groups.FamilyPreset
import com.arthurrios.finova.domain.groups.FamilyShare
import com.arthurrios.finova.domain.groups.FamilyTransferLink
import com.arthurrios.finova.domain.groups.GroupMember
import com.arthurrios.finova.domain.groups.GroupPermissions
import com.arthurrios.finova.domain.model.TransactionCategory
import com.arthurrios.finova.ui.dashboard.MonthPageUi
import java.time.LocalDate
import java.time.YearMonth
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/** What the screens of a limited person are given, and what the transfer form does. */
class FamilyScreensTest {
    private val month = YearMonth.of(2027, 1)

    /** A page with the group's own numbers in every field that a limited person's phone could still add up. */
    private val whole = MonthPageUi(
        month, isCurrentMonth = true, isPastMonth = false, usedValue = 777_00, budgetLimit = 888_00, finalBalance = 999_00, currentBalance = 666_00,
        transactions = emptyList(), allocations = listOf(BudgetAllocation(1, month, TransactionCategory.fromKey("market"), 555_00, false, null, 444_00)),
        deferredCardSpending = 333_00, reservedPlan = 222_00, budgetBalance = 111_00,
    )
    private val ledger = FamilyLedger(
        balance = 999_00, forecast = 998_00,
        allocations = listOf(FamilyAllocation("market", "", 500_00), FamilyAllocation("meals", "", 300_00)),
        entries = listOf(
            FamilyEntry("a", "Mine", "market", 20_00, authorId = "teen", date = LocalDate.of(2027, 1, 5)),
            FamilyEntry("b", "Theirs", "meals", 120_00, authorId = "owner", date = LocalDate.of(2027, 1, 6)),
        ),
        dayBalances = List(31) { 900_00L },
    )

    private fun page(access: FamilyAccess): MonthPageUi {
        val person = FamilyPerson("teen", "Lucas", access = access)
        val view = FamilyMemberView.make(person, ledger)
        return whole.limited(view, FamilyCard.make(person, view, ledger.allocations), ledger.allocations.takeIf { person.seesEverything })
    }

    @Test fun aTeensPageHoldsOnlyTheirLimitAndNoNumberOfTheGroup() {
        val page = page(FamilyAccess.of(FamilyPreset.TEEN).withShare(FamilyShare.OwnLimit(50_00), "market").withShare(FamilyShare.Progress, "meals"))
        assertEquals(listOf(50_00L), page.allocations.map { it.allocated })
        assertEquals(listOf(20_00L), page.allocations.map { it.used })
        assertEquals(listOf(FamilyRow.Progress("meals", 40)), page.family!!.rows)
        assertNull(page.currentBalance)
        assertNull(page.finalBalance)
        assertNull(page.reservedPlan)
        assertNull(page.budgetBalance)
        assertEquals(0L, page.deferredCardSpending)
        assertEquals(0L, page.family!!.balance(10))
        assertFalse(page.family!!.seesEverything)
        // Whatever else is added to the page later: none of the group's numbers may be in it.
        listOf("99900", "99800", "90000", "88800", "77700", "66600", "55500", "44400", "33300", "22200", "11100", "12000", "50000", "30000")
            .forEach { assertFalse("$it is in $page", page.toString().contains(it)) }
    }

    @Test fun nothingSharedMeansTheCardDoesNotTurn() = assertTrue(page(FamilyAccess.of(FamilyPreset.TEEN)).family!!.isEmpty)

    @Test fun aPartnerSeesTheWholeMonth() {
        val page = page(FamilyAccess.of(FamilyPreset.PARTNER))
        assertEquals(999_00L, page.currentBalance)
        assertEquals(listOf(500_00L, 300_00L), page.allocations.map { it.allocated })
        assertTrue(page.family!!.seesEverything)
    }

    private fun group(id: String) = FamilyGroup(
        id = id, name = id, currency = "BRL", ownerUid = "owner",
        members = listOf("owner", "me", "teen").map { GroupMember.create(uid = it, name = it, permissions = GroupPermissions.fullAccess) }, createdAtMillis = 0,
    )
    private val groups = listOf(group("Home"), group("Trip"))
    private fun start(groupId: String?, person: String? = null, mayTake: Set<String> = setOf("Home")) = FamilyTransferForm.start("me", groups, mayTake, groupId, person)!!

    @Test fun theFormStartsWhereTheMoneyUsuallyGoes() {
        assertEquals(FamilyTransferForm.Act.Take, start("Home").act)
        assertEquals(FamilyTransferForm.Act.Give, start("Trip").act) // may not take there
        assertEquals("Trip", start("Trip").group.id)
        assertEquals(FamilyTransferForm.Act.Give, start(null).act)
        assertEquals(FamilyTransferForm.Act.Send("teen"), start("Home", "teen").act)
        assertNull(FamilyTransferForm.start("me", emptyList(), emptySet(), null, null))
    }

    @Test fun someoneWhoMayNotTakeAsks() = assertEquals(FamilyTransferForm.Act.Ask, start("Trip").swapped().act)

    @Test fun swappingNeverSendsFromSomeoneElsesPersonal() {
        val swapped = start("Home", "teen").swapped()
        assertEquals(FamilySide.Personal, swapped.from)
        assertEquals(FamilySide.Group("Home"), swapped.to)
    }

    @Test fun aPersonGoesWithTheirGroup() {
        assertEquals(FamilySide.Person("teen"), start("Home", "teen").fromGroup("Home").to)
        assertEquals(FamilySide.Personal, start("Home", "teen").fromGroup("Trip").to)
    }

    @Test fun editingKeepsTheSides() {
        fun form(link: FamilyTransferLink) = FamilyTransferForm.editing("me", groups[0], link)
        assertEquals(FamilySide.Person("teen"), form(FamilyTransferLink("1", "Home", to = "teen")).to)
        assertEquals(FamilySide.Personal, form(FamilyTransferLink("1", "Home", from = "me")).from)
        assertEquals(FamilyTransferForm.Act.Take, form(FamilyTransferLink("1", "Home", to = "me")).act)
    }
}
