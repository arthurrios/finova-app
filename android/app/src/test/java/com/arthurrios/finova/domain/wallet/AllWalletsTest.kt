package com.arthurrios.finova.domain.wallet

import com.arthurrios.finova.domain.allocation.AllocationRow
import com.arthurrios.finova.domain.allocation.Allocations
import com.arthurrios.finova.domain.model.Transaction
import com.arthurrios.finova.domain.model.TransactionCategory
import com.arthurrios.finova.domain.model.TransactionType
import com.arthurrios.finova.domain.sync.SyncJson
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.File
import java.time.LocalDate
import java.time.YearMonth

/** The made-up month every app checks "All wallets" against: `docs/samples/all-wallets.json`. */
@Suppress("UNCHECKED_CAST")
class AllWalletsTest {
    private val sample = SyncJson.parse(
        generateSequence(File("").absoluteFile) { it.parentFile }.map { File(it, "docs/samples/all-wallets.json") }.first { it.isFile }.readText(),
    ) as Map<String, Any?>
    private val january = YearMonth.of(2027, 1)
    private val today = LocalDate.parse(sample["today"] as String)
    private val categories = mapOf(
        "Groceries" to TransactionCategory.Groceries, "Transportation" to TransactionCategory.Transportation,
        "Housing" to TransactionCategory.fromKey("housing"), "Restaurant" to TransactionCategory.Meals, "Salary" to TransactionCategory.Salary,
    )

    private val store = InMemoryWalletStore()
    private var clock = 0L
    private val service = WalletService(store, { "BRL" }, today = { today }, now = { ++clock })
    private val uuids = mutableMapOf<String, String>()
    private val mainOpening = long(map(sample["main"])["opening"])
    private val mainPlan = map(map(sample["main"])["allocations"]).map { (name, v) ->
        AllocationRow(month = january, category = categories.getValue(name), amount = long(v))
    }

    private fun map(value: Any?) = value as? Map<String, Any?> ?: emptyMap()
    private fun list(value: Any?) = (value as? List<Any?>).orEmpty()
    private fun long(value: Any?) = (value as Number).toLong()

    private suspend fun build() {
        for (item in list(sample["wallets"]).map(::map)) {
            uuids[item["id"] as String] = service.createWallet(item["name"] as String, item["currency"] as String, long(item["opening"])).uuid
        }
        for (row in list(map(sample["main"])["rows"]).map(::map)) {
            val cents = long(row["cents"])
            val date = LocalDate.parse(row["date"] as String)
            if (row["transfer"] != null) {
                service.transfer(WalletTransferSide.Main, WalletTransferSide.Of(uuids.getValue(row["to"] as String)), -cents, -cents, date)
            } else {
                store.insertMainRow(Transaction(
                    title = row["title"] as String, category = categories.getValue(row["cat"] as String),
                    type = if (cents > 0) TransactionType.Income else TransactionType.Expense, amount = kotlin.math.abs(cents),
                    date = date, budgetMonth = january, creditCardId = if (row["card"] == true) 1L else null,
                ))
            }
        }
        for (item in list(sample["wallets"]).map(::map)) for (row in list(item["rows"]).map(::map)) {
            val cents = long(row["cents"])
            val date = LocalDate.parse(row["date"] as String)
            val own = uuids.getValue(item["id"] as String)
            when {
                row["from"] != null -> Unit
                row["to"] != null -> service.transfer(WalletTransferSide.Of(own), WalletTransferSide.Of(uuids.getValue(row["to"] as String)), -cents, -cents, date)
                else -> service.addEntry(own, WalletEntryKind.Expense, -cents, date, row["title"] as String, categories.getValue(row["cat"] as String).key)
            }
        }
        map(sample["walletBudgets"]).forEach { (currency, plan) -> setPlan(currency, map(plan)) }
    }

    private suspend fun setPlan(key: String, plan: Map<String, Any?>) {
        plan["budget"]?.let { service.setBudget(key, january, long(it)) }
        map(plan["allocations"]).forEach { (name, v) -> service.createAllocation(key, january, categories.getValue(name).key, long(v), repeating = true) }
    }

