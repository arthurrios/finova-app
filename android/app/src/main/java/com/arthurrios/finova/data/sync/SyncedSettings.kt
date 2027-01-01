package com.arthurrios.finova.data.sync

import androidx.sqlite.db.SupportSQLiteDatabase
import com.arthurrios.finova.data.db.SyncFieldClocks
import com.arthurrios.finova.domain.importer.DeterministicIdentity
import java.time.YearMonth
import java.time.ZoneId

/**
 * Settings that sync like rows (docs/sync-wire-format.md "settings"): the balance offset and the
 * month the balance starts from. Port of iOS `SyncedSettings.swift`. The app reads them from
 * `user_settings`; this keeps the `SyncSettings` table (wire table `settings`) and that row the same.
 *
 * - One row per setting. Its uuid comes from the setting name, so every device writes the same row.
 * - A user edit (Adjust balance) goes through the triggers, so it gets a clock and wins by time.
 * - A value the user did not edit on this device (one held from before sync) is written with no
 *   clock. The first full pull then replaces it with another device's value, and it is sent only
 *   when the cloud has none (plan rule R2).
 * - Defaults never get a row: offset 0, start "all history".
 *
 * Values travel as iOS writes them: the offset in minor units, the start as an iOS month anchor
 * (epoch seconds), or [ALL_HISTORY].
 */
object SyncedSettings {
    const val BALANCE_OFFSET = "balanceOffset"
    const val BALANCE_HISTORY_START = "balanceHistoryStart"
    val all = listOf(BALANCE_OFFSET, BALANCE_HISTORY_START)

    /** iOS `BalanceHistoryStart.allHistory` (`Int.min`): every transaction counts. */
    const val ALL_HISTORY = Long.MIN_VALUE

    fun uuid(name: String): String = DeterministicIdentity.v5("setting|$name")

    // ---- Account currency (iOS SyncedSettings "accountCurrency")

    /**
     * The currency the account's amounts are kept in, one value for every device. A device that kept
     * its own (Android: the phone's language) and converted with it wrote dollar amounts as reais into
     * the shared data (2026-12-12). It lives in [com.arthurrios.finova.data.UserSettingsStore], so it
     * is not in [all].
     */
    const val ACCOUNT_CURRENCY = "accountCurrency"

    /** "BRL" → one integer (three letters, 8 bits each): the `value` column holds integers. */
    fun packCurrency(code: String): Long? {
        val b = code.uppercase().toByteArray(Charsets.US_ASCII)
        if (b.size != 3 || b.any { it !in 65..90 }) return null
        return (b[0].toLong() shl 16) or (b[1].toLong() shl 8) or b[2].toLong()
    }

    fun unpackCurrency(value: Long): String? {
        if (value shr 24 != 0L) return null
        val b = byteArrayOf(((value shr 16) and 0xFF).toByte(), ((value shr 8) and 0xFF).toByte(), (value and 0xFF).toByte())
        if (b.any { it !in 65..90 }) return null
        return String(b, Charsets.US_ASCII)
    }

    /** The account's currency, when a device of the account has set it. */
    fun storedAccountCurrency(db: SupportSQLiteDatabase): String? =
        db.query("SELECT value FROM $TABLE WHERE uuid = ? AND is_deleted = 0", arrayOf(uuid(ACCOUNT_CURRENCY))).use {
            if (it.moveToFirst() && !it.isNull(0)) unpackCurrency(it.getLong(0)) else null
        }

    /** True when the account currency comes from a pick in Settings (a real clock), not an offer (time 0). */
    fun isCurrencyEdited(db: SupportSQLiteDatabase): Boolean =
        db.query("SELECT MAX(clock) FROM SyncFieldState WHERE tbl = ? AND uuid = ?",
            arrayOf(SyncFieldClocks.SETTINGS, uuid(ACCOUNT_CURRENCY))).use {
            it.moveToFirst() && !it.isNull(0) && !it.getString(0).startsWith("0000000000000000")
        }

    /** The user picked a currency in Settings: it becomes the account's, on every device (with a clock). */
    fun recordCurrencyEdit(db: SupportSQLiteDatabase, code: String) {
        packCurrency(code)?.let { recordEdit(db, ACCOUNT_CURRENCY, it) }
    }

    /** This device's currency, no clock, only when the account has none (call it after a full download). */
    fun backfillCurrency(db: SupportSQLiteDatabase, code: String) {
        packCurrency(code)?.let { recordUnclocked(db, ACCOUNT_CURRENCY, it) }
    }

