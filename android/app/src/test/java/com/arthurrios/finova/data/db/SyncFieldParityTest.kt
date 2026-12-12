package com.arthurrios.finova.data.db

import org.junit.Assert.assertEquals
import org.junit.Test
import java.io.File

/**
 * iPhone ⇄ Android: every wallet table travels with the same wire fields on both apps. Reads the
 * iOS list from `Finova/Sources/Core/Database/SyncFieldClocks.swift` in this repository.
 */
class SyncFieldParityTest {
    private fun iosTables(): Map<String, Set<String>> {
        val file = listOf("../../Finova", "../Finova", "Finova").map { File(it, "Sources/Core/Database/SyncFieldClocks.swift") }
            .first { it.exists() }
        val text = file.readText()
        val table = Regex("""SyncedTable\(wire: "(\w+)", local: "\w+", columns: \[(.*?)\]\)""", RegexOption.DOT_MATCHES_ALL)
        return table.findAll(text).associate { m ->
            m.groupValues[1] to Regex("\"(\\w+)\"").findAll(m.groupValues[2]).map { it.groupValues[1] }.toSet()
        }
    }

    private fun androidFields(wire: String): Set<String> =
        SyncFieldClocks.tables.first { it.wire == wire }.columns.values
            .map { if (it == SyncFieldClocks.DELETED_FIELD) "is_deleted" else it }.toSet()

    @Test fun walletTablesTravelWithTheIphoneFields() {
        val ios = iosTables()
        for (wire in listOf("wallets", "wallet_entries")) {
            assertEquals(wire, ios.getValue(wire), androidFields(wire))
        }
        // Android has no created_at on the currency budgets: iOS sends it, Android keeps it as an extra field.
        for (wire in listOf("currency_budgets", "currency_budget_allocations")) {
            assertEquals(wire, ios.getValue(wire) - "created_at", androidFields(wire))
        }
    }

    @Test fun aWalletTransferTravelsOnTheTransaction() {
        val ios = iosTables().getValue("transactions")
        val android = androidFields("transactions")
        assertEquals(true, "wallet_transfer_uuid" in ios && "wallet_transfer_uuid" in android)
    }

    @Test fun settingsTravelAsTheIphoneWritesThem() {
        assertEquals(iosTables().getValue("settings"), androidFields("settings"))
        val ios = listOf("../../Finova", "../Finova", "Finova").map { File(it, "Sources/Core/Sync/SyncedSettings.swift") }
            .first { it.exists() }.readText()
        // Same names, same uuid recipe: both apps write the same row.
        for (name in com.arthurrios.finova.data.sync.SyncedSettings.all) assertEquals(name, true, ios.contains("\"$name\""))
        assertEquals(true, ios.contains("DeterministicIdentity.v5(\"setting|\\(name)\")"))
        assertEquals(Long.MIN_VALUE, com.arthurrios.finova.data.sync.SyncedSettings.ALL_HISTORY) // iOS Int.min
    }
}
