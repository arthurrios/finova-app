package com.arthurrios.finova.data.groups

import android.content.Context
import android.util.Log
import androidx.work.Constraints
import androidx.work.CoroutineWorker
import androidx.work.ExistingWorkPolicy
import androidx.work.ForegroundInfo
import androidx.work.NetworkType
import androidx.work.OneTimeWorkRequestBuilder
import androidx.work.OutOfQuotaPolicy
import androidx.work.WorkManager
import androidx.work.WorkerParameters
import androidx.work.workDataOf
import com.arthurrios.finova.AppContainer
import com.arthurrios.finova.appContainer
import com.arthurrios.finova.data.db.DataSpace
import com.arthurrios.finova.data.db.SyncDeviceId
import com.arthurrios.finova.data.sync.GoogleDriveAuth
import com.arthurrios.finova.data.sync.PrefsSeqStore
import com.arthurrios.finova.domain.groups.DriveGroupCloud
import com.arthurrios.finova.domain.groups.GroupActivityNotifier
import com.arthurrios.finova.domain.groups.gets
import com.arthurrios.finova.domain.groups.GroupActivityText
import com.arthurrios.finova.domain.groups.GroupDenial
import com.arthurrios.finova.domain.groups.GroupDeviceKeyStore
import com.arthurrios.finova.domain.groups.GroupDeviceKeys
import com.arthurrios.finova.domain.groups.GroupDriveRunner
import com.arthurrios.finova.domain.groups.GroupDriveService
import com.arthurrios.finova.domain.groups.GroupNoticeIncoming
import com.arthurrios.finova.domain.groups.IncomingNotice
import com.arthurrios.finova.domain.groups.ShownNotices
import com.arthurrios.finova.domain.groups.GroupKeyStore
import com.arthurrios.finova.domain.groups.GroupNoticeData
import com.arthurrios.finova.domain.groups.GroupNoticeRun
import com.arthurrios.finova.domain.groups.GroupServiceException
import com.arthurrios.finova.domain.ledger.LedgerCalculator
import com.google.firebase.messaging.FirebaseMessaging
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.flow.flowOn
import kotlinx.coroutines.withContext

/**
 * The app's family group pieces on Google Drive, for the signed-in login: the sealed key store, the
 * push address, alerts, and group runs (in [GroupPullWorker]). Screens come in plan step 8.
 */
class GroupRuntime(private val context: Context, private val container: AppContainer) {
    private val noticePrefs = context.getSharedPreferences("group_notices", Context.MODE_PRIVATE)
    private val seqPrefs = context.getSharedPreferences("sync_drive_group_seq", Context.MODE_PRIVATE)
    private val activityPrefs = context.getSharedPreferences("group_activity", Context.MODE_PRIVATE)

    val pushTokens = PushTokenStore(PrefsStringStore(noticePrefs))
    val keys: GroupKeyStore by lazy { SealedGroupKeyStore.forApp(context) }
    val auth: GoogleDriveAuth by lazy { GoogleDriveAuth.forGroups(context) }
    val deviceId: String by lazy { SyncDeviceId.current(context) }

    /** The login group runs are for (the same as personal sync). */
    fun account(): String? = container.sync.syncAccount()

    fun local(account: String): RoomGroupLocalSpace {
        val database = container.databases.forUser(account)
        return RoomGroupLocalSpace.forDatabase(database, deviceId) { tag -> container.backupService().createBackup(database, tag) }
    }

    /**
     * "Member alerts", this phone only. Off also takes this phone's push address out of the group at
     * the next run (started now), so the other phones stop sending to it.
     */
    fun setAlertsOn(groupId: String, account: String, on: Boolean) {
        activityPrefs.edit().putBoolean(GroupActivityNotifier.enabledKey(groupId, account), on).apply()
        requestPull("member alerts switch")
    }

    /** "Notify me about changes" for one group (default on). */
    fun alertsOn(groupId: String, account: String): Boolean {
        val key = GroupActivityNotifier.enabledKey(groupId, account)
        return GroupActivityNotifier.isEnabled(if (activityPrefs.contains(key)) activityPrefs.getBoolean(key, true) else null)
    }

    /** What limited people get and send (private family sharing). */
    fun parts(account: String): com.arthurrios.finova.domain.groups.FamilyDriveParts {
        val local = local(account)
        return com.arthurrios.finova.domain.groups.FamilyDriveParts(
            local, auth::groupBackend, keys,
            ledgers = { groupId, login, withBalance -> kotlinx.coroutines.runBlocking { ledgers(groupId, login, withBalance) } },
            refused = { FamilyMoneyService.refused(it, local) },
            log = { Log.i(TAG, it) },
        )
    }

    /** The group's months as the family rules read them. */
    suspend fun ledgers(groupId: String, account: String, withBalance: Boolean = true): Map<String, com.arthurrios.finova.domain.groups.FamilyLedger> {
        val space = DataSpace(groupId, account)
        val finance = container.financeRepository(space)
        return com.arthurrios.finova.domain.groups.FamilyLedgerReader.ledgers(
            finance.ledgerRows.first(), container.allocationRepository(space).all.first(), if (withBalance) finance.balanceOffset.first() else null,
            java.time.LocalDate.now(), com.arthurrios.finova.domain.groups.FamilySettings(local(account)).visibility(groupId),
        )
    }

