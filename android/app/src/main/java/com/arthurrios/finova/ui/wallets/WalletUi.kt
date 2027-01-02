package com.arthurrios.finova.ui.wallets

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.produceState
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.res.stringResource
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.foundation.BorderStroke
import com.arthurrios.finova.R
import com.arthurrios.finova.domain.fx.FxCurrency
import com.arthurrios.finova.domain.model.TransactionCategory
import com.arthurrios.finova.domain.model.TransactionType
import com.arthurrios.finova.domain.wallet.Wallet
import com.arthurrios.finova.domain.wallet.WalletEntry
import com.arthurrios.finova.domain.wallet.WalletEntryKind
import com.arthurrios.finova.domain.wallet.WalletMath
import com.arthurrios.finova.ui.dashboard.displayName
import com.arthurrios.finova.ui.dashboard.icon
import com.arthurrios.finova.ui.format.HiddenValue
import com.arthurrios.finova.ui.fx.FxFormat
import com.arthurrios.finova.ui.theme.CornerRadius
import com.arthurrios.finova.ui.theme.FinovaColors
import com.arthurrios.finova.ui.theme.FinovaType
import com.arthurrios.finova.ui.theme.Spacing
import java.math.BigDecimal
import java.text.NumberFormat
import java.time.LocalDate
import java.time.YearMonth
import java.time.format.DateTimeFormatter
import java.time.format.TextStyle
import java.util.Locale

/** Text helpers for the wallet screens. Port of WalletText (WalletUI.swift). */
object WalletText {
    fun money(amount: Long, currency: String, hidden: Boolean = false): String =
        if (hidden) HiddenValue else FxFormat.amount(amount, currency)

    /** "+US$ 10,00" / "−US$ 10,00". */
    fun signed(amount: Long, currency: String, hidden: Boolean = false): String =
        if (hidden) HiddenValue else (if (amount < 0) "−" else "+") + FxFormat.amount(kotlin.math.abs(amount), currency)

    /** "5,6000": a rate with four decimals in the phone's number style. */
    fun rate(rateMicros: Long): String = NumberFormat.getNumberInstance(Locale.getDefault()).apply {
        minimumFractionDigits = 4
        maximumFractionDigits = 4
    }.format(BigDecimal.valueOf(rateMicros, 6))

    /** "Dec 15"; another year adds it ("Dec 15, 2029"), so a far repeat month never looks current. */
    fun shortDate(date: LocalDate, today: LocalDate = LocalDate.now()): String {
        val en = Locale.getDefault().language == "en"
        val pattern = when {
            date.year == today.year -> if (en) "MMM d" else "d MMM"
            else -> if (en) "MMM d, yyyy" else "d MMM yyyy"
        }
        return date.format(DateTimeFormatter.ofPattern(pattern, Locale.getDefault())).replace(".", "")
    }

    fun monthShort(month: YearMonth): String =
        month.month.getDisplayName(TextStyle.SHORT, Locale.getDefault()).replace(".", "")

    fun currencyName(code: String): String =
        runCatching { java.util.Currency.getInstance(code).getDisplayName(Locale.getDefault()) }.getOrDefault(code)
            .replaceFirstChar { it.titlecase(Locale.getDefault()) }

    fun category(key: String?, isIncome: Boolean): TransactionCategory = WalletMath.category(key, isIncome)

    /** Typed text (digits) → minor units in [currency], for the percent and rate fields. */
    fun digits(currency: String): Int = FxCurrency.digits(currency)
}

/** The main account's name: the one the person gave it, or "Main". */
@Composable
fun mainAccountName(): String = mainAccountNameOrNull() ?: stringResource(R.string.wallet_balances_main)

/** The wallet each card belongs to, by the card's id. Empty while only one wallet can hold a card: there is nothing to tell apart. */
@Composable
fun rememberCardWallets(): Map<Long, String> {
    val container = (LocalContext.current.applicationContext as? com.arthurrios.finova.FinovaApplication)?.container ?: return emptyMap()
    val changes by container.wallets.changes.collectAsState()
    val main = mainAccountName()
    val owners by produceState(emptyMap<Long, String>(), changes, main) {
        value = runCatching {
            val names = container.wallets.cardWallets().associate { it.uuid to it.name }
            if (names.isEmpty()) emptyMap() else container.wallets.cardAccounts().mapValues { (_, account) -> names[account] ?: main }
        }.getOrDefault(emptyMap())
    }
    return owners
}

