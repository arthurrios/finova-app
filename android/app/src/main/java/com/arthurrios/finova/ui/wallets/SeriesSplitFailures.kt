package com.arthurrios.finova.ui.wallets

import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.res.stringResource
import com.arthurrios.finova.R
import kotlinx.coroutines.flow.MutableSharedFlow
import kotlinx.coroutines.flow.SharedFlow

/**
 * A new repeating or installment income was saved, but its split could not go on every month (one
 * month's income is smaller than the parts, or a part has no rate). Nothing of the split is written,
 * and the user is told, as iOS does after the add sheet closes.
 */
object SeriesSplitFailures {
    private val _failed = MutableSharedFlow<Unit>(extraBufferCapacity = 4)
    val failed: SharedFlow<Unit> = _failed

    fun report() {
        _failed.tryEmit(Unit)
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
    var show by remember { mutableStateOf(false) }
    LaunchedEffect(Unit) { SeriesSplitFailures.failed.collect { show = true } }
    if (show) {
        AlertDialog(
            onDismissRequest = { show = false },
            title = { Text(stringResource(R.string.wallet_split_series_failed_title)) },
            text = { Text(stringResource(R.string.wallet_split_series_failed_body)) },
            confirmButton = { TextButton(onClick = { show = false }) { Text(stringResource(R.string.alert_ok)) } },
        )
    }
}
