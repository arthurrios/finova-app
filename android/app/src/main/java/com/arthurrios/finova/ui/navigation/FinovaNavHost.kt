package com.arthurrios.finova.ui.navigation

import androidx.compose.foundation.layout.ime
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.saveable.rememberSaveable
import com.arthurrios.finova.domain.coachmarks.CoachMarkGuideId
import com.arthurrios.finova.domain.wallet.AllWallets
import kotlinx.coroutines.launch
import androidx.compose.animation.EnterTransition
import androidx.compose.animation.ExitTransition
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.foundation.layout.consumeWindowInsets
import androidx.compose.foundation.layout.navigationBars
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.stringResource
import androidx.lifecycle.viewmodel.compose.viewModel
import androidx.lifecycle.viewmodel.initializer
import androidx.lifecycle.viewmodel.viewModelFactory
import androidx.navigation.NavType
import androidx.navigation.compose.NavHost
import androidx.navigation.navArgument
import com.arthurrios.finova.ui.budgets.BudgetsScreen
import com.arthurrios.finova.ui.cards.AddCreditCardScreen
import com.arthurrios.finova.ui.profile.ProfileScreen
import com.arthurrios.finova.ui.profile.ProfileViewModel
import com.arthurrios.finova.ui.early.EarlyPaymentScreen
import com.arthurrios.finova.ui.early.EarlyPaymentViewModel
import com.arthurrios.finova.ui.statement.StatementDetailsScreen
import com.arthurrios.finova.ui.statement.StatementPaymentScreen
import com.arthurrios.finova.ui.statement.StatementPaymentViewModel
import com.arthurrios.finova.ui.statement.StatementDetailsViewModel
import com.arthurrios.finova.ui.cards.AddCreditCardViewModel
import com.arthurrios.finova.ui.cards.CreditCardsScreen
import com.arthurrios.finova.ui.cards.CreditCardsViewModel
import com.arthurrios.finova.ui.details.TransactionDetailsScreen
import com.arthurrios.finova.ui.details.TransactionDetailsViewModel
import com.arthurrios.finova.ui.budgets.BudgetsViewModel
import androidx.navigation.compose.composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.navigation.compose.currentBackStackEntryAsState
import androidx.navigation.compose.rememberNavController
import com.arthurrios.finova.R
import com.arthurrios.finova.ui.dashboard.displayName
import com.arthurrios.finova.auth.AuthRepository
import com.arthurrios.finova.data.UserSettingsStore
import com.arthurrios.finova.security.Biometrics
import com.arthurrios.finova.ui.dashboard.DashboardViewModel
import com.arthurrios.finova.appContainer
import androidx.compose.runtime.getValue
import androidx.compose.runtime.setValue
import androidx.compose.ui.graphics.asImageBitmap
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import com.arthurrios.finova.ui.dashboard.DashboardScreen
import com.arthurrios.finova.ui.login.LoginRoute
import com.arthurrios.finova.ui.login.LoginViewModel
import com.arthurrios.finova.ui.register.RegisterRoute
import com.arthurrios.finova.ui.register.RegisterViewModel
import com.arthurrios.finova.ui.splash.SplashRoute
import com.arthurrios.finova.ui.splash.SplashViewModel
import com.arthurrios.finova.ui.theme.FinovaColors
import com.arthurrios.finova.ui.theme.FinovaType
import com.arthurrios.finova.ui.theme.Spacing

/** Routes. Port of AppFlowController.swift. */
object Routes {
    const val SPLASH = "splash"
    const val LOGIN = "login"
    const val REGISTER = "register"
    const val DASHBOARD = "dashboard"
    const val BUDGETS = "budgets?month={month}"
    const val DETAILS = "details/{id}"
    fun details(id: Long) = "details/$id"
    const val CARDS = "cards"
    const val CARD_PURCHASES = "cards/{id}/purchases"
    fun cardPurchases(id: Long) = "cards/$id/purchases"
    const val PROFILE = "profile"
    const val SETTINGS = "settings"
    const val CATEGORIES = "categories"
    const val GUIDES = "settings/guides"
    const val BACKUPS = "settings/backups"
    const val SYNC = "settings/sync"
    const val GROUPS = "settings/groups"
    const val GROUP_CREATE = "groups/create"
    const val GROUP = "group/{id}"
    fun group(id: String) = "group/$id"
    const val GROUP_MEMBER = "group/{id}/member/{uid}"
    fun groupMember(id: String, uid: String) = "group/$id/member/$uid"
    const val LINKED_ACCOUNT = "group/{id}/linked/{uid}"
    fun linkedAccount(id: String, uid: String) = "group/$id/linked/$uid"
    const val FAMILY_TOGETHER = "group/{id}/together"
    fun familyTogether(id: String) = "group/$id/together"
    const val GROUP_ACCESS = "group/{id}/access/{uid}"
    fun groupAccess(id: String, uid: String) = "group/$id/access/$uid"
    const val GROUP_JOIN = "groups/join"
    const val NOTIFICATION_SETTINGS = "settings/notifications"
    const val NOTIFICATIONS = "notifications"
    const val EARLY = "early/{id}"
    fun early(id: Long) = "early/$id"
    const val STATEMENT = "statement/{id}"
    fun statement(id: Long) = "statement/$id"
    const val PAY_STATEMENT = "statement/{id}/pay"
    fun payStatement(id: Long) = "statement/$id/pay"
    /** Add when id is 0, edit otherwise. */
    const val CARD_FORM = "cards/form?id={id}"
    fun cardForm(id: Long = 0) = "cards/form?id=$id"
    const val TAGS = "tags"
    const val TAG_EDIT = "tags/{id}"
    fun tagEdit(id: String) = "tags/$id"
    const val TAG_CATEGORIES = "tags/{id}/categories"
    fun tagCategories(id: String) = "tags/$id/categories"
    /** A category's allocation (or unallocated spending) in a month; month is yyyyMM. */
    const val ALLOCATION = "allocation/{category}/{month}"
    fun allocation(month: java.time.YearMonth, category: com.arthurrios.finova.domain.model.TransactionCategory) =
        "allocation/${category.key}/${month.year * 100 + month.monthValue}"
    /** The budget history: [category] empty for the whole month; month is yyyyMM, 0 for this month. */
    const val HISTORY = "history?category={category}&month={month}"
    fun history(month: java.time.YearMonth?, category: com.arthurrios.finova.domain.model.TransactionCategory? = null) =
        "history?category=${category?.key.orEmpty()}&month=" + (month?.let { it.year * 100 + it.monthValue } ?: 0)
    /** Statement import: the history (and file picker), then the column check and the review. */
    const val IMPORT = "import"
    const val IMPORT_MAPPING = "import/mapping"
    const val IMPORT_REVIEW = "import/review"
    fun budgets(month: java.time.YearMonth?) = "budgets?month=" + (month?.let { it.year * 100 + it.monthValue } ?: 0)
    /** 2.0 tabs and wallet screens. */
    const val BUDGETS_TAB = "budgetsTab"
    const val WALLETS = "wallets"
    const val WALLET = "wallet/{uuid}"
    fun wallet(uuid: String) = "wallet/$uuid"
    const val WALLET_ENTRY = "wallet/entry/{uuid}"
    /** A row of a wallet's card is a row of the main ledger: it opens there, as the main list opens it. */
    fun walletEntry(uuid: String): String {
        val card = com.arthurrios.finova.domain.wallet.WalletCards.rowId(uuid) ?: return "wallet/entry/$uuid"
        return if (card < 0) statement(com.arthurrios.finova.domain.card.StatementBook.statementOf(card)) else details(card)
    }
    const val WALLET_BUDGET = "wallet/budget/{currency}"
    /** A wallet currency's budgets on the main Budgets screen (iOS WalletNavigator.showBudget). */
    const val WALLET_BUDGETS = "wallet/budgets/{currency}"
    fun walletBudgets(key: String) = "wallet/budgets/${android.net.Uri.encode(key)}"
    /** A wallet currency's plan for one category, on the main Allocation Details screen. */
    const val WALLET_ALLOCATION = "wallet/allocation/{currency}/{category}/{month}"
    fun walletAllocation(key: String, month: java.time.YearMonth, category: com.arthurrios.finova.domain.model.TransactionCategory) =
        "wallet/allocation/${android.net.Uri.encode(key)}/${category.key}/${month.year * 100 + month.monthValue}"
    /** [key]: a currency's shared plan, or one wallet's own (`PlanKey`). */
    fun walletBudget(key: String) = "wallet/budget/${android.net.Uri.encode(key)}"
}

