package com.arthurrios.finova.ui.cards

import androidx.lifecycle.ViewModel
import androidx.lifecycle.viewModelScope
import com.arthurrios.finova.data.UserSettingsStore
import com.arthurrios.finova.data.repo.CardRepository
import com.arthurrios.finova.data.repo.FinanceRepository
import com.arthurrios.finova.domain.model.CardBrand
import com.arthurrios.finova.domain.model.CardColor
import com.arthurrios.finova.domain.model.CreditCard
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch

/** What the form holds. Days are null until picked, as the iOS pickers start empty. */
data class CardForm(
    val name: String = "",
    val lastFour: String = "",
    val brand: CardBrand = CardBrand.Visa,
    val closingDay: Int? = null,
    val dueDay: Int? = null,
    val creditLimit: Long = 0,
    val color: CardColor = CardColor.Blue,
    val isDefault: Boolean = false,
    /** Set after a failed save, so errors show only once the user tried. */
    val showErrors: Boolean = false,
) {
    val nameError: Boolean get() = name.isBlank()
    val lastFourError: Boolean get() = lastFour.length != 4
    val closingDayError: Boolean get() = closingDay == null
    val dueDayError: Boolean get() = dueDay == null
    val isValid: Boolean get() = !nameError && !lastFourError && !closingDayError && !dueDayError
}

/** An account a card can belong to. [name] null: the main account. */
data class CardAccountChoice(val id: String, val name: String?)

/** "Wallet" on the card form. [choices]: the main account first. */
data class CardAccountField(
    val choices: List<CardAccountChoice>,
    /** Null: a new card, and the person has not chosen yet. Never filled in alone when there is a choice. */
    val selected: String?,
    /** The account the saved card belongs to. */
    val saved: String,
    /** Set for a card in use: when the next open statement is due ([nextDue] null: there is none yet). */
    val isInUse: Boolean,
    val nextDue: java.time.LocalDate? = null,
    /** There are other wallets, all in another currency: this one. Cards are in the main currency. */
    val onlyIn: String? = null,
) {
    val canChoose: Boolean get() = choices.size > 1
    val moves: Boolean get() = isInUse && selected != saved
}

/** Port of AddCreditCardViewModel plus the validation in AddCreditCardView. */
class AddCreditCardViewModel(
    private val cards: CardRepository,
    private val finance: FinanceRepository,
    private val settings: UserSettingsStore,
    private val editingId: Long?,
    private val wallets: com.arthurrios.finova.domain.wallet.WalletService? = null,
) : ViewModel() {
    private var editing: CreditCard? = null
    val isEditMode: Boolean get() = editingId != null
    val currencyCode: String get() = settings.currencyCode

    private val _form = MutableStateFlow(CardForm())
    val form: StateFlow<CardForm> = _form.asStateFlow()

    /** The card on every device, once read: its group history (family groups). */
    private val _cardUuid = MutableStateFlow<String?>(null)
    val cardUuid: StateFlow<String?> = _cardUuid.asStateFlow()

    /** Null while it is read, and for someone who sees only a part of a group. A card is not saved before it is here. */
    private val _account = MutableStateFlow<CardAccountField?>(null)
    val account: StateFlow<CardAccountField?> = _account.asStateFlow()
    fun selectAccount(id: String) = _account.update { it?.copy(selected = id) }

    init {
        readWallets()
        if (editingId != null) viewModelScope.launch {
            cards.card(editingId)?.let { card ->
                editing = card
                _cardUuid.value = card.uuid
                _form.value = CardForm(
                    name = card.name,
                    lastFour = card.lastFourDigits,
                    brand = card.brand,
                    closingDay = card.closingDay,
                    dueDay = card.dueDay,
                    creditLimit = card.creditLimit ?: 0,
                    color = card.color,
                    isDefault = card.isDefault,
                )
            }
        }
    }

    /** The wallets could not be read: said on the form, and nothing is saved in the main account instead. */
    private val _walletsFailed = MutableStateFlow(false)
    val walletsFailed: StateFlow<Boolean> = _walletsFailed.asStateFlow()

    private fun readWallets() {
        if (wallets != null) viewModelScope.launch {
            val field = runCatching { accountField(wallets) }.getOrNull()
            _walletsFailed.value = field == null
            // What was chosen stays while that wallet is there.
            _account.update { old -> field?.copy(selected = old?.selected?.takeIf { id -> field.choices.any { it.id == id } } ?: field.selected) }
        }
    }

    private suspend fun accountField(wallets: com.arthurrios.finova.domain.wallet.WalletService): CardAccountField {
        val open = wallets.cardWallets()
        val main = com.arthurrios.finova.domain.wallet.AllWallets.MAIN
        val saved = editingId?.let { wallets.cardAccounts()[it] } ?: main
        return CardAccountField(
            listOf(CardAccountChoice(main, null)) + open.map { CardAccountChoice(it.uuid, it.name) },
            selected = saved.takeIf { editingId != null || open.isEmpty() }, saved = saved, isInUse = editingId != null,
            nextDue = editingId?.let { wallets.firstOpenStatement(it)?.second },
            onlyIn = wallets.mainCurrency.takeIf { open.isEmpty() && wallets.hasWallets() },
        )
    }

    fun edit(change: (CardForm) -> CardForm) = _form.update(change)

    private var isSaving = false

    /** Returns false and turns the errors on when the form is not complete. */
    fun save(onSaved: () -> Unit) {
        if (isSaving) return
        val f = _form.value
        val account = _account.value
        if (wallets != null && account == null) {
            _form.update { it.copy(showErrors = true) }
            return readWallets()
        }
        if (!f.isValid || (account != null && account.selected == null)) {
            _form.update { it.copy(showErrors = true) }
            return
        }
        val card = (editing ?: CreditCard(name = "", lastFourDigits = "", closingDay = 1, dueDay = 1)).copy(
            name = f.name.trim(),
            lastFourDigits = f.lastFour,
            brand = f.brand,
            closingDay = f.closingDay!!,
            dueDay = f.dueDay!!,
            // An empty limit field means no limit, as on iOS.
            creditLimit = f.creditLimit.takeIf { it > 0 },
            color = f.color,
            isDefault = f.isDefault,
        )
        val daysChanged = editing?.let { it.closingDay != card.closingDay || it.dueDay != card.dueDay } == true
        isSaving = true
        viewModelScope.launch {
            // Deleted or archived on another device meanwhile: it is chosen again, never the main account without a word.
            if (account != null && wallets != null && account.selected != account.saved) {
                val now = runCatching { accountField(wallets) }.getOrNull()
                if (now == null || now.choices.none { it.id == account.selected }) {
                    _walletsFailed.value = now == null
                    _account.value = now?.copy(selected = if (now.canChoose) null else now.selected)
                    _form.update { it.copy(showErrors = true) }
                    isSaving = false
                    return@launch
                }
            }
            val id = cards.save(card)
            // New days reshape the cycles still ahead, as AddCreditCardViewModel does on iOS.
            if (daysChanged) finance.applyCardCycleChange(id)
            account?.selected?.takeIf { it != account.saved }?.let { wallets?.setCardAccount(id, it, isNew = !account.isInUse) }
            onSaved()
        }
    }
}
