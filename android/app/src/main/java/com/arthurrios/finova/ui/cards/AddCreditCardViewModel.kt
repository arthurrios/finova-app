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

/** "Account" on the card form. [choices]: the main account first. */
data class CardAccountField(
    val choices: List<CardAccountChoice>,
    val selected: String,
    /** The account the saved card belongs to. */
    val saved: String,
    /** Set for a card in use: when the next open statement is due ([nextDue] null: there is none yet). */
    val isInUse: Boolean,
    val nextDue: java.time.LocalDate? = null,
) {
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

    /** Null while it is read, and when no wallet can hold a card. */
    private val _account = MutableStateFlow<CardAccountField?>(null)
    val account: StateFlow<CardAccountField?> = _account.asStateFlow()
    fun selectAccount(id: String) = _account.update { it?.copy(selected = id) }

    init {
        if (wallets != null) viewModelScope.launch {
            val open = wallets.cardWallets()
            if (open.isEmpty()) return@launch
            val main = com.arthurrios.finova.domain.wallet.AllWallets.MAIN
            val saved = editingId?.let { wallets.cardAccounts()[it] } ?: main
            _account.value = CardAccountField(
                listOf(CardAccountChoice(main, null)) + open.map { CardAccountChoice(it.uuid, it.name) },
                selected = saved, saved = saved, isInUse = editingId != null,
                nextDue = editingId?.let { wallets.firstOpenStatement(it)?.second },
            )
        }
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

    fun edit(change: (CardForm) -> CardForm) = _form.update(change)

    /** Returns false and turns the errors on when the form is not complete. */
    fun save(onSaved: () -> Unit) {
        val f = _form.value
        if (!f.isValid) {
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
        viewModelScope.launch {
            val id = cards.save(card)
            // New days reshape the cycles still ahead, as AddCreditCardViewModel does on iOS.
            if (daysChanged) finance.applyCardCycleChange(id)
            _account.value?.takeIf { it.selected != it.saved }?.let { wallets?.setCardAccount(id, it.selected, isNew = !it.isInUse) }
            onSaved()
        }
    }
}
