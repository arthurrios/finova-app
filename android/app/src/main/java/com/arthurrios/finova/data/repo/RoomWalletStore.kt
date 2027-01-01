package com.arthurrios.finova.data.repo

import android.content.SharedPreferences
import androidx.core.content.edit
import androidx.room.withTransaction
import com.arthurrios.finova.data.db.CurrencyBudgetAllocationEntity
import com.arthurrios.finova.data.db.CurrencyBudgetEntity
import com.arthurrios.finova.data.db.FinovaDatabase
import com.arthurrios.finova.data.db.WalletEntity
import com.arthurrios.finova.data.db.WalletEntryEntity
import com.arthurrios.finova.domain.model.BusinessDayRule
import com.arthurrios.finova.domain.model.Transaction
import com.arthurrios.finova.domain.wallet.CurrencyAllocationRow
import com.arthurrios.finova.domain.wallet.CurrencyBudgetRow
import com.arthurrios.finova.domain.wallet.Wallet
import com.arthurrios.finova.domain.wallet.WalletCosts
import com.arthurrios.finova.domain.wallet.WalletEntry
import com.arthurrios.finova.domain.wallet.WalletEntryKind
import com.arthurrios.finova.domain.wallet.WalletFollowSettings
import com.arthurrios.finova.domain.wallet.WalletSeriesInfo
import com.arthurrios.finova.domain.wallet.WalletSeriesKind
import com.arthurrios.finova.domain.wallet.WalletStore
import java.time.YearMonth

/**
 * The app's [WalletStore]: the signed-in account's Room file, plus per-currency follow settings in
 * preferences keyed by uid (as the main follow settings are). [database] is read on every call, so
 * a sign-in with another account reads that account's file. [space] is read on every call too: the
 * active space (personal, or a family group; see `DataSpace`). In a group, wallets are the owner's
 * to manage (`GroupAction.ManageWallets`); entries follow the transaction switches.
 */
