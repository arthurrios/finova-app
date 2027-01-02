package com.arthurrios.finova

import androidx.room.withTransaction
import android.app.Application
import android.content.Context
import com.arthurrios.finova.auth.AuthRepository
import com.arthurrios.finova.data.ProfileImageStore
import com.arthurrios.finova.data.UserSettingsStore
import com.arthurrios.finova.data.db.UserDatabaseProvider
import com.arthurrios.finova.data.repo.AllocationRepository
import com.arthurrios.finova.data.repo.TagRepository
import com.arthurrios.finova.data.repo.CardRepository
import com.arthurrios.finova.data.repo.FinanceRepository
import com.arthurrios.finova.security.Biometrics
import kotlinx.coroutines.launch
import kotlinx.coroutines.tasks.await

/** The app's shared objects, built once. Plays the role of the iOS singletons (`.shared`). */
class AppContainer(private val context: Context) {
    val authRepository = AuthRepository(context).also { auth ->
        // Sign-out: the next login (this one or another) starts in the personal space.
        auth.beforeSignOut = { uid -> spacePrefs.edit().remove(com.arthurrios.finova.data.groups.ActiveSpace.KEY_PREFIX + uid).apply(); activeSpaces?.second?.reset() }
    }
    val settings = UserSettingsStore(context)
    val biometrics = Biometrics(context)
    val databases = UserDatabaseProvider(context)
    val profileImages = ProfileImageStore(context)

    /** Google Drive sync (test logins only in this build). */
    val sync: com.arthurrios.finova.data.sync.SyncController by lazy { com.arthurrios.finova.data.sync.SyncController(context, this) }

    /** Family groups on Google Drive: keys, push address, alerts, group runs. */
    val groups: com.arthurrios.finova.data.groups.GroupRuntime by lazy { com.arthurrios.finova.data.groups.GroupRuntime(context, this) }

    /** The signed-in account, or the local one in a build without Firebase. */
    fun currentUid(): String = authRepository.currentUser()?.firebaseUid ?: UserDatabaseProvider.LOCAL_UID

    private var activeSpaces: Pair<String, com.arthurrios.finova.data.groups.ActiveSpace>? = null
    private val spacePrefs by lazy { context.getSharedPreferences("nituva_active_space", Context.MODE_PRIVATE) }

    /**
     * The space the screens show and write (personal or one family group) of whoever is signed in
     * (iOS `ActiveSpace`). Background work (reminders, sync repairs, seeding) always uses
     * [DataSpace.PERSONAL].
     */
    @Synchronized
    fun activeSpace(): com.arthurrios.finova.data.groups.ActiveSpace {
        val uid = currentUid()
        activeSpaces?.takeIf { it.first == uid }?.let { return it.second }
        val store = object : com.arthurrios.finova.data.groups.ActiveSpace.Store {
            override fun get(key: String) = spacePrefs.getString(key, null)
            override fun set(key: String, value: String?) {
                spacePrefs.edit().apply { if (value == null) remove(key) else putString(key, value) }.apply()
            }
        }
        val space = com.arthurrios.finova.data.groups.ActiveSpace(
            account = uid,
            store = store,
            isActiveMember = { groupId ->
                runCatching { groups.local(uid).load(groupId)?.activeMember(uid) != null }.getOrDefault(false)
            },
            rules = { groupId ->
                { action ->
                    val group = runCatching { groups.local(uid).load(groupId) }.getOrNull()
                    if (group == null) com.arthurrios.finova.domain.groups.GroupDecision.Denied(com.arthurrios.finova.domain.groups.GroupDenial.NOT_A_MEMBER)
                    else if (action == com.arthurrios.finova.domain.groups.GroupAction.GenerateRows && groups.hasHoles(groupId, uid))
                        com.arthurrios.finova.domain.groups.GroupDecision.Denied(com.arthurrios.finova.domain.groups.GroupDenial.NOT_HYDRATED)
                    else com.arthurrios.finova.domain.groups.GroupRules.decide(action, uid, group, groups.isHydrated(groupId, uid))
                }
            },
        )
        activeSpaces = uid to space
        return space
    }

    /** The active space now (see [activeSpace]). */
    fun spaceNow(): com.arthurrios.finova.data.db.DataSpace = activeSpace().current()

