package com.arthurrios.finova.data

import android.content.SharedPreferences
import androidx.core.content.edit
import com.arthurrios.finova.data.db.DeleteAct
import com.arthurrios.finova.data.db.FinovaDatabase
import com.arthurrios.finova.data.sync.SyncedSettings
import com.arthurrios.finova.domain.wallet.AllWallets
import com.arthurrios.finova.domain.wallet.PlanKey
import com.arthurrios.finova.domain.wallet.WalletSplit
import com.arthurrios.finova.domain.wallet.WalletView
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import java.util.UUID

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

    // ---- The person's own views ------------------------------------------------------------------

    /** The space's views in the person's order, also the ones whose accounts are all gone ([WalletView.isShown]). */
    suspend fun views(groupId: String?): List<WalletView> = withContext(Dispatchers.IO) {
        SyncedSettings.textsStarting(database().openHelper.readableDatabase, WalletView.PREFIX)
            .mapNotNull { (uuid, text) -> WalletView.parse(uuid, text) }.filter { it.group == groupId }.sortedWith(WalletView.ORDER)
    }

    /** Makes a view, last in the list. Null with no name or no account. */
    suspend fun createView(groupId: String?, name: String, accounts: Set<String>): WalletView? =
        saveView(WalletView(UUID.randomUUID().toString().uppercase(), name, accounts, groupId, (views(groupId).lastOrNull()?.order ?: -1) + 1))

    /** Saves the whole view. Null, and nothing saved, with no name or no account. */
    suspend fun saveView(view: WalletView): WalletView? {
        val clean = view.cleaned() ?: return null
        withContext(Dispatchers.IO) {
            val db = database()
            db.runInTransaction { SyncedSettings.recordTextRow(db.openHelper.writableDatabase, clean.uuid, "walletView", clean.text) }
        }
        changed()
        return clean
    }

    /** Deletes the view and its own totals. Wallets, their plans and "All wallets" stay as they are. */
    suspend fun deleteView(view: WalletView) {
        withContext(Dispatchers.IO) {
            val db = database()
            DeleteAct.run(db) {
                db.runInTransaction {
                    val sql = db.openHelper.writableDatabase
                    SyncedSettings.deleteRow(sql, view.uuid)
                    for (table in listOf("currency_budgets", "currency_budget_allocations")) {
                        sql.execSQL("UPDATE $table SET is_deleted = 1 WHERE currency = ? AND is_deleted = 0", arrayOf(PlanKey.view(view.uuid)))
                    }
                }
            }
        }
        changed()
    }

    private fun openKey(groupId: String?) = "home.account.${uid()}.${groupId ?: "personal"}"

    /** The account Home shows: a wallet's uuid, [AllWallets.ACCOUNT_ID], a view's [WalletView.key], or null for the main account. */
    fun openAccount(groupId: String?): String? = prefs.getString(openKey(groupId), null)

    fun setOpenAccount(groupId: String?, account: String?) = prefs.edit { if (account == null) remove(openKey(groupId)) else putString(openKey(groupId), account) }

    private fun entryKey(groupId: String?) = "entry.account.${uid()}.${groupId ?: "personal"}"

    /** The wallet the last new income or expense went to, on this phone: [AllWallets.MAIN] or a wallet's uuid. */
    fun usedLast(groupId: String?): String? = prefs.getString(entryKey(groupId), null)

    fun setUsedLast(groupId: String?, account: String) = prefs.edit { putString(entryKey(groupId), account) }
}