@Composable
fun FinovaNavHost(
    startRoute: String? = null,
    notificationTarget: String? = null,
    onNotificationTargetOpened: () -> Unit = {},
    /** A family group invite link the app was opened with (plan step 8). */
    joinLink: String? = null,
    onJoinLinkOpened: () -> Unit = {},
    /** A tapped family group alert opens its group. */
    groupToOpen: String? = null,
    onGroupOpened: () -> Unit = {},
) {
    val navController = rememberNavController()
    val appContext = LocalContext.current.applicationContext
    val currentEntry by navController.currentBackStackEntryAsState()
    // A tapped notification opens its transaction or statement, on top of the dashboard, once the
    // user is past the splash (and its sign-in and biometric checks), as iOS does.
    LaunchedEffect(notificationTarget, currentEntry) {
        val target = com.arthurrios.finova.domain.notifications.NotificationTarget.decode(notificationTarget) ?: return@LaunchedEffect
        if (runCatching { navController.getBackStackEntry(Routes.DASHBOARD) }.isFailure) return@LaunchedEffect
        // The row is in one space only: a group's bill opens in the group, everything else in Personal.
        appContext.appContainer.activeSpace().switchTo((target as? com.arthurrios.finova.domain.notifications.NotificationTarget.Transaction)?.groupId)
        navController.navigate(target.route())
        onNotificationTargetOpened()
    }
    LaunchedEffect(groupToOpen, currentEntry) {
        val id = groupToOpen ?: return@LaunchedEffect
        if (runCatching { navController.getBackStackEntry(Routes.DASHBOARD) }.isFailure) return@LaunchedEffect
        onGroupOpened()
        // iOS switches the app to the group's space; the group screen opens on top.
        appContext.appContainer.activeSpace().switchTo(id)
        navController.navigate(Routes.group(id))
    }
    com.arthurrios.finova.ui.groups.GroupRefusalDialog()
    com.arthurrios.finova.ui.wallets.SeriesSplitFailedDialog()
    // An invite link opens the join screen once the user is past the splash and signed in.
    var pendingJoinLink by androidx.compose.runtime.saveable.rememberSaveable { androidx.compose.runtime.mutableStateOf<String?>(null) }
    LaunchedEffect(joinLink, currentEntry) {
        if (joinLink == null) return@LaunchedEffect
        if (runCatching { navController.getBackStackEntry(Routes.DASHBOARD) }.isFailure) return@LaunchedEffect
        // Used once, so the same link opens again after the person left the join screen. The same link
        // while that screen shows changes nothing; another link takes its place.
        val showing = currentEntry?.destination?.route == Routes.GROUP_JOIN && joinLink == pendingJoinLink
        pendingJoinLink = joinLink
        onJoinLinkOpened()
        if (!showing) navController.navigate(Routes.GROUP_JOIN) { popUpTo(Routes.GROUP_JOIN) { inclusive = true } }
    }

    // Any screen past the login is the user being in, also one Android restores after the process
    // was stopped: the launch's sync may start now (SyncController.onUnlocked).
    val shownRoute = currentEntry?.destination?.route
    LaunchedEffect(shownRoute) {
        if (shownRoute != null && shownRoute !in setOf(Routes.SPLASH, Routes.LOGIN, Routes.REGISTER)) {
            kotlinx.coroutines.withContext(kotlinx.coroutines.Dispatchers.IO) {
                appContext.appContainer.sync.onUnlocked()
                // Family groups start with the same gate (a cold start opens it here, after onResume).
                runCatching { appContext.appContainer.groups.onAppForeground() }
            }
        }
    }
    val coachMarks = androidx.compose.runtime.remember { appContext.appContainer.coachMarks }
    // The signed-in account was deleted on another device (Drive "deleted" marker): sync already
    // stopped and signed out; show the login. This phone's local data stays.
    val deletedElsewhere by appContext.appContainer.sync.accountDeletedElsewhere.collectAsState()
    LaunchedEffect(deletedElsewhere) {
        if (deletedElsewhere) {
            coachMarks.stop()
            navController.navigate(Routes.LOGIN) { popUpTo(0) { inclusive = true } }
            appContext.appContainer.sync.clearAccountDeletedElsewhere()
        }
    }
    // Family groups: the members' photos, for every list and history of the open group.
    val spaces = appContext.appContainer.activeSpace()
    val openSpace by spaces.space.collectAsStateWithLifecycle()
    val groupChanges by appContext.appContainer.groups.changes.collectAsStateWithLifecycle()
    // A group this person came back to opens by itself, only while the plain dashboard shows: a sheet, a dialog or
    // a menu takes the window's focus, and other forms are screens of their own.
    val hasFocus = androidx.compose.ui.platform.LocalWindowInfo.current.isWindowFocused
    val isTyping = androidx.compose.foundation.layout.WindowInsets.ime.getBottom(androidx.compose.ui.platform.LocalDensity.current) > 0
    LaunchedEffect(groupChanges, shownRoute, hasFocus, isTyping) {
        if (shownRoute == Routes.DASHBOARD && navController.currentDestination?.route == Routes.DASHBOARD && hasFocus && !isTyping) spaces.openWaiting()
    }
    val faces by androidx.compose.runtime.produceState(com.arthurrios.finova.ui.groups.GroupFaces.NONE, openSpace, groupChanges) {
        value = kotlinx.coroutines.withContext(kotlinx.coroutines.Dispatchers.IO) {
            runCatching { appContext.appContainer.groups.faces(openSpace.groupId) }.getOrDefault(com.arthurrios.finova.ui.groups.GroupFaces.NONE)
        }
    }
    androidx.compose.runtime.CompositionLocalProvider(
        com.arthurrios.finova.ui.coachmarks.LocalCoachMarks provides coachMarks,
        com.arthurrios.finova.ui.groups.LocalGroupFaces provides faces,
    ) {
    com.arthurrios.finova.ui.coachmarks.CoachMarkRoot(coachMarks, navController, Routes.DASHBOARD)
    // 2.0: Home, Budgets, +, Wallets and Profile in a tab bar under the tab roots.
    val currentTab = FinovaTab.entries.firstOrNull { it.route == currentEntry?.destination?.route }
    var addRequests by androidx.compose.runtime.saveable.rememberSaveable { androidx.compose.runtime.mutableIntStateOf(0) }
    var transferOverTab by androidx.compose.runtime.saveable.rememberSaveable { androidx.compose.runtime.mutableStateOf(false) }
    var addOverTab by androidx.compose.runtime.saveable.rememberSaveable { androidx.compose.runtime.mutableStateOf(false) }
    // The screen that form opened over, and the wallet and type it starts with when that is a wallet's screen.
    var openedOver by rememberSaveable { mutableStateOf<String?>(null) }
    var addInWallet by rememberSaveable { mutableStateOf<Pair<String, com.arthurrios.finova.domain.model.TransactionType>?>(null) }
    // Family groups (layer 1): the + adds a transaction, so it is locked like the dashboard's.
    val addLock = com.arthurrios.finova.ui.groups.rememberGroupLock(
        com.arthurrios.finova.domain.groups.GroupAction.Create(com.arthurrios.finova.domain.groups.GroupDataKind.TRANSACTIONS),
    )
    // Family groups: someone who sees a part of the group has no whole budget or wallet to open.
    val limitedOwner by androidx.compose.runtime.produceState<String?>(null, openSpace, groupChanges) {
        value = kotlinx.coroutines.withContext(kotlinx.coroutines.Dispatchers.IO) {
            val groups = appContext.appContainer.groups
            val id = openSpace.groupId
            val login = groups.account()
            if (id == null || login == null || !groups.isLimited(id, login)) null
            else groups.local(login).load(id)?.let { com.arthurrios.finova.ui.groups.GroupText.ownerName(it) }.orEmpty()
        }
    }
    var saysPart by androidx.compose.runtime.remember { androidx.compose.runtime.mutableStateOf(false) }
    if (saysPart) com.arthurrios.finova.ui.family.FamilyPartDialog(limitedOwner.orEmpty()) { saysPart = false }
    /** False, with the reason on screen, for a limited person. */
    fun ensureWholeGroup(): Boolean = (limitedOwner == null).also { if (!it) saysPart = true }
    fun selectTab(tab: FinovaTab) {
        if ((tab == FinovaTab.Budgets || tab == FinovaTab.Wallets) && !ensureWholeGroup()) return
        if (tab == FinovaTab.Home) navController.popBackStack(Routes.DASHBOARD, inclusive = false)
        else navController.navigate(tab.route) {
            popUpTo(Routes.DASHBOARD) { saveState = true }
            launchSingleTop = true
            restoreState = true
        }
    }
    Column(Modifier.fillMaxSize()) {
    androidx.compose.foundation.layout.Box(
        Modifier.weight(1f).then(
            if (currentTab != null) Modifier.consumeWindowInsets(androidx.compose.foundation.layout.WindowInsets.navigationBars) else Modifier
        )
    ) {
    NavHost(navController = navController, startDestination = startRoute ?: Routes.SPLASH) {
        composable(
            Routes.SPLASH,
            // The splash animates into login itself, so the switch must not add its own fade.
            exitTransition = { ExitTransition.None },
        ) {
            val viewModel: SplashViewModel = viewModel(
                factory = viewModelFactory {
                    initializer {
                        SplashViewModel(
                            AuthRepository(appContext),
                            UserSettingsStore(appContext),
                            Biometrics(appContext),
                        )
                    }
                }
            )
            SplashRoute(
                viewModel = viewModel,
                onLogin = {
                    navController.navigate(Routes.LOGIN) {
                        popUpTo(Routes.SPLASH) { inclusive = true }
                    }
                },
                onDashboard = {
                    navController.navigate(Routes.DASHBOARD) {
                        popUpTo(Routes.SPLASH) { inclusive = true }
                    }
                },
            )
        }
        composable(
            Routes.LOGIN,
            enterTransition = {
                if (initialState.destination.route == Routes.SPLASH) EnterTransition.None else null
            },
        ) {
            val viewModel: LoginViewModel = viewModel(
                factory = viewModelFactory {
                    initializer {
                        LoginViewModel(
                            AuthRepository(appContext),
                            UserSettingsStore(appContext),
                            Biometrics(appContext),
                        )
                    }
                }
            )
            // No sync starts behind the login screen (SyncController.onLocked).
            LaunchedEffect(Unit) { appContext.appContainer.sync.onLocked() }
            LoginRoute(
                viewModel = viewModel,
                onSignedIn = {
                    navController.navigate(Routes.DASHBOARD) {
                        popUpTo(Routes.LOGIN) { inclusive = true }
                    }
                },
                onRegister = { navController.navigate(Routes.REGISTER) },
            )
        }
        composable(Routes.REGISTER) {
            val viewModel: RegisterViewModel = viewModel(
                factory = viewModelFactory {
                    initializer {
                        RegisterViewModel(
                            AuthRepository(appContext),
                            UserSettingsStore(appContext),
                            Biometrics(appContext),
                        )
                    }
                }
            )
            RegisterRoute(
                viewModel = viewModel,
                onRegistered = {
                    navController.navigate(Routes.DASHBOARD) {
                        popUpTo(Routes.LOGIN) { inclusive = true }
                    }
                },
                onBackToLogin = { navController.popBackStack() },
            )
        }
        composable(Routes.DASHBOARD) {
            // Family groups: one dashboard per space, so a switch reads the other space's rows.
            val activeSpace by appContext.appContainer.activeSpace().space.collectAsStateWithLifecycle()
            androidx.compose.runtime.LaunchedEffect(activeSpace.groupId) { appContext.appContainer.wallets.spaceChanged() }
            var showsSpaces by androidx.compose.runtime.saveable.rememberSaveable { androidx.compose.runtime.mutableStateOf(false) }
            if (showsSpaces) {
                com.arthurrios.finova.ui.groups.SpaceSwitcherSheet(
                    onDismiss = { showsSpaces = false },
                    onCreateGroup = { navController.navigate(Routes.GROUP_CREATE) },
                    onOpenGroup = { navController.navigate(Routes.group(it)) },
                )
            }
            val viewModel: DashboardViewModel = viewModel(
                key = dashboardKey(activeSpace.groupId),
                factory = viewModelFactory {
                    initializer {
                        val container = appContext.appContainer
                        // Seeds the categories and starts the catalog for this account.
                        container.categoryRepository()
                        DashboardViewModel(container.financeRepository(), container.settings, container.cardRepository(), container.allocationRepository(), container.tagRepository(), fx = container.fx, followIncome = container.followIncome, wallets = container.wallets,
                            family = container.groups.familyFlow(container.spaceNow().groupId, container.groups.account()))
                    }
                }
            )
            val state by viewModel.state.collectAsStateWithLifecycle()
            // A finished import asks for the month of its newest row.
            val showMonth by it.savedStateHandle.getStateFlow<Int?>(SHOW_MONTH_INDEX, null).collectAsStateWithLifecycle()
            androidx.compose.runtime.LaunchedEffect(showMonth) {
                showMonth?.let { index ->
                    viewModel.onSelectMonth(index)
                    it.savedStateHandle[SHOW_MONTH_INDEX] = null
                }
            }
            // Read again each time the dashboard shows, so a photo picked in My Account appears.
            var avatar by androidx.compose.runtime.remember { androidx.compose.runtime.mutableStateOf<androidx.compose.ui.graphics.ImageBitmap?>(null) }
            androidx.lifecycle.compose.LifecycleResumeEffect(Unit) {
                val container = appContext.appContainer
                avatar = container.profileImages.load(container.currentUid())?.asImageBitmap()
                onPauseOrDispose { }
            }
            val unread by appContext.appContainer.notificationHistory().items.collectAsStateWithLifecycle()
            // Asks once for permission to send reminders (Android 13+), as iOS asks at first launch.
            val askNotifications = androidx.activity.compose.rememberLauncherForActivityResult(
                androidx.activity.result.contract.ActivityResultContracts.RequestPermission(),
            ) { }
            androidx.compose.runtime.LaunchedEffect(Unit) {
                if (android.os.Build.VERSION.SDK_INT >= android.os.Build.VERSION_CODES.TIRAMISU &&
                    androidx.core.content.ContextCompat.checkSelfPermission(appContext, android.Manifest.permission.POST_NOTIFICATIONS) !=
                    android.content.pm.PackageManager.PERMISSION_GRANTED
                ) askNotifications.launch(android.Manifest.permission.POST_NOTIFICATIONS)
            }
            val notificationPrefs by appContext.appContainer.notificationSettings.preferences.collectAsStateWithLifecycle()
            // Asks here, on every return: the only place an automatic guide can begin.
            // Wallet repeats are written a year ahead; this tops them up, like the main ledger's pass.
            androidx.compose.runtime.LaunchedEffect(Unit) {
                val space = appContext.appContainer.spaceNow()
                if (space.isGroup && !space.mayGenerateRows) return@LaunchedEffect
                runCatching { appContext.appContainer.wallets.topUpSeries() }
                runCatching { appContext.appContainer.wallets.topUpAllocations() }
            }
            androidx.lifecycle.compose.LifecycleResumeEffect(Unit) {
                coachMarks.dashboardDidAppear()
                onPauseOrDispose { }
            }
            // 2.0: the account chip. A wallet takes the card and list's place, like iOS selectAccount.
            val wallets = walletsViewModel(appContext)
            val walletRevision by wallets.revision.collectAsStateWithLifecycle()
            // The account last open here, one per space, kept on this phone.
            val accountPrefs = appContext.appContainer.accountPrefs
            var activeWallet by androidx.compose.runtime.saveable.rememberSaveable(activeSpace.groupId) {
                androidx.compose.runtime.mutableStateOf(accountPrefs.openAccount(activeSpace.groupId))
            }
            val selectAccount = { account: String? -> activeWallet = account; accountPrefs.setOpenAccount(activeSpace.groupId, account) }
            var homeSheet by androidx.compose.runtime.remember { androidx.compose.runtime.mutableStateOf<com.arthurrios.finova.ui.wallets.HomeWalletSheet?>(null) }
            val manageWalletsLock = com.arthurrios.finova.ui.groups.rememberGroupLock(com.arthurrios.finova.domain.groups.GroupAction.ManageWallets)
            val budgetsLock = com.arthurrios.finova.ui.groups.rememberGroupLock(
                com.arthurrios.finova.domain.groups.GroupAction.Create(com.arthurrios.finova.domain.groups.GroupDataKind.BUDGETS),
            )
            val accounts by androidx.compose.runtime.produceState(emptyList<com.arthurrios.finova.ui.wallets.SwitcherAccount>(), walletRevision) {
                value = wallets.switcherAccounts()
            }
            // An archived or deleted wallet falls back to the main balance, a view that is gone to "All wallets".
            androidx.compose.runtime.LaunchedEffect(accounts) {
                if (activeWallet != null && accounts.isNotEmpty() && accounts.none { it.walletUuid == activeWallet }) selectAccount(
                    accounts.firstOrNull { it.isSum && com.arthurrios.finova.domain.wallet.PlanKey.isTotal(activeWallet!!) }?.walletUuid,
                )
            }
            // A guide is about the main account, or about "All wallets": the gear asks for a wallet
            // first anywhere else. Only shown, not saved, so the person's own account is back at the end.
            val guideSession by coachMarks.session.collectAsStateWithLifecycle()
            val guide = guideSession?.guide
            val allWallets = AllWallets.ACCOUNT_ID.takeIf { id -> accounts.any { it.walletUuid == id } }
            var ranGuide by rememberSaveable { mutableStateOf(false) }
            LaunchedEffect(guide, allWallets) {
                when {
                    guide == CoachMarkGuideId.AllWallets -> activeWallet = allWallets
                    guide != null -> activeWallet = null
                    ranGuide -> activeWallet = accountPrefs.openAccount(activeSpace.groupId)
                }
                ranGuide = guide != null
            }
            // A limited person's dashboard has no wallets, and a group's loads before its chip shows.
            val showsWallets = state.family == null && !(state.isLoading && activeSpace.isGroup)
            androidx.compose.runtime.LaunchedEffect(state.family != null) { if (state.family != null) activeWallet = null }
            val walletUuid = activeWallet.takeIf { showsWallets }
            // Subscriptions (2.0): the one-time Founder note shows here only, never over other screens.
            com.arthurrios.finova.ui.paywall.FounderNote()
            androidx.compose.foundation.layout.Box {
            DashboardScreen(
                state.copy(unreadNotifications = unread.count { !it.isRead }),
                viewModel,
                spaceTitle = com.arthurrios.finova.ui.groups.rememberSpaceTitle(),
                onSpaceTitle = { showsSpaces = true },
                onOpenNotifications = { navController.navigate(Routes.NOTIFICATIONS) },
                avatar = avatar,
                onOpenProfile = { navController.navigate(Routes.PROFILE) },
                onOpenBudgets = { if (ensureWholeGroup()) navController.navigate(Routes.budgets(it)) },
                onOpenTransaction = { navController.navigate(Routes.details(it)) },
                onCreateCard = { navController.navigate(Routes.cardForm()) },
                onOpenStatement = { navController.navigate(Routes.statement(it)) },
                onOpenAllocation = { month, category -> navController.navigate(Routes.allocation(month, category)) },
                onOpenTags = { if (ensureWholeGroup()) navController.navigate(Routes.TAGS) },
                onEditTag = { navController.navigate(Routes.tagEdit(it)) },
                onOpenHistory = { if (ensureWholeGroup()) navController.navigate(Routes.history(it)) },
                addRequests = addRequests,
                showAddButton = false,
                accountChip = {
                    if (showsWallets) com.arthurrios.finova.ui.wallets.AccountSwitcherChip(
                        accounts = accounts,
                        selected = walletUuid,
                        hidden = state.valuesHidden,
                        onSelect = selectAccount,
                        onChoose = { homeSheet = com.arthurrios.finova.ui.wallets.HomeWalletSheet.Choose },
                        onNewView = { homeSheet = com.arthurrios.finova.ui.wallets.HomeWalletSheet.ViewForm(null) },
                        onEditView = { homeSheet = com.arthurrios.finova.ui.wallets.HomeWalletSheet.ViewForm(it) },
                        onManage = { selectTab(FinovaTab.Wallets) },
                    )
                },
                account = activeWallet,
                wallets = wallets.takeIf { state.family == null },
                walletPage = walletUuid?.let { uuid ->
                    { month, budgetSide, onFlip, main ->
                        if (com.arthurrios.finova.domain.wallet.PlanKey.isTotal(uuid)) com.arthurrios.finova.ui.wallets.AllWalletsPage(
                            view = uuid.takeIf { com.arthurrios.finova.domain.wallet.PlanKey.viewUuid(it) != null },
                            viewModel = wallets, month = month, search = main.search, hidden = state.valuesHidden,
                            showsChart = state.showsDailyChart, onToggleChart = viewModel::onToggleDailyChart,
                            onToggleValues = viewModel::onToggleValues, showingBudget = budgetSide, onFlip = onFlip, tagBook = state.tagBook,
                            actions = com.arthurrios.finova.ui.wallets.AllWalletsActions(
                                onOpenMain = { row ->
                                    val statementId = row.statementId
                                    navController.navigate(if (row.statementTransactionCount != null && statementId != null) Routes.statement(statementId) else Routes.details(row.id))
                                },
                                onDeleteMain = main.onDeleteMain,
                                onOpenEntry = { navController.navigate(Routes.walletEntry(it)) },
                                onOpenCategory = { m, category -> homeSheet = com.arthurrios.finova.ui.wallets.HomeWalletSheet.Category(m, category) },
                                onOpenLimit = { m -> if (com.arthurrios.finova.ui.groups.GroupLocks.ensure(budgetsLock)) homeSheet = com.arthurrios.finova.ui.wallets.HomeWalletSheet.Split(m, null) },
                                onOpenHistory = { selectTab(FinovaTab.Budgets) },
                                onAdjustBalance = {
                                    if (com.arthurrios.finova.ui.groups.GroupLocks.ensure(manageWalletsLock)) homeSheet = com.arthurrios.finova.ui.wallets.HomeWalletSheet.Adjust(main)
                                },
                                onOpenTags = { navController.navigate(Routes.TAGS) },
                                onEditTag = { navController.navigate(Routes.tagEdit(it)) },
                                createTag = viewModel::createTag,
                            ),
                        ) else com.arthurrios.finova.ui.wallets.WalletMonthPage(
                            viewModel = wallets,
                            walletUuid = uuid,
                            month = month,
                            search = main.search,
                            showingBudget = budgetSide,
                            onFlip = onFlip,
                            tagBook = state.tagBook,
                            onOpenAllocation = { code, m, category -> navController.navigate(Routes.walletAllocation(code, m, category)) },
                            onOpenTags = { navController.navigate(Routes.TAGS) },
                            onEditTag = { navController.navigate(Routes.tagEdit(it)) },
                            createTag = viewModel::createTag,
                            hidden = state.valuesHidden,
                            showsChart = state.showsDailyChart,
                            onToggleChart = viewModel::onToggleDailyChart,
                            onToggleValues = viewModel::onToggleValues,
                            onOpenEntry = { navController.navigate(Routes.walletEntry(it)) },
                            onDeleteCardRow = main.onDeleteMain,
                            onOpenBudget = { navController.navigate(Routes.walletBudget(it)) },
                            // A budget shared with other wallets asks first: only this wallet, or all of them.
                            onOpenBudgets = { homeSheet = com.arthurrios.finova.ui.wallets.HomeWalletSheet.Target(uuid, month, isLimit = true) },
                            onDefineBudget = { homeSheet = com.arthurrios.finova.ui.wallets.HomeWalletSheet.Target(uuid, month, isLimit = true) },
                        )
                    }
                },
                onAddToWallet = walletUuid?.let { uuid ->
                    { budget, month, main ->
                        val isAll = com.arthurrios.finova.domain.wallet.PlanKey.isTotal(uuid)
                        when {
                            budget && month != null -> if (!isAll) homeSheet = com.arthurrios.finova.ui.wallets.HomeWalletSheet.Target(uuid, month, isLimit = false)
                                else if (com.arthurrios.finova.ui.groups.GroupLocks.ensure(budgetsLock)) homeSheet = com.arthurrios.finova.ui.wallets.HomeWalletSheet.NewAllocation(month)
                            else -> main.onAdd()
                        }
                    }
                },
            )
            homeSheet?.let { sheet ->
                com.arthurrios.finova.ui.wallets.HomeWalletSheets(
                    sheet, wallets, hidden = state.valuesHidden,
                    canEditPlans = budgetsLock == null,
                    onShow = { homeSheet = it },
                    view = walletUuid?.takeIf { com.arthurrios.finova.domain.wallet.PlanKey.viewUuid(it) != null },
                    onViewSaved = selectAccount,
                    onOpenPart = { key, month, category ->
                        navController.navigate(
                            if (key == com.arthurrios.finova.domain.wallet.AllWallets.MAIN) Routes.allocation(month, category) else Routes.walletAllocation(key, month, category),
                        )
                    },
                    onOpenLimit = { key -> navController.navigate(Routes.walletBudgets(key)) },
                )
            }
            // The "App updates" switch also governs this in-app prompt (Android has no update push).
            com.arthurrios.finova.ui.update.UpdatePrompt(enabled = notificationPrefs.appUpdates && !notificationPrefs.allDisabled)            // "Rate updated: US$ 1 = R$ 5,7651", once, only when a refresh really moved live income.
            com.arthurrios.finova.ui.fx.FxRateHintHost(viewModel.rateHints, Modifier.align(androidx.compose.ui.Alignment.BottomCenter))
            }
        }
        composable(Routes.CATEGORIES) {
            com.arthurrios.finova.ui.categories.CategoriesScreen(onBack = { navController.popBackStack() })
        }
        composable(Routes.TAGS) {
            com.arthurrios.finova.ui.tags.AllocationTagsScreen(
                tagsViewModel(),
                onBack = { navController.popBackStack() },
                onEdit = { navController.navigate(Routes.tagEdit(it)) },
            )
        }
        composable(Routes.TAG_EDIT) { entry ->
            val id = entry.arguments?.getString("id").orEmpty()
            com.arthurrios.finova.ui.tags.AllocationTagEditScreen(
                tagsViewModel(),
                tagId = id,
                onBack = { navController.popBackStack() },
                onCategories = { navController.navigate(Routes.tagCategories(id)) },
            )
        }
        composable(Routes.TAG_CATEGORIES) { entry ->
            com.arthurrios.finova.ui.tags.AllocationTagCategoriesScreen(
                tagsViewModel(),
                tagId = entry.arguments?.getString("id").orEmpty(),
                onBack = { navController.popBackStack() },
            )
        }
        composable(
            Routes.ALLOCATION,
            arguments = listOf(navArgument("category") { type = NavType.StringType }, navArgument("month") { type = NavType.IntType }),
        ) { entry ->
            val key = entry.arguments?.getString("category").orEmpty()
            val packed = entry.arguments?.getInt("month") ?: 0
            // fromKey keeps a hidden or custom category the screen was opened for.
            val category = com.arthurrios.finova.domain.model.TransactionCategory.fromKey(key)
            val month = java.time.YearMonth.of(packed / 100, (packed % 100).coerceIn(1, 12))
            var whoSees by androidx.compose.runtime.remember { androidx.compose.runtime.mutableStateOf(false) }
            val viewModel: com.arthurrios.finova.ui.allocation.AllocationDetailsViewModel = viewModel(
                factory = viewModelFactory {
                    initializer {
                        val container = appContext.appContainer
                        com.arthurrios.finova.ui.allocation.AllocationDetailsViewModel(
                            container.financeRepository(), container.allocationRepository(), container.settings, category, month,
                            family = container.groups.familyFlow(container.spaceNow().groupId, container.groups.account()),
                            divided = { com.arthurrios.finova.ui.family.GroupFamilyStore.divided(container, key, month) },
                        )
                    }
                }
            )
            com.arthurrios.finova.ui.allocation.AllocationDetailsScreen(
                viewModel,
                onBack = { navController.popBackStack() },
                onOpenTransaction = { navController.navigate(Routes.details(it)) },
                onOpenHistory = { if (ensureWholeGroup()) navController.navigate(Routes.history(month, category)) },
                onWhoSees = { whoSees = true },
            )
            if (whoSees) com.arthurrios.finova.ui.family.FamilyWhoSeesSheet(appContext.appContainer.spaceNow().groupId, allocation = key) { whoSees = false }
        }
        composable(
            Routes.HISTORY,
            arguments = listOf(
                navArgument("category") { type = NavType.StringType; defaultValue = "" },
                navArgument("month") { type = NavType.IntType; defaultValue = 0 },
            ),
        ) { entry ->
            val key = entry.arguments?.getString("category").orEmpty()
            val packed = entry.arguments?.getInt("month") ?: 0
            val category = key.takeIf { it.isNotEmpty() }?.let { com.arthurrios.finova.domain.model.TransactionCategory.fromKey(it) }
            val month = packed.takeIf { it > 0 }?.let { java.time.YearMonth.of(it / 100, (it % 100).coerceIn(1, 12)) }
            val viewModel: com.arthurrios.finova.ui.history.BudgetHistoryViewModel = viewModel(
                factory = viewModelFactory {
                    initializer {
                        val container = appContext.appContainer
                        com.arthurrios.finova.ui.history.BudgetHistoryViewModel(
                            container.financeRepository(), container.allocationRepository(), container.settings, container.currentUid(),
                            filter = category?.let { com.arthurrios.finova.domain.history.BudgetHistoryFilter.Category(it) }
                                ?: com.arthurrios.finova.domain.history.BudgetHistoryFilter.WholeMonth,
                            month = month,
                        )
                    }
                }
            )
            com.arthurrios.finova.ui.history.BudgetHistoryScreen(
                viewModel,
                onBack = { navController.popBackStack() },
                onOpenTransaction = { navController.navigate(Routes.details(it)) },
            )
        }
        composable(Routes.STATEMENT, arguments = listOf(navArgument("id") { type = NavType.LongType })) { entry ->
            val id = entry.arguments?.getLong("id") ?: 0L
            val viewModel: StatementDetailsViewModel = viewModel(
                factory = viewModelFactory {
                    initializer {
                        val container = appContext.appContainer
                        StatementDetailsViewModel(container.financeRepository(), container.cardRepository(), container.settings, id)
                    }
                }
            )
            StatementDetailsScreen(
                viewModel,
                onBack = { navController.popBackStack() },
                onOpenTransaction = { navController.navigate(Routes.details(it)) },
                onPay = { navController.navigate(Routes.payStatement(id)) },
            )
        }
        composable(Routes.PAY_STATEMENT, arguments = listOf(navArgument("id") { type = NavType.LongType })) { entry ->
            val id = entry.arguments?.getLong("id") ?: 0L
            val viewModel: StatementPaymentViewModel = viewModel(
                factory = viewModelFactory {
                    initializer {
                        val container = appContext.appContainer
                        StatementPaymentViewModel(container.financeRepository(), container.cardRepository(), container.settings, id)
                    }
                }
            )
            StatementPaymentScreen(viewModel, onBack = { navController.popBackStack() })
        }
        composable(Routes.DETAILS, arguments = listOf(navArgument("id") { type = NavType.LongType })) { entry ->
            val id = entry.arguments?.getLong("id") ?: 0L
            val viewModel: TransactionDetailsViewModel = viewModel(
                factory = viewModelFactory {
                    initializer {
                        val container = appContext.appContainer
                        TransactionDetailsViewModel(container.financeRepository(), container.settings, id, container.cardRepository(), fx = container.fx, splits = container.wallets)
                    }
                }
            )
            TransactionDetailsScreen(
                viewModel,
                onBack = { navController.popBackStack() },
                onCreateCard = { navController.navigate(Routes.cardForm()) },
                onPayEarly = { navController.navigate(Routes.early(id)) },
                onOpenTransaction = { navController.navigate(Routes.details(it)) },
                onOpenWalletEntry = { navController.navigate(Routes.walletEntry(it)) },
            )
        }
        composable(Routes.EARLY, arguments = listOf(navArgument("id") { type = NavType.LongType })) { entry ->
            val id = entry.arguments?.getLong("id") ?: 0L
            val viewModel: EarlyPaymentViewModel = viewModel(
                factory = viewModelFactory {
                    initializer {
                        val container = appContext.appContainer
                        EarlyPaymentViewModel(container.financeRepository(), container.cardRepository(), container.settings, id)
                    }
                }
            )
            EarlyPaymentScreen(
                viewModel,
                onBack = { navController.popBackStack() },
                // The selection is replaced by the payment made, so back returns to the transaction
                // the user started from, as on iOS.
                onPaid = { paymentId ->
                    navController.navigate(Routes.details(paymentId)) { popUpTo(Routes.EARLY) { inclusive = true } }
                },
            )
        }
        composable(
            Routes.BUDGETS,
            arguments = listOf(navArgument("month") { type = NavType.IntType; defaultValue = 0 }),
        ) { entry ->
            val raw = entry.arguments?.getInt("month") ?: 0
            val month = if (raw > 0) java.time.YearMonth.of(raw / 100, raw % 100) else null
            val viewModel: BudgetsViewModel = viewModel(
                factory = viewModelFactory {
                    initializer {
                        val container = appContext.appContainer
                        BudgetsViewModel(container.financeRepository(), container.settings, month, container.followIncome)
                    }
                }
            )
            BudgetsScreen(viewModel, onBack = { navController.popBackStack() }, onManageTags = { navController.navigate(Routes.TAGS) })
        }
        composable(Routes.PROFILE) {
            val viewModel: ProfileViewModel = viewModel(
                factory = viewModelFactory {
                    initializer {
                        val info = appContext.packageManager.getPackageInfo(appContext.packageName, 0)
                        ProfileViewModel(appContext.appContainer, "Nituva v${info.versionName} (${androidx.core.content.pm.PackageInfoCompat.getLongVersionCode(info)})")
                    }
                }
            )
            ProfileScreen(
                viewModel,
                // Profile is a tab root (the tab bar shows), so no back button, like iOS hideBackButtonForTabRoot.
                onBack = null,
                onCreditCards = { navController.navigate(Routes.CARDS) },
                onSettings = { navController.navigate(Routes.SETTINGS) },
                onLoggedOut = {
                    coachMarks.stop()
                    navController.navigate(Routes.LOGIN) { popUpTo(0) { inclusive = true } }
                },
            )
        }
        composable(Routes.SETTINGS) {
            val viewModel: com.arthurrios.finova.ui.settings.SettingsViewModel = viewModel(
                factory = viewModelFactory {
                    initializer {
                        val info = appContext.packageManager.getPackageInfo(appContext.packageName, 0)
                        com.arthurrios.finova.ui.settings.SettingsViewModel(appContext.appContainer, info.versionName.orEmpty())
                    }
                }
            )
            com.arthurrios.finova.ui.settings.SettingsScreen(
                viewModel,
                onBack = { navController.popBackStack() },
                onNotifications = { navController.navigate(Routes.NOTIFICATION_SETTINGS) },
                onSignedOut = {
                    coachMarks.stop()
                    navController.navigate(Routes.LOGIN) { popUpTo(0) { inclusive = true } }
                },
                onImport = { navController.navigate(Routes.IMPORT) },
                onGuides = { navController.navigate(Routes.GUIDES) },
                onCategories = { navController.navigate(Routes.CATEGORIES) },
                onBackups = { navController.navigate(Routes.BACKUPS) },
                onSync = { navController.navigate(Routes.SYNC) },
                onGroups = { navController.navigate(Routes.GROUPS) },
            )
        }
        composable(Routes.GROUPS) {
            com.arthurrios.finova.ui.groups.GroupsListScreen(
                onBack = { navController.popBackStack() },
                onOpenGroup = { navController.navigate(Routes.group(it)) },
                onCreate = { navController.navigate(Routes.GROUP_CREATE) },
            )
        }
        composable(Routes.GROUP_CREATE) {
            com.arthurrios.finova.ui.groups.CreateGroupScreen(
                onBack = { navController.popBackStack() },
                onCreated = { id -> navController.navigate(Routes.group(id)) { popUpTo(Routes.GROUP_CREATE) { inclusive = true } } },
            )
        }
        composable(Routes.GROUP) { entry ->
            val id = entry.arguments?.getString("id") ?: return@composable
            com.arthurrios.finova.ui.groups.GroupDetailsScreen(
                groupId = id,
                onBack = { navController.popBackStack() },
                onOpenMember = { uid -> navController.navigate(Routes.groupMember(id, uid)) },
                onOpenAccess = { uid -> navController.navigate(Routes.groupAccess(id, uid)) },
            )
        }
        composable(Routes.GROUP_ACCESS) { entry ->
            val id = entry.arguments?.getString("id") ?: return@composable
            val uid = entry.arguments?.getString("uid") ?: return@composable
            var sendsTo by androidx.compose.runtime.remember { androidx.compose.runtime.mutableStateOf<String?>(null) }
            // Over the screen, not a page of its own: it shows the choices that are not saved yet.
            var seesAs by androidx.compose.runtime.remember { androidx.compose.runtime.mutableStateOf<Pair<com.arthurrios.finova.ui.family.GroupFamilyStore, String>?>(null) }
            com.arthurrios.finova.ui.family.FamilyAccessScreen(
                id, uid, onBack = { navController.popBackStack() }, onRole = { navController.navigate(Routes.groupMember(id, it)) },
                onSeeAs = { store, person -> seesAs = store to person }, onSendMoney = { sendsTo = it },
            )
            seesAs?.let { (store, person) ->
                androidx.activity.compose.BackHandler { seesAs = null }
                com.arthurrios.finova.ui.family.FamilySeeAsScreen(store, person) { seesAs = null }
            }
            sendsTo?.let { person -> com.arthurrios.finova.ui.family.FamilyTransferSheet(groupId = id, person = person) { sendsTo = null } }
        }
        composable(Routes.GROUP_MEMBER) { entry ->
            val id = entry.arguments?.getString("id") ?: return@composable
            val uid = entry.arguments?.getString("uid") ?: return@composable
            com.arthurrios.finova.ui.groups.MemberPermissionsScreen(id, uid, onBack = { navController.popBackStack() })
        }
        composable(Routes.GROUP_JOIN) {
            com.arthurrios.finova.ui.groups.GroupJoinScreen(
                link = pendingJoinLink ?: "",
                onClose = { navController.popBackStack() },
                onJoined = { id -> navController.navigate(Routes.group(id)) { popUpTo(Routes.GROUP_JOIN) { inclusive = true } } },
            )
        }
        composable(Routes.SYNC) {
            com.arthurrios.finova.ui.sync.SyncSettingsScreen(onBack = { navController.popBackStack() })
        }
        composable(Routes.BACKUPS) {
            com.arthurrios.finova.ui.backups.BackupsScreen(onBack = { navController.popBackStack() })
        }
        composable(Routes.GUIDES) {
            com.arthurrios.finova.ui.coachmarks.CoachMarkGuidesScreen(coachMarks, onBack = { navController.popBackStack() })
        }
        composable(Routes.IMPORT) { entry ->
            val viewModel = importViewModel(entry, appContext)
            val onStep: (com.arthurrios.finova.ui.importer.ImportStep) -> Unit = { step ->
                when (step) {
                    com.arthurrios.finova.ui.importer.ImportStep.Mapping -> navController.navigate(Routes.IMPORT_MAPPING)
                    com.arthurrios.finova.ui.importer.ImportStep.Review -> navController.navigate(Routes.IMPORT_REVIEW)
                    com.arthurrios.finova.ui.importer.ImportStep.Finished -> navController.popBackStack(Routes.IMPORT, inclusive = false)
                }
            }
            com.arthurrios.finova.ui.importer.ImportHistoryScreen(viewModel, onBack = { navController.popBackStack() }, onStep = onStep)
        }
        // The column check and the review share the history screen's view model: one flow, one plan.
        composable(Routes.IMPORT_MAPPING) {
            val parent = androidx.compose.runtime.remember(it) { navController.getBackStackEntry(Routes.IMPORT) }
            val viewModel = importViewModel(parent, appContext)
            com.arthurrios.finova.ui.importer.ImportMappingScreen(
                viewModel,
                onBack = { navController.popBackStack() },
                onStep = { step ->
                    if (step == com.arthurrios.finova.ui.importer.ImportStep.Review) {
                        navController.navigate(Routes.IMPORT_REVIEW) { popUpTo(Routes.IMPORT_MAPPING) { inclusive = true } }
                    }
                },
            )
        }
        composable(Routes.IMPORT_REVIEW) {
            val parent = androidx.compose.runtime.remember(it) { navController.getBackStackEntry(Routes.IMPORT) }
            val viewModel = importViewModel(parent, appContext)
            // With more files queued, the next file starts as soon as the history is back.
            val backToHistory = {
                viewModel.reset()
                navController.popBackStack(Routes.IMPORT, inclusive = false)
                viewModel.startNextFile()
            }
            // Opens the dashboard on the newest added row's month, so the user sees what was added.
            // A month outside the carousel has no card: back to the history instead. As iOS.
            // Also after a discard: when it was the last file of a pick, earlier files may have
            // added rows, and the dashboard opens on their month.
            val afterReview = {
                val month = viewModel.newestAddedDate?.let { java.time.YearMonth.from(it) }
                val index = month?.let { com.arthurrios.finova.domain.time.SeriesMonths.carouselIndex(it, java.time.YearMonth.now()) }
                val dashboard = runCatching { navController.getBackStackEntry(Routes.DASHBOARD) }.getOrNull()
                if (!viewModel.hasQueuedFiles && index != null && dashboard != null) {
                    viewModel.reset()
                    dashboard.savedStateHandle[SHOW_MONTH_INDEX] = index
                    navController.popBackStack(Routes.DASHBOARD, inclusive = false)
                    Unit
                } else backToHistory()
            }
            val onFinished = {
                viewModel.noteAdded(viewModel.state.value.newestIncludedDate)
                afterReview()
            }
            com.arthurrios.finova.ui.importer.ImportReviewScreen(
                viewModel, onDiscard = afterReview, onFinished = onFinished,
                onCreateCard = { navController.navigate(Routes.cardForm()) },
            )
        }
        composable(Routes.NOTIFICATION_SETTINGS) {
            com.arthurrios.finova.ui.notifications.NotificationSettingsScreen(
                appContext.appContainer.notificationSettings,
                reminders = androidx.compose.runtime.remember { com.arthurrios.finova.notifications.PersonalRemindersSwitch(appContext.appContainer) },
                onBack = { navController.popBackStack() },
            )
        }
        composable(Routes.NOTIFICATIONS) {
            com.arthurrios.finova.ui.notifications.NotificationHistoryScreen(
                appContext.appContainer.notificationHistory(),
                onBack = { navController.popBackStack() },
                onOpen = {
                    appContext.appContainer.activeSpace().switchTo((it as? com.arthurrios.finova.domain.notifications.NotificationTarget.Transaction)?.groupId)
                    navController.navigate(it.route())
                },
            )
        }
        composable(Routes.CARDS) {
            val viewModel: CreditCardsViewModel = viewModel(
                factory = viewModelFactory {
                    initializer {
                        val container = appContext.appContainer
                        CreditCardsViewModel(container.cardRepository(), container.settings)
                    }
                }
            )
            CreditCardsScreen(
                viewModel,
                onBack = { navController.popBackStack() },
                onAdd = { navController.navigate(Routes.cardForm()) },
                onEdit = { navController.navigate(Routes.cardForm(it)) },
                onPurchases = if (limitedOwner != null) { id -> navController.navigate(Routes.cardPurchases(id)) } else null,
                onPart = { ensureWholeGroup() },
            )
        }
        composable(Routes.CARD_PURCHASES, arguments = listOf(navArgument("id") { type = NavType.LongType })) { entry ->
            com.arthurrios.finova.ui.family.FamilyCardScreen(
                entry.arguments?.getLong("id") ?: 0, onOpen = { navController.navigate(Routes.details(it)) }, onBack = { navController.popBackStack() },
            )
        }
        composable(Routes.LINKED_ACCOUNT) { entry ->
            com.arthurrios.finova.ui.family.FamilyLinkedAccountScreen(
                entry.arguments?.getString("id").orEmpty(), entry.arguments?.getString("uid").orEmpty(), onBack = { navController.popBackStack() },
            )
        }
        composable(Routes.FAMILY_TOGETHER) { entry ->
            com.arthurrios.finova.ui.family.FamilyTogetherScreen(entry.arguments?.getString("id").orEmpty(), onBack = { navController.popBackStack() })
        }
        composable(
            Routes.CARD_FORM,
            arguments = listOf(navArgument("id") { type = NavType.LongType; defaultValue = 0L }),
        ) { entry ->
            val id = entry.arguments?.getLong("id")?.takeIf { it > 0 }
            val viewModel: AddCreditCardViewModel = viewModel(
                factory = viewModelFactory {
                    initializer {
                        val container = appContext.appContainer
                        AddCreditCardViewModel(container.cardRepository(), container.financeRepository(), container.settings, id, container.wallets.takeIf { limitedOwner == null })
                    }
                }
            )
            AddCreditCardScreen(
                viewModel,
                onBack = { navController.popBackStack() },
                onSaved = {
                    coachMarks.post(com.arthurrios.finova.domain.coachmarks.CoachMarkEvent.CreditCardSaved)
                    navController.popBackStack()
                },
            )
        }
        walletRoutes(navController, appContext, ::selectTab, onAdd = { wallet, type ->
            if (com.arthurrios.finova.ui.groups.GroupLocks.ensure(addLock)) {
                addInWallet = wallet to type
                openedOver = Routes.WALLET
                addOverTab = true
            }
        })
    }
    }
    // The bar lives outside every screen, but a guide only looks at the screen on top. So its +
    // belongs to the screen it sits over, or the salary and transaction guides never find it.
    if (currentTab != null) androidx.compose.runtime.CompositionLocalProvider(
        com.arthurrios.finova.ui.coachmarks.LocalCoachMarkScreen provides currentEntry,
    ) {
        FinovaTabBar(
            current = currentTab,
            onSelect = ::selectTab,
            onAdd = {
                // Like iOS (nav.onPlus): on another tab the add sheet opens over that tab. On Home the
                // dashboard checks the lock itself (its budget side adds an allocation instead).
                if (currentTab == FinovaTab.Home) addRequests++
                else if (com.arthurrios.finova.ui.groups.GroupLocks.ensure(addLock)) {
                    addInWallet = null
                    openedOver = currentEntry?.destination?.route
                    addOverTab = true
                }
            },
            addLocked = addLock != null,
        )
    }
    if (transferOverTab) com.arthurrios.finova.ui.family.FamilyTransferSheet(appContext.appContainer.spaceNow().groupId) { transferOverTab = false }
    if (addOverTab) {
        // The dashboard sits under every tab, so its view model (made by the dashboard) is there.
        val dashboardEntry = androidx.compose.runtime.remember(currentEntry) { runCatching { navController.getBackStackEntry(Routes.DASHBOARD) }.getOrNull() }
        if (dashboardEntry == null) {
            addOverTab = false
        } else {
            val dashboard: DashboardViewModel = viewModel(
                viewModelStoreOwner = dashboardEntry,
                key = dashboardKey(appContext.appContainer.spaceNow().groupId),
            )
            val dashboardState by dashboard.state.collectAsStateWithLifecycle()
            val budgetLock = com.arthurrios.finova.ui.groups.rememberGroupLock(
                com.arthurrios.finova.domain.groups.GroupAction.Create(com.arthurrios.finova.domain.groups.GroupDataKind.BUDGETS),
            )
            // The tab or screen under the form. Its card form opens over it, and the form waits for the way back.
            val under = androidx.compose.runtime.remember { openedOver?.let { runCatching { navController.getBackStackEntry(it) }.getOrNull() } ?: dashboardEntry }
            val openSpace = appContext.appContainer.spaceNow().groupId
            androidx.compose.runtime.CompositionLocalProvider(
                androidx.lifecycle.viewmodel.compose.LocalViewModelStoreOwner provides dashboardEntry,
                androidx.lifecycle.compose.LocalLifecycleOwner provides under,
            ) { com.arthurrios.finova.ui.addtransaction.NewTransactionForm(
                wallets = walletsViewModel(appContext).takeIf { dashboardState.family == null },
                openAccount = addInWallet?.first ?: appContext.appContainer.accountPrefs.openAccount(openSpace),
                startType = addInWallet?.second,
                currencyCode = dashboardState.currencyCode,
                defaultRule = dashboardState.defaultBusinessDayRule,
                cards = dashboardState.cards,
                onSaveMain = dashboard::onSaveTransaction,
                onSaved = {
                    addOverTab = false
                    coachMarks.post(com.arthurrios.finova.domain.coachmarks.CoachMarkEvent.TransactionSaved)
                },
                onDismiss = { addOverTab = false },
                onCreateCard = { navController.navigate(Routes.cardForm()) },
                onTransfer = { addOverTab = false; transferOverTab = true },
                canAllocate = { category, month ->
                    budgetLock == null &&
                        com.arthurrios.finova.domain.allocation.AllocationDrafts.isFree(dashboardState.allocationRows, category, month)
                },
                previewAllocation = dashboard::previewRepeat,
            ) }
        }
    }
    }
    }
}

