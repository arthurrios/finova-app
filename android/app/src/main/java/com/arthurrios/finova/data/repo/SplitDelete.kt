package com.arthurrios.finova.data.repo

import com.arthurrios.finova.domain.model.Transaction

/**
 * A split income takes its parts with it when it is deleted (iOS `TransactionRepository.deleteBatch`
 * → `splitPartLegIds`). Before, Android kept every deleted month's parts as plain transfers: each
 * kept taking money out of the main balance as "To <wallet>" (Arthur 2026-12-17).
 */
object SplitDelete {
    /** A wallet entry, as far as a split delete needs it. */
    data class Part(val splitOfTransactionId: Long?, val transferUuid: String?, val isDeleted: Boolean)

    /** Ids of the main-ledger legs of the live parts of [incomeIds], other than those ids. */
    fun partLegIds(incomeIds: Set<Long>, entries: List<Part>, rows: List<Transaction>): Set<Long> {
        val transfers = entries.filter { !it.isDeleted && it.splitOfTransactionId in incomeIds }
            .mapNotNull { it.transferUuid }.toSet()
        if (transfers.isEmpty()) return emptySet()
        return rows.filter { it.walletTransferUuid in transfers && it.id !in incomeIds }.map { it.id }.toSet()
    }

    /**
     * Log-only (iOS 3c37ae2a, Arthur 2026-12-17 "log only first"): main legs of split parts whose
     * income is gone, or whose wallet side was deleted while the leg stayed. [liveIds] = ids of live
     * main-ledger rows. Parts an older Android build already unlinked look like plain transfers and
     * are not found (no link is left to tell them apart).
     */
    fun orphanLegIds(entries: List<Part>, rows: List<Transaction>, liveIds: Set<Long>): Set<Long> {
        val byTransfer = entries.filter { it.transferUuid != null }.groupBy { it.transferUuid!! }
        return rows.filter { row ->
            val transfer = row.walletTransferUuid ?: return@filter false
            val parts = byTransfer[transfer].orEmpty()
            val live = parts.filter { !it.isDeleted }
            live.any { it.splitOfTransactionId != null && it.splitOfTransactionId !in liveIds } ||
                (live.isEmpty() && parts.any { it.splitOfTransactionId != null })
        }.map { it.id }.toSet()
    }
}
