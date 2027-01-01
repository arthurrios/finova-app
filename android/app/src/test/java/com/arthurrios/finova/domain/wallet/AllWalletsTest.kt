package com.arthurrios.finova.domain.wallet

import com.arthurrios.finova.domain.allocation.AllocationRow
import com.arthurrios.finova.domain.allocation.Allocations
import com.arthurrios.finova.domain.card.StatementBook
import com.arthurrios.finova.domain.model.Budget
import com.arthurrios.finova.domain.model.CreditCard
import com.arthurrios.finova.domain.model.CreditCardStatement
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

    /** A search looks in every month of every wallet in the view, and only in those. */
    @Test fun noMonthGivesEveryMonthsRows() = runBlocking {
        build()
        val own = uuids.values.first()
        val before = all().rows().size
        service.addEntry(own, WalletEntryKind.Expense, 1_000, LocalDate.of(2026, 3, 4), "Old one", TransactionCategory.Groceries.key)
        service.addEntry(own, WalletEntryKind.Expense, 1_000, LocalDate.of(2027, 6, 4), "Later one", TransactionCategory.Groceries.key)
        fun every(out: Set<String> = emptySet()) = all(out).rows(null, store.main) { id -> store.main.any { it.id == id } }
        assertEquals(before, all().rows().size)
        assertEquals(before + 2, every().size)
        assertEquals(LocalDate.of(2027, 6, 4) to LocalDate.of(2026, 3, 4), every().first().date to every().last().date)
        assertTrue(every(setOf(own)).none { it is AllWallets.Row.Entry && it.entry.walletUuid == own })
    }

    /** In one of the person's own views, a search looks only in its accounts, in every month. */
    @Test fun everyMonthOfAViewHasOnlyItsAccounts() = runBlocking {
        build()
        for (id in listOf("nubank", "wise")) {
            service.addEntry(uuids.getValue(id), WalletEntryKind.Expense, 1_000, LocalDate.of(2026, 3, 4), "Old $id", TransactionCategory.Groceries.key)
        }
        fun every(vararg names: String) = sums(view(*names)).rows(null, store.main) { id -> store.main.any { it.id == id } }
        fun old(rows: List<AllWallets.Row>) = rows.mapNotNull { (it as? AllWallets.Row.Entry)?.entry?.title }.filter { it.startsWith("Old") }
        assertEquals(listOf("Old nubank"), old(every("nubank", "bradesco")))
        assertTrue(every("nubank", "bradesco").none { it is AllWallets.Row.Main })
        assertTrue(every("main", "wise").any { it is AllWallets.Row.Main })
        assertEquals(listOf("Old wise"), old(every("main", "wise")))
    }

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

    // ---- A person's own views ------------------------------------------------------------------

    private suspend fun ownPlans() {
        build()
        for (code in listOf("BRL", "USD")) {
            store.budgetRows.replaceAll { if (it.currency == code) it.copy(isDeleted = true) else it }
            store.allocationRows.replaceAll { if (it.currency == code) it.copy(isDeleted = true) else it }
        }
        setPlan(PlanKey.wallet(uuids.getValue("nubank")), mapOf("budget" to 60_000, "allocations" to mapOf("Groceries" to 50_000)))
        setPlan(PlanKey.wallet(uuids.getValue("bradesco")), mapOf("budget" to 40_000, "allocations" to mapOf("Transportation" to 30_000)))
    }

    private fun view(vararg names: String) = WalletView("v-" + names.joinToString("-"), "View", names.map { uuids[it] ?: it }.toSet())

    private fun sums(view: WalletView, totalKey: String? = view.key) = runBlocking {
        AllWallets("BRL", service.plans(), RateBook("BRL", january, mapOf("USD" to 5_400_000L)), setOf("main"), view, totalKey)
    }

    @Test fun aViewAddsUpOnlyItsAccounts() = runBlocking {
        ownPlans()
        val banks = sums(view("main", "nubank"))
        val reserve = sums(view("bradesco", "wise", "gone"))
        assertEquals(2 to 2, banks.shownCount to reserve.shownCount)
        // The two views split everybody between them, so they add up to "All wallets".
        val all = all()
        fun AllWallets.figures() = month().let { listOf(balance(mainBalance(today), today).minor, it.used.minor, it.limit?.minor ?: 0, it.lines.sumOf { l -> l.allocated }) }
        assertEquals(all.figures(), banks.figures().zip(reserve.figures()) { a, b -> a + b })
        assertEquals(40_000L, reserve.month().limit!!.minor)
        assertEquals(listOf(PlanKey.wallet(uuids.getValue("bradesco"))), reserve.month().limitLine.parts.map { it.key }.filter { it != PlanKey.wallet(uuids.getValue("wise")) && it != "USD" })
        // A transfer with one side in the view is one row, as with accounts left out.
        val rest = uuids.values.toSet() - uuids.getValue("nubank")
        assertEquals(all(rest).rows().map { it.date to it::class }, banks.rows().map { it.date to it::class })
        // An archived wallet's plan doesn't count in a view.
        service.setArchived(uuids.getValue("bradesco"), true)
        assertNull(sums(view("bradesco", "wise")).month().limit)
    }

    @Test fun aViewHasItsOwnTotal() = runBlocking {
        ownPlans()
        val view = view("nubank", "bradesco")
        setPlan(PlanKey.ALL, mapOf("budget" to 700_000, "allocations" to mapOf("Groceries" to 200_000)))
        val before = all().month()
        assertEquals(100_000L to 0L, sums(view).month().let { it.limit!!.minor to it.limitLine.notInAWallet })
        setPlan(view.key, mapOf("budget" to 150_000, "allocations" to mapOf("Groceries" to 80_000)))
        val month = sums(view).month()
        assertEquals(150_000L to 50_000L, month.limit!!.minor to month.limitLine.notInAWallet)
        assertEquals(80_000L to 30_000L, month.line("Groceries").let { it.allocated to it.notInAWallet })
        // Neither total is in the other one, and a family group's view has none.
        assertEquals(before, all().month())
        assertEquals(100_000L, sums(view, totalKey = null).month().limit!!.minor)
        // Archived or not, a view's total is a plan of no wallet.
        assertTrue(service.plans().keys(january).none(PlanKey::isTotal))
        assertEquals("BRL", service.plans().currency(view.key, "BRL"))
        assertEquals(0L, service.usedTotal(view.key, january))
        val parts = sums(view).formParts(january, null, mainMonth(january)!!)
        assertEquals(listOf("nubank", "bradesco").map { PlanKey.wallet(uuids.getValue(it)) }, parts.map { it.key })
        val form = SplitForm.opening("BRL", 150_000, parts.map { SplitForm.Part(it.key, it.wallets.map { w -> w.uuid }, it.currency, null, it.allocated) }, WalletSplit.None, view.key)
        assertEquals(parts.associate { it.key to it.allocated } + (view.key to 150_000L), form.amounts)
        assertEquals(parts.map { it.key }.toSet(), form.copy(totalKey = null).amounts.keys)
    }

    @Test fun aViewsHistoryCountsOnlyItsWallets() = runBlocking {
        build()
        val nubank = uuids.getValue("nubank")
        val others = uuids.values.toSet() - nubank
        val whole = WalletBudgetHistory("BRL", service).history(today)
        val mine = WalletBudgetHistory("BRL", service, others).history(today)
        val rest = WalletBudgetHistory("BRL", service, setOf(nubank)).history(today)
        fun used(h: com.arthurrios.finova.domain.history.BudgetHistory) = h.wholeMonth.months.sumOf { it.spent }
        fun planned(h: com.arthurrios.finova.domain.history.BudgetHistory) = h.wholeMonth.months.last().planned
        assertEquals(used(whole), used(mine) + used(rest))
        assertTrue(used(mine) > 0 && used(rest) > 0)
        // The shared plan stays whole while one of its wallets is shown, and leaves with the last one.
        assertEquals(100_000L, planned(mine))
        assertEquals(0L, planned(WalletBudgetHistory("BRL", service, uuids.values.toSet()).history(today)))
    }

    @Test fun aViewIsSavedAsTheTextEveryAppReads() {
        val view = WalletView("u", "Daily", setOf("w-1", "main"), order = 2)
        assertEquals("""view:{"accounts":["main","w-1"],"name":"Daily","order":2}""", view.text)
        assertEquals("""view:{"accounts":["main","w-1"],"group":"g","name":"Daily","order":2}""", view.copy(group = "g").text)
        assertEquals(view, WalletView.parse("u", view.text))
        assertEquals(0, WalletView.parse("u", """view:{"accounts":["a"],"name":"x"}""")!!.order)
        for (bad in listOf("view:", "view:{}", "view:[1]", """{"accounts":["a"],"name":"x"}""")) assertNull(bad, WalletView.parse("u", bad))
        assertNull(view.copy(name = "  ").cleaned())
        assertNull(view.copy(accounts = emptySet()).cleaned())
        assertEquals("a".repeat(40), view.copy(name = "  " + "a".repeat(60)).cleaned()!!.name)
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

    // ---- Cards that belong to a wallet ----

    private val purchases = mapOf("Shopping" to TransactionCategory.fromKey("shopping"))

    private fun statementId(card: Long, due: LocalDate): Long =
        store.statements.firstOrNull { it.creditCardId == card && it.dueDate == due }?.id
            ?: (store.statements.size + 1L).also { store.statements += CreditCardStatement(it, card, due.minusDays(7), due) }

    private suspend fun buildCards(case: Map<String, Any?>) {
        build()
        val dinner = store.main.indexOfFirst { it.title == "Dinner" }
        store.cards += CreditCard(id = 1, name = "Main card", lastFourDigits = "1111", closingDay = 3, dueDay = 10)
        store.main[dinner] = store.main[dinner].copy(statementId = statementId(1, LocalDate.of(2027, 2, 10)))
        val card = map(case["card"])
        val accounts = (card["accounts"] as String?)?.replace("nubank", uuids.getValue("nubank"))
        store.cards += CreditCard(id = 2, name = card["card"] as String, lastFourDigits = "2222", closingDay = 3, dueDay = 10, accounts = accounts)
        for (row in list(case["rows"]).map(::map)) {
            val date = LocalDate.parse(row["date"] as String)
            val cents = -long(row["cents"])
            if (row["payment"] == true) {
                val debit = store.insertMainRow(Transaction(
                    title = "Payment", category = TransactionCategory.CreditCard, type = TransactionType.Expense, amount = cents, date = date,
                    budgetMonth = YearMonth.from(date), isStatementPayment = true,
                ))
                store.insertMainRow(Transaction(
                    title = "Payment", category = TransactionCategory.CreditCard, type = TransactionType.Income, amount = cents, date = date,
                    budgetMonth = YearMonth.of(2027, 2), creditCardId = 2, statementId = statementId(2, LocalDate.of(2027, 2, 10)), statementPaymentId = debit,
                ))
            } else store.insertMainRow(Transaction(
                title = row["title"] as String, category = (categories + purchases).getValue(row["cat"] as String), type = TransactionType.Expense,
                amount = cents, date = date, budgetMonth = YearMonth.from(date), creditCardId = 2,
                statementId = statementId(2, LocalDate.parse(row["statementDue"] as String)),
            ))
        }
    }

    /** What the main account reads, as `FinanceRepository.ledgerRows` makes it. */
    private fun ledger(): List<Transaction> {
        val every = store.main + StatementBook.statementRows(store.cards, store.statements, store.main)
        return CardAccounts.of(store.cards, store.statements, every, store.walletRows, "BRL").mainRows(every)
    }

    private fun mainMonths() = MainMonths(
        ledger(), mainOpening, listOf(Budget(january, long(map(sample["main"])["budget"]))), mainPlan, store.statements, today,
    )

    @Test fun everyCardCaseOfTheSample() {
        for (case in list(sample["cards"]).map(::map)) AllWalletsTest().runCardCase(case)
    }

    private fun runCardCase(case: Map<String, Any?>) = runBlocking {
        buildCards(case)
        val name = case["name"] as String
        val expected = map(case["expected"])
        val all = all(list(case["out"]).map { uuids.getValue(it as String) }.toSet())
        val main = mainMonths()
        val month = all.month(january, main::month)
        for ((day, value) in map(expected["balance"])) {
            val date = LocalDate.parse(day)
            assertEquals("$name: $day", long(value), all.balance(main.balance(date), date).minor)
        }
        for ((id, value) in map(expected["balancePerWalletOnFeb10"])) {
            val date = LocalDate.of(2027, 2, 10)
            assertEquals("$name: $id", long(value), if (id == "main") main.balance(date) else service.balance(uuids.getValue(id), date))
        }
        assertEquals("$name: used", long(expected["used"]), month.used.minor)
        for ((id, value) in map(expected["usedPerAccount"])) {
            val used = if (id == "main") main.month(january).used else WalletMath.usage(service.plans().budgetEntriesOf(uuids.getValue(id)), january).values.sum()
            assertEquals("$name: used $id", long(value), used)
        }
        expected["Groceries"]?.let { v -> assertEquals(name, long(map(v)["planned"]) to long(map(v)["used"]), month.line("Groceries").let { it.allocated to it.used }) }
        // What the cards owe after January is the same whoever they belong to.
        if (case["out"] == null && "none" !in (map(case["card"])["accounts"] as String?).orEmpty()) {
            val owed = store.main.filter { it.creditCardId != null && it.date > LocalDate.of(2027, 1, 1) }.sumOf { -it.signedAmount }
            assertEquals("$name: owed", owed, month.commitment!!.outstandingCard)
        }
    }

    @Test fun aWalletsCardShowsInItsListOnce() = runBlocking {
        buildCards(map(list(sample["cards"]).first()))
        val nubank = uuids.getValue("nubank")
        val mine = service.listEntries(nubank).mapNotNull { it.card }
        assertEquals(listOf(CardEntry.Kind.Statement, CardEntry.Kind.Purchase), mine.map { it.kind })
        assertTrue(mainMonths().rows(january).none { it.creditCardId == 2L })
        val rows = all().rows(january, mainMonths().rows(january)) { true }
        assertEquals(1, rows.count { it is AllWallets.Row.Entry && it.entry.card?.kind == CardEntry.Kind.Purchase })
        // Deleted: its past goes with it, and the open bill is the main account's again.
        service.deleteWallet(nubank)
        assertEquals("000000=none,202702=main", store.cards.last().accounts)
        assertTrue(mainMonths().rows(january).any { it.creditCardId == 2L })
    }

    @Test fun anInstallmentPurchaseIsOneRowAndCountsMonthByMonth() = runBlocking {
        build()
        val nubank = uuids.getValue("nubank")
        store.cards += CreditCard(id = 2, name = "Visa", lastFourDigits = "2222", closingDay = 3, dueDay = 10)
        service.setCardAccount(2, nubank, isNew = true)
        fun row(parent: Long?, n: Int?, amount: Long, month: Int) = Transaction(
            title = "Laptop", category = TransactionCategory.Groceries, type = TransactionType.Expense, amount = amount, date = LocalDate.of(2027, month, 10),
            budgetMonth = YearMonth.of(2027, month), creditCardId = 2, parentTransactionId = parent, hasInstallments = parent == null, installmentNumber = n,
            totalInstallments = n?.let { 3 }, originalAmount = 30_000, statementId = n?.let { statementId(2, LocalDate.of(2027, month, 10)) },
        )
        val parent = store.insertMainRow(row(null, null, 0, 1).copy(date = LocalDate.of(2027, 1, 5)))
        for (n in 1..3) store.insertMainRow(row(parent, n, 10_000, n + 1))
        val listed = service.listEntries(nubank).filter { it.card?.kind == CardEntry.Kind.Purchase }
        assertEquals(listOf(30_000L to january), listed.map { it.amountMinor to it.monthAnchor })
        for (month in 2..4) assertEquals(10_000L, WalletMath.usage(service.plans().budgetEntriesOf(nubank), YearMonth.of(2027, month)).values.sum())
        // An early payment of the last two leaves Nubank that day, and their bills are gone.
        val before = service.balance(nubank, LocalDate.of(2027, 1, 31))
        val debit = store.insertMainRow(Transaction(
            title = "Early", category = TransactionCategory.Groceries, type = TransactionType.Expense, amount = 19_000, date = LocalDate.of(2027, 1, 14),
            budgetMonth = january, isEarlyPayment = true,
        ))
        store.main.replaceAll { if (it.installmentNumber in 2..3) it.copy(settledByTransactionId = debit) else it }
        assertEquals(before - 19_000, service.balance(nubank, LocalDate.of(2027, 1, 31)))
        assertEquals(before - 29_000, service.balance(nubank, LocalDate.of(2027, 6, 1)))
        assertTrue(ledger().none { it.title == "Early" || it.title == "Laptop" })
    }

    @Test fun everyCardMoveOfTheSample() {
        for (move in list(sample["cardMoves"]).map(::map)) {
            val open = (move["firstOpenClosing"] as String).toInt().let { YearMonth.of(it / 100, it % 100) }
            val before = CardAccountHistory.parse(move["before"] as String?)
            val after = (move["deleted"] as String?)?.let { before.leave(it, open, CardAccountHistory.NONE) } ?: before.move(move["to"] as String, open)
            assertEquals(move["after"], after.text)
        }
        assertEquals("000000=a,202702=main", CardAccountHistory.parse("000000=a").leave("a", YearMonth.of(2027, 2), null).text)
        assertEquals("000000=x", CardAccountHistory.parse("000000=a,202703=b").rename(mapOf("a" to "x", "b" to "x")).text)
        assertNull(CardAccountHistory.parse("202702=a").rename(emptyMap()).text)
    }

    @Test fun aCardMovesFromTheFirstBillNotDueAndNotPaid() {
        val card = CreditCard(id = 2, name = "Visa", lastFourDigits = "2222", closingDay = 3, dueDay = 10)
        fun bill(id: Long, due: LocalDate, paid: Boolean = false) = CreditCardStatement(id, 2, due.minusDays(7), due, isPaid = paid)
        val january10 = bill(1, LocalDate.of(2027, 1, 10))
        val february10 = bill(2, LocalDate.of(2027, 2, 10))
        fun first(vararg bills: CreditCardStatement, rows: List<Transaction> = emptyList()) = CardAccounts.firstOpenStatement(card, bills.toList(), rows, today)
        assertEquals(YearMonth.of(2027, 2) to null, first())
        assertEquals(YearMonth.of(2027, 2) to february10.dueDate, first(february10, january10))
        assertEquals(YearMonth.of(2027, 3) to null, first(january10, february10.copy(isPaid = true)))
        val credit = Transaction(
            title = "p", category = TransactionCategory.CreditCard, type = TransactionType.Income, amount = 1, date = today, budgetMonth = january,
            creditCardId = 2, statementId = 2, statementPaymentId = 9,
        )
        assertEquals(YearMonth.of(2027, 3) to null, first(january10, february10, rows = listOf(credit)))
    }
}