@Composable
private fun tagsViewModel(): com.arthurrios.finova.ui.tags.TagsViewModel {
    val appContext = LocalContext.current.applicationContext
    return viewModel(factory = viewModelFactory { initializer { com.arthurrios.finova.ui.tags.TagsViewModel(appContext.appContainer.tagRepository()) } })
}

private fun com.arthurrios.finova.domain.notifications.NotificationTarget.route(): String = when (this) {
    is com.arthurrios.finova.domain.notifications.NotificationTarget.Transaction -> Routes.details(id)
    is com.arthurrios.finova.domain.notifications.NotificationTarget.Statement -> Routes.statement(id)
}

/** The import flow's view model, scoped to the history screen's entry so all three screens share it. */
@Composable
private fun importViewModel(owner: androidx.navigation.NavBackStackEntry, appContext: android.content.Context): com.arthurrios.finova.ui.importer.ImportViewModel {
    val names = com.arthurrios.finova.domain.model.TransactionCategory.entries.associateWith {
        it.displayName()
    }
    val untitled = androidx.compose.ui.res.stringResource(R.string.import_untitled)
    val billPaymentTitle = androidx.compose.ui.res.stringResource(R.string.import_bill_payment_title)
    return viewModel(
        viewModelStoreOwner = owner,
        factory = viewModelFactory {
            initializer {
                val container = appContext.appContainer
                com.arthurrios.finova.ui.importer.ImportViewModel(
                    container.importRepository(), container.financeRepository(), container.settings, names, untitled, billPaymentTitle,
                    // Subscriptions (2.0): a PDF import counts toward the free monthly number.
                    onApplied = { isPdf -> if (isPdf) container.entitlements.recordPdfImport() },
                )
            }
        },
    )
}

/** Dashboard back-stack key: the carousel index a finished import asks to open. */
private const val SHOW_MONTH_INDEX = "show_month_index"

/** One dashboard view model per space (family groups): personal, or one per group. */
private fun dashboardKey(groupId: String?) = "dashboard-" + (groupId ?: "personal")