class RoomWalletStore(
    private val database: () -> FinovaDatabase,
    private val prefs: SharedPreferences,
    private val uid: () -> String,
    private val space: () -> com.arthurrios.finova.data.db.DataSpace = { com.arthurrios.finova.data.db.DataSpace.PERSONAL },
) : WalletStore {
    private val g get() = space().groupId
    override suspend fun <T> inTransaction(block: suspend () -> T): T = database().withTransaction { block() }
    override suspend fun <T> deleteAct(block: suspend () -> T): T = com.arthurrios.finova.data.db.DeleteAct.run(database()) { block() }

    override suspend fun wallets() = database().wallets().wallets(g).map { it.toDomain() }

    override suspend fun upsertWallet(wallet: Wallet) {
        val s = space()
        val dao = database().wallets()
        val owner = dao.walletOwner(wallet.uuid)
        if (owner != null && owner.groupId != s.groupId) s.requireRow(owner, com.arthurrios.finova.domain.groups.GroupDataKind.TRANSACTIONS, delete = false)
        s.require(com.arthurrios.finova.domain.groups.GroupAction.ManageWallets)
        dao.upsertWallet(wallet.toEntity().copy(sharedGroupId = owner?.groupId ?: s.groupId, createdByUid = owner?.createdBy ?: s.creator(null)))
    }

    override suspend fun entries() = database().wallets().entries(g).map { it.toDomain() }

    override suspend fun upsertEntries(entries: List<WalletEntry>) {
        val s = space()
        val dao = database().wallets()
        val rows = entries.map { entry ->
            val owner = dao.entryOwner(entry.uuid)
            if (owner == null) s.requireCreate(com.arthurrios.finova.domain.groups.GroupDataKind.TRANSACTIONS)
            else s.requireRow(owner, com.arthurrios.finova.domain.groups.GroupDataKind.TRANSACTIONS, delete = entry.isDeleted)
            entry.toEntity().copy(sharedGroupId = owner?.groupId ?: s.groupId, createdByUid = owner?.createdBy ?: s.creator(null))
        }
        dao.upsertEntries(rows)
    }

    override suspend fun currencyBudgets() = database().wallets().budgets(g).map {
        CurrencyBudgetRow(it.currency, it.month, it.amount, it.uuid, it.isDeleted)
    }

    override suspend fun derivedCurrencyBudgetUuid(currency: String, month: java.time.YearMonth): String? {
        val owner = space().groupId?.let { "group:$it" } ?: uid()
        val uuid = com.arthurrios.finova.domain.importer.DeterministicIdentity.currencyBudget(owner, currency, month)
        return uuid.takeIf { database().wallets().budgetOwner(it) == null }
    }

    override suspend fun upsertCurrencyBudget(row: CurrencyBudgetRow) {
        val s = space()
        val dao = database().wallets()
        val owner = dao.budgetOwner(row.uuid)
        if (owner == null) s.requireCreate(com.arthurrios.finova.domain.groups.GroupDataKind.BUDGETS)
        else s.requireRow(owner, com.arthurrios.finova.domain.groups.GroupDataKind.BUDGETS, delete = row.isDeleted)
        dao.upsertBudget(
            CurrencyBudgetEntity(row.uuid, row.currency, row.month, row.amount, row.isDeleted)
                .copy(sharedGroupId = owner?.groupId ?: s.groupId, createdByUid = owner?.createdBy ?: s.creator(null)),
        )
    }

    override suspend fun currencyAllocations() = database().wallets().allocations(g).map {
        CurrencyAllocationRow(it.id, it.uuid, it.currency, it.month, it.categoryKey, it.amount, it.isRecurring, it.isDeleted, it.repeatRule)
    }

    override suspend fun insertCurrencyAllocation(row: CurrencyAllocationRow) {
        val s = space()
        s.requireCreate(com.arthurrios.finova.domain.groups.GroupDataKind.BUDGETS)
        val db = database()
        // A month of a repeat has a fixed uuid: a deleted row that holds it gives it up (`SyncIdentity`).
        if (row.repeatRule != null) com.arthurrios.finova.data.db.SyncFieldClocks.dropTombstone(
            db.openHelper.writableDatabase, "currency_budget_allocations", row.uuid, 0,
        )
        val uuid = if (db.wallets().allocationsWithUuid(row.uuid) == 0) row.uuid else java.util.UUID.randomUUID().toString().uppercase()
        db.wallets().insertAllocation(
            CurrencyBudgetAllocationEntity(0, uuid, row.currency, row.month, row.categoryKey, row.amount, row.isRecurring, row.isDeleted, row.repeatRule)
                .copy(sharedGroupId = s.groupId, createdByUid = s.creator(null)),
        )
    }

    override suspend fun updateCurrencyAllocation(row: CurrencyAllocationRow) {
        requireAllocationRight(row, delete = row.isDeleted)
        database().wallets().setAllocation(row.id, row.amount, row.isDeleted, row.repeatRule)
    }

    override suspend fun requireAllocationRight(row: CurrencyAllocationRow, delete: Boolean) =
        space().requireRow(database().wallets().allocationOwner(row.id), com.arthurrios.finova.domain.groups.GroupDataKind.BUDGETS, delete)

    override suspend fun insertMainRow(row: Transaction): Long = database().transactions().insert(row.toEntity(), space())
    override suspend fun mainRows(): List<Transaction> = database().transactions().getAll(g).map { it.toDomain() }

    override suspend fun creditCards() = database().creditCards().getAll(g).map { it.toModel() }
    override suspend fun cardStatements() = database().statements().getAll(g).map { it.toModel() }
    /** As the main account reads them: without a repeat's own month when that month was deleted. */
    override suspend fun cardRows(): List<Transaction> = FinanceRepository(database(), space = space()).storedRows()
    override suspend fun setCardAccounts(cardId: Long, accounts: String?) = database().creditCards().setAccounts(cardId, accounts, space())

    override suspend fun deleteMainRows(ids: List<Long>) = database().transactions().deleteByIds(ids, space())
    override suspend fun setMainRowAmount(id: Long, amount: Long) = database().transactions().setAmount(id, amount, space())

    private fun key(currency: String, name: String) = "walletFollowsIncome.$currency.$name.${uid()}"

    override fun followSettings(currency: String): WalletFollowSettings {
        fun month(v: Int) = YearMonth.of(v / 100, v % 100)
        fun months(name: String) = prefs.getStringSet(key(currency, name), emptySet()).orEmpty().mapNotNull { it.toIntOrNull()?.let(::month) }.toSet()
        return WalletFollowSettings(
            isEnabled = prefs.getBoolean(key(currency, "enabled"), false),
            percent = prefs.getInt(key(currency, "percent"), 100),
            startMonth = prefs.getInt(key(currency, "startMonth"), 0).takeIf { it > 0 }?.let(::month),
            optedOutMonths = months("optedOut"),
            linkedMonths = months("linked"),
        )
    }

    override fun setFollowSettings(currency: String, settings: WalletFollowSettings) {
        prefs.edit {
            putBoolean(key(currency, "enabled"), settings.isEnabled)
            putInt(key(currency, "percent"), settings.percent)
            putInt(key(currency, "startMonth"), settings.startMonth?.let { it.year * 100 + it.monthValue } ?: 0)
            putStringSet(key(currency, "optedOut"), settings.optedOutMonths.map { (it.year * 100 + it.monthValue).toString() }.toSet())
            putStringSet(key(currency, "linked"), settings.linkedMonths.map { (it.year * 100 + it.monthValue).toString() }.toSet())
        }
    }
}

