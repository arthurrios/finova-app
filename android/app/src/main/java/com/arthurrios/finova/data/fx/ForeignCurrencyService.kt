package com.arthurrios.finova.data.fx

import android.content.Context
import androidx.core.content.edit
import androidx.room.withTransaction
import com.arthurrios.finova.data.db.FinovaDatabase
import com.arthurrios.finova.data.repo.toDomain
import com.arthurrios.finova.domain.fx.ForeignAmount
import com.arthurrios.finova.domain.fx.FxEditPlanner
import com.arthurrios.finova.domain.fx.FxQuote
import com.arthurrios.finova.domain.fx.FxRowPlanner
import com.arthurrios.finova.domain.fx.FxSource
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.MutableSharedFlow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.SharedFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import java.time.LocalDate

/**
 * Saved quotes and the provider defaults. iOS keeps quotes in an `FxRates` table and the defaults
 * in UserDefaults; here both live in one small preferences file. Rates are not account data, so
 * one file serves every account on the phone, like the iOS defaults.
 */
class FxStore(context: Context) {
    private val prefs = context.getSharedPreferences("finova_fx", Context.MODE_PRIVATE)

    data class Cached(val quote: FxQuote, val fetchedAt: Long)

    fun cached(base: String, quote: String, requested: String): Cached? {
        val raw = prefs.getString(key(base, quote, requested), null) ?: return null
        val parts = raw.split(";")
        if (parts.size < 5) return null
        return Cached(
            FxQuote(
                base = base,
                quote = quote,
                date = parts[0],
                rateMicros = parts[1].toLongOrNull() ?: return null,
                source = FxSource.fromKey(parts[2]) ?: FxSource.Ecb,
                quotedAt = parts[3].toLongOrNull(),
            ),
            fetchedAt = parts[4].toLongOrNull() ?: 0,
        )
    }

    fun store(quote: FxQuote, requested: String, fetchedAt: Long) = prefs.edit {
        putString(
            key(quote.base, quote.quote, requested),
            listOf(quote.date, quote.rateMicros, quote.source.key, quote.quotedAt ?: "", fetchedAt).joinToString(";"),
        )
    }

    /** The provider difference saved as the default for one currency, in micros. */
    fun providerDiffMicros(currency: String): Long = prefs.getLong("fxProviderDiffMicros.$currency", 0)

    /** The provider fee saved as the default for one currency, in basis points. */
    fun providerFeeBps(currency: String): Long = prefs.getLong("fxProviderFeeBps.$currency", 0)

    fun saveDefaults(currency: String, diffMicros: Long, feeBps: Long) = prefs.edit {
        putLong("fxProviderDiffMicros.$currency", diffMicros)
        putLong("fxProviderFeeBps.$currency", feeBps)
    }

    var lastRateHintAt: Long
        get() = prefs.getLong("fxLastRateHintAt", 0)
        set(value) = prefs.edit { putLong("fxLastRateHintAt", value) }

    private fun key(base: String, quote: String, requested: String) = "rate|$base|$quote|$requested"
}

/**
 * Keeps foreign-currency income converted: live before payday, locked on payday. Port of
 * ForeignCurrencyService.swift. Runs when the app comes to the front, when the dashboard opens,
 * and after a foreign income is saved.
 */