    /** Money between Personal and the groups of this login. */
    fun money(account: String): FamilyMoneyService {
        val database = container.databases.forUser(account)
        val parts = parts(account)
        return FamilyMoneyService(
            account = account, db = { database.openHelper.writableDatabase }, local = local(account),
            transaction = { block -> database.runInTransaction(block) },
            currency = { container.settings.currencyCode }, text = ::activityText,
            personal = { withEntries ->
                kotlinx.coroutines.runBlocking {
                    val finance = container.financeRepository(DataSpace(null, account))
                    com.arthurrios.finova.domain.groups.FamilyLedgerReader.personal(
                        finance.ledgerRows.first(), finance.balanceOffset.first(), account, withEntries, java.time.LocalDate.now(),
                    )
                }
            },
            sharedText = parts::sharedText,
        )
    }

    // Private family sharing: what this phone tells by itself. Nothing is sent to a limited person's push address.

    /** The open group as a limited person sees it. Null: this login sees the whole group. Off the main thread. */
    suspend fun familySpace(groupId: String, account: String): com.arthurrios.finova.domain.groups.FamilySpace? {
        val local = local(account)
        if (!com.arthurrios.finova.domain.groups.FamilySettings(local).isLimited(account, groupId)) return null
        val rows = container.financeRepository(DataSpace(groupId, account)).ledgerRows.first()
        return com.arthurrios.finova.domain.groups.FamilySpace.load(groupId, account, local) {
            com.arthurrios.finova.domain.groups.FamilyLedgerReader.entries(rows)
        }
    }

    /** [familySpace], again after every change of the group or its rows. Null at once in Personal. */
    fun familyFlow(groupId: String?, account: String?): kotlinx.coroutines.flow.Flow<com.arthurrios.finova.domain.groups.FamilySpace?> {
        if (groupId == null || account == null) return kotlinx.coroutines.flow.flowOf(null)
        return kotlinx.coroutines.flow.combine(changes, container.financeRepository(DataSpace(groupId, account)).ledgerRows) { _, rows ->
            com.arthurrios.finova.domain.groups.FamilySpace.load(groupId, account, local(account)) {
                com.arthurrios.finova.domain.groups.FamilyLedgerReader.entries(rows)
            }
        }.flowOn(kotlinx.coroutines.Dispatchers.IO)
    }

    fun isLimited(groupId: String?, account: String?): Boolean = groupId != null && account != null &&
        com.arthurrios.finova.domain.groups.FamilySettings(local(account)).isLimited(account, groupId)

    /** Limits, allocations and balance of a limited person. With the group's alerts off it still remembers, and tells nothing. */
    @Synchronized fun checkFamily(groupId: String, account: String) {
        val local = local(account)
        val key = com.arthurrios.finova.domain.groups.FamilyAlertRules.stateKey(groupId, account)
        val held = local.state(key)
        val space = kotlinx.coroutines.runBlocking { familySpace(groupId, account) }
        val access = space?.person?.access
        if (space == null || access == null) {
            // Sees everything again: a later limit starts afresh.
            if (held != null) local.setState(key, null)
            return
        }
        val group = local.load(groupId)?.takeIf { space.hasArrived } ?: return
        val month = java.time.YearMonth.now()
        val old = com.arthurrios.finova.domain.groups.FamilyAlertState.read(held)
        val (news, state) = com.arthurrios.finova.domain.groups.FamilyAlertRules.check(
            access, space.view(month), com.arthurrios.finova.domain.groups.FamilyPartView.monthKey(month), old,
        )
        if (state != old) local.setState(key, state.text)
        val lookup = RoomRowLookup(container.databases.forUser(account))
        val text = activityText()
        val name = com.arthurrios.finova.domain.groups.FamilyAlertRules.categoryName(text) { category ->
            if (category.startsWith("custom_")) lookup.row("Categories", "key", category)?.get("name") as? String else null
        }
        val lines = com.arthurrios.finova.domain.groups.FamilyAlertRules.lines(news, space.ownerName, group.currency, text, name)
        tell(lines.map {
            com.arthurrios.finova.domain.groups.GroupActivityNotice(groupId, group.ownerUid, "${group.name}: $it", groupName = group.name, headline = it)
        }, account)
    }

    /**
     * Changes nobody sends an encrypted alert for: those of a limited person, which the others find in the
     * group's files; and, on a limited person's phone, everyone's that they may see.
     */
    private fun familyNews(run: com.arthurrios.finova.domain.groups.GroupRunChanges, database: androidx.room.RoomDatabase) {
        if (run.wasFirstPull || run.changed.isEmpty() || !alertsOn(run.groupId, run.account)) return
        val local = local(run.account)
        val settings = com.arthurrios.finova.domain.groups.FamilySettings(local)
        val group = local.load(run.groupId) ?: return
        val now = System.currentTimeMillis() / 1000
        var news = if (settings.isLimited(run.account, run.groupId)) {
            val access = settings.member(run.account, run.groupId)?.access ?: return
            if (!access.gets(com.arthurrios.finova.domain.groups.FamilyAlert.ACTIVITY)) return
            com.arthurrios.finova.domain.groups.FamilyAlertRules.visible(run, access, settings.visibility(run.groupId), now, java.time.ZoneId.systemDefault())
        } else {
            val limited = settings.members(run.groupId).filter { it.isLimited && !group.isOwner(it.uid) }.map { it.uid }.toSet()
            val keep = run.changed.filterTo(mutableSetOf()) { run.makers[it] in limited }
            run.copy(changed = keep, makers = run.makers.filterKeys { it in keep }, before = run.before.filterKeys { it in keep }, after = run.after.filterKeys { it in keep })
        }
        news = GroupActivityNotifier.withoutShown(news, shown.shownRows(now))
        if (news.changed.isEmpty()) return
        val notices = GroupActivityNotifier.notices(news, group, activityText(), RoomRowLookup(database)).filter { it.memberUid != run.account }
            .map { notice ->
                val own = news.changed.filter { news.makers[it] == notice.memberUid }.ifEmpty { news.changed }
                notice.copy(rows = own.map { "${it.table}|${it.id}" }.sorted())
            }
        tell(notices, run.account)
    }