    /** A group changed: the active space falls back to personal if its group is gone. */
    fun recheckActiveSpace() { activeSpaces?.second?.recheck() }

    /**
     * The money data of whoever is signed in (or the local account in a build without Firebase), in
     * [space]: the active space for screens, [DataSpace.PERSONAL] for background work.
     */
    fun financeRepository(space: com.arthurrios.finova.data.db.DataSpace = spaceNow()): FinanceRepository =
        FinanceRepository(
            currentDatabase(),
            defaultRule = { settings.defaultBusinessDayRule },
            fxLatestMicros = fx::cachedLatestMicros,
            appCurrency = { settings.currencyCode },
            space = space,
            onMonthsMade = { ids ->
                runCatching {
                    wallets.copySplitToNewMonths(ids, fx::cachedLatestMicros) { currency, day -> fx.cachedClose(currency, day.toString())?.rateMicros }
                }.onFailure { android.util.Log.w("Wallet", "Split not copied to new months", it) }
            },
            familyMoney = { groups.account()?.let(groups::money) },
        )

    /** "Budget follows income" (1.7.0): settings per account and the recompute. */
    val followIncome: com.arthurrios.finova.data.BudgetFollowsIncomeService by lazy {
        com.arthurrios.finova.data.BudgetFollowsIncomeService(context, ::currentUid)
    }

    /** Foreign-currency income: rates, the lock pass and the provider defaults (1.7.0). */
    val fx: com.arthurrios.finova.data.fx.ForeignCurrencyService by lazy {
        com.arthurrios.finova.data.fx.ForeignCurrencyService(
            store = com.arthurrios.finova.data.fx.FxStore(context),
            database = { currentDatabase() },
            appCurrencyCode = { settings.currencyCode },
            activeSpace = ::spaceNow,
        ).also { service ->
            // The pass changes personal rows only, so their split parts are read and written in the
            // personal space, even while a group is open (the open group's space has none of them).
            service.afterRowsWritten = { ids ->
                personalWallets.resyncSplits(ids, service::cachedLatestMicros)
                wallets.markChanged()
            }
            service.beforeOpenPass = { sync.waitForOpenRun() }
            service.splitPartsOf = { id -> personalWallets.splitParts(id).map { it.sourceMinor } }
        }
    }

    /**
     * Wallets in other currencies (2.0). One service for the app: it reads the signed-in account's
     * database on every call, and its [com.arthurrios.finova.domain.wallet.WalletService.changes]
     * tells every screen to read again.
     */
    val wallets: com.arthurrios.finova.domain.wallet.WalletService by lazy { walletService(::spaceNow) }

    /** The main account's name, who counts in "All wallets", and the account last open on Home. */
    val accountPrefs: com.arthurrios.finova.data.AccountPrefs by lazy {
        com.arthurrios.finova.data.AccountPrefs(
            { currentDatabase() }, context.getSharedPreferences("finova_wallets", Context.MODE_PRIVATE), ::currentUid, changed = { wallets.markChanged() },
        )
    }

    /** Saves an amount for all wallets and its parts, in the space on screen. */
    fun allWalletsPlanWriter(): com.arthurrios.finova.data.AllWalletsPlanWriter {
        val repository = financeRepository()
        val database = currentDatabase()
        return com.arthurrios.finova.data.AllWalletsPlanWriter(
            wallets, repository, allocationRepository(),
            transaction = { block -> database.withTransaction { block() } },
            optOutMain = { followIncome.optOut(it, repository.space.groupId) },
        )
    }

    /** The same wallets, always in the personal space: for the rate pass, which changes personal rows only. */
    private val personalWallets: com.arthurrios.finova.domain.wallet.WalletService by lazy {
        walletService { com.arthurrios.finova.data.db.DataSpace(null, currentUid()) }
    }

