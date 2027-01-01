package com.arthurrios.finova.data

import android.content.SharedPreferences
import androidx.core.content.edit
import com.arthurrios.finova.data.db.FinovaDatabase
import com.arthurrios.finova.data.sync.SyncedSettings
import com.arthurrios.finova.domain.wallet.AllWallets
import com.arthurrios.finova.domain.wallet.WalletSplit
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

/**
 * What a person chose about their accounts: the main account's name, who counts in "All wallets" and
 * how a new total is split. These follow the person to their other devices, and live in their own
 * settings also for a family group. The account last open on Home stays on this device.
 */
class AccountPrefs(
    private val database: () -> FinovaDatabase,
    private val prefs: SharedPreferences,
    private val uid: () -> String,
    private val changed: () -> Unit,
) {
    private suspend fun read(name: String) = withContext(Dispatchers.IO) { SyncedSettings.text(database().openHelper.readableDatabase, name) }

    private suspend fun write(name: String, value: String) {
        withContext(Dispatchers.IO) {
            val db = database()
            db.runInTransaction { SyncedSettings.recordText(db.openHelper.writableDatabase, name, value) }
        }
        changed()
    }

    /** Null: it has none. A group's main account has no name yet. */
    suspend fun mainName(groupId: String?): String? =
        if (groupId != null) null else read(SyncedSettings.MAIN_ACCOUNT_NAME)?.trim()?.take(SyncedSettings.MAIN_ACCOUNT_NAME_MAX)?.takeIf { it.isNotEmpty() }

    suspend fun setMainName(name: String) = write(SyncedSettings.MAIN_ACCOUNT_NAME, name.trim().take(SyncedSettings.MAIN_ACCOUNT_NAME_MAX).trim())

    suspend fun leftOut(groupId: String?): Set<String> = AllWallets.parseOut(read(SyncedSettings.perSpace(SyncedSettings.ALL_WALLETS_OUT, groupId)))

    suspend fun setLeftOut(groupId: String?, out: Set<String>) =
        write(SyncedSettings.perSpace(SyncedSettings.ALL_WALLETS_OUT, groupId), AllWallets.outText(out))

    suspend fun split(groupId: String?): WalletSplit = WalletSplit.parse(read(SyncedSettings.perSpace(SyncedSettings.WALLET_SPLIT, groupId)))

    suspend fun setSplit(groupId: String?, choice: WalletSplit) = write(SyncedSettings.perSpace(SyncedSettings.WALLET_SPLIT, groupId), choice.text)

    private fun openKey(groupId: String?) = "home.account.${uid()}.${groupId ?: "personal"}"

    /** The account Home shows: a wallet's uuid, [AllWallets.ACCOUNT_ID], or null for the main account. */
    fun openAccount(groupId: String?): String? = prefs.getString(openKey(groupId), null)

    fun setOpenAccount(groupId: String?, account: String?) = prefs.edit { if (account == null) remove(openKey(groupId)) else putString(openKey(groupId), account) }
}