    /** An alert made on this phone, in the group's channel and in the in-app list. */
    private fun tell(notices: List<com.arthurrios.finova.domain.groups.GroupActivityNotice>, account: String) {
        val now = System.currentTimeMillis() / 1000
        for (notice in notices) {
            if (!alertsOn(notice.groupId, account)) continue
            val content = notice.content(java.util.UUID.randomUUID().toString(), notice.rows)
            val (title, body) = content.shown(com.arthurrios.finova.domain.groups.GroupNoticeTime.suffix(content.t, now, java.time.ZoneId.systemDefault(), activityText()))
            val stacked = content.w != null
            val show = IncomingNotice.Show(
                notice.groupId, content.id, title, body, if (stacked) emptyList() else content.d, content.r, time = content.t,
                headline = if (stacked) content.b else null, stack = if (stacked) content.d else emptyList(), lines = content.e ?: emptyList(),
                listOnly = com.arthurrios.finova.domain.groups.GroupNoticeTime.isStale(content.t, now),
            )
            if (content.r.isNotEmpty()) shown.record(content.id, content.r, now)
            if (!show.listOnly) poster.show(show)
            runCatching { keepInList(show) }.onFailure { Log.w(TAG, "Group alert not listed", it) }
        }
    }

    private fun activityText(): GroupActivityText = java.util.Locale.getDefault().let { GroupActivityText.forLanguage(it.toLanguageTag(), it) }

    private val webAccess = com.arthurrios.finova.domain.groups.GroupWebAccess(
        name = { groupId -> account()?.let { local(it).load(groupId)?.name } }, keys = keys, log = { Log.i(TAG, it) }, files = { container.sync.personalFiles() },
    )

    private fun runner(account: String): GroupDriveRunner {
        val local = local(account)
        val money = money(account)
        val database = container.databases.forUser(account)
        return GroupDriveRunner(
            local = local,
            backend = auth::groupBackend,
            keys = keys,
            seqStore = { target, login -> PrefsSeqStore(seqPrefs, "${DriveGroupCloud.space(target.groupId)}${target.storeVariant}.$login", deviceId) },
            backup = { tag -> runCatching { container.backupService().createBackup(database, tag) }.isSuccess },
            log = { Log.i(TAG, it) },
            notices = GroupNoticeRun(
                local, pushTokens::get, ::alertsOn, log = { Log.i(TAG, it) }, sender = sender,
                text = { java.util.Locale.getDefault().let { GroupActivityText.forLanguage(it.toLanguageTag(), it) } },
                lookup = RoomRowLookup(database),
                deviceKeys = deviceKeys,
                profilePhoto = container.profileImages::bytes, shrinkPhoto = ::smallPhoto,
                shrinkForRelay = { file, side, quality -> com.arthurrios.finova.data.ProfileImageStore.square(file, side, quality) },
            ),
            onChanged = { run ->
                GroupChangeLogStore.record(database.openHelper.writableDatabase, run)
                runCatching { familyNews(run, database) }.onFailure { Log.w(TAG, "Family news not shown", it) }
            },
            family = com.arthurrios.finova.domain.groups.FamilyRun(parts(account), refreshShared = money::refreshShared, settle = money::settle) { groupId ->
                checkFamily(groupId, account)
                val notices = money.notices(groupId)
                if (notices.isNotEmpty()) tell(notices, account)
            },
            webAccess = webAccess,
        )
    }

    // The group service (plan step 8: the screens call it, off the main thread)

    private val _changes = kotlinx.coroutines.flow.MutableStateFlow(0)

    /** Bumps on every group change made here or pulled: the group screens reload on it. */
    val changes: kotlinx.coroutines.flow.StateFlow<Int> = _changes

    fun notifyChanged() {
        _changes.value += 1
        container.recheckActiveSpace()
    }

    private fun smallPhoto(file: ByteArray) =
        com.arthurrios.finova.data.ProfileImageStore.square(file, com.arthurrios.finova.domain.groups.GroupMemberPhotos.SIDE)

    /** The members' photos of one group, mine from this phone when it has one. */
    fun photos(groupId: String, account: String): Map<String, ByteArray> {
        val mine = container.profileImages.bytes(account)?.let(::smallPhoto)
        return com.arthurrios.finova.domain.groups.GroupMemberPhotos(local(account)).load(groupId) +
            (mine?.let { mapOf(account to it) } ?: emptyMap())
    }

    /** The faces of the open group; none in the personal space. Reads the database: off the main thread. */
    fun faces(groupId: String?): com.arthurrios.finova.ui.groups.GroupFaces {
        val account = account() ?: return com.arthurrios.finova.ui.groups.GroupFaces.NONE
        val group = groupId?.let(local(account)::load) ?: return com.arthurrios.finova.ui.groups.GroupFaces.NONE
        return com.arthurrios.finova.ui.groups.GroupFaces.of(group, photos(groupId, account))
    }

