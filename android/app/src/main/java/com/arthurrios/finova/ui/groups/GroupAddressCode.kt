package com.arthurrios.finova.ui.groups

import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.height
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.unit.dp
import com.arthurrios.finova.R

/**
 * Owner's phone: a View only member's new phone asks for group alerts (iOS `groups.alerts.confirm`).
 * Confirm only when the member's phone shows the same 16-digit code ([MemberAddressCode]).
 * The group screens (plan step 8) show it for each `GroupRuntime.addressRequests` entry.
 */
@Composable
fun AddressRequestDialog(
    memberName: String,
    code: String,
    onConfirm: () -> Unit,
    onRefuse: () -> Unit,
    onLater: () -> Unit,
) {
    AlertDialog(
        onDismissRequest = onLater,
        title = { Text(stringResource(R.string.groups_alerts_confirm_title)) },
        text = {
            Column {
                Text(stringResource(R.string.groups_alerts_confirm_message, memberName, code))
                Spacer(Modifier.height(12.dp))
                Text(code, style = MaterialTheme.typography.titleLarge, fontFamily = FontFamily.Monospace)
            }
        },
        confirmButton = { TextButton(onClick = onConfirm) { Text(stringResource(R.string.groups_alerts_confirm_ok)) } },
        dismissButton = {
            Row {
                TextButton(onClick = onRefuse) { Text(stringResource(R.string.groups_alerts_confirm_no)) }
                TextButton(onClick = onLater) { Text(stringResource(R.string.groups_alerts_confirm_later)) }
            }
        },
    )
}

/** A View only member's phone: the code to show the owner (`GroupRuntime.myAddressCode`). */
@Composable
fun MemberAddressCode(code: String, modifier: Modifier = Modifier) {
    Text(stringResource(R.string.groups_alerts_code_member, code), modifier = modifier, style = MaterialTheme.typography.bodyMedium)
}
