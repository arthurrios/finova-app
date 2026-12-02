package com.arthurrios.finova.ui.coachmarks

import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.ui.res.stringResource
import com.arthurrios.finova.R
import com.arthurrios.finova.ui.theme.FinovaColors
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.lifecycle.compose.LocalLifecycleOwner
import androidx.navigation.NavController
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.collectLatest
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.map

/** How often a running guide looks at the screen. Thirty times a second, as on iOS. */
private const val TICK_MILLIS = 33L

/**
 * Connects the guides to this activity: the stage they look at, the layer they draw in, and the tick
 * that runs while one is up. Must come before the screens, so their targets find the stage set.
 */
@Composable
fun CoachMarkRoot(center: CoachMarkCenter, navController: NavController, dashboardRoute: String) {
    val lifecycle = LocalLifecycleOwner.current.lifecycle
    val scope = rememberCoroutineScope()
    val registry = remember(center, navController) { CoachMarkRegistry(navController, lifecycle, scope, dashboardRoute) }
    DisposableEffect(center, registry) {
        center.stage = registry
        registry.onSheetClosed = center::sheetDidClose
        onDispose { if (center.stage === registry) center.stage = null }
    }
    CoachMarkWindowLayer(center, registry.rootHost)
    StopGuideQuestion(center)
    LaunchedEffect(center) {
        center.session.map { it != null }.distinctUntilChanged().collectLatest { running ->
            while (running) {
                center.tick()
                delay(TICK_MILLIS)
            }
        }
    }
}

/** While [isLoading], steps on this screen do not judge what is missing from it. */
@Composable
fun CoachMarkLoading(isLoading: Boolean) {
    val center = LocalCoachMarks.current
    val token = remember { Any() }
    DisposableEffect(center, token, isLoading) {
        center?.registry?.setLoading(token, isLoading)
        onDispose { center?.registry?.setLoading(token, false) }
    }
}

/**
 * Stop in an automatic guide asks how far to go: this guide, or every guide the app starts by itself.
 * A Material alert, as iOS uses its system alert. The mark steps aside meanwhile and comes back on
 * Cancel.
 */
@Composable
private fun StopGuideQuestion(center: CoachMarkCenter) {
    val asking by center.stopQuestion.collectAsState()
    if (!asking) return
    androidx.compose.material3.AlertDialog(
        onDismissRequest = center::cancelStop,
        title = { androidx.compose.material3.Text(stringResource(R.string.coach_marks_stop_title)) },
        text = { androidx.compose.material3.Text(stringResource(R.string.coach_marks_stop_message)) },
        confirmButton = {
            androidx.compose.foundation.layout.Column(horizontalAlignment = androidx.compose.ui.Alignment.End) {
                androidx.compose.material3.TextButton(onClick = center::stopThisGuide) {
                    androidx.compose.material3.Text(stringResource(R.string.coach_marks_stop_this_guide))
                }
                androidx.compose.material3.TextButton(onClick = center::stopAllGuides) {
                    androidx.compose.material3.Text(stringResource(R.string.coach_marks_stop_all_guides), color = FinovaColors.MainRed)
                }
                androidx.compose.material3.TextButton(onClick = center::cancelStop) {
                    androidx.compose.material3.Text(stringResource(R.string.coach_marks_stop_cancel))
                }
            }
        },
    )
}