    /** A new profile photo: the screens draw it, and every group gets it. */
    fun onNewPhoto() {
        notifyChanged()
        val account = account() ?: return
        if (auth.isConnected && local(account).registeredZones(account).any { it.isDrive }) requestPull("profile photo")
    }

    /**
     * The row that gives a month of a wallet currency's plan its amount: the month's own, else the
     * repeating one that covers it. Null in the personal space.
     */
    fun walletAllocationUuid(currency: String, category: String, month: java.time.YearMonth): String? {
        val account = account() ?: return null
        val groupId = container.spaceNow().groupId ?: return null
        val at = month.year * 100 + month.monthValue
        return container.databases.forUser(account).openHelper.writableDatabase.query(
            """SELECT uuid FROM currency_budget_allocations
                WHERE shared_group_id = ? AND currency = ? AND category_key = ? AND is_deleted = 0
                  AND (month = ? OR (is_recurring = 1 AND month < ?))
                ORDER BY (month = ? AND is_recurring = 0) DESC, month DESC, id DESC LIMIT 1""",
            arrayOf<Any?>(groupId, currency, category, at, at, at),
        ).use { if (it.moveToFirst()) it.getString(0) else null }
    }

    /** The person must choose the group's files in Google's list: the group screen shows a row. */
    fun needsFilePick(groupId: String, account: String): Boolean {
        // The owner moved the group to new files.
        if (service(account).mustChooseNewFiles(groupId, account)) return true
        val place = local(account).zone(groupId, account)?.driveFolderId?.let(com.arthurrios.finova.domain.groups.DriveSlotPlace::parse)
        return place != null && auth.slotAccess.needsPick(place.folder)
    }

    /**
     * Nothing more comes until the person chooses files, so Home says it too. Not yet true for a new part
     * this phone did not look at: that one may only need the next sync.
     */
    fun waitsForFiles(groupId: String, account: String): Boolean {
        val next = service(account).nextFiles(groupId, account) ?: return needsFilePick(groupId, account)
        return com.arthurrios.finova.domain.groups.DriveSlotPlace.parse(next)?.let { auth.slotAccess.needsPick(it.folder) } == true
    }

    /** The row and Home's button "Choose the group's files". */
    fun chooseFiles(groupId: String, account: String) {
        service(account).chooseFiles(groupId, account)
        clearFilesNotice(groupId, account)
    }

    /** The phone alert about new files goes once they are chosen. */
    private fun clearFilesNotice(groupId: String, account: String) {
        if (runCatching { waitsForFiles(groupId, account) }.getOrDefault(true)) return
        poster.clear("move-$groupId")
    }

    /** This login's name, for its member row. */
    fun myName(): String = container.authRepository.currentUser()?.name ?: ""

    /**
     * How this login stands with groups, for the guides. Limited: the group on screen is one this person
     * sees only a part of.
     */
    suspend fun coachMarkFact(): com.arthurrios.finova.domain.coachmarks.CoachMarkGroupFact =
        kotlinx.coroutines.withContext(kotlinx.coroutines.Dispatchers.IO) {
            val mine = account()
            val isMember = mine != null && runCatching { groups(mine).any { it.activeMember(mine) != null } }.getOrDefault(false)
            if (isLimited(container.spaceNow().groupId, mine)) com.arthurrios.finova.domain.coachmarks.CoachMarkGroupFact.Limited
            else if (isMember) com.arthurrios.finova.domain.coachmarks.CoachMarkGroupFact.Member
            else com.arthurrios.finova.domain.coachmarks.CoachMarkGroupFact.None
        }

    /** A limited person may add their own expenses to the group on screen. */
    suspend fun canAddInGroup(): Boolean = withContext(kotlinx.coroutines.Dispatchers.IO) {
        val mine = account()
        val groupId = container.spaceNow().groupId
        mine != null && groupId != null && isLimited(groupId, mine) && money(mine).mayAdd(groupId)
    }

    /** The Drive groups of [account] on this phone (any member state). */
    fun groups(account: String): List<com.arthurrios.finova.domain.groups.FamilyGroup> {
        val local = local(account)
        return local.registeredZones(account).filter { it.isDrive }.mapNotNull { local.load(it.groupId) }
    }

    /** The group is about to be read again from the start: the app must not fill in months now ([GroupReread]). */
    fun hasHoles(groupId: String, account: String): Boolean =
        runCatching { com.arthurrios.finova.domain.groups.GroupReread.isOwed(groupId, account, local(account)) }.getOrDefault(true)

    fun isHydrated(groupId: String, account: String): Boolean =
        runCatching { local(account).syncStore(groupId, account).firstPullDone }.getOrDefault(false)

    /** Make, invite, join, permissions, remove, leave and delete, for the signed-in [account]. */
    fun service(account: String): GroupDriveService {
        val database = container.databases.forUser(account)
        val runner = runner(account)
        return GroupDriveService(
            local = local(account),
            backendProvider = auth::groupBackend,
            keys = keys,
            runGroup = { target, login -> runner.run(target, login).also { notifyChanged() } },
            backup = { tag -> runCatching { container.backupService().createBackup(database, tag) }.isSuccess },
            canOwnGroups = { container.entitlements.canOwnGroup },
            notices = sender,
            log = { Log.i(TAG, it) },
            changed = ::notifyChanged,
            runBridge = { older, login -> runner.run(older, login, bridge = true).also { notifyChanged() } },
            parts = parts(account),
            webAccess = webAccess,
        ).also { runner.onMembersChanged = it::applyFolderPermissions }
    }