    private fun walletService(space: () -> com.arthurrios.finova.data.db.DataSpace) =
        com.arthurrios.finova.domain.wallet.WalletService(
            store = com.arthurrios.finova.data.repo.RoomWalletStore(
                database = { currentDatabase() },
                prefs = context.getSharedPreferences("finova_wallets", Context.MODE_PRIVATE),
                uid = ::currentUid,
                space = space,
            ),
            mainCurrencyProvider = { settings.currencyCode },
            savedDefaults = { code -> fx.store.providerDiffMicros(code) to fx.store.providerFeeBps(code) },
            legTitle = { toWallet, name ->
                context.getString(if (toWallet) R.string.wallet_leg_to else R.string.wallet_leg_from, name)
            },
        )

    fun cardRepository(space: com.arthurrios.finova.data.db.DataSpace = spaceNow()): CardRepository = CardRepository(currentDatabase(), space)

    fun allocationRepository(space: com.arthurrios.finova.data.db.DataSpace = spaceNow()): AllocationRepository = AllocationRepository(currentDatabase(), space)

    fun importRepository(space: com.arthurrios.finova.data.db.DataSpace = spaceNow()): com.arthurrios.finova.data.repo.ImportRepository =
        com.arthurrios.finova.data.repo.ImportRepository(currentDatabase(), financeRepository(space))

    fun currentDatabase() = databases.forUser(currentUid())

    /** Backups of whoever is signed in (Settings → Backups). */
    fun backupService(): com.arthurrios.finova.data.backup.BackupService =
        com.arthurrios.finova.data.backup.BackupService.forUser(context, currentUid())

    /** A backup of the open database, now. Disk work: call it off the main thread. */
    fun createBackup(tag: String = com.arthurrios.finova.data.backup.BackupNaming.MANUAL) =
        backupService().createBackup(currentDatabase(), tag)

    private var tags: TagRepository? = null
    private var history: com.arthurrios.finova.notifications.NotificationHistoryStore? = null

    /** Ads (1.7.0): off unless Remote Config turns them on. Never for Plus / Founders (2.0). See docs/ads-plan.md. */
    val ads: com.arthurrios.finova.ads.AdsController by lazy {
        com.arthurrios.finova.ads.AdsController(context, hidesAds = { entitlements.hidesAds }) { authRepository.currentUser()?.firebaseUid }
    }

    /** Subscriptions (2.0): Google Play Billing. */
    val billing: com.arthurrios.finova.data.purchases.PlayBillingGateway by lazy {
        com.arthurrios.finova.data.purchases.PlayBillingGateway(context).also { gateway ->
            gateway.onPurchasesUpdated = { refreshEntitlements() }
        }
    }

    /** Subscriptions (2.0): the one "may the user do this?" for every screen. See docs/subscription-plan.md. */
    /** PLUS-UID-FALLBACK is logged once per launch. */
    @Volatile private var loggedUidFallback = false

    val entitlements: com.arthurrios.finova.data.purchases.Entitlements by lazy {
        com.arthurrios.finova.data.purchases.Entitlements(
            gateway = billing,
            store = com.arthurrios.finova.data.purchases.SharedPrefsStore(
                context.getSharedPreferences("nituva_entitlements", Context.MODE_PRIVATE),
            ),
            currentUid = {
                val uid = authRepository.currentUser()?.firebaseUid
                // Same check as iOS PLUS-UID-FALLBACK: the app has a saved user but Firebase has none.
                // Logged once per launch; the uid itself is never logged.
                if (uid != null && !loggedUidFallback &&
                    com.google.firebase.FirebaseApp.getApps(context).isNotEmpty() &&
                    com.google.firebase.auth.FirebaseAuth.getInstance().currentUser == null
                ) {
                    loggedUidFallback = true
                    android.util.Log.w(com.arthurrios.finova.data.purchases.Entitlements.TAG,
                        "PLUS-UID-FALLBACK: Firebase has no current user; using the saved app user")
                }
                uid
            },
            accountCreatedMillis = {
                if (com.google.firebase.FirebaseApp.getApps(context).isEmpty()) null
                else com.google.firebase.auth.FirebaseAuth.getInstance().currentUser?.metadata?.creationTimestamp
            },
            licenseKey = BuildConfig.PLAY_LICENSE_KEY,
            log = { android.util.Log.i(com.arthurrios.finova.data.purchases.Entitlements.TAG, it) },
            installMillis = {
                runCatching { context.packageManager.getPackageInfo(context.packageName, 0).firstInstallTime }.getOrNull()
            },
            reloadAccount = { done ->
                val user = if (com.google.firebase.FirebaseApp.getApps(context).isEmpty()) null
                else com.google.firebase.auth.FirebaseAuth.getInstance().currentUser
                user?.reload()?.addOnCompleteListener { done() }
            },
            fetchGift = fetchGift@{
                if (com.google.firebase.FirebaseApp.getApps(context).isEmpty()) return@fetchGift null
                val user = com.google.firebase.auth.FirebaseAuth.getInstance().currentUser ?: return@fetchGift null
                val projectId = com.google.firebase.FirebaseApp.getInstance().options.projectId
                    ?: return@fetchGift com.arthurrios.finova.data.purchases.GiftFetchResult.Failed
                val token = runCatching {
                    user.getIdToken(false).await().token
                }.getOrNull() ?: return@fetchGift com.arthurrios.finova.data.purchases.GiftFetchResult.Failed
                kotlinx.coroutines.withContext(kotlinx.coroutines.Dispatchers.IO) {
                    com.arthurrios.finova.data.purchases.GiftList.fetch(projectId, user.email, user.uid, token, System.currentTimeMillis())
                }
            },
        )
    }