/** The wallet whose balance a card's statement leaves. Null: not asked with one wallet, or that wallet is gone. */
@Composable
fun rememberStatementWallet(statement: com.arthurrios.finova.domain.model.CreditCardStatement?): String? {
    val container = (LocalContext.current.applicationContext as? com.arthurrios.finova.FinovaApplication)?.container ?: return null
    val changes by container.wallets.changes.collectAsState()
    val main = mainAccountName()
    val name by produceState<String?>(null, statement?.id, changes, main) {
        value = if (statement == null) null else runCatching {
            val service = container.wallets
            val account = if (service.cardWallets().isEmpty()) null else service.statementAccount(statement.creditCardId, java.time.YearMonth.from(statement.closingDate))
            account?.let { service.wallet(it)?.name ?: main }
        }.getOrNull()
    }
    return name
}

/** Null: the person gave it no name. */
@Composable
fun mainAccountNameOrNull(): String? {
    val container = (LocalContext.current.applicationContext as? com.arthurrios.finova.FinovaApplication)?.container ?: return null
    val space by container.activeSpace().space.collectAsState()
    val changes by container.wallets.changes.collectAsState()
    val name by produceState<String?>(MainNames[space.groupId], space.groupId, changes) {
        value = runCatching { container.accountPrefs.mainName(space.groupId) }.getOrNull().also { MainNames[space.groupId] = it }
    }
    return name
}

/** The last name read per space, so a screen doesn't open with "Main" and then change. */
private val MainNames = object {
    private val names = java.util.concurrent.ConcurrentHashMap<String, String>()
    operator fun get(group: String?) = names[group.orEmpty()]
    operator fun set(group: String?, name: String?) { if (name == null) names.remove(group.orEmpty()) else names[group.orEmpty()] = name }
}

/** "From Nubank", "To Main". */
@Composable
internal fun transferTitle(isIn: Boolean, other: Wallet?): String =
    transferTitle(LocalContext.current, isIn, other?.name ?: mainAccountNameOrNull())

/** [name]: the account on the other side. Null: the main one, without a name of its own. */
private fun transferTitle(context: android.content.Context, isIn: Boolean, name: String?): String =
    if (name == null) context.getString(if (isIn) R.string.wallet_entry_from_main else R.string.wallet_entry_to_main)
    else context.getString(if (isIn) R.string.wallet_leg_from else R.string.wallet_leg_to, name)

private val WalletEntry.isTransferLeg: Boolean get() = kind == WalletEntryKind.TransferIn || kind == WalletEntryKind.TransferOut

/** [other]: the wallet on the other side of a transfer. Null: the main account. */
@Composable
fun walletEntryTitle(entry: WalletEntry, other: Wallet? = null): String =
    walletEntryTitle(LocalContext.current, entry, other, if (entry.isTransferLeg && other == null) mainAccountNameOrNull() else null)

/** [mainName]: the name the person gave the main account, if any. */
fun walletEntryTitle(context: android.content.Context, entry: WalletEntry, other: Wallet?, mainName: String?): String = when (entry.kind) {
    WalletEntryKind.TransferIn, WalletEntryKind.TransferOut -> transferTitle(context, entry.kind == WalletEntryKind.TransferIn, other?.name ?: mainName)
    WalletEntryKind.Adjustment -> context.getString(R.string.wallet_entry_adjustment)
    else -> entry.title?.takeIf { it.isNotBlank() }
        ?.let { if (entry.card?.kind == com.arthurrios.finova.domain.wallet.CardEntry.Kind.Statement) context.getString(R.string.credit_card_statement_title, it) else it }
        ?: WalletText.category(entry.category, entry.kind == WalletEntryKind.Income).displayName(context)
}

