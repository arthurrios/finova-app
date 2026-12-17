package com.arthurrios.finova.data.sync

import com.arthurrios.finova.domain.sync.SyncValue
import java.time.Instant
import java.time.LocalDate
import java.time.YearMonth
import java.time.ZoneId
import java.time.ZoneOffset

/**
 * Android values ↔ the values iOS sends today (Arthur chose plan A, 2026-12-11): Android converts
 * at its edge, iOS does not change. Checked units:
 *
 * | Kind  | Columns                                              | iOS (wire)                 | Android            |
 * |-------|------------------------------------------------------|----------------------------|--------------------|
 * | DAY   | date, unadjusted_date, closing_date, due_date, paid_date, opening_date | epoch seconds | epoch day   |
 * | MONTH | budget_month, series_period, series_end_period, month | month anchor (epoch s)    | yyyymm             |
 * | MILLIS| created_at (not categories)                          | epoch seconds              | epoch milliseconds |
 * | BOOL  | is_*, has_*, fx_is_received                          | true / false               | 0 / 1              |
 * | LINK  | credit_card_id, statement_id, parent_*_id, …         | the other row's uuid       | local id           |
 *
 * fx_rate_date, fx_locked_at, fx_entry_rate_date, categories.created_at and the group tables' times
 * (FamilyGroups.created_at, FamilyGroupMembers.joined_at) are epoch seconds on both.
 *
 * Months need no zone: an iOS anchor is midnight on the 1st in some zone between UTC−12 and UTC+14,
 * so 14 hours later it is inside its own month in UTC (iOS `DeterministicIdentity.monthKey`).
 * Days do need one: an iOS date is a full time stamp. Android reads it in the phone's zone, as an
 * iPhone in that zone would. A day made on Android is sent as local noon. A date or month that came
 * from another device and was not changed here is sent back exactly as it came (`RoomSyncStore`,
 * `SyncWireOriginals`), so Android never moves the iPhone's date. What stays: two phones in
 * different zones can SHOW a late-evening row on different days, the same as two iPhones today.
 */
object WireValues {
    enum class Kind { DAY, MONTH, MILLIS, BOOL, LINK, PLAIN }

    private val dayColumns = setOf("date", "unadjusted_date", "closing_date", "due_date", "paid_date", "opening_date")
    private val monthColumns = setOf("budget_month", "series_period", "month", "series_end_period")

    /** Local link column → the local table it points at. */
    val linkTargets: Map<String, String> = mapOf(
        "credit_card_id" to "credit_cards",
        "statement_id" to "credit_card_statements",
        "parent_transaction_id" to "transactions",
        "settled_by_transaction_id" to "transactions",
        "cancelled_by_transaction_id" to "transactions",
        "statement_payment_id" to "transactions",
        "parent_allocation_id" to "budget_allocations",
        "split_of_transaction_id" to "transactions",
    )

    fun kind(localTable: String, column: String): Kind = when {
        column in linkTargets -> Kind.LINK
        column in dayColumns -> Kind.DAY
        column in monthColumns -> Kind.MONTH
        column == "created_at" && localTable !in SECONDS_CREATED_AT -> Kind.MILLIS
        isYesNo(column) -> Kind.BOOL
        else -> Kind.PLAIN
    }

    /** Tables whose `created_at` is epoch seconds on Android too, as on iOS. */
    private val SECONDS_CREATED_AT = setOf("categories", "FamilyGroups")

    fun isYesNo(column: String) = column.startsWith("is_") || column.startsWith("has_") || column == "fx_is_received"

    /** A stored value (not a link) → the wire. */
    fun toWire(kind: Kind, raw: Any?, zone: ZoneId): SyncValue {
        if (raw == null) return SyncValue.Null
        val number = (raw as? Number)?.toLong()
        return when (kind) {
            Kind.DAY -> number?.let { SyncValue.Int(daySeconds(it, zone)) } ?: plain(raw)
            Kind.MONTH -> number?.let { SyncValue.Int(monthAnchor(it.toInt(), zone)) } ?: plain(raw)
            Kind.MILLIS -> number?.let { SyncValue.Int(Math.floorDiv(it, 1000L)) } ?: plain(raw)
            Kind.BOOL -> number?.let { SyncValue.Bool(it != 0L) } ?: plain(raw)
            Kind.LINK, Kind.PLAIN -> plain(raw)
        }
    }

    private fun plain(raw: Any): SyncValue = when (raw) {
        is Number -> SyncValue.Int(raw.toLong())
        is String -> SyncValue.Text(raw)
        is Boolean -> SyncValue.Bool(raw)
        else -> SyncValue.Text(raw.toString())
    }

    /** A wire value (not a link) → what the column stores. */
    fun toLocal(kind: Kind, value: SyncValue, zone: ZoneId): Any? {
        val number = when (value) {
            is SyncValue.Int -> value.value
            is SyncValue.Bool -> if (value.value) 1L else 0L
            else -> null
        }
        return when (value) {
            SyncValue.Null -> null
            is SyncValue.Text -> value.value
            else -> when (kind) {
                Kind.DAY -> epochDay(number!!, zone)
                Kind.MONTH -> monthKey(number!!).toLong()
                Kind.MILLIS -> number!! * 1000L
                else -> number
            }
        }
    }

    /** iOS epoch seconds → the day in [zone]. */
    fun epochDay(seconds: Long, zone: ZoneId): Long =
        Instant.ofEpochSecond(seconds).atZone(zone).toLocalDate().toEpochDay()

    /** A day → noon of that day in [zone], in epoch seconds (the same day in zones less than 12 hours away). */
    fun daySeconds(epochDay: Long, zone: ZoneId): Long =
        LocalDate.ofEpochDay(epochDay).atTime(12, 0).atZone(zone).toEpochSecond()

    /** An iOS month anchor → yyyymm, the same in every zone. */
    fun monthKey(anchor: Long): Int {
        val utc = Instant.ofEpochSecond(anchor + ANCHOR_SHIFT_SECONDS).atZone(ZoneOffset.UTC)
        return utc.year * 100 + utc.monthValue
    }

    /** yyyymm → the iOS month anchor: midnight on the 1st in [zone]. */
    fun monthAnchor(yyyymm: Int, zone: ZoneId): Long =
        YearMonth.of(yyyymm / 100, yyyymm % 100).atDay(1).atStartOfDay(zone).toEpochSecond()

    private const val ANCHOR_SHIFT_SECONDS = 14L * 60 * 60
}