    /** Once per move: "<group> has new files in Google Drive. Open the group and choose them." */
    private fun mustChooseFiles(group: com.arthurrios.finova.domain.groups.FamilyGroup, moveTag: String) {
        notifyChanged() // Home and the group screen show the step.
        val key = "move-notice.${group.id}.$moveTag"
        if (noticePrefs.getBoolean(key, false)) return
        noticePrefs.edit().putBoolean(key, true).apply()
        poster.local(group.id, "move-${group.id}", context.getString(com.arthurrios.finova.R.string.groups_files_notice, group.name))
    }

    /** One run of every Drive group, and the next step of each move (the group worker). */
    internal fun syncAll(account: String, reason: String?) {
        val before = local(account).registeredZones(account).map { it.groupId }.toSet()
        service(account).syncAll(account, ::mustChooseFiles) { zone, error ->
            Log.w(TAG, "Group ${zone.groupId.take(8)} run failed ($reason)", error)
            if (error is com.arthurrios.finova.domain.groups.DriveSlotException.NotAllPicked) notifyChanged()
        }
        // Chosen on another way, or the group is gone.
        before.forEach { clearFilesNotice(it, account) }
    }

    /** Who added this row and who changed what since. Null for a personal row. */
    fun history(table: String, uuid: String): com.arthurrios.finova.domain.groups.GroupRowHistory? {
        val account = account() ?: return null
        return GroupChangeLogStore.load(container.databases.forUser(account).openHelper.writableDatabase, table, uuid, account, local(account)::load)
    }

    // Personal data in and out of a group (iOS `GroupPersonalCopy.run` and `GroupPersonalMerge.run`)

    /** The owner can start this group from their personal data: it is downloaded and still empty. */
    fun canCopyPersonal(group: com.arthurrios.finova.domain.groups.FamilyGroup, account: String): Boolean =
        group.isOwner(account) && isHydrated(group.id, account) &&
            runCatching { GroupPersonalCopy.isAvailable(container.databases.forUser(account).openHelper.writableDatabase, group.id) }.getOrDefault(false)

    /**
     * Copies the personal rows into the group, opens the group, and sets its starting balance so
     * today's balance is the personal one. Not cancelled halfway: rows without their balance are wrong.
     */
    suspend fun copyPersonal(groupId: String, account: String): GroupPersonalCopy.Summary = withContext(NonCancellable) {
        requireDownloaded(groupId, account, ownerOnly = true)
        val space = container.activeSpace()
        space.switchTo(null)
        val balance = balanceToday(DataSpace(null, account))
        val database = container.databases.forUser(account)
        val summary = database.runInTransaction(java.util.concurrent.Callable {
            GroupPersonalCopy.copyRows(database.openHelper.writableDatabase, groupId, account)
        })
        if (!space.switchTo(groupId)) throw GroupCopyException("the group can not be opened")
        val difference = balance - balanceToday(space.current())
        if (difference != 0L) {
            val repository = container.financeRepository(space.current())
            repository.setBalanceOffset(repository.balanceOffset.first() + difference)
        }
        container.wallets.markChanged()
        notifyChanged()
        Log.i(TAG, "Group ${groupId.take(8)}: started from personal, ${summary.transactions} transactions")
        summary
    }

    /** A backup, then the group's rows into personal, which is the open space afterwards. */
    suspend fun copyToPersonal(groupId: String, account: String): GroupPersonalMerge.Summary = withContext(NonCancellable) {
        requireDownloaded(groupId, account, ownerOnly = false)
        val database = container.databases.forUser(account)
        runCatching { container.backupService().createBackup(database, "pre-group-merge") }
            .onFailure { throw GroupServiceException.BackupFailed() }
        container.activeSpace().switchTo(null)
        val summary = database.runInTransaction(java.util.concurrent.Callable {
            GroupPersonalMerge.mergeRows(database.openHelper.writableDatabase, groupId, account)
        })
        container.wallets.markChanged()
        notifyChanged()
        Log.i(TAG, "Group ${groupId.take(8)}: copied to personal, ${summary.updated} updated, ${summary.added} added")
        summary
    }

    private fun requireDownloaded(groupId: String, account: String, ownerOnly: Boolean) {
        val group = local(account).load(groupId)
        val denial = when {
            group?.activeMember(account) == null -> GroupDenial.NOT_A_MEMBER
            ownerOnly && !group.isOwner(account) -> GroupDenial.ONLY_OWNER
            // Before the first full download a part of the group would be read as the whole.
            !isHydrated(groupId, account) -> GroupDenial.NOT_HYDRATED
            else -> return
        }
        throw GroupServiceException.NotAllowed(denial)
    }

    private suspend fun balanceToday(space: DataSpace): Long {
        val repository = container.financeRepository(space)
        return LedgerCalculator.balanceOn(repository.ledgerRows.first(), repository.balanceOffset.first(), java.time.LocalDate.now())
    }

    // Account delete (iOS `PendingGroupExits`, this phone only)

    private val exitPrefs = context.getSharedPreferences("group_account_exits", Context.MODE_PRIVATE)

    /** BEFORE the account is deleted: decide and keep what each group needs. Throws offline. */
    fun prepareAccountDeletion(account: String) {
        // With a group on this phone and no group Drive access, this throws: the delete waits.
        val exits = service(account).accountExits(account)
        saveExits(account, exits)
    }