    private val entitlementScope = kotlinx.coroutines.MainScope()

    /** Reads Play purchases again (start, onResume, after a purchase flow). */
    fun refreshEntitlements() {
        entitlementScope.launch { runCatching { entitlements.refreshStore() } }
        entitlementScope.launch { runCatching { entitlements.refreshGift() } }
    }

    /** Once at launch: purchases, Remote Config, and the account listener for the Founder flag. */
    fun startEntitlements() {
        refreshEntitlements()
        if (com.google.firebase.FirebaseApp.getApps(context).isEmpty()) return
        com.google.firebase.auth.FirebaseAuth.getInstance().addAuthStateListener {
            entitlements.accountChanged()
            entitlementScope.launch { runCatching { entitlements.refreshGift() } }
        }
        val config = com.google.firebase.remoteconfig.FirebaseRemoteConfig.getInstance()
        fun read() = entitlements.applyRemote(com.arthurrios.finova.data.purchases.EntitlementsRemote.read(config))
        read() // last activated values: work offline after one fetch
        config.fetchAndActivate().addOnCompleteListener { read() }
    }

    val notificationSettings = com.arthurrios.finova.notifications.NotificationSettingsStore(context)

    /** Drops or rewrites a reminder in the shade whose transaction was deleted or changed (any path). */
    val reminderSweep: com.arthurrios.finova.notifications.ReminderSweep by lazy {
        com.arthurrios.finova.notifications.ReminderSweep(context, this)
    }

    /** The guides. One for the app, so a guide survives moving between screens. */
    val coachMarks: com.arthurrios.finova.ui.coachmarks.CoachMarkCenter by lazy {
        com.arthurrios.finova.ui.coachmarks.CoachMarkCenter(
            store = com.arthurrios.finova.domain.coachmarks.CoachMarkStateStore(
                com.arthurrios.finova.data.SharedCoachMarkPreferences(context),
            ),
            data = {
                com.arthurrios.finova.data.CoachMarkLedger.facts(
                    financeRepository(com.arthurrios.finova.data.db.DataSpace.PERSONAL), cardRepository(com.arthurrios.finova.data.db.DataSpace.PERSONAL), allocationRepository(com.arthurrios.finova.data.db.DataSpace.PERSONAL),
                    group = groups.coachMarkFact(),
                    canCreateGroup = entitlements.canOwnGroup,
                    canAddInGroup = groups.canAddInGroup(),
                    hasOtherWallets = wallets.hasWallets(),
                    choosesCardWallet = wallets.cardWallets().isNotEmpty(),
                )
            },
            currentUid = ::currentUid,
            scope = kotlinx.coroutines.MainScope(),
            isInGroup = { spaceNow().isGroup },
        )
    }

    /** The sent-notification list of whoever is signed in. */
    @Synchronized
    fun notificationHistory(): com.arthurrios.finova.notifications.NotificationHistoryStore {
        val uid = currentUid()
        history?.takeIf { it.uid == uid }?.let { return it }
        return com.arthurrios.finova.notifications.NotificationHistoryStore(context, uid).also { history = it }
    }