class ForeignCurrencyService(
    val store: FxStore,
    private val database: () -> FinovaDatabase,
    private val appCurrencyCode: () -> String,
    private val provider: FxRateProvider = FallbackRateProvider(AwesomeRateProvider(), FrankfurterRateProvider()),
    private val nowSeconds: () -> Long = { System.currentTimeMillis() / 1000 },
    private val today: () -> LocalDate = { LocalDate.now() },
    /** The active space, for a row the user saves. The automatic pass changes personal rows only. */
    private val activeSpace: () -> com.arthurrios.finova.data.db.DataSpace = { com.arthurrios.finova.data.db.DataSpace.PERSONAL },
) {
    val appCurrency: String get() = appCurrencyCode()

    private val mutex = Mutex()

    /** Called with the ids of income rows whose reais were rewritten, so split parts follow (2.0). */
    var afterRowsWritten: (suspend (List<Long>) -> Unit)? = null

    /** The parts of a split income, in its currency (empty = not split). Set by the app container. */
    var splitPartsOf: (suspend (Long) -> List<Long>)? = null

    private val _hints = MutableSharedFlow<FxQuote>(extraBufferCapacity = 1)

    /** A refresh moved live foreign income to a new rate; the dashboard says so, at most once an hour. */
    val rateHints: SharedFlow<FxQuote> = _hints

    private val _version = MutableStateFlow(0)

    /** Bumped whenever a new live quote is saved, so rows and Details re-read their badge. */
    val quotesVersion: StateFlow<Int> = _version

    /** The newest saved quote for [currency] → app currency, however old. */
    fun cachedLatest(currency: String): FxQuote? =
        sameCurrencyQuote(currency, today().toString()) ?: store.cached(currency, appCurrency, "latest")?.quote

    /**
     * 1 = 1 for the app currency itself: a wallet in the main currency (2.0) converts at no rate.
     * Null for any other currency.
     */
    fun sameCurrencyQuote(currency: String, day: String): FxQuote? =
        if (currency.uppercase() != appCurrency.uppercase()) null
        else FxQuote(currency, appCurrency, day, com.arthurrios.finova.domain.fx.FxMath.MICROS_PER_UNIT, FxSource.Market)

    /** Micros of [cachedLatest], for the repository's new recurring months. */
    fun cachedLatestMicros(currency: String): Long? = cachedLatest(currency)?.rateMicros

    /**
     * Newest rate for [currency]. Uses the saved one unless it is older than five minutes. Offline,
     * it returns the saved quote however old: good enough to show, never to lock.
     */
    suspend fun latest(currency: String, force: Boolean = false): FxQuote? = withContext(Dispatchers.IO) {
        val base = currency
        val quote = appCurrency
        if (base == quote) return@withContext sameCurrencyQuote(base, today().toString())
        val saved = store.cached(base, quote, "latest")
        if (!force && saved != null && nowSeconds() - saved.fetchedAt < LATEST_MAX_AGE_SECONDS) return@withContext saved.quote
        try {
            provider.latest(base, quote).also {
                store.store(it, "latest", nowSeconds())
                _version.value++
            }
        } catch (e: kotlinx.coroutines.CancellationException) {
            throw e
        } catch (_: Exception) {
            saved?.quote
        }
    }

    /**
     * A live quote that may freeze a payday row: fetched within five minutes and dated payday
     * itself. A stale offline quote, or yesterday's ECB rate, returns null and the row stays live.
     */
    private fun lockableLatest(currency: String, payday: String): FxQuote? {
        val saved = store.cached(currency, appCurrency, "latest") ?: return null
        if (nowSeconds() - saved.fetchedAt >= LATEST_MAX_AGE_SECONDS || saved.quote.date != payday) return null
        return saved.quote
    }

    /** The saved closing rate of [day], or null. Never the network (the Budgets tab's first draw). */
    fun cachedClose(currency: String, day: String): FxQuote? =
        sameCurrencyQuote(currency, day) ?: store.cached(currency, appCurrency, "close:$day")?.quote

    /** The closing rate of [day], downloaded when not saved yet. Null offline. */
    suspend fun close(currency: String, day: String): FxQuote? =
        sameCurrencyQuote(currency, day) ?: withContext(Dispatchers.IO) { historical(currency, day) }

    /** The closing rate of [day]. Only past days are saved: today's close keeps moving. */
    private suspend fun historical(currency: String, day: String): FxQuote? {
        val key = "close:$day"
        store.cached(currency, appCurrency, key)?.let { return it.quote }
        return try {
            provider.historical(currency, appCurrency, day).also {
                if (day < today().toString()) store.store(it, key, nowSeconds())
            }
        } catch (e: kotlinx.coroutines.CancellationException) {
            throw e
        } catch (_: Exception) {
            null
        }
    }

    /** Waits for the sync run of this app open. Set by the app container. */
    var beforeOpenPass: (suspend () -> Unit)? = null

    /**
     * The pass at app open. Sync goes first: a final value typed on another device must arrive before
     * this device may lock the same row with the market rate.
     */
    suspend fun refreshAtOpen() {
        beforeOpenPass?.invoke()
        refresh()
    }

    /** Locks every due row and moves every live row to the newest rate. */
    suspend fun refresh(force: Boolean = false) {
        if (!mutex.tryLock()) return
        try {
            withContext(Dispatchers.IO) { runPass(force) }
        } finally {
            mutex.unlock()
        }
    }

    private suspend fun runPass(force: Boolean) {
        val db = database()
        val app = appCurrency
        // Amounts are written in `app`: only when that is the account's currency on every device.
        val steps = passSteps(com.arthurrios.finova.data.sync.SyncedSettings.allowsAutomaticConversion(db.openHelper.writableDatabase, app))
        if (PassStep.LOG_SPLIT_LEFTOVERS in steps) logOrphanSplitLegs(db)
        if (PassStep.CONVERT !in steps) return
        repairReceivedOnSplits(db, app)
        // Foreign rows the pass may still change: live ones in another currency than the app's.
        val rows = db.transactions().getAll(null).map { it.toDomain() }
            .filter { row -> row.foreign?.let { !it.isLocked && it.currency != app } == true }
        if (rows.isEmpty()) return

        val todayText = today().toString()
        val latestByCurrency = mutableMapOf<String, FxQuote>()
        for (currency in rows.mapNotNull { it.foreign?.currency }.toSet() - app) {
            latest(currency, force)?.let { latestByCurrency[currency] = it }
        }
        val historicalByKey = mutableMapOf<String, FxQuote>()
        for (row in rows) {
            val fx = row.foreign ?: continue
            if (fx.currency == app) continue
            val payday = row.date.toString()
            if (payday > todayText) continue
            val key = "${fx.currency}|$payday"
            if (key in historicalByKey) continue
            val answer = if (payday == todayText) lockableLatest(fx.currency, payday) else historical(fx.currency, payday)
            if (answer != null) historicalByKey[key] = answer
        }

        val stamp = nowSeconds()
        val planned = rows.mapNotNull { row ->
            val fx = row.foreign ?: return@mapNotNull null
            FxRowPlanner.plan(
                id = row.id, date = row.date, amount = row.amount, fx = fx, appCurrency = app, today = todayText,
                latest = latestByCurrency[fx.currency], historical = historicalByKey["${fx.currency}|${row.date}"],
                now = stamp,
            )
        }
        if (planned.isEmpty()) return
        // The rates came over the network. A row the user (or sync) changed meanwhile, for one a final
        // value just typed, is left alone: the next pass reads it again.
        val read = rows.associate { it.id to it.foreign }
        val changes = db.withTransaction {
            val current = db.transactions().getAll(null).map { it.toDomain() }.associate { it.id to it.foreign }
            planned.filter { current[it.id] == read[it.id] }.onEach {
                write(db, it.id, it.foreign, it.amount, com.arthurrios.finova.data.db.DataSpace.PERSONAL)
            }
        }
        if (changes.isEmpty()) return
        // A split income's parts follow its new rate (iOS ForeignCurrencyService.apply).
        afterRowsWritten?.invoke(changes.map { it.id })

        val moved = changes.firstOrNull { it.isLiveMove }?.foreign?.currency?.let { latestByCurrency[it] }
        if (moved != null && stamp - store.lastRateHintAt >= RATE_HINT_MIN_INTERVAL_SECONDS) {
            store.lastRateHintAt = stamp
            _hints.tryEmit(moved)
        }
    }

    /** One row's conversion as stored now (a pass or sync may have written it while a dialog was open). */
    suspend fun stored(id: Long): ForeignAmount? = withContext(Dispatchers.IO) {
        database().transactions().getAll(null).firstOrNull { it.id == id }?.toDomain()?.foreign
    }

    /** Saves one row's conversion (a typed final value, for one). */
    suspend fun save(id: Long, foreign: ForeignAmount?, amount: Long) = withContext(Dispatchers.IO) {
        write(database(), id, foreign, amount, activeSpace())
        afterRowsWritten?.invoke(listOf(id))
    }

    /** Personal ledger only, like the rest of this pass. Deletes nothing (log-only first). */
    private suspend fun logOrphanSplitLegs(db: FinovaDatabase) {
        runCatching {
            val rows = db.transactions().getAll(null).map { it.toDomain() }
            val entries = db.wallets().entries(null).map {
                com.arthurrios.finova.data.repo.SplitDelete.Part(it.splitOfTransactionId, it.transferUuid, it.isDeleted)
            }
            val found = com.arthurrios.finova.data.repo.SplitDelete.orphanLegIds(entries, rows, rows.map { it.id }.toSet())
            if (found.isNotEmpty()) android.util.Log.w("Split", "${found.size} leftover split part(s) found, not removed (log-only): ${found.take(50)}")
        }
    }

    /**
     * Rows saved by tester builds with the amount received on the whole split income, and typed final
     * values whose amount another device moved.
     */
    private suspend fun repairReceivedOnSplits(db: FinovaDatabase, app: String) {
        val partsOf = splitPartsOf ?: return
        val repaired = mutableListOf<Long>()
        for (row in db.transactions().getAll(null).map { it.toDomain() }) {
            val fx = row.foreign ?: continue
            if (!fx.isReceivedAmount) continue
            val parts = partsOf(row.id)
            val result = FxEditPlanner.repairReceivedOnSplit(fx, row.amount, parts, app)
                ?: FxEditPlanner.repairMovedReceived(fx, row.amount, app) ?: continue
            write(db, row.id, result.foreign, result.amount, com.arthurrios.finova.data.db.DataSpace.PERSONAL)
            repaired += row.id
        }
        if (repaired.isNotEmpty()) afterRowsWritten?.invoke(repaired)
    }

    private suspend fun write(db: FinovaDatabase, id: Long, fx: ForeignAmount?, amount: Long, space: com.arthurrios.finova.data.db.DataSpace) {
        db.transactions().updateForeign(
            id = id, amount = amount, currency = fx?.currency, fxAmount = fx?.amount, rateMicros = fx?.rateMicros,
            rateDate = fx?.rateDate, lockedAt = fx?.lockedAt, entryRateMicros = fx?.entryRateMicros,
            entryRateDate = fx?.entryRateDate, isReceived = fx?.isReceivedAmount ?: false,
            rateSource = fx?.rateSource, feeBps = fx?.feeBps, spreadMicros = fx?.spreadMicros, space = space,
        )
    }

    /** What one launch pass does. */
    enum class PassStep { LOG_SPLIT_LEFTOVERS, CONVERT }

    companion object {
        /**
         * The leftover split check writes nothing, so it runs even with automatic conversion off;
         * repairs and rate moves write amounts in the app currency, so they need it on.
         */
        fun passSteps(conversionAllowed: Boolean): Set<PassStep> =
            if (conversionAllowed) setOf(PassStep.LOG_SPLIT_LEFTOVERS, PassStep.CONVERT) else setOf(PassStep.LOG_SPLIT_LEFTOVERS)


        /** The live quote is refreshed at most this often (and on every return to the front). */
        const val LATEST_MAX_AGE_SECONDS = 5 * 60L

        /** The "Rate updated" hint shows at most once an hour: the market moves all day. */
        const val RATE_HINT_MIN_INTERVAL_SECONDS = 60 * 60L
    }
}