    /**
     * AFTER the account is gone: deletes owned groups for everyone and leaves joined ones. What
     * fails stays stored, and [retryAccountExits] tries again at the next app start.
     */
    fun finishAccountDeletion(account: String): Throwable? {
        val exits = loadExits(account)
        if (exits.isEmpty()) return null
        val service = service(account)
        var first: Throwable? = null
        val left = exits.filter { exit ->
            runCatching { service.finish(exit, account) }.onFailure {
                Log.w(TAG, "Account delete: group ${exit.groupId.take(8)} not done", it)
                if (first == null) first = it
            }.isFailure
        }
        saveExits(account, left)
        notifyChanged()
        return first
    }

    /** App start: account deletes whose group part did not finish (offline). */
    fun retryAccountExits() {
        val accounts = exitPrefs.all.keys.toList()
        if (accounts.isEmpty()) return
        Thread { accounts.forEach { runCatching { finishAccountDeletion(it) } } }.start()
    }

    private fun saveExits(account: String, exits: List<com.arthurrios.finova.domain.groups.GroupExit>) {
        if (exits.isEmpty()) { exitPrefs.edit().remove(account).commit(); return }
        val json = com.arthurrios.finova.domain.sync.SyncJson.write(exits.map {
            mapOf("g" to it.groupId, "z" to it.target.zoneOwner, "d" to it.deletes, "c" to it.cloudUser)
        })
        exitPrefs.edit().putString(account, json).commit()
    }

    private fun loadExits(account: String): List<com.arthurrios.finova.domain.groups.GroupExit> {
        val json = exitPrefs.getString(account, null) ?: return emptyList()
        return runCatching {
            (com.arthurrios.finova.domain.sync.SyncJson.parse(json) as List<*>).map { item ->
                val m = item as Map<*, *>
                val groupId = m["g"] as String
                com.arthurrios.finova.domain.groups.GroupExit(
                    groupId, com.arthurrios.finova.domain.groups.GroupZoneTarget(groupId, m["z"] as String), m["d"] as Boolean, m["c"] as String,
                )
            }
        }.getOrDefault(emptyList())
    }

    // When group runs start (the group sync worker)

    /** The sync clock when the running group run started; null while none runs. */
    @Volatile internal var runStartClock: String? = null
    private var watched: Pair<String, androidx.room.InvalidationTracker.Observer>? = null

    /**
     * The app came to the front (and the user is past the login screen): watch this login's local
     * writes for group edits, and run every group once. Nothing when this phone has no Drive group
     * or the group Drive access is not given.
     */
    fun onAppForeground() {
        if (!container.sync.loginGate.isOpen) return
        val account = account() ?: return
        if (!auth.isConnected) return
        if (local(account).registeredZones(account).none { it.isDrive }) return
        watchEdits(account)
        requestPull("foreground")
    }

    private fun watchEdits(account: String) {
        if (watched?.first == account) return
        val db = container.databases.forUser(account)
        val tables by lazy { GroupEditTrigger.groupTables(db.openHelper.writableDatabase) }
        val observer = object : androidx.room.InvalidationTracker.Observer(
            (com.arthurrios.finova.data.db.SyncFieldClocks.watchedRoomTables + listOf("FamilyGroups", "FamilyGroupMembers")).distinct().toTypedArray(),
        ) {
            override fun onInvalidated(tables: Set<String>) {
                val edited = runCatching {
                    GroupEditTrigger.edited(db.openHelper.writableDatabase, runStartClock, tablesFor())
                }.getOrDefault(false)
                if (edited) GroupPullWorker.enqueueAfterEdit(context)
            }

            private fun tablesFor() = tables
        }
        watched?.let { (old, previous) -> runCatching { container.databases.forUser(old).invalidationTracker.removeObserver(previous) } }
        db.invalidationTracker.addObserver(observer)
        watched = account to observer
    }

    /** Called by the worker around one run of every group. */
    internal fun runStarted(account: String) {
        runStartClock = runCatching {
            container.databases.forUser(account).openHelper.writableDatabase
                .query(com.arthurrios.finova.data.sync.SyncEditTrigger.CLOCK_NOW).use { if (it.moveToFirst()) it.getString(0) else null }
        }.getOrNull() ?: ""
    }

    internal fun runEnded() {
        runStartClock = null
        notifyChanged()
    }

    // Sending (plan step 7d)

    private val secrets by lazy { SealedNoticeSecrets(SealedGroupKeyStore.appValues(context, "group_notice_secrets")) }

    /** The relay calls: groupNotice, registerNoticeGroup, deleteNoticeGroup (App Check, no sign-in). */
    val sender: GroupNoticeSender by lazy {
        GroupNoticeSender(NoticeRelayTransport::call, secrets, secrets, PrefsStringStore(noticePrefs), log = { Log.i(TAG, it) })
    }

    // View only members' addresses (plan step 7e)

    val deviceKeys: GroupDeviceKeyStore by lazy { KeystoreGroupDeviceKeys() }

    /**
     * Owner's phone: a View only member's sealed address arrived. Written when signed by the key in
     * the member's row; a new phone waits for the code check (a local notice tells the owner).
     */
    fun onAddress(box: String, account: String) {
        val local = local(account)
        when (val outcome = GroupNoticeData(local).acceptAddress(box, account, System.currentTimeMillis() / 1000)) {
            is GroupNoticeData.AddressOutcome.Written -> requestPull("address")
            is GroupNoticeData.AddressOutcome.WaitingForOwner -> {
                val name = local.load(outcome.groupId)?.activeMember(outcome.uid)?.name ?: return
                val text = java.util.Locale.getDefault().let { GroupActivityText.forLanguage(it.toLanguageTag(), it) }
                val notice = GroupActivityNotifier.addressRequest(outcome.groupId, outcome.uid, name, text)
                poster.local(outcome.groupId, "address-${outcome.groupId}-${outcome.uid}", notice.body)
            }
            GroupNoticeData.AddressOutcome.Unchanged, GroupNoticeData.AddressOutcome.Refused -> {}
        }
    }

