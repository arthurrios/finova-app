package com.arthurrios.finova.domain.tags

import kotlin.math.abs

/**
 * The fixed tag colours. Port of AllocationTagPalette.swift. Each has two tones: [Entry.arc], bright,
 * for the ring on the dark card, and [Entry.ink], dark, for chips and rows on light surfaces.
 * [Entry.inkDark] replaces [Entry.ink] in dark mode: 3:1 on the dark page, 4.5:1 under light text.
 * [Entry.iconDark] is for icons in dark mode only: brighter, about 7:1 on rows. Never under light text.
 * Index order is storage order and must never change.
 */
object AllocationTagPalette {
    data class Entry(val name: String, val arc: Long, val ink: Long, val inkDark: Long, val iconDark: Long)

    val entries = listOf(
        Entry("sky", 0xFF38BDF8, 0xFF075985, 0xFF0679AC, 0xFF2FB1EA),
        Entry("orange", 0xFFFB923C, 0xFFC2410C, 0xFFB95504, 0xFFF48B36),
        Entry("teal", 0xFF2DD4BF, 0xFF115E59, 0xFF1A8073, 0xFF27B9A7),
        Entry("rose", 0xFFFB7185, 0xFFBE123C, 0xFFE50627, 0xFFFB8192),
        Entry("lime", 0xFFA3E635, 0xFF4D7C0F, 0xFF547E10, 0xFF7FB624),
        Entry("indigo", 0xFF818CF8, 0xFF4F46E5, 0xFF5261F5, 0xFF96A0F9),
        Entry("green", 0xFF4ADE80, 0xFF15803D, 0xFF18833F, 0xFF38BD69),
        Entry("violet", 0xFFC084FC, 0xFF7E22CE, 0xFF9A3AFA, 0xFFC58EFC),
    )

    /** The order new tags take colours in, chosen for hue spread (see the iOS notes). */
    val assignmentOrder = listOf(5, 2, 3, 4, 0, 1, 6, 7)

    fun clamp(index: Int): Int = abs(index) % entries.size
    fun entry(index: Int): Entry = entries[clamp(index)]

    /** The first unused colour in [assignmentOrder]; past eight tags, the least used one. */
    fun nextColorIndex(existing: List<AllocationTag>): Int {
        val uses = IntArray(entries.size)
        existing.forEach { uses[clamp(it.colorIndex)]++ }
        var best = assignmentOrder.first()
        var bestUses = Int.MAX_VALUE
        for (index in assignmentOrder) {
            if (uses[index] < bestUses) {
                best = index
                bestUses = uses[index]
                if (bestUses == 0) break
            }
        }
        return best
    }
}