    /** One per account, shared by every screen so a change shows everywhere at once. */
    @Synchronized
    fun tagRepository(): TagRepository {
        val uid = currentUid()
        tags?.takeIf { it.uid == uid }?.let { return it }
        return TagRepository(context, uid).also { tags = it }
    }

    private var categories: Pair<String, com.arthurrios.finova.data.repo.CategoryRepository>? = null
    private var categoriesJob: kotlinx.coroutines.Job? = null
    private val categoryScope = kotlinx.coroutines.MainScope()

    /**
     * The categories of whoever is signed in (custom categories, 2.0). The first call for an
     * account seeds the 27 defaults and starts feeding `CategoryCatalog`, which every screen reads.
     */
    @Synchronized
    fun categoryRepository(): com.arthurrios.finova.data.repo.CategoryRepository {
        val uid = currentUid()
        categories?.takeIf { it.first == uid }?.let { return it.second }
        categoriesJob?.cancel()
        com.arthurrios.finova.domain.model.CategoryCatalog.reset()
        val repo = com.arthurrios.finova.data.repo.CategoryRepository(currentDatabase(), spaces = activeSpace().space)
        categories = uid to repo
        categoriesJob = repo.start(categoryScope)
        return repo
    }

    /**
     * Starts the category catalog at launch, so a screen that opens first (a restore after the
     * process was killed, a tapped notification) shows custom, hidden and renamed categories, not
     * only the 27 defaults. Signed out, nothing starts: no account to read, and the dashboard
     * starts it after sign-in. A build without Firebase always uses the local account.
     */
    fun startCategoriesIfSignedIn() {
        val noFirebase = com.google.firebase.FirebaseApp.getApps(context).isEmpty()
        if (noFirebase || authRepository.currentUser() != null) categoryRepository()
    }

    /** Deletes this account's data on this phone: its database, photo, tags and saved details. */
    fun clearLocalData(uid: String) {
        databases.close()
        context.deleteDatabase(com.arthurrios.finova.data.db.FinovaDatabase.fileName(uid))
        profileImages.delete(uid)
        settings.forgetUser(uid)
        coachMarks.forget(uid)
        TagRepository(context, uid).removeAll()
        tags = null
        spacePrefs.edit().remove(com.arthurrios.finova.data.groups.ActiveSpace.KEY_PREFIX + uid).apply()
        activeSpaces = null
        categoriesJob?.cancel()
        categories = null
        com.arthurrios.finova.domain.model.CategoryCatalog.reset()
        com.arthurrios.finova.notifications.NotificationHistoryStore(context, uid).removeAll()
        history = null
    }
}

class FinovaApplication : Application() {
    val container: AppContainer by lazy { AppContainer(this) }

    override fun onCreate() {
        super.onCreate()
        // PDFBox reads its fonts and glyph lists from the APK's assets; once, before any PDF opens.
        com.tom_roush.pdfbox.android.PDFBoxResourceLoader.init(applicationContext)
        // Family groups: a refused group write shows the lock message instead of crashing.
        com.arthurrios.finova.ui.groups.GroupWriteRefusals.install()
        container.startCategoriesIfSignedIn()
        // Subscriptions (2.0): purchases + Founder flag from launch, so no ad shows to a payer.
        container.startEntitlements()
        com.arthurrios.finova.notifications.DailyNotificationWorker.schedule(this)
        // App Check proves calls to the notice relay come from this app (no sign-in is sent).
        com.arthurrios.finova.debug.AppCheckSetup.install()
        // Family group alerts: make sure the groups know this phone's current push address.
        container.groups.refreshPushToken()
        // A deleted group's relay entry that could not be removed yet: try again.
        container.groups.sender.retryPendingDeletes()
        container.groups.retryAccountExits()
        // A Drive copy an account delete could not remove: try again, quietly, off the main thread.
        Thread {
            runCatching { container.sync.retryPendingCloudErase() }
                .onFailure { android.util.Log.w("NituvaSync", "Pending cloud delete retry failed", it) }
        }.start()
    }
}

val Context.appContainer: AppContainer get() = (applicationContext as FinovaApplication).container