    /** The rate pass writes amounts in [appCurrency]: only when that is the account's (or it has none yet). */
    fun allowsAutomaticConversion(db: SupportSQLiteDatabase, appCurrency: String): Boolean =
        storedAccountCurrency(db)?.let { it == appCurrency.uppercase() } ?: true

    // ---- Personal reminders switch (iOS SpaceReminders "remindersOff.personal")

    /**
     * The personal space's "Reminders" switch, one value per login on every phone: 1 = off, 0 or no
     * row = on. A family group has its own row (`remindersOff.group.<id>`). Not in [all]: they are read here.
     */
    const val REMINDERS_OFF_PERSONAL = "remindersOff.personal"

    /** True when the login switched its personal reminders off (on any of its phones). */
    fun personalRemindersOff(db: SupportSQLiteDatabase): Boolean = isOn(db, REMINDERS_OFF_PERSONAL)

    fun groupRemindersOff(db: SupportSQLiteDatabase, groupId: String): Boolean = isOn(db, remindersOffGroup(groupId))

    fun remindersOffGroup(groupId: String) = "remindersOff.group.$groupId"

    private fun isOn(db: SupportSQLiteDatabase, name: String): Boolean =
        db.query("SELECT value FROM $TABLE WHERE uuid = ? AND is_deleted = 0", arrayOf(uuid(name))).use {
            it.moveToFirst() && !it.isNull(0) && it.getLong(0) == 1L
        }

    /** The user flipped the switch: a user edit (with a clock), so it syncs to the login's other phones. */
    fun recordRemindersOff(db: SupportSQLiteDatabase, off: Boolean, groupId: String? = null) {
        recordEdit(db, groupId?.let(::remindersOffGroup) ?: REMINDERS_OFF_PERSONAL, if (off) 1L else 0L)
    }

    // ---- Text settings (iOS SyncedSettings "mainAccountName", "allWalletsOut", "walletSplit")

    /** The main account's name in Personal, for example its bank's. Empty or no row: "Main". */
    const val MAIN_ACCOUNT_NAME = "mainAccountName"
    const val MAIN_ACCOUNT_NAME_MAX = 40
    /** Who is left out of "All wallets" ([com.arthurrios.finova.domain.wallet.AllWallets.parseOut]). */
    const val ALL_WALLETS_OUT = "allWalletsOut"
    /** How a new total is split by itself ([com.arthurrios.finova.domain.wallet.WalletSplit]). */
    const val WALLET_SPLIT = "walletSplit"

    /** A person's own choice about a space: a family group has a row of its own, in the person's settings. */
    fun perSpace(name: String, groupId: String?) = if (groupId == null) name else "$name|$groupId"

    fun text(db: SupportSQLiteDatabase, name: String): String? =
        db.query("SELECT CAST(value AS TEXT) FROM $TABLE WHERE uuid = ? AND is_deleted = 0", arrayOf(uuid(name))).use {
            if (it.moveToFirst() && !it.isNull(0)) it.getString(0) else null
        }

    /** A user edit, with a clock. The same text again changes nothing. */
    fun recordText(db: SupportSQLiteDatabase, name: String, value: String) {
        if (text(db, name).orEmpty() != value) recordEdit(db, name, value)
    }

    /** Every live row whose text starts with [prefix], by uuid: a row's `name` does not travel. */
    fun textsStarting(db: SupportSQLiteDatabase, prefix: String): List<Pair<String, String>> =
        db.query("SELECT uuid, CAST(value AS TEXT) FROM $TABLE WHERE is_deleted = 0 AND value LIKE ?", arrayOf("$prefix%")).use {
            buildList { while (it.moveToNext()) add(it.getString(0) to it.getString(1)) }
        }

    /** A user edit of a row with a uuid of its own, not one made from its name. */
    fun recordTextRow(db: SupportSQLiteDatabase, uuid: String, name: String, value: String) {
        val exists = db.query("SELECT 1 FROM $TABLE WHERE uuid = ?", arrayOf(uuid)).use { it.moveToFirst() }
        if (exists) db.execSQL("UPDATE $TABLE SET value = ?, is_deleted = 0 WHERE uuid = ?", arrayOf(value, uuid))
        else db.execSQL("INSERT INTO $TABLE (uuid, name, value) VALUES (?, ?, ?)", arrayOf(uuid, name, value))
    }

    fun deleteRow(db: SupportSQLiteDatabase, uuid: String) = db.execSQL("UPDATE $TABLE SET is_deleted = 1 WHERE uuid = ?", arrayOf(uuid))

    private const val TABLE = SyncFieldClocks.SETTINGS_TABLE

