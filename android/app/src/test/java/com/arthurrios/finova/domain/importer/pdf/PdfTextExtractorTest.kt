package com.arthurrios.finova.domain.importer.pdf

import com.arthurrios.finova.domain.importer.ImportError
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertThrows
import org.junit.Assert.assertTrue
import org.junit.Test

/** Spec steps 1-2, tests 1 and 2: words with positions, and the password. All values made up. */
class PdfTextExtractorTest {
    @Test fun aSyntheticPdfRoundTripsWordsAndPositions() {
        val data = SyntheticPdf.build(
            listOf(
                listOf(SyntheticPdf.Run(40f, 100f, "15/07 MERCADO FAKE -12,50"), SyntheticPdf.Run(300f, 200f, "Total 99,00")),
                listOf(SyntheticPdf.Run(50f, 80f, "Segunda página")),
            ),
        )
        val doc = PdfTextExtractor.extract(data)
        assertEquals(2, doc.pages.size)
        val first = doc.pages[0]
        assertEquals(listOf("15/07", "MERCADO", "FAKE", "-12,50", "Total", "99,00"), first.words.map { it.text })
        val date = first.words[0]
        assertEquals(40.0, date.x, 1.0)
        // Baseline 100 pt from the top; the word box sits just above it.
        assertTrue("top ${date.y}", date.y in 88.0..100.0)
        assertTrue(date.height in 5.0..12.0)
        assertTrue(first.words[1].x > date.x + date.width)
        assertEquals(300.0, first.words[4].x, 1.0)
        assertTrue(first.words[4].y > date.y + 90)
        assertEquals(listOf("Segunda", "página"), doc.pages[1].words.map { it.text })
        assertTrue(doc.pages.all { it.hasText })
        assertEquals("p0 y", PdfTextExtractor.debugDump(doc).lineSequence().first().take(4))
    }

    @Test fun notAPdfCannotBeRead() {
        assertThrows(ImportError.CannotReadFile::class.java) { PdfTextExtractor.extract("%PDF-1.7\nnot really".toByteArray()) }
    }

    @Test fun aLockedPdfAsksForItsPassword() {
        val secret = "s3cret-fake"
        val data = SyntheticPdf.build(listOf(SyntheticPdf.lines("15/07 LOJA FAKE 10,00")), userPassword = secret)
        assertThrows(ImportError.PdfPasswordRequired::class.java) { PdfTextExtractor.extract(data) }
        assertThrows(ImportError.PdfPasswordWrong::class.java) { PdfTextExtractor.extract(data, "nope") }
        val doc = PdfTextExtractor.extract(data, secret)
        assertEquals(listOf("15/07", "LOJA", "FAKE", "10,00"), doc.pages.single().words.map { it.text })
        assertFalse(doc.toString().contains(secret))
        assertFalse(PdfTextExtractor.debugDump(doc).contains(secret))
    }
}
