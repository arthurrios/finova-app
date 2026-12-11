package com.arthurrios.finova.ui.dashboard

import androidx.compose.foundation.Canvas
import androidx.compose.foundation.gestures.detectHorizontalDragGestures
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.PathEffect
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.StrokeJoin
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.hapticfeedback.HapticFeedbackType
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalHapticFeedback
import androidx.compose.ui.semantics.ProgressBarRangeInfo
import androidx.compose.ui.semantics.progressBarRangeInfo
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.setProgress
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.unit.dp
import com.arthurrios.finova.ui.theme.FinovaColors
import kotlin.math.roundToInt

/**
 * The month's balance at the end of each day, as one line on the dark month card. Port of
 * DailyBalanceChartView.swift: the day slider in picture form. It shows the same days, marks the same
 * selected day with a dot, and a drag or a tap picks a day the same way. Days after today are a
 * forecast and draw dashed; a dashed line marks zero when the month crosses it.
 *
 * Drawn with a Compose Canvas, no chart library.
 *
 * @param balances one balance per day, in cents; index 0 is day 1.
 * @param today today's day in the current month; 0 for any other month.
 * @param isFutureMonth the whole month is still ahead, so the whole line is a forecast.
 */
@Composable
fun DailyBalanceChart(
    balances: List<Long>,
    today: Int,
    isFutureMonth: Boolean,
    selectedDay: Int,
    onDayChange: (Int) -> Unit,
    stateText: String,
    modifier: Modifier = Modifier,
) {
    val haptics = LocalHapticFeedback.current
    val count = balances.size
    val currentDay by rememberUpdatedState(selectedDay)
    val currentOnDayChange by rememberUpdatedState(onDayChange)
    val insetX = 5.dp
    val insetY = 6.dp

    fun dayAt(x: Float, width: Float, inset: Float): Int {
        val plot = width - 2 * inset
        if (count <= 1 || plot <= 0) return 1
        val fraction = ((x - inset) / plot).coerceIn(0f, 1f)
        return (fraction * (count - 1)).roundToInt() + 1
    }

    Canvas(
        modifier
            .fillMaxWidth()
            .height(40.dp)
            .semantics {
                stateDescription = stateText
                progressBarRangeInfo = ProgressBarRangeInfo(selectedDay.toFloat(), 1f..count.coerceAtLeast(1).toFloat(), (count - 2).coerceAtLeast(0))
                setProgress { value ->
                    val day = value.roundToInt().coerceIn(1, count.coerceAtLeast(1))
                    if (day != currentDay) currentOnDayChange(day)
                    true
                }
            }
            .pointerInput(count) {
                detectTapGestures { offset ->
                    currentOnDayChange(dayAt(offset.x, size.width.toFloat(), insetX.toPx()))
                }
            }
            .pointerInput(count) {
                fun pick(x: Float) {
                    val day = dayAt(x, size.width.toFloat(), insetX.toPx())
                    if (day != currentDay) {
                        haptics.performHapticFeedback(HapticFeedbackType.TextHandleMove)
                        currentOnDayChange(day)
                    }
                }
                detectHorizontalDragGestures(
                    onDragStart = { pick(it.x) },
                    onHorizontalDrag = { change, _ -> pick(change.position.x) },
                )
            },
    ) {
        if (count == 0) return@Canvas
        val left = insetX.toPx()
        val top = insetY.toPx()
        val plotW = size.width - 2 * left
        val plotH = size.height - 2 * top
        var low = balances.min().toFloat()
        var high = balances.max().toFloat()
        // A flat month still gets a visible, centred line.
        if (high - low < 1f) { low -= 1f; high += 1f }
        fun point(day: Int): Offset {
            val x = if (count > 1) left + plotW * (day - 1) / (count - 1) else left + plotW / 2
            val y = top + plotH - plotH * (balances[day - 1] - low) / (high - low)
            return Offset(x, y)
        }

        if (low < 0f && high > 0f) {
            val y = top + plotH - plotH * (0f - low) / (high - low)
            drawLine(
                color = FinovaColors.OnDark.Track,
                start = Offset(left, y),
                end = Offset(left + plotW, y),
                strokeWidth = 1.dp.toPx(),
                pathEffect = PathEffect.dashPathEffect(floatArrayOf(3.dp.toPx(), 4.dp.toPx())),
            )
        }

        // A past month is all known; the current month splits at today; a future month is all forecast.
        val lastKnown = when {
            today > 0 -> today.coerceAtMost(count)
            isFutureMonth -> 1
            else -> count
        }
        val lineWidth = 2.5.dp.toPx()
        if (!isFutureMonth) {
            val past = Path().apply {
                point(1).let { moveTo(it.x, it.y) }
                for (d in 2..lastKnown) point(d).let { lineTo(it.x, it.y) }
            }
            drawPath(past, FinovaColors.OnDark.Magenta, style = Stroke(lineWidth, cap = StrokeCap.Round, join = StrokeJoin.Round))
        }
        if (lastKnown < count || isFutureMonth) {
            val start = if (isFutureMonth) 1 else lastKnown
            val future = Path().apply {
                point(start).let { moveTo(it.x, it.y) }
                for (d in (start + 1)..count) point(d).let { lineTo(it.x, it.y) }
            }
            drawPath(
                future, FinovaColors.OnDark.Magenta.copy(alpha = 0.6f),
                style = Stroke(
                    lineWidth, cap = StrokeCap.Round, join = StrokeJoin.Round,
                    pathEffect = PathEffect.dashPathEffect(floatArrayOf(4.dp.toPx(), 5.dp.toPx())),
                ),
            )
        }

        val center = point(selectedDay.coerceIn(1, count))
        drawLine(FinovaColors.OnDark.Text.copy(alpha = 0.35f), Offset(center.x, 0f), Offset(center.x, size.height), 1.dp.toPx())
        drawCircle(FinovaColors.OnDark.Text, radius = 5.dp.toPx(), center = center)
    }
}
