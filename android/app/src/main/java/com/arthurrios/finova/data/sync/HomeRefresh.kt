package com.arthurrios.finova.data.sync

import android.content.Context
import android.util.Log
import androidx.work.WorkInfo
import androidx.work.WorkManager
import com.arthurrios.finova.AppContainer
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.withTimeoutOrNull
import java.util.UUID

/**
 * Pull to refresh on Home (iOS `DashboardViewController.dashboardViewDidRequestRefresh`): one sync
 * run of the personal space and one run of every Drive group. The screens reload by themselves when
 * the runs write (Room flows, `GroupRuntime.changes`).
 */
object HomeRefresh {
    /** The spinner never stays longer than this (offline, a run waits for a network). */
    const val MAX_WAIT_MILLIS = 20_000L

    /** Starts the runs and returns when they have ended, or after [MAX_WAIT_MILLIS]. */
    suspend fun run(context: Context, container: AppContainer) {
        val started: List<UUID> = listOfNotNull(
            runCatching { container.sync.requestSync("pull-to-refresh") }.getOrNull(),
            runCatching { container.groups.requestPull("pull-to-refresh") }.getOrNull(),
        )
        if (started.isEmpty()) return
        val work = WorkManager.getInstance(context)
        withTimeoutOrNull(MAX_WAIT_MILLIS) {
            combine(started.map { work.getWorkInfoByIdFlow(it) }) { infos -> infos.map { it?.state } }
                .first(::settled)
        } ?: Log.i(TAG, "Pull to refresh: runs still going after ${MAX_WAIT_MILLIS / 1000} s, spinner stops")
    }

    /**
     * True when every run started by the pull has ended: done, failed or cancelled. A null state is a
     * run WorkManager has not stored yet, so it still counts as waiting.
     */
    fun settled(states: List<WorkInfo.State?>): Boolean = states.all { it?.isFinished == true }

    private const val TAG = "HomeRefresh"
}
