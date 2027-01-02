package com.arthurrios.finova.ui.navigation

import android.content.Context
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.lifecycle.viewmodel.compose.viewModel
import androidx.lifecycle.viewmodel.initializer
import androidx.lifecycle.viewmodel.viewModelFactory
import androidx.navigation.NavGraphBuilder
import androidx.navigation.NavHostController
import androidx.navigation.compose.composable
import com.arthurrios.finova.appContainer
import com.arthurrios.finova.domain.purchases.PaidFeature
import kotlinx.coroutines.launch
import com.arthurrios.finova.ui.dashboard.displayName
import com.arthurrios.finova.ui.budgetstab.BudgetsTabScreen
import com.arthurrios.finova.ui.budgetstab.BudgetsTabViewModel
import com.arthurrios.finova.ui.history.BudgetHistoryScreen
import com.arthurrios.finova.ui.history.BudgetHistoryViewModel
import com.arthurrios.finova.ui.wallets.CurrencyBudgetScreen
import com.arthurrios.finova.ui.wallets.WalletAccountScreen
import com.arthurrios.finova.ui.wallets.WalletEntryDetailsScreen
import com.arthurrios.finova.ui.wallets.WalletFormSheet
import com.arthurrios.finova.ui.wallets.WalletsScreen
import com.arthurrios.finova.ui.wallets.WalletsViewModel

@Composable
internal fun walletsViewModel(appContext: Context): WalletsViewModel = viewModel(
    // One per space: a group's wallets add up with the group's own main account.
    key = "wallets-${appContext.appContainer.activeSpace().space.collectAsState().value.groupId.orEmpty()}",
    factory = viewModelFactory {
        initializer {
            val container = appContext.appContainer
            WalletsViewModel(
                service = container.wallets,
                repository = container.financeRepository(),
                fx = container.fx,
                settings = container.settings,
                // Money sent to a wallet lowers the main follows-income (Q4 = b): read it again.
                afterWrite = { container.followIncome.recompute(container.financeRepository()) },
                allocations = container.allocationRepository(),
                accounts = container.accountPrefs,
                planWriter = container.allWalletsPlanWriter(),
            )
        }
    },
)

/** A plan's currency and name ("US$", "Nubank"). Null until read. */
@Composable
private fun planOf(appContext: Context, key: String): Pair<String, String>? {
    val service = appContext.appContainer.wallets
    val uuid = com.arthurrios.finova.domain.wallet.PlanKey.walletUuid(key) ?: return key to key
    val plan by androidx.compose.runtime.produceState<Pair<String, String>?>(null, key) {
        value = service.wallet(uuid)?.let { it.currency to it.name } ?: (service.mainCurrency to service.mainCurrency)
    }
    return plan
}

