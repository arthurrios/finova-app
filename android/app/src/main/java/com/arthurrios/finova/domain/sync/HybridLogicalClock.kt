package com.arthurrios.finova.domain.sync

import java.util.Locale
import kotlin.random.Random

/**
 * The change time of one synced field (docs/sync-wire-format.md section 2). Port of the iOS
 * `HybridLogicalClock`. The text form has fixed widths, so comparing two clocks as text gives the
 * same order as comparing them as values. Both apps and both clouds rely on that.
 */
data class HybridLogicalClock(val millis: Long, val counter: Int, val device: String) : Comparable<HybridLogicalClock> {
    init {
        require(counter in 0..MAX_COUNTER) { "counter out of range" }
        require(isValidDevice(device)) { "device id must be 8 lowercase hex digits" }
    }

    /** `<16-digit ms>-<4-hex counter>-<8-hex device>`. */
    override fun toString(): String = String.format(Locale.ROOT, "%016d-%04x-%s", millis, counter, device)

    override fun compareTo(other: HybridLogicalClock): Int = compareValuesBy(this, other, { it.millis }, { it.counter }, { it.device })

    companion object {
        const val MAX_COUNTER = 0xFFFF

        /** Parses the text form. Null for anything that is not exactly that form: a damaged clock is never trusted. */
        fun parse(text: String): HybridLogicalClock? {
            val parts = text.split("-")
            if (parts.size != 3) return null
            val (ms, counter, device) = parts
            if (ms.length != 16 || !ms.all { it in '0'..'9' }) return null
            if (counter.length != 4 || !counter.all { it in '0'..'9' || it in 'a'..'f' }) return null
            if (!isValidDevice(device)) return null
            return HybridLogicalClock(ms.toLong(), counter.toInt(16), device)
        }

        fun isValidDevice(device: String) = device.length == 8 && device.all { it in '0'..'9' || it in 'a'..'f' }
    }
}

/** Makes new clocks for this device. One per app run, shared by every write. */
class HybridLogicalClockGenerator(
    val device: String,
    private val now: () -> Long = System::currentTimeMillis,
) {
    private var lastMillis = 0L
    private var lastCounter = 0

    init {
        require(HybridLogicalClock.isValidDevice(device)) { "device id must be 8 lowercase hex digits" }
    }

    /** A clock later than every clock this generator has made or seen. */
    @Synchronized
    fun next(): HybridLogicalClock {
        val wall = now()
        when {
            wall > lastMillis -> { lastMillis = wall; lastCounter = 0 }
            // 65,536 changes in one millisecond: move to the next millisecond instead of wrapping.
            lastCounter == HybridLogicalClock.MAX_COUNTER -> { lastMillis += 1; lastCounter = 0 }
            else -> lastCounter += 1
        }
        return HybridLogicalClock(lastMillis, lastCounter, device)
    }

    /** Call for every clock that arrives from another device, so the next local change is later. */
    @Synchronized
    fun observe(remote: HybridLogicalClock) {
        if (remote.millis > now() + MAX_ADOPTED_DRIFT_MILLIS) return
        if (remote.millis > lastMillis) {
            lastMillis = remote.millis
            lastCounter = remote.counter
        } else if (remote.millis == lastMillis && remote.counter > lastCounter) {
            lastCounter = remote.counter
        }
    }

    companion object {
        /**
         * A clock from another device further ahead than this is still stored and compared, but this
         * device does not adopt it as its own "now". One broken phone clock can not drag every other
         * device years into the future.
         */
        const val MAX_ADOPTED_DRIFT_MILLIS = 24L * 60 * 60 * 1000

        fun makeDeviceId(): String = String.format(Locale.ROOT, "%08x", Random.nextInt().toLong() and 0xFFFFFFFFL)
    }
}