    private fun mainBalance(day: LocalDate) = mainOpening + store.main.filter { it.creditCardId == null && it.date <= day }.sumOf { it.signedAmount }

    private fun mainMonth(month: YearMonth): AllWallets.MainMonth? = if (month != january) null else AllWallets.MainMonth(
        used = Allocations.usage(store.main, january).values.sum(), limit = long(map(sample["main"])["budget"]),
        allocations = Allocations.withUsage(mainPlan, store.main, january), offPlan = Allocations.unallocatedSpending(mainPlan, store.main, january),
        commitment = Allocations.PlanSoFar().apply { add(january, Allocations.withUsage(mainPlan, store.main, january)) }.commitment(),
    )

    private fun all(out: Set<String> = emptySet(), usd: Long? = 5_400_000) = runBlocking {
        AllWallets("BRL", service.plans(), RateBook("BRL", january, listOfNotNull(usd?.let { "USD" to it }).toMap()), out)
    }

    private fun AllWallets.rows() = rows(january, store.main) { id -> store.main.any { it.id == id } }
    private fun AllWallets.month() = month(january, ::mainMonth)
    private fun AllWallets.Month.line(name: String) = lines.first { it.category == categories.getValue(name) }

    @Test fun theSampleAddsUp() = runBlocking {
        build()
        val expected = map(sample["expected"])
        val all = all()
        for ((day, value) in map(expected["balance"])) {
            val date = LocalDate.parse(day)
            assertEquals(day, AllWallets.Total(long(value), isConverted = true), all.balance(mainBalance(date), date))
        }
        for ((id, value) in map(expected["balancePerWalletOn15"])) {
            assertEquals(id, long(value), if (id == "main") mainBalance(today) else service.balance(uuids.getValue(id), today))
        }
        val month = all.month()
        assertEquals(long(expected["used"]), month.used.minor)
        assertEquals(long(expected["limit"]), month.limit!!.minor)
        assertEquals(map(expected["categories"]).keys.map { categories.getValue(it) }.toSet(), month.lines.map { it.category }.toSet())
        for ((name, v) in map(expected["categories"])) {
            assertEquals(name, long(map(v)["planned"]) to long(map(v)["used"]), month.line(name).let { it.allocated to it.used })
        }
        // Main 20000 left, the shared plans 5000 (Groceries) and 10000 (Transportation).
        assertEquals(35_000L, month.commitment!!.reservedPlan)
        val rows = all.rows()
        assertEquals(long(expected["listRows"]), rows.size.toLong())
        assertEquals(long(expected["transferRows"]), rows.count { it is AllWallets.Row.Move }.toLong())
        assertEquals(rows.sortedByDescending { it.date }, rows)
        fun income(row: AllWallets.Row) = when (row) {
            is AllWallets.Row.Main -> row.transaction.type == TransactionType.Income
            is AllWallets.Row.Entry -> row.entry.signedAmount > 0
            is AllWallets.Row.Move -> null
        }
        assertEquals(long(expected["incomeFilterSum"]), all.total(rows.filter { income(it) == true }).minor)
        assertEquals(long(expected["expenseFilterSum"]), all.total(rows.filter { income(it) == false }).minor)
        assertEquals(long(expected["searchMarketSum"]), all.total(rows.filter {
            (it as? AllWallets.Row.Main)?.transaction?.title == "Market" || (it as? AllWallets.Row.Entry)?.entry?.title == "Market"
        }).minor)
        val without = map(expected["withoutUsdRate"])
        val blind = all(usd = null)
        assertEquals(AllWallets.Total(long(without["balanceOn15"]), false, listOf("USD")), blind.balance(mainBalance(today), today))
        assertEquals(long(without["used"]), blind.month().used.minor)
        assertEquals(long(without["limit"]), blind.month().limit!!.minor)
        assertEquals(without["leftOut"], blind.month().missing)
    }