/** The Budgets and Wallets tabs and the wallet screens (2.0). */
fun NavGraphBuilder.walletRoutes(navController: NavHostController, appContext: Context, selectTab: (FinovaTab) -> Unit,
    /** The form of a new income or expense, filled in with a wallet. */
    onAdd: (wallet: String, type: com.arthurrios.finova.domain.model.TransactionType) -> Unit,
) {
    composable(Routes.BUDGETS_TAB) {
        val viewModel: BudgetsTabViewModel = viewModel(
            factory = viewModelFactory {
                initializer {
                    val container = appContext.appContainer
                    BudgetsTabViewModel(
                        wallets = container.wallets,
                        repository = container.financeRepository(),
                        allocations = container.allocationRepository(),
                        fx = container.fx,
                        settings = container.settings,
                        prefs = appContext.getSharedPreferences("finova_wallets", Context.MODE_PRIVATE),
                        uid = container.currentUid(),
                        allCurrencies = { tapped ->
                            val entitlements = container.entitlements
                            if (tapped) entitlements.requirePlus(PaidFeature.ALL_CURRENCY_BUDGETS, entitlements.canUseAllCurrencyBudgets)
                            else entitlements.canUseAllCurrencyBudgets
                        },
                        views = { container.wallets.wallets().let { open -> container.accountPrefs.views(container.spaceNow().groupId).filter { it.isShown(open) } } },
                    )
                }
            }
        )
        var splitting by remember { mutableStateOf<Pair<java.time.YearMonth, String?>?>(null) }
        val budgetsLock = com.arthurrios.finova.ui.groups.rememberGroupLock(
            com.arthurrios.finova.domain.groups.GroupAction.Create(com.arthurrios.finova.domain.groups.GroupDataKind.BUDGETS),
        )
        splitting?.let { (month, view) -> com.arthurrios.finova.ui.wallets.SplitSheet(walletsViewModel(appContext), month, null, view = view) { splitting = null } }
        BudgetsTabScreen(
            viewModel,
            onSplitTotal = { month, view -> if (com.arthurrios.finova.ui.groups.GroupLocks.ensure(budgetsLock)) splitting = month to view },
            onManageWallets = { selectTab(FinovaTab.Wallets) },
            onOpenMainSettings = { navController.navigate(Routes.budgets(null)) },
            onOpenWalletSettings = { navController.navigate(Routes.walletBudgets(it)) },
            currencyContent = { code -> CurrencyHistory(viewModel, code, navController, appContext) },
        )
    }
    composable(Routes.WALLETS) {
        val viewModel = walletsViewModel(appContext)
        var creating by remember { mutableStateOf(false) }
        val scope = androidx.compose.runtime.rememberCoroutineScope()
        WalletsScreen(
            viewModel,
            onOpenMain = { selectTab(FinovaTab.Home) },
            onOpenWallet = { navController.navigate(Routes.wallet(it)) },
            onOpenLinked = { id, uid -> navController.navigate(Routes.linkedAccount(id, uid)) },
            onTogether = { navController.navigate(Routes.familyTogether(it)) },
            onNewWallet = {
                // Subscriptions (2.0): extra wallets are Plus only.
                val entitlements = appContext.appContainer.entitlements
                scope.launch {
                    val open = appContext.appContainer.wallets.wallets(false).size
                    if (entitlements.requirePlus(PaidFeature.EXTRA_WALLET, entitlements.canCreateWallet(open))) creating = true
                }
            },
        )
        if (creating) WalletFormSheet(viewModel, null, onDismiss = { creating = false }, onCreated = { navController.navigate(Routes.wallet(it)) })
    }
    composable(Routes.WALLET) { entry ->
        val uuid = entry.arguments?.getString("uuid").orEmpty()
        WalletAccountScreen(
            walletsViewModel(appContext),
            uuid,
            onBack = { navController.popBackStack() },
            onOpenBudget = { navController.navigate(Routes.walletBudget(it)) },
            onOpenEntry = { navController.navigate(Routes.walletEntry(it)) },
            onAdd = { onAdd(uuid, it) },
        )
    }
    composable(Routes.WALLET_ENTRY) { entry ->
        val uuid = entry.arguments?.getString("uuid").orEmpty()
        val service = appContext.appContainer.wallets
        // Like iOS WalletNavigator.showEntry: an income or expense made in the wallet opens the main
        // Transaction Details screen in the wallet's currency; transfers and adjustments keep their
        // own screen (two legs, costs).
        val plain by androidx.compose.runtime.produceState<Boolean?>(null, uuid) {
            val e = service.entry(uuid)
            value = e != null && e.transferUuid == null && e.splitOfTransactionId == null &&
                (e.kind == com.arthurrios.finova.domain.wallet.WalletEntryKind.Income || e.kind == com.arthurrios.finova.domain.wallet.WalletEntryKind.Expense)
        }
        when (plain) {
            null -> Unit
            true -> {
                val details: com.arthurrios.finova.ui.details.TransactionDetailsViewModel = viewModel(
                    key = "wallet-entry-$uuid",
                    factory = viewModelFactory {
                        initializer {
                            val container = appContext.appContainer
                            com.arthurrios.finova.ui.details.TransactionDetailsViewModel(
                                container.financeRepository(), container.settings, 0L, container.cardRepository(),
                                wallet = com.arthurrios.finova.ui.details.WalletDetailsSource(
                                    container.wallets, uuid, categoryName = { it.displayName(appContext) },
                                ),
                            )
                        }
                    },
                )
                com.arthurrios.finova.ui.details.TransactionDetailsScreen(
                    details,
                    onBack = { navController.popBackStack() },
                    onOpenTransaction = { id -> details.walletEntryUuid(id)?.let { navController.navigate(Routes.walletEntry(it)) } },
                )
            }
            false -> WalletEntryDetailsScreen(
                walletsViewModel(appContext),
                uuid,
                onBack = { navController.popBackStack() },
                onOpenTransaction = { navController.navigate(Routes.details(it)) },
            )
        }
    }
    composable(Routes.WALLET_ALLOCATION) { entry ->
        val code = entry.arguments?.getString("currency").orEmpty()
        val key = entry.arguments?.getString("category").orEmpty()
        val packed = entry.arguments?.getString("month")?.toIntOrNull() ?: 0
        val category = com.arthurrios.finova.domain.model.TransactionCategory.fromKey(key)
        val month = java.time.YearMonth.of(packed / 100, (packed % 100).coerceIn(1, 12))
        val money = planOf(appContext, code)?.first ?: return@composable
        val details: com.arthurrios.finova.ui.allocation.AllocationDetailsViewModel = viewModel(
            key = "wallet-allocation-$code-$key-$packed",
            factory = viewModelFactory {
                initializer {
                    val container = appContext.appContainer
                    com.arthurrios.finova.ui.allocation.AllocationDetailsViewModel(
                        container.financeRepository(), container.allocationRepository(), container.settings, category, month,
                        wallet = com.arthurrios.finova.ui.allocation.WalletAllocationSource(
                            container.wallets, money, category, month, categoryName = { it.displayName(appContext) }, planKey = code,
                        ),
                    )
                }
            },
        )
        com.arthurrios.finova.ui.allocation.AllocationDetailsScreen(
            details,
            onBack = { navController.popBackStack() },
            onOpenTransaction = { id -> details.walletEntryUuid(id)?.let { navController.navigate(Routes.walletEntry(it)) } },
        )
    }
    composable(Routes.WALLET_BUDGETS) { entry ->
        val code = entry.arguments?.getString("currency").orEmpty()
        val money = planOf(appContext, code)?.first ?: return@composable
        val budgets: com.arthurrios.finova.ui.budgets.BudgetsViewModel = viewModel(
            key = "wallet-budgets-$code",
            factory = viewModelFactory {
                initializer {
                    val container = appContext.appContainer
                    com.arthurrios.finova.ui.budgets.BudgetsViewModel(
                        com.arthurrios.finova.ui.budgets.WalletBudgetsSource(code, container.wallets, currencyCode = money),
                        container.settings,
                        initialMonth = null,
                    )
                }
            },
        )
        com.arthurrios.finova.ui.budgets.BudgetsScreen(budgets, onBack = { navController.popBackStack() }, onManageTags = { navController.navigate(Routes.TAGS) })
    }
    composable(Routes.WALLET_BUDGET) { entry ->
        val code = entry.arguments?.getString("currency").orEmpty()
        val (money, name) = planOf(appContext, code) ?: return@composable
        CurrencyBudgetScreen(
            walletsViewModel(appContext),
            money,
            planKey = code, planName = name,
            onBack = { navController.popBackStack() },
            onOpenAllocation = { month, category -> navController.navigate(Routes.walletAllocation(code, month, category)) },
        )
    }
}

/** One currency inside the Budgets tab: the budget history, embedded (the tab draws the header). */
@Composable
private fun CurrencyHistory(tab: BudgetsTabViewModel, code: String, navController: NavHostController, appContext: Context) {
    val isMain = code == tab.wallets.mainCurrency
    // A key may be the main-currency wallets ("BRL+wallets"): read their plain currency.
    val plan = com.arthurrios.finova.domain.wallet.BudgetKey.currency(code)
    val currency = tab.state.collectAsState().value.currency(code)
    val history: BudgetHistoryViewModel = viewModel(
        key = "history-$code",
        factory = viewModelFactory {
            initializer {
                val container = appContext.appContainer
                BudgetHistoryViewModel(
                    container.financeRepository(), container.allocationRepository(), container.settings, container.currentUid(),
                    source = if (isMain) null else tab.walletSource(plan),
                    currencyCode = currency,
                )
            }
        },
    )
    BudgetHistoryScreen(
        history,
        onBack = {},
        onOpenTransaction = { id ->
            if (id > 0) navController.navigate(Routes.details(id))
            else tab.entryUuid(plan, id)?.let { navController.navigate(Routes.walletEntry(it)) }
        },
        embedded = true,
    )
}