/** A white card with the iOS corner radius (WalletViews.card). */
@Composable
fun WalletCard(modifier: Modifier = Modifier, spacing: androidx.compose.ui.unit.Dp = Spacing.S3, content: @Composable ColumnScope.() -> Unit) {
    Column(
        modifier
            .fillMaxWidth()
            .clip(RoundedCornerShape(CornerRadius.ExtraLarge))
            .background(FinovaColors.Gray100)
            .padding(Spacing.S4),
        verticalArrangement = Arrangement.spacedBy(spacing),
        content = content,
    )
}

/** A titled list in a card: "ENTRIES 3", then the rows with thin lines between. */
@Composable
fun WalletListCard(title: String, count: Int?, modifier: Modifier = Modifier, rows: @Composable ColumnScope.() -> Unit) {
    Column(
        modifier
            .fillMaxWidth()
            .clip(RoundedCornerShape(CornerRadius.ExtraLarge))
            .background(FinovaColors.Gray100),
    ) {
        Row(Modifier.padding(start = Spacing.S4, end = Spacing.S4, top = Spacing.S4, bottom = Spacing.S2), verticalAlignment = Alignment.CenterVertically) {
            Text(title.uppercase(), style = FinovaType.TitleXS, color = FinovaColors.Gray500, modifier = Modifier.weight(1f))
            if (count != null) Text(count.toString(), style = FinovaType.TitleXS, color = FinovaColors.Gray500)
        }
        rows()
    }
}

@Composable
fun WalletRow(
    title: String,
    subtitle: String?,
    amount: String?,
    modifier: Modifier = Modifier,
    iconText: String? = null,
    iconRes: Int? = null,
    amountColor: Color = FinovaColors.Gray700,
    chevron: Boolean = false,
    background: Color = Color.Transparent,
    indent: Boolean = false,
    onClick: (() -> Unit)? = null,
) {
    Column(modifier.background(background)) {
        HorizontalDivider(color = FinovaColors.Gray200)
        Row(
            Modifier
                .fillMaxWidth()
                .then(if (onClick != null) Modifier.clickable(onClick = onClick) else Modifier)
                .padding(start = if (indent) Spacing.S10 else Spacing.S4, end = Spacing.S4, top = Spacing.S3, bottom = Spacing.S3),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            if (iconText != null || iconRes != null) {
                Box(
                    Modifier.size(36.dp).clip(CircleShape).background(FinovaColors.Gray200),
                    contentAlignment = Alignment.Center,
                ) {
                    if (iconRes != null) Icon(painterResource(iconRes), null, tint = FinovaColors.MainMagenta, modifier = Modifier.size(18.dp))
                    else Text(iconText.orEmpty(), style = FinovaType.TitleXS, color = FinovaColors.MainMagenta, maxLines = 1)
                }
                Spacer(Modifier.width(Spacing.S3))
            }
            Column(Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                Text(title, style = FinovaType.TextSMBold, color = FinovaColors.Gray700, maxLines = 1, overflow = TextOverflow.Ellipsis)
                if (!subtitle.isNullOrBlank()) Text(subtitle, style = FinovaType.TextXS, color = FinovaColors.Gray500, maxLines = 2, overflow = TextOverflow.Ellipsis)
            }
            if (amount != null) {
                Spacer(Modifier.width(Spacing.S2))
                Text(amount, style = FinovaType.TextSMBold, color = amountColor, maxLines = 1)
            }
            if (chevron) {
                Spacer(Modifier.width(Spacing.S2))
                Icon(painterResource(R.drawable.ic_chevron_right), null, tint = FinovaColors.Gray400, modifier = Modifier.size(12.dp))
            }
        }
    }
}

