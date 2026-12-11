package com.arthurrios.finova.data.sync

import com.arthurrios.finova.data.sync.WireValues.Kind
import com.arthurrios.finova.domain.sync.SyncNotificationPlan
import com.arthurrios.finova.domain.sync.SyncProgress
import com.arthurrios.finova.domain.sync.SyncValue
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.time.LocalDate
import java.time.ZoneId
import java.time.ZonedDateTime

class WireValuesTest {
    private val saoPaulo = ZoneId.of("America/Sao_Paulo")
    private val zones = listOf("Pacific/Kiritimati", "Pacific/Auckland", "Asia/Tokyo", "UTC", "America/Sao_Paulo", "America/Los_Angeles", "Etc/GMT+12")
        .map(ZoneId::of)

    /** An iOS month anchor: midnight on the 1st in the zone of the iPhone that made it. */
    private fun iosAnchor(year: Int, month: Int, zone: ZoneId) = ZonedDateTime.of(year, month, 1, 0, 0, 0, 0, zone).toEpochSecond()

    @Test fun anIosMonthAnchorReadsAsItsMonthInEveryZone() {
        for (made in zones) {
            for (month in 1..12) {
                assertEquals("made in $made", 2026_00 + month, WireValues.monthKey(iosAnchor(2026, month, made)))
            }
        }
    }

    @Test fun anAndroidMonthBecomesTheIosAnchorOfThisPhonesZone() {
        assertEquals(iosAnchor(2026, 12, saoPaulo), WireValues.monthAnchor(202612, saoPaulo))
        // And back, the same month whatever zone reads it.
        for (zone in zones) assertEquals(202612, WireValues.monthKey(WireValues.monthAnchor(202612, zone)))
        assertEquals(202612L, WireValues.toLocal(Kind.MONTH, SyncValue.Int(iosAnchor(2026, 12, saoPaulo)), ZoneId.of("UTC")))
    }

    @Test fun anIosDateReadsAsItsDayInThePhonesZone() {
        // 22:30 on 10 Dec in São Paulo is already 11 Dec in UTC: read in São Paulo it stays the 10th.
        val late = ZonedDateTime.of(2026, 12, 10, 22, 30, 0, 0, saoPaulo).toEpochSecond()
        assertEquals(LocalDate.of(2026, 12, 10).toEpochDay(), WireValues.toLocal(Kind.DAY, SyncValue.Int(late), saoPaulo))
        // The known risk of plan A: a phone in another zone reads the next day.
        assertEquals(LocalDate.of(2026, 12, 11).toEpochDay(), WireValues.toLocal(Kind.DAY, SyncValue.Int(late), ZoneId.of("UTC")))
    }

    @Test fun anAndroidDayIsSentAsLocalNoonAndComesBackTheSameDay() {
        val day = LocalDate.of(2026, 3, 8).toEpochDay()
        val wire = WireValues.toWire(Kind.DAY, day, saoPaulo) as SyncValue.Int
        assertEquals(ZonedDateTime.of(2026, 3, 8, 12, 0, 0, 0, saoPaulo).toEpochSecond(), wire.value)
        for (zone in listOf("UTC", "America/Los_Angeles", "Asia/Kolkata", "America/Sao_Paulo").map(ZoneId::of)) {
            // Noon in São Paulo is the same day in every zone less than 12 hours away (LA to Kolkata).
            assertEquals(day, WireValues.toLocal(Kind.DAY, wire, zone))
        }
    }

    @Test fun createdAtIsSecondsOnTheWireAndMillisecondsHere() {
        assertEquals(SyncValue.Int(1_765_300_000), WireValues.toWire(Kind.MILLIS, 1_765_300_000_123L, saoPaulo))
        assertEquals(1_765_300_000_000L, WireValues.toLocal(Kind.MILLIS, SyncValue.Int(1_765_300_000), saoPaulo))
        assertEquals(Kind.MILLIS, WireValues.kind("credit_cards", "created_at"))
        assertEquals(Kind.PLAIN, WireValues.kind("categories", "created_at"))
        assertEquals(Kind.PLAIN, WireValues.kind("transactions", "fx_locked_at"))
    }

    @Test fun yesNoColumnsTravelAsTrueFalse() {
        assertEquals(SyncValue.Bool(true), WireValues.toWire(Kind.BOOL, 1L, saoPaulo))
        assertEquals(SyncValue.Bool(false), WireValues.toWire(Kind.BOOL, 0L, saoPaulo))
        assertEquals(1L, WireValues.toLocal(Kind.BOOL, SyncValue.Bool(true), saoPaulo))
        assertEquals(Kind.BOOL, WireValues.kind("transactions", "fx_is_received"))
        assertEquals(Kind.BOOL, WireValues.kind("transactions", "has_installments"))
        assertEquals(Kind.LINK, WireValues.kind("transactions", "statement_id"))
        assertEquals(SyncValue.Null, WireValues.toWire(Kind.DAY, null, saoPaulo))
        assertNull(WireValues.toLocal(Kind.DAY, SyncValue.Null, saoPaulo))
    }
}

class SyncNotificationPlanTest {
    private var now = 0L
    private val plan = SyncNotificationPlan(now = { now })

    @Test fun aFirstSyncShowsFromTheStartAndEndsDone() {
        val start = plan.progress(SyncProgress.Started(firstSync = true)) as SyncNotificationPlan.Action.Show
        assertEquals(SyncNotificationPlan.Step.CONNECTING, start.content.step)
        assertEquals(SyncNotificationPlan.Kind.FIRST, start.content.kind)
        now += 2_000
        val saving = plan.progress(SyncProgress.Saving(50, 200)) as SyncNotificationPlan.Action.Show
        assertEquals(25, saving.content.percent)
        val end = plan.progress(SyncProgress.Finished) as SyncNotificationPlan.Action.End
        assertEquals(SyncNotificationPlan.Step.DONE, end.content.step)
    }

    @Test fun aSmallSyncShowsNothing() {
        assertNull(plan.progress(SyncProgress.Started(firstSync = false)))
        assertNull(plan.progress(SyncProgress.Downloading(300)))
        assertNull(plan.progress(SyncProgress.Saving(300, 300)))
        assertNull(plan.progress(SyncProgress.Sending(5, 5)))
        assertNull(plan.progress(SyncProgress.Finished))
    }

    @Test fun aBigCatchUpShowsOnceItPassesOneThousand() {
        plan.progress(SyncProgress.Started(firstSync = false))
        assertNull(plan.progress(SyncProgress.Downloading(1_000)))
        val shown = plan.progress(SyncProgress.Downloading(1_001)) as SyncNotificationPlan.Action.Show
        assertEquals(SyncNotificationPlan.Kind.CATCH_UP, shown.content.kind)
        assertNull("the percent is unknown while receiving", shown.content.percent)
        assertTrue(plan.isLive)
    }

    @Test fun countsInsideAStepAreThrottledButStepsAreNot() {
        plan.progress(SyncProgress.Started(firstSync = true))
        now += 2_000
        plan.progress(SyncProgress.Downloading(10))
        now += 100
        assertNull(plan.progress(SyncProgress.Downloading(20)))
        assertTrue(plan.progress(SyncProgress.Saving(0, 20)) is SyncNotificationPlan.Action.Show)
        assertTrue(plan.failed() is SyncNotificationPlan.Action.End)
        assertNull("already ended", plan.failed())
    }
}
