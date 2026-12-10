package com.arthurrios.finova.ui.categories

import androidx.compose.runtime.saveable.Saver
import com.arthurrios.finova.domain.model.TransactionCategory

/**
 * Keeps a category in saved state as its key. [TransactionCategory] is a plain class since 2.0
 * (custom categories), which a Bundle cannot hold: a sheet that kept one in `rememberSaveable`
 * crashed on rotation, Home, or process death. Restores through [TransactionCategory.fromKey],
 * so a custom key the catalog has not loaded yet is kept, never re-filed.
 */
val TransactionCategorySaver: Saver<TransactionCategory?, String> = Saver(
    save = { it?.key },
    restore = { TransactionCategory.fromKey(it) },
)
