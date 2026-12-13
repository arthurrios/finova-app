package com.arthurrios.finova.data.sync

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

/** The account currency travels as the iPhone writes it (iOS SyncedSettings.packCurrency). */
class AccountCurrencyWireTest {
    @Test fun brlPacksToTheIphonesValue() {
        assertEquals(0x42524CL, SyncedSettings.packCurrency("BRL"))
        assertEquals(0x42524CL, SyncedSettings.packCurrency("brl"))
        assertEquals("BRL", SyncedSettings.unpackCurrency(0x42524CL))
        assertEquals("USD", SyncedSettings.unpackCurrency(SyncedSettings.packCurrency("USD")!!))
    }

    @Test fun anythingElseIsRefused() {
        assertNull(SyncedSettings.packCurrency("R$"))
        assertNull(SyncedSettings.packCurrency("REAL"))
        assertNull(SyncedSettings.unpackCurrency(1L shl 30))
        assertNull(SyncedSettings.unpackCurrency(0L))
    }
}
