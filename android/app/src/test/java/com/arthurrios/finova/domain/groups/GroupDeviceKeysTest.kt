package com.arthurrios.finova.domain.groups

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/** Plan step 7e: device keys and the 16-digit code, against values the iOS code made. */
class GroupDeviceKeysTest {
    @Test fun theCodeIsTheIphonesCode() {
        // Made by the real iOS GroupDeviceKeys.confirmCode (Finova/Sources/Core/Groups/GroupDeviceKeys.swift).
        assertEquals("6621 9164 0081 6799",
            GroupDeviceKeys.confirmCode("G1", "uid-carla", "0000000c", "Ws9+xYjiKS/qsGuI5RZup5lOVyxpfZ7xv0TFCgIopWw="))
        assertEquals("0946 4278 7112 0480", GroupDeviceKeys.confirmCode("group-fixture-0001", "u", "d", "k"))
    }

    @Test fun aSignedAddressVerifiesAndAnyChangeBreaksIt() {
        val keys = MemoryGroupDeviceKeys()
        val signer = keys.signer("G1", "uid-carla")
        assertTrue("the same key on each ask", signer === keys.signer("G1", "uid-carla"))
        assertFalse("one key per group", signer.publicKeyText == keys.signer("G2", "uid-carla").publicKeyText)
        val now = 1_766_000_000L
        val signed = GroupDeviceKeys.signed(GroupNoticeAddress(u = "uid-carla", d = "0000000c", t = "token-c"), "G1", signer, now)
        assertEquals(signer.publicKeyText, signed.k)
        assertEquals(88, signed.s!!.length)
        assertTrue(GroupAddressSignature.verify(signed, "G1", now))
        assertFalse(GroupAddressSignature.verify(signed.copy(t = "token-x"), "G1", now))
        assertFalse(GroupAddressSignature.verify(signed, "G2", now))
        assertFalse("too old", GroupAddressSignature.verify(signed, "G1", now + GroupDeviceKeys.MAX_AGE_SECONDS + 1))
        assertFalse("from the future", GroupAddressSignature.verify(signed, "G1", now - 11 * 60))
    }
}
