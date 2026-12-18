package com.arthurrios.finova.data.sync

import android.content.Context
import android.content.pm.ServiceInfo
import android.os.Build
import android.util.Log
import androidx.work.Constraints
import androidx.work.CoroutineWorker
import androidx.work.ExistingWorkPolicy
import androidx.work.ForegroundInfo
import androidx.work.NetworkType
import androidx.work.OneTimeWorkRequestBuilder
import androidx.work.WorkManager
import androidx.work.WorkerParameters
import androidx.work.workDataOf
import com.arthurrios.finova.appContainer
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import java.util.concurrent.TimeUnit

/**
 * One sync run in the background (the Android counterpart of the iOS background task). WorkManager
 * keeps it going when the app leaves the screen, retries a run that stopped, and needs a network.
 * A big run becomes foreground work (type dataSync) with the progress notification.
 */
class SyncWorker(context: Context, params: WorkerParameters) : CoroutineWorker(context, params) {
    override suspend fun doWork(): Result = withContext(Dispatchers.IO) {
        val sync = applicationContext.appContainer.sync
        val reason = inputData.getString(KEY_REASON) ?: "?"
        var foregroundAsked = false
        val done = sync.runOnce(
            reason = reason,
            confirmDeletes = inputData.getBoolean(KEY_CONFIRM_DELETES, false),
            shouldStop = { isStopped },
            foreground = { notification ->
                val info = if (Build.VERSION.SDK_INT >= 29) {
                    ForegroundInfo(SyncProgressNotification.NOTIFICATION_ID, notification, ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC)
                } else {
                    ForegroundInfo(SyncProgressNotification.NOTIFICATION_ID, notification)
                }
                // Starting foreground work is refused while the app is in the background on Android 12+;
                // the notification still shows (posted by the controller) and the run goes on.
                runCatching { kotlinx.coroutines.runBlocking { setForeground(info) } }.onFailure {
                    if (!foregroundAsked) Log.w("SyncWorker", "Foreground work refused: ${it.message}")
                }
                foregroundAsked = true
            },
        )
        if (done) Result.success() else if (runAttemptCount < 3) Result.retry() else Result.failure()
    }

    companion object {
        private const val NAME = "nituva-drive-sync"
        private const val KEY_REASON = "reason"
        private const val KEY_CONFIRM_DELETES = "confirmDeletes"

        private fun request(reason: String, confirmDeletes: Boolean, delaySeconds: Long) =
            OneTimeWorkRequestBuilder<SyncWorker>()
                .setInputData(workDataOf(KEY_REASON to reason, KEY_CONFIRM_DELETES to confirmDeletes))
                .setConstraints(Constraints.Builder().setRequiredNetworkType(NetworkType.CONNECTED).build())
                .setInitialDelay(delaySeconds, TimeUnit.SECONDS)
                .build()

        /** A run now; one that is already waiting or running is followed by this one (APPEND_OR_REPLACE). */
        /** Returns the new run's id (pull to refresh waits for it). */
        fun enqueue(context: Context, reason: String, confirmDeletes: Boolean = false): java.util.UUID {
            val request = request(reason, confirmDeletes, 0)
            WorkManager.getInstance(context).enqueueUniqueWork(NAME, ExistingWorkPolicy.APPEND_OR_REPLACE, request)
            return request.id
        }

        /** A local edit: one run a few seconds later, however many edits come in between. */
        fun enqueueAfterEdit(context: Context) {
            WorkManager.getInstance(context)
                .enqueueUniqueWork("$NAME-edit", ExistingWorkPolicy.REPLACE, OneTimeWorkRequestBuilder<SyncKickWorker>()
                    .setInitialDelay(EDIT_DELAY_SECONDS, TimeUnit.SECONDS).build())
        }

        const val EDIT_DELAY_SECONDS = 4L
    }
}

/** Waits out a burst of edits, then asks for one sync run. */
class SyncKickWorker(context: Context, params: WorkerParameters) : CoroutineWorker(context, params) {
    override suspend fun doWork(): Result {
        applicationContext.appContainer.sync.requestSync("local-change")
        return Result.success()
    }
}