    /** Owner's phone: the phones waiting for the code check in one group. */
    fun addressRequests(groupId: String, account: String): List<GroupNoticeData.AddressRequest> =
        GroupNoticeData(local(account)).addressRequests(groupId, System.currentTimeMillis() / 1000)

    /** Owner's phone: the codes matched. The group run sends the new phone's key and address. */
    fun confirmAddress(request: GroupNoticeData.AddressRequest, account: String) {
        if (GroupNoticeData(local(account)).confirmAddress(request)) requestPull("address-confirmed")
    }

    fun refuseAddress(request: GroupNoticeData.AddressRequest, account: String) = GroupNoticeData(local(account)).refuseAddress(request)

    /**
     * The group screen's code line (iOS `myAlertsCode`): a View only member's phone whose key is not
     * in the group yet. Null for the owner, a member who can write, or a phone already known.
     */
    fun myAddressCodeIfNeeded(groupId: String, account: String): String? {
        val local = local(account)
        val data = GroupNoticeData(local)
        if (local.load(groupId)?.isOwner(account) != false || !data.isViewOnly(groupId, account)) return null
        val signer = deviceKeys.signer(groupId, account) ?: return null
        if (data.deviceKeys(groupId, account)[deviceId] == signer.publicKeyText) return null
        return GroupDeviceKeys.confirmCode(groupId, account, deviceId, signer.publicKeyText)
    }

    /** A View only member's phone: the code it shows the owner. Null before its key exists. */
    fun myAddressCode(groupId: String, account: String): String? {
        val signer = deviceKeys.signer(groupId, account) ?: return null
        return GroupDeviceKeys.confirmCode(groupId, account, deviceId, signer.publicKeyText)
    }

    // Push address (plan step 7a)

    /** Asks Firebase for the current address; a new one goes to every group. */
    fun refreshPushToken() {
        runCatching {
            FirebaseMessaging.getInstance().token.addOnSuccessListener { token ->
                if (!token.isNullOrEmpty() && token != pushTokens.get()) onNewToken(token)
            }
        }.onFailure { Log.w(TAG, "No push address", it) }
    }

    /**
     * Firebase gave this phone a new address: saved, written on this login's member row of every
     * group this phone can write to (iOS `GroupNoticeData.setMyToken`), then a group run sends it
     * (a View only member's run sends it to the owner instead).
     */
    fun onNewToken(token: String) {
        pushTokens.save(token)
        Thread {
            runCatching {
                val account = account() ?: return@runCatching
                val local = local(account)
                val data = GroupNoticeData(local)
                val zones = local.registeredZones(account).filter { it.isDrive }
                for (zone in zones) {
                    // A limited person gets no push: it would say what they may not see.
                    if (data.isViewOnly(zone.groupId, account) || isLimited(zone.groupId, account)) continue
                    data.setMyToken(if (alertsOn(zone.groupId, account)) token else "", zone.groupId, account, deviceId)
                }
                if (zones.isNotEmpty()) requestPull("push-address")
            }.onFailure { Log.w(TAG, "Push address not written", it) }
        }.start()
    }

    // Alerts (plan step 7c)

    val shown = ShownNotices({ noticePrefs.getString(SHOWN_KEY, null) }, { noticePrefs.edit().putString(SHOWN_KEY, it).commit() })
    private val poster by lazy { GroupNoticePoster(context) }

    /** The notice keys of this login's groups on this phone (none when signed out). */
    fun noticeKeys(account: String?): Map<String, ByteArray> {
        account ?: return emptyMap()
        val local = local(account)
        val data = GroupNoticeData(local)
        return local.registeredZones(account).mapNotNull { zone -> data.noticeKey(zone.groupId)?.let { zone.groupId to it } }.toMap()
    }

    /**
     * A message from the notice relay (called on FCM's own background thread). An alert is shown
     * with the real text, or the generic text when its box does not open; then a group run pulls
     * the change. A group whose "Notify me about changes" switch is off shows nothing.
     */
    fun onMessage(data: Map<String, String>) {
        val account = runCatching { account() }.getOrNull()
        val keys = runCatching { noticeKeys(account) }.getOrDefault(emptyMap())
        val phone = java.util.Locale.getDefault().let { GroupActivityText.forLanguage(it.toLanguageTag(), it) }
        when (val incoming = GroupNoticeIncoming.classify(data, keys.values, shown, System.currentTimeMillis() / 1000, phone)) {
            is IncomingNotice.Show -> if (account == null || alertsOn(incoming.groupId, account)) {
                // Over 7 days old: only the in-app list, under the change's own date.
                if (!incoming.listOnly) poster.show(incoming)
                if (account != null) runCatching { keepInList(incoming) }.onFailure { Log.w(TAG, "Group alert not listed", it) }
            }
            IncomingNotice.Generic -> poster.generic()
            is IncomingNotice.Address -> if (account != null) runCatching { onAddress(incoming.box, account) }
                .onFailure { Log.w(TAG, "Address not handled", it) }
            IncomingNotice.Duplicate, IncomingNotice.Ignore -> {}
        }
        if (data["type"] == GroupNoticeIncoming.TYPE_NOTICE && account != null) requestPull("group-notice")
    }