    @Test fun everyCaseOfTheSample() {
        for (case in list(sample["cases"]).map(::map)) {
            val name = case["name"] as String
            val test = AllWalletsTest()
            test.runCase(name, case)
        }
    }

    private fun runCase(name: String, case: Map<String, Any?>) = runBlocking {
        build()
        for (code in list(case["removeShared"])) {
            store.budgetRows.replaceAll { if (it.currency == code) it.copy(isDeleted = true) else it }
            store.allocationRows.replaceAll { if (it.currency == code) it.copy(isDeleted = true) else it }
        }
        map(case["own"]).forEach { (id, plan) -> setPlan(PlanKey.wallet(uuids.getValue(id)), map(plan)) }
        if (case["all"] != null) setPlan(PlanKey.ALL, map(case["all"]))
        val all = all(list(case["out"]).map { uuids[it] ?: it as String }.toSet())
        val month = all.month()
        val rows = all.rows()
        for ((key, value) in map(case["expected"])) {
            val label = "$name: $key"
            when (key) {
                "limit" -> assertEquals(label, long(value), month.limit!!.minor)
                "limitNotInAWallet" -> assertEquals(label, long(value), month.limitLine.notInAWallet)
                "used" -> assertEquals(label, long(value), month.used.minor)
                "balanceOn15" -> assertEquals(label, long(value), all.balance(mainBalance(today), today).minor)
                "listRows" -> assertEquals(label, long(value), rows.size.toLong())
                "transferRows" -> assertEquals(label, long(value), rows.count { it is AllWallets.Row.Move }.toLong())
                "nubank", "bradesco", "sharedBRL" -> {
                    val plan = uuids[key]?.let(PlanKey::wallet) ?: "BRL"
                    assertEquals(label, long(map(value)["limit"]), service.budgetAmount(plan, january))
                    assertEquals(label, long(map(value)["used"]), service.usedTotal(plan, january))
                }
                else -> {
                    val line = month.line(key)
                    assertEquals(label, long(map(value)["planned"]) to long(map(value)["used"]), line.allocated to line.used)
                    map(value)["notInAWallet"]?.let { assertEquals(label, long(it), line.notInAWallet) }
                }
            }
        }
    }

    @Test fun aTypedTotalHoldsBackTheWholeRest() = runBlocking {
        build()
        setPlan(PlanKey.ALL, mapOf("allocations" to mapOf("Groceries" to 200_000)))
        // Groceries 200000 − 115800, and Transportation's 10000.
        assertEquals(94_200L, all().month().commitment!!.reservedPlan)
    }

    @Test fun someoneWhoLeavesEveryoneOutSeesEveryone() = runBlocking {
        build()
        val everyone = uuids.values.toSet() + AllWallets.MAIN
        assertEquals(4, all(everyone).shownCount)
        assertEquals(2, all(everyone - AllWallets.MAIN - uuids.getValue("wise")).shownCount)
        assertEquals(setOf("a", "main"), AllWallets.parseOut("main, a,"))
    }

    @Test fun aSplitIncomeIsOneRow() = runBlocking {
        build()
        val salary = store.main.first { it.title == "Salary" }.id
        service.saveSplit(salary, listOf(IncomeSplitPart(uuids.getValue("nubank"), 300_000))) { null }
        fun amount(all: AllWallets) = all.rows().filterIsInstance<AllWallets.Row.Main>().firstOrNull { it.transaction.id == salary }?.transaction?.amount
        assertEquals(9, all().rows().size)
        assertEquals(800_000L, amount(all()))
        assertEquals(500_000L, amount(all(setOf(uuids.getValue("nubank")))))
        val withoutMain = all(setOf(AllWallets.MAIN)).rows()
        assertEquals(6, withoutMain.size)
        assertTrue(withoutMain.any { it is AllWallets.Row.Entry && it.entry.signedAmount == 300_000L })
    }

