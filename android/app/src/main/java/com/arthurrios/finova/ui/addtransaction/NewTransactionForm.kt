package com.arthurrios.finova.ui.addtransaction

import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.saveable.rememberSaveableStateHolder
import androidx.compose.runtime.setValue
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.stringResource
import androidx.lifecycle.compose.LifecycleResumeEffect
import com.arthurrios.finova.R
import com.arthurrios.finova.appContainer
import com.arthurrios.finova.domain.allocation.AllocationRepeatPreview
import com.arthurrios.finova.domain.allocation.AllocationRepeatRequest
import com.arthurrios.finova.domain.model.BusinessDayRule
import com.arthurrios.finova.domain.model.CreditCard
import com.arthurrios.finova.domain.model.TransactionCategory
import com.arthurrios.finova.domain.model.TransactionType
import com.arthurrios.finova.domain.wallet.AllWallets
import com.arthurrios.finova.ui.wallets.WalletsViewModel
import java.time.YearMonth

/**
 * The form of every new income and expense, with its wallet filled in and easy to change. The main
 * account's entries and every card purchase are saved by [onSaveMain]; the others go to their wallet.
 */
@Composable
fun NewTransactionForm(
    /** Null: no wallet field (someone who sees only a part of a group). */
    wallets: WalletsViewModel?,
    /** What Home shows, which decides the wallet the form starts with. Null: the main account. */
    openAccount: String?,
    currencyCode: String,
    defaultRule: BusinessDayRule,
    cards: List<CreditCard>,
    onSaveMain: (AddTransactionRequest) -> Unit,
    onSaved: (AddTransactionRequest) -> Unit,
    onDismiss: () -> Unit,
    onCreateCard: () -> Unit,
    canAllocate: ((TransactionCategory, YearMonth) -> Boolean)?,
    previewAllocation: suspend (AllocationRepeatRequest) -> AllocationRepeatPreview,
    onTransfer: (() -> Unit)?,
    startType: TransactionType? = null,
) {
    val container = LocalContext.current.appContainer
    // It saves in the space it was opened in, or not at all.
    val space = rememberSaveable { container.spaceNow().groupId.orEmpty() }
    var start by rememberSaveable { mutableStateOf<String?>(null) }
    val changes by container.wallets.changes.collectAsState()
    val loaded by produceState<Pair<Boolean, EntryWalletField?>>(false to null, wallets, changes, cards) {
        val options = wallets?.entryWallets().orEmpty()
        value = true to if (wallets == null || (options.size < 2 && start == null)) null else EntryWalletField(
            options, container.wallets.cardAccounts(), start ?: wallets.startWallet(options, openAccount).also { start = it },
            isOpen = { id -> id == AllWallets.MAIN || container.wallets.wallet(id)?.isArchived == false },
        )
    }
    if (!loaded.first) return
    val field = loaded.second

    var saving by remember { mutableStateOf(false) }
    var failed by remember { mutableStateOf(false) }
    fun done(request: AddTransactionRequest) {
        request.account?.let { wallets?.wasUsed(it) }
        onSaved(request)
    }
    fun save(request: AddTransactionRequest) {
        if (saving) return
        failed = container.spaceNow().groupId.orEmpty() != space
        if (failed) return
        val wallet = request.account?.takeIf { it != AllWallets.MAIN && request.draft.creditCardId == null }
        if (wallet == null || wallets == null) {
            onSaveMain(request)
            return done(request)
        }
        saving = true
        wallets.addEntry(wallet, request) { error ->
            saving = false
            failed = error != null
            if (error == null) done(request)
        }
    }

    // "Create Card" leaves for the card's form. What was typed waits here for the way back.
    var creatingCard by rememberSaveable { mutableStateOf(false) }
    LifecycleResumeEffect(Unit) {
        creatingCard = false
        onPauseOrDispose { }
    }
    val typed = rememberSaveableStateHolder()
    if (!creatingCard) typed.SaveableStateProvider("form") {
        AddTransactionSheet(
            currencyCode = currencyCode,
            defaultRule = defaultRule,
            onSave = ::save,
            onDismiss = onDismiss,
            cards = cards,
            onCreateCard = {
                creatingCard = true
                onCreateCard()
            },
            canAllocate = canAllocate,
            previewAllocation = previewAllocation,
            onTransfer = onTransfer,
            wallets = field,
            startType = startType,
            saving = saving,
            error = if (failed) stringResource(R.string.wallet_form_failed) else null,
        )
    }
}
