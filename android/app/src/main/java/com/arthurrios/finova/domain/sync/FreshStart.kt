package com.arthurrios.finova.domain.sync

/** What a store keeps about "Start the cloud fresh" (iOS `DatabaseSyncStore`, "Space generation"). */
interface FreshStartStore : SyncLocalStore {
    /** The generation of the cloud space this device last synced with. */
    var knownGeneration: String?
    /** No sync state for the cloud: never connected, or disconnected. */
    val isNewToPlace: Boolean
    /** This device started the space fresh and has not sent all its rows yet. */
    val freshUploadPending: Boolean
    /** This device started the space fresh and old files may still be there. */
    val freshWipePending: Boolean

    /** In one transaction: forgets the cloud (all rows wait to be sent), knows [generation], both marks on. */
    fun beginFresh(generation: String)
    fun freshWipeDone()
    fun freshUploadDone()
}

/**
 * "Start the cloud fresh from this device" (iOS `FreshStart`, docs/sync-wire-format.md "Space
 * generation"). Android has one cloud, so iOS's "required generation" for a cloud left out is not
 * needed here.
 *
 * The marker is written BEFORE the old files are deleted (iOS deletes first): the other devices wait
 * from the first moment, and an app that stops in the middle goes on with the delete at the next run.
 */
object FreshStart {
    sealed interface Gate {
        /** Sync as usual. */
        data object Proceed : Gate
        /** Another device is still uploading its fresh copy: read and send nothing. */
        data object Wait : Gate
        /** Another device's fresh copy is complete: this run takes it (`SyncRunOptions.freshCopy`). */
        data class TakeCopy(val generation: String) : Gate
    }

    /** Before each run. [remote] is the cloud's marker (null: none). */
    fun gate(remote: SyncSpaceGeneration?, store: FreshStartStore, device: String): Gate {
        if (remote == null || remote.id == store.knownGeneration) return Gate.Proceed
        val mine = remote.device == device
        return when {
            // This phone's own start stopped right after the marker: go on with it.
            mine && !remote.ready -> { store.beginFresh(remote.id); Gate.Proceed }
            !remote.ready -> Gate.Wait
            // A new device joins like any space (the join question asks first). A device that was ever
            // part of a fresh start is not new: its old rows must not mix in.
            mine || (store.isNewToPlace && store.knownGeneration == null) -> { store.knownGeneration = remote.id; Gate.Proceed }
            else -> Gate.TakeCopy(remote.id)
        }
    }

    /** Marks the space as this device's fresh copy (not ready) and empties it. The backup was taken before. */
    fun start(cloud: DriveSyncCloud, store: FreshStartStore, generation: SyncSpaceGeneration) {
        cloud.writeGeneration(generation)
        store.beginFresh(generation.id)
        finishWipe(cloud, store)
    }

    /** Deletes what is left of the old copy. Nothing is read or sent before this ends. */
    fun finishWipe(cloud: DriveSyncCloud, store: FreshStartStore) {
        if (!store.freshWipePending) return
        cloud.deleteOldCopy()
        cloud.claim(store.account)
        store.freshWipeDone()
    }

    /** After a run that ended well: when this device's fresh copy is complete, the others may take it. */
    fun markReadyIfComplete(cloud: DriveSyncCloud, store: FreshStartStore, device: String): Boolean {
        val id = store.knownGeneration ?: return false
        if (!store.freshUploadPending || store.dirtyChanges().isNotEmpty()) return false
        // Another device started fresh after this one: its marker stays, the next run obeys it.
        val remote = cloud.readGeneration()
        if (remote != null && remote.id != id) return false
        cloud.writeGeneration(SyncSpaceGeneration(id, device, ready = true))
        store.freshUploadDone()
        return true
    }
}
