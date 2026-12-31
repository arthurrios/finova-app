package com.arthurrios.finova.domain.groups

import com.arthurrios.finova.domain.sync.DriveSyncException
import java.util.Base64
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/** The small form of a change file in a slot (the same sample as iOS `GroupDrivePackingTests`). */
class GroupDrivePackingTest {
    private val plain = "{\"t\":\"transactions\",\"id\":\"T1\",\"v\":{\"title\":\"Café\"}}\n".repeat(3).toByteArray()
    /** Made by another program (Python zlib): both apps must read it. */
    private val sample = Base64.getDecoder().decode("AatWKlGyUiopSswrTkwuyczPK1bSUcpMAYqFGAJZZUpW1UolmSU5qUAR58S0wyuVamu5qummCQA=")

    @Test fun readsWhatAnotherProgramPacked() = assertArrayEquals(plain, GroupDrivePacking.unpack(sample))

    @Test fun whatIsPackedComesBackAndIsSmaller() {
        val big = plain + plain + plain
        val packed = GroupDrivePacking.pack(big)
        assertTrue(packed.size < big.size / 3)
        assertArrayEquals(big, GroupDrivePacking.unpack(packed))
        assertArrayEquals(ByteArray(0), GroupDrivePacking.unpack(GroupDrivePacking.pack(ByteArray(0))))
    }

    @Test fun plainFilesAreReadAsTheyAre() = assertArrayEquals(plain, GroupDrivePacking.unpack(plain))

    @Test fun aBrokenFileIsAnErrorNotACrash() {
        for (bad in listOf(sample.copyOf(20), byteArrayOf(1), byteArrayOf(1, -1, -1, -1))) {
            assertTrue(runCatching { GroupDrivePacking.unpack(bad) }.exceptionOrNull() is DriveSyncException)
        }
    }
}