    @Test fun aTransferBetweenWalletsHasTwoSidesAndNoMainRow() = runBlocking {
        build()
        val before = store.main.size
        val id = service.transfer(WalletTransferSide.Of(uuids.getValue("nubank")), WalletTransferSide.Of(uuids.getValue("wise")), 54_000, 10_000, today)
        val (sent, got) = store.entryRows.filter { it.transferUuid == id }
        assertEquals(before, store.main.size)
        assertEquals(listOf(5_400_000L, 5_400_000L), listOf(sent.rateMicros, got.rateMicros))
        assertEquals("USD" to 10_000L, sent.counterCurrency to sent.counterAmountMinor)
        assertEquals("BRL" to 54_000L, got.counterCurrency to got.counterAmountMinor)
        assertEquals(WalletTransferSide.Of(uuids.getValue("wise")), service.otherSide(sent))
        assertEquals("Nubank", service.otherWallets()[got.uuid]?.name)
        assertEquals(WalletTransferSide.Main, service.otherSide(store.entryRows.first { it.counterAmountMinor == 200_000L }))
        service.deleteEntry(got.uuid)
        assertTrue(store.entryRows.filter { it.transferUuid == id }.all { it.isDeleted })
    }

    @Test fun aNewAmountGoesToTheWalletsOwnPlanUnlessASharedOneExists() = runBlocking {
        build()
        fun target(id: String) = runBlocking { service.plans().let { p -> p.target(p.wallets.first { it.uuid == uuids[id] }, january) } }
        assertEquals(WalletPlans.Target("BRL", asks = true), target("nubank"))
        assertEquals(WalletPlans.Target("USD", asks = false), target("wise"))
        val parts = all().formParts(january, TransactionCategory.Groceries, mainMonth(january)!!)
        assertEquals(listOf("main" to 80_000L, "BRL" to 50_000L, "USD" to 0L), parts.map { it.key to it.allocated })
        assertEquals(listOf(60_000L, 45_000L, 10_800L), parts.map { it.usedMain })
        setPlan(PlanKey.wallet(uuids.getValue("nubank")), mapOf("budget" to 1_000))
        assertEquals(WalletPlans.Target(PlanKey.wallet(uuids.getValue("nubank")), asks = false), target("nubank"))
        assertEquals(20_000L, service.usedTotal("BRL", january))
        service.deleteWallet(uuids.getValue("nubank"))
        assertNull(service.budgetAmount(PlanKey.wallet(uuids.getValue("nubank")), january))
    }

    @Test fun everyReadyMadeSplitOfTheSample() {
        for (case in list(sample["presets"]).map(::map)) {
            val accounts = list(case["accounts"]).map(::map).map { a ->
                WalletSplit.Account(listOf(a["id"] as String), a["currency"] as String, a["rate_micros"]?.let(::long))
            }
            val choice = WalletSplit.parse(case["choice"] as String)
            assertEquals(case["choice"], choice.text)
            val parts = WalletSplit.parts(choice, accounts, long(case["total"]), "BRL")
            assertEquals(case["name"] as String, list(case["parts"]).map(::long), parts)
            assertTrue(WalletSplit.follows(choice, accounts, long(case["total"]), parts, "BRL"))
        }
    }

    @Test fun equalPartsStayReadyMadeWhenAWalletIsAdded() {
        fun account(vararg ids: String) = WalletSplit.Account(ids.toList(), "BRL")
        val three = listOf(account("main"), account("a"), account("new"))
        assertTrue(WalletSplit.follows(WalletSplit.Equal, three, 100_001, listOf(50_001, 50_000, 0), "BRL"))
        assertTrue(!WalletSplit.follows(WalletSplit.Equal, three, 100_001, listOf(60_001, 40_000, 0), "BRL"))
        // A budget two wallets share gets both their shares.
        assertEquals(listOf(25_001L, 50_000L, 25_000L), WalletSplit.parts(WalletSplit.Equal, listOf(account("main"), account("a", "b"), account("c")), 100_001, "BRL"))
        for (bad in listOf("percent:main=101", "percent:a=0", "percent:", "one:", "half", "percent:a=60,b=50")) assertEquals(bad, WalletSplit.None, WalletSplit.parse(bad))
    }
}