    /** The in-app Notifications list keeps the alert, dated by when the change was made. */
    private fun keepInList(notice: IncomingNotice.Show) {
        val (title, body) = notice.listEntry
        container.notificationHistory().add(
            id = GroupActivityNotifier.IDENTIFIER_PREFIX + notice.id, title = title, body = body,
            type = GroupActivityNotifier.CATEGORY_IDENTIFIER,
            now = notice.time?.times(1000) ?: System.currentTimeMillis(),
        )
    }

    private var rereadTries = 0

    /**
     * A group that still must be read again makes no months of a repeat ([com.arthurrios.finova.domain.groups.GroupReread]):
     * try again by itself after 5 minutes, then later each time (at most about 5 hours).
     */
    internal fun retryReread(account: String) {
        if (groups(account).none { hasHoles(it.id, account) }) { rereadTries = 0; return }
        GroupPullWorker.enqueueLater(context, 5L shl rereadTries.coerceAtMost(6))
        rereadTries += 1
    }

    /** Runs every Drive group of this login soon (expedited when the system allows it). */
    fun requestPull(reason: String) = GroupPullWorker.enqueue(context, reason)

    companion object {
        const val TAG = "NituvaGroups"
        private const val SHOWN_KEY = "shown"
    }
}

/** The FCM address Firebase last gave this phone (iOS `GroupNoticeData.savedPushToken`). */
class PushTokenStore(private val store: StringStore) {
    fun get(): String? = store.get(KEY)?.takeIf { it.isNotEmpty() }
    fun save(token: String) = store.put(KEY, token)

    private companion object {
        const val KEY = "groups.notice.pushToken"
    }
}

/** One run of every Drive group of the signed-in login. */
class GroupPullWorker(context: Context, params: WorkerParameters) : CoroutineWorker(context, params) {
    /** Expedited work on Android 11 and older runs as a short foreground job: it needs a notice. */
    override suspend fun getForegroundInfo(): ForegroundInfo {
        GroupNoticeChannel.ensure(applicationContext)
        val notice = androidx.core.app.NotificationCompat.Builder(applicationContext, GroupNoticeChannel.ID)
            .setSmallIcon(com.arthurrios.finova.R.drawable.ic_bell)
            .setContentTitle(applicationContext.getString(com.arthurrios.finova.R.string.groups_push_running))
            .setPriority(androidx.core.app.NotificationCompat.PRIORITY_LOW)
            .setSilent(true)
            .build()
        return if (android.os.Build.VERSION.SDK_INT >= 29) {
            ForegroundInfo(NOTIFICATION_ID, notice, android.content.pm.ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC)
        } else {
            ForegroundInfo(NOTIFICATION_ID, notice)
        }
    }

    override suspend fun doWork(): Result {
        val groups = applicationContext.appContainer.groups
        val account = groups.account() ?: return Result.success()
        if (groups.auth.groupBackend() == null) return Result.success()
        groups.runStarted(account)
        try {
            groups.syncAll(account, inputData.getString(REASON))
            groups.retryReread(account)
        } finally {
            groups.runEnded()
        }
        return Result.success()
    }

    companion object {
        private const val NAME = "nituva-group-pull"
        private const val NOTIFICATION_ID = 4711
        private const val REASON = "reason"

        /** Returns the new run's id (pull to refresh waits for it). */
        fun enqueue(context: Context, reason: String): java.util.UUID {
            val request = OneTimeWorkRequestBuilder<GroupPullWorker>()
                .setExpedited(OutOfQuotaPolicy.RUN_AS_NON_EXPEDITED_WORK_REQUEST)
                .setConstraints(Constraints.Builder().setRequiredNetworkType(NetworkType.CONNECTED).build())
                .setInputData(workDataOf(REASON to reason))
                .build()
            WorkManager.getInstance(context).enqueueUniqueWork(NAME, ExistingWorkPolicy.APPEND_OR_REPLACE, request)
            return request.id
        }

        fun enqueueLater(context: Context, minutes: Long) {
            WorkManager.getInstance(context).enqueueUniqueWork(
                "$NAME-reread", ExistingWorkPolicy.REPLACE,
                OneTimeWorkRequestBuilder<GroupKickWorker>()
                    .setInitialDelay(minutes, java.util.concurrent.TimeUnit.MINUTES)
                    .setConstraints(Constraints.Builder().setRequiredNetworkType(NetworkType.CONNECTED).build())
                    .build(),
            )
        }

        /** A group edit: one run a few seconds later, however many edits come in between. */
        fun enqueueAfterEdit(context: Context) {
            WorkManager.getInstance(context).enqueueUniqueWork(
                "$NAME-edit", ExistingWorkPolicy.REPLACE,
                OneTimeWorkRequestBuilder<GroupKickWorker>()
                    .setInitialDelay(com.arthurrios.finova.data.sync.SyncWorker.EDIT_DELAY_SECONDS, java.util.concurrent.TimeUnit.SECONDS)
                    .build(),
            )
        }
    }
}

/** Waits out a burst of group edits, then asks for one group run. */
class GroupKickWorker(context: Context, params: WorkerParameters) : CoroutineWorker(context, params) {
    override suspend fun doWork(): Result {
        val groups = applicationContext.appContainer.groups
        // A limited person's own expense: how much is left, also with no connection.
        val account = groups.account()
        if (account != null) groups.groups(account).filter { groups.isLimited(it.id, account) }.forEach { runCatching { groups.checkFamily(it.id, account) } }
        groups.requestPull("local-change")
        return Result.success()
    }
}