/** An entry row of a wallet list: icon, title, date and detail, signed amount. */
@Composable
fun WalletEntryRow(entry: WalletEntry, currency: String, mainCurrency: String, hidden: Boolean, other: Wallet? = null, onClick: () -> Unit) {
    var subtitle = WalletText.shortDate(entry.date)
    val isIncome = entry.kind == WalletEntryKind.Income
    when (entry.kind) {
        WalletEntryKind.TransferIn, WalletEntryKind.TransferOut -> {
            val counter = entry.counterAmountMinor
            val rate = entry.rateMicros
            if (counter != null && rate != null && !hidden && entry.counterCurrency in listOf(null, mainCurrency)) {
                subtitle += " · " + stringResource(
                    if (entry.kind == WalletEntryKind.TransferIn) R.string.wallet_entry_sent_detail else R.string.wallet_entry_received_detail,
                    WalletText.money(counter, mainCurrency), WalletText.rate(rate),
                )
            }
        }
        WalletEntryKind.Income, WalletEntryKind.Expense -> {
            val category = WalletText.category(entry.category, isIncome)
            if (!entry.title.isNullOrBlank()) subtitle += " · " + category.displayName()
            if (isIncome) subtitle += " · " + stringResource(R.string.wallet_entry_received_in_wallet)
            entry.series?.let { s ->
                if (s.installmentNumber != null && s.totalInstallments != null) subtitle += " · ${s.installmentNumber}/${s.totalInstallments}"
            }
        }
        WalletEntryKind.Adjustment -> Unit
    }
    val icon = when (entry.kind) {
        WalletEntryKind.TransferIn -> R.drawable.ic_arrow_down
        WalletEntryKind.TransferOut -> R.drawable.ic_arrow_up
        WalletEntryKind.Adjustment -> null
        else -> WalletText.category(entry.category, isIncome).icon(if (isIncome) TransactionType.Income else TransactionType.Expense)
    }
    val color = when (entry.kind) {
        WalletEntryKind.Income -> FinovaColors.MainGreen
        WalletEntryKind.Expense -> FinovaColors.MainRed
        else -> FinovaColors.Gray700
    }
    WalletRow(
        title = walletEntryTitle(entry, other),
        subtitle = subtitle,
        amount = WalletText.signed(entry.signedAmount, currency, hidden),
        iconRes = icon,
        iconText = if (icon == null) FxFormat.symbol(currency) else null,
        amountColor = color,
        chevron = true,
        onClick = onClick,
    )
}

/** The outlined button iOS calls "ghost" (WalletViews.ghostButton). */
@Composable
fun WalletGhostButton(text: String, onClick: () -> Unit, modifier: Modifier = Modifier, locked: Boolean = false) {
    OutlinedButton(
        onClick = onClick,
        shape = RoundedCornerShape(CornerRadius.Large),
        border = BorderStroke(1.dp, FinovaColors.Gray300),
        colors = ButtonDefaults.outlinedButtonColors(containerColor = FinovaColors.Gray100, contentColor = FinovaColors.Gray700),
        modifier = modifier.fillMaxWidth().height(Spacing.ButtonHeight),
    ) {
        // Family groups: a lock before the label; the button stays enabled, a tap explains.
        if (locked) {
            com.arthurrios.finova.ui.groups.GroupLockIcon()
            androidx.compose.foundation.layout.Spacer(Modifier.width(6.dp))
        }
        Text(text, style = FinovaType.ButtonSM, maxLines = 1)
    }
}

/** Used against budget, green under, red over (WalletViews.progress). */
@Composable
fun WalletProgress(used: Long, total: Long) {
    val fraction = if (total <= 0) 0f else (used.toFloat() / total).coerceIn(0f, 1f)
    LinearProgressIndicator(
        progress = { fraction },
        color = if (total > 0 && used > total) FinovaColors.MainRed else FinovaColors.MainMagenta,
        trackColor = FinovaColors.Gray200,
        drawStopIndicator = {},
        modifier = Modifier.fillMaxWidth().height(6.dp).clip(RoundedCornerShape(3.dp)),
    )
}

@Composable
fun WalletCaption(text: String, color: Color = FinovaColors.Gray500) {
    Text(text.uppercase(), style = FinovaType.TitleXS, color = color)
}

/** The red outlined delete button of the wallet screens. */
@Composable
fun WalletDangerButton(text: String, onClick: () -> Unit, modifier: Modifier = Modifier) {
    OutlinedButton(
        onClick = onClick,
        shape = RoundedCornerShape(CornerRadius.Large),
        border = BorderStroke(1.dp, FinovaColors.MainRed),
        colors = ButtonDefaults.outlinedButtonColors(contentColor = FinovaColors.MainRed),
        modifier = modifier.fillMaxWidth().height(Spacing.ButtonHeight),
    ) { Text(text, style = FinovaType.ButtonSM, maxLines = 1) }
}
