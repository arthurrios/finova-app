package com.arthurrios.finova.ui.importer

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Test
import java.time.LocalDate

/** The multi-file import queue: order, "file N of M", and the month the dashboard opens on. */
class ImportFileQueueTest {

    @Test fun oneFileHasNoPosition() {
        val queue = ImportFileQueue<String>()
        queue.start(listOf("a"))
        assertEquals("a", queue.next())
        assertNull(queue.position)
        assertFalse(queue.hasMore)
    }

    @Test fun fourFilesCountOneToFour() {
        val queue = ImportFileQueue<String>()
        queue.start(listOf("a", "b", "c", "d"))
        listOf("a", "b", "c", "d").forEachIndexed { index, name ->
            assertEquals(name, queue.next())
            assertEquals((index + 1) to 4, queue.position)
        }
        assertFalse(queue.hasMore)
        assertNull(queue.next())
        assertNull(queue.position)
    }

    @Test fun anUnreadableFileTakesItsTurnLikeTheOthers() {
        val queue = ImportFileQueue<ImportViewModel.PickedFile>()
        val bad = ImportViewModel.PickedFile.Unreadable(com.arthurrios.finova.domain.importer.ImportError.EmptyFile)
        val good = ImportViewModel.PickedFile.Ready(LoadedFile("b.pdf", byteArrayOf(1)))
        queue.start(listOf(bad, good))
        assertEquals(bad, queue.next())
        assertEquals(1 to 2, queue.position)
        assertEquals(good, queue.next())
        assertEquals(2 to 2, queue.position)
    }

    @Test fun aNewPickReplacesTheOldOne() {
        val queue = ImportFileQueue<String>()
        queue.start(listOf("a", "b"))
        queue.next()
        queue.noteAdded(LocalDate.of(2026, 9, 1))
        queue.start(listOf("c"))
        assertNull(queue.newestAddedDate)
        assertEquals("c", queue.next())
        assertFalse(queue.hasMore)
    }

    @Test fun newestAddedDateIsTheMaxOverAllFiles() {
        val queue = ImportFileQueue<String>()
        queue.start(listOf("a", "b", "c"))
        queue.noteAdded(LocalDate.of(2026, 9, 26))
        queue.noteAdded(LocalDate.of(2023, 5, 31))
        queue.noteAdded(null) // a file with nothing added
        queue.noteAdded(LocalDate.of(2026, 12, 7))
        assertEquals(LocalDate.of(2026, 12, 7), queue.newestAddedDate)
    }
}
