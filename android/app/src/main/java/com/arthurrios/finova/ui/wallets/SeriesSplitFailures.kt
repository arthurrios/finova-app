package com.arthurrios.finova.ui.wallets

import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.ui.res.stringResource
import com.arthurrios.finova.R
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow

/**
 * A new repeating or installment income was saved, but its split could not go on every month (one
 * month's income is smaller than the parts, or a part has no rate). Nothing of the split is written,
 * and the user is told, as iOS does after the add sheet closes.
 */
object SeriesSplitFailures {
    /**
     * True until the user closes the message. A state, not an event: a failure while no screen
     * listens (the sheet closing, the app in the background) is still shown when the root dialog
     * comes back.
     */
    private val _pending = MutableStateFlow(false)
    val pending: StateFlow<Boolean> = _pending

    fun report() {
        _pending.value = true
    }

    fun dismiss() {
        _pending.value = false
    }

    /**
     * A new series split: [save] gets the series' first month. No first month (it could not be
     * found) is a failure too, so the user is never left without the parts and without a word.
     */
    suspend fun saveForNewSeries(firstMonthId: Long?, log: (Throwable) -> Unit = {}, save: suspend (Long) -> Unit): Boolean =
        if (firstMonthId == null) {
            log(IllegalStateException("The new series has no first month"))
            report()
            false
        } else {
            saveOrReport(log) { save(firstMonthId) }
        }

    /**
     * Runs [save]. A failure is passed to [log] and reported. Returns true when the split was saved.
     * The saved split is all or nothing ([com.arthurrios.finova.domain.wallet.WalletService.applySplitToSeries]).
     */
    suspend fun saveOrReport(log: (Throwable) -> Unit = {}, save: suspend () -> Unit): Boolean =
        runCatching { save() }.fold(
            onSuccess = { true },
            onFailure = {
                log(it)
                report()
                false
            },
        )
}

/** Shows "Split saved for no other month" when a new series split failed. Put once at the app's root. */
@Composable
fun SeriesSplitFailedDialog() {
    val show by SeriesSplitFailures.pending.collectAsState()
    if (show) {
        AlertDialog(
            onDismissRequest = SeriesSplitFailures::dismiss,
            title = { Text(stringResource(R.string.wallet_split_series_failed_title)) },
            text = { Text(stringResource(R.string.wallet_split_series_failed_body)) },
            confirmButton = { TextButton(onClick = SeriesSplitFailures::dismiss) { Text(stringResource(R.string.alert_ok)) } },
        )
    }
}