    private fun rowExists(db: SupportSQLiteDatabase, name: String): Boolean =
        db.query("SELECT 1 FROM $TABLE WHERE uuid = ?", arrayOf(uuid(name))).use { it.moveToFirst() }

    /** A user edit. The triggers stamp it. */
    private fun recordEdit(db: SupportSQLiteDatabase, name: String, value: Any) {
        if (rowExists(db, name)) {
            db.execSQL("UPDATE $TABLE SET value = ?, is_deleted = 0 WHERE uuid = ?", arrayOf(value, uuid(name)))
        } else {
            db.execSQL("INSERT INTO $TABLE (uuid, name, value) VALUES (?, ?, ?)", arrayOf(uuid(name), name, value))
        }
    }

    /**
     * Adjust balance. The offset was set against this device's balance start, so the two travel as
     * a pair: the start gets a new clock in the same edit (even "all history"). Whichever device's
     * offset wins by clock, its start wins too. Call it inside a transaction.
     */
    fun recordOffsetEdit(db: SupportSQLiteDatabase, offset: Long, start: YearMonth?, zone: ZoneId) {
        recordEdit(db, BALANCE_OFFSET, offset)
        // The update trigger stamps only a changed value: force a new clock on the start.
        if (rowExists(db, BALANCE_HISTORY_START)) {
            db.execSQL("UPDATE $TABLE SET value = NULL WHERE uuid = ?", arrayOf(uuid(BALANCE_HISTORY_START)))
        }
        recordEdit(db, BALANCE_HISTORY_START, startToWire(start, zone))
    }

    /** A value this device holds but the user did not edit here: no clock, and only when there is no row. */
    fun recordUnclocked(db: SupportSQLiteDatabase, name: String, value: Long) {
        if (rowExists(db, name)) return
        db.execSQL("UPDATE SyncClock SET applying = 1 WHERE id = 1")
        try {
            db.execSQL("INSERT INTO $TABLE (uuid, name, value) VALUES (?, ?, ?)", arrayOf(uuid(name), name, value))
        } finally {
            db.execSQL("UPDATE SyncClock SET applying = 0 WHERE id = 1")
        }
    }

    /**
     * Before a sync: an offset this device had before sync gets its row (no clock). Android has no
     * start of its own (it always counted all history), so only a start that came from the cloud
     * has a row. Defaults get no row: an empty device must not send them.
     */
    fun backfill(db: SupportSQLiteDatabase) {
        val offset = db.query("SELECT balance_offset FROM user_settings WHERE id = 0").use {
            if (it.moveToFirst() && !it.isNull(0)) it.getLong(0) else 0L
        }
        if (offset != 0L) recordUnclocked(db, BALANCE_OFFSET, offset)
    }

    /**
     * After a pull: copies the rows to `user_settings`. A setting with no row keeps the value the
     * app has. Returns true when a value changed. Call it inside a transaction.
     */
    fun applyToUserSettings(db: SupportSQLiteDatabase, zone: ZoneId): Boolean {
        val values = mutableMapOf<String, Long?>()
        db.query("SELECT uuid, value FROM $TABLE WHERE is_deleted = 0").use { c ->
            while (c.moveToNext()) {
                val name = all.firstOrNull { uuid(it) == c.getString(0) } ?: continue
                values[name] = if (c.isNull(1)) null else c.getLong(1)
            }
        }
        val current = db.query("SELECT balance_offset, balance_history_start FROM user_settings WHERE id = 0").use {
            if (it.moveToFirst()) it.getLong(0) to (if (it.isNull(1)) null else it.getInt(1)) else null
        }
        var offset = current?.first ?: 0L
        var start = current?.second
        values[BALANCE_OFFSET]?.let { offset = it }
        if (values.containsKey(BALANCE_HISTORY_START)) {
            values[BALANCE_HISTORY_START]?.let { start = startFromWire(it) }
        }
        if (current != null && current.first == offset && current.second == start) return false
        if (current == null && offset == 0L && start == null) return false
        db.execSQL(
            "INSERT OR REPLACE INTO user_settings (id, balance_offset, balance_history_start) VALUES (0, ?, ?)",
            arrayOf(offset, start),
        )
        return true
    }

    /** yyyymm (or null for all history) → the wire value. */
    fun startToWire(start: YearMonth?, zone: ZoneId): Long =
        start?.let { WireValues.monthAnchor(it.year * 100 + it.monthValue, zone) } ?: ALL_HISTORY

    /** The wire value → yyyymm, or null for all history. */
    fun startFromWire(value: Long): Int? = if (value == ALL_HISTORY) null else WireValues.monthKey(value)
}
