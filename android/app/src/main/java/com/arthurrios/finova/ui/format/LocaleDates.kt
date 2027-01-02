package com.arthurrios.finova.ui.format

import java.time.chrono.IsoChronology
import java.time.format.DateTimeFormatter
import java.time.format.DateTimeFormatterBuilder
import java.time.format.FormatStyle
import java.util.Locale

/**
 * Numeric dates in the user's own order, matching iOS (`DateFormatter.displayDate`, template
 * "ddMMyyyy"): en_US "12/20/2026", pt_BR "20/12/2026" (as before). Display only.
 *
 * The order and separator come from the locale's SHORT pattern ("M/d/yy" in en_US, "dd/MM/y" in
 * pt_BR); the fields are then padded to two-digit day and month and a four-digit year, so every
 * locale gets the same width.
 */
object LocaleDates {
    fun numericDate(locale: Locale = Locale.getDefault()): DateTimeFormatter =
        DateTimeFormatter.ofPattern(pattern(locale, withYear = true), locale)

    /** Day and month only: en_US "12/20", pt_BR "20/12". */
    fun numericDayMonth(locale: Locale = Locale.getDefault()): DateTimeFormatter =
        DateTimeFormatter.ofPattern(pattern(locale, withYear = false), locale)

    /** Day and short month name: en_US "Jan 25", pt_BR "25 de jan". */
    fun shortDay(date: java.time.LocalDate, locale: Locale = Locale.getDefault()): String =
        date.format(DateTimeFormatter.ofPattern(android.text.format.DateFormat.getBestDateTimePattern(locale, "MMMd"), locale)).replace(".", "")

    internal fun pattern(locale: Locale, withYear: Boolean): String {
        val short = DateTimeFormatterBuilder.getLocalizedDateTimePattern(
            FormatStyle.SHORT, null, IsoChronology.INSTANCE, locale,
        )
        // The first letter of each field, in the locale's order.
        val order = short.filter { it == 'd' || it == 'M' || it == 'y' }.toList().distinct()
            .ifEmpty { listOf('d', 'M', 'y') }
        val separator = short.firstOrNull { !it.isLetter() && it != '\'' }?.toString() ?: "/"
        return order.filter { withYear || it != 'y' }.joinToString(separator) {
            when (it) {
                'd' -> "dd"
                'M' -> "MM"
                else -> "yyyy"
            }
        }
    }
}