fun WalletEntity.toDomain() = Wallet(
    uuid, name, currency, openingBalanceMinor, openingDate, sortOrder, isArchived,
    WalletCosts(spreadMicros, feeBps, iofBps, fixedFeeMinor, fixedFeeCurrency), isDeleted, createdAt,
)

fun Wallet.toEntity() = WalletEntity(
    uuid, name, currency, openingBalanceMinor, openingDate, sortOrder, isArchived,
    costs.spreadMicros, costs.feeBps, costs.iofBps, costs.fixedFeeMinor, costs.fixedFeeCurrency, isDeleted, createdAt,
)

fun WalletEntryEntity.toDomain() = WalletEntry(
    uuid = uuid, walletUuid = walletUuid, kind = WalletEntryKind.fromKey(kind) ?: WalletEntryKind.Adjustment,
    amountMinor = amountMinor, date = date, title = title, category = category, transferUuid = transferUuid,
    rateMicros = rateMicros, counterCurrency = counterCurrency, counterAmountMinor = counterAmountMinor,
    marketRateMicros = marketRateMicros,
    costs = if (hasCosts) WalletCosts(spreadMicros ?: 0, feeBps ?: 0, iofBps, fixedFeeMinor ?: 0, fixedFeeCurrency) else null,
    feeMainMinor = feeMainMinor, iofMainMinor = iofMainMinor,
    splitOfTransactionId = splitOfTransactionId, splitSourceMinor = splitSourceMinor,
    series = if (seriesUuid != null && seriesPeriod != null) WalletSeriesInfo(
        seriesUuid, WalletSeriesKind.fromKey(seriesKind) ?: WalletSeriesKind.Recurring, seriesPeriod,
        installmentNumber, totalInstallments, originalAmountMinor, seriesEndPeriod,
    ) else null,
    businessDayRule = businessDayRule?.let { k -> BusinessDayRule.entries.firstOrNull { it.key == k } },
    unadjustedDate = unadjustedDate, creditCardUuid = creditCardUuid, statementUuid = statementUuid,
    isDeleted = isDeleted, createdAt = createdAt, createdByUid = createdByUid,
)

fun WalletEntry.toEntity() = WalletEntryEntity(
    uuid = uuid, walletUuid = walletUuid, kind = kind.key, amountMinor = amountMinor, date = date, title = title,
    category = category, transferUuid = transferUuid, rateMicros = rateMicros, counterCurrency = counterCurrency,
    counterAmountMinor = counterAmountMinor, marketRateMicros = marketRateMicros, hasCosts = costs != null,
    spreadMicros = costs?.spreadMicros, feeBps = costs?.feeBps, iofBps = costs?.iofBps, fixedFeeMinor = costs?.fixedFeeMinor,
    fixedFeeCurrency = costs?.fixedFeeCurrency, feeMainMinor = feeMainMinor, iofMainMinor = iofMainMinor,
    splitOfTransactionId = splitOfTransactionId, splitSourceMinor = splitSourceMinor,
    seriesUuid = series?.uuid, seriesKind = series?.kind?.key, seriesPeriod = series?.period,
    installmentNumber = series?.installmentNumber, totalInstallments = series?.totalInstallments,
    originalAmountMinor = series?.originalAmountMinor, seriesEndPeriod = series?.endPeriod,
    businessDayRule = businessDayRule?.key, unadjustedDate = unadjustedDate, creditCardUuid = creditCardUuid,
    statementUuid = statementUuid, isDeleted = isDeleted, createdAt = createdAt,
)
