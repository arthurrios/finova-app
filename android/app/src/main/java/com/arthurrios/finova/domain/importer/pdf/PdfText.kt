package com.arthurrios.finova.domain.importer.pdf

import com.arthurrios.finova.domain.importer.ImportError
import com.tom_roush.pdfbox.pdmodel.PDDocument
import com.tom_roush.pdfbox.pdmodel.encryption.InvalidPasswordException
import com.tom_roush.pdfbox.text.PDFTextStripper
import com.tom_roush.pdfbox.text.TextPosition
import kotlin.math.abs
import kotlin.math.max

/** One word of a PDF page, in points. Origin at the TOP-LEFT of the page; y grows down. */
data class PdfWord(val text: String, val x: Double, val y: Double, val width: Double, val height: Double) {
    val centerY: Double get() = y + height / 2
}

data class PdfPageText(val index: Int, val width: Double, val height: Double, val words: List<PdfWord>) {
    val hasText: Boolean get() = words.isNotEmpty()
}

data class PdfTextDocument(val pages: List<PdfPageText>)

/**
 * A PDF's text as words with positions (spec step 1; iOS `PDFTextExtractor`). The password is only a
 * parameter: it is never stored, logged, or put in a plan or a batch.
 */
object PdfTextExtractor {
    fun extract(data: ByteArray, password: String? = null): PdfTextDocument {
        val document = try {
            if (password == null) PDDocument.load(data) else PDDocument.load(data, password)
        } catch (_: InvalidPasswordException) {
            throw if (password == null) ImportError.PdfPasswordRequired else ImportError.PdfPasswordWrong
        } catch (_: Exception) {
            throw ImportError.CannotReadFile
        }
        return document.use { doc ->
            try {
                PdfTextDocument((0 until doc.numberOfPages).map { index -> page(doc, index) })
            } catch (e: ImportError) {
                throw e
            } catch (_: Exception) {
                throw ImportError.CannotReadFile
            }
        }
    }

    private fun page(doc: PDDocument, index: Int): PdfPageText {
        val box = doc.getPage(index).cropBox
        val collector = WordCollector()
        collector.startPage = index + 1
        collector.endPage = index + 1
        collector.getText(doc)
        collector.flush()
        val words = collector.words.sortedWith(compareBy<PdfWord> { it.y }.thenBy { it.x })
        return PdfPageText(index, box.width.toDouble(), box.height.toDouble(), words)
    }

    /**
     * pdfbox hands over runs of characters with their positions. A new word starts at whitespace (or
     * where pdfbox itself puts a word separator), when the gap from the previous character's right
     * edge is > max(1.0, 0.3 × character height), or when the vertical centres differ by > 0.5 × height.
     * A gap that far BACKWARDS also starts a word: pdfbox hands characters over in content-stream
     * order, and a statement may draw the amount column before the column to its left.
     */
    private class WordCollector : PDFTextStripper() {
        val words = mutableListOf<PdfWord>()
        private val text = StringBuilder()
        private var left = 0.0
        private var top = 0.0
        private var right = 0.0
        private var bottom = 0.0
        private var lastRight = 0.0
        private var lastCenter = 0.0
        private var lastHeight = 0.0

        override fun writeString(string: String?, textPositions: MutableList<TextPosition>?) {
            for (position in textPositions.orEmpty()) add(position)
        }

        override fun writeWordSeparator() = flush()
        override fun writeLineSeparator() = flush()

        private fun add(position: TextPosition) {
            val unicode = position.unicode ?: return
            if (unicode.isBlank()) { flush(); return }
            val x = position.xDirAdj.toDouble()
            val height = position.heightDir.toDouble()
            val y = position.yDirAdj.toDouble() - height
            val width = position.widthDirAdj.toDouble()
            val center = y + height / 2
            if (text.isNotEmpty()) {
                val gap = x - lastRight
                val reference = max(height, lastHeight)
                if (abs(gap) > max(1.0, 0.3 * reference) || abs(center - lastCenter) > 0.5 * reference) flush()
            }
            if (text.isEmpty()) {
                left = x; top = y; right = x + width; bottom = y + height
            } else {
                left = minOf(left, x); top = minOf(top, y); right = maxOf(right, x + width); bottom = maxOf(bottom, y + height)
            }
            text.append(unicode)
            lastRight = x + width
            lastCenter = center
            lastHeight = height
        }

        fun flush() {
            val value = text.toString().trim()
            if (value.isNotEmpty()) words += PdfWord(value, left, top, right - left, bottom - top)
            text.setLength(0)
        }
    }

    /** One line per word: `p<page> y<int> x<int> w<int> h<int> <text>`. For local checks only. */
    fun debugDump(doc: PdfTextDocument): String = buildString {
        for (page in doc.pages) for (word in page.words) {
            append("p").append(page.index).append(" y").append(word.y.toInt()).append(" x").append(word.x.toInt())
                .append(" w").append(word.width.toInt()).append(" h").append(word.height.toInt()).append(' ').append(word.text).append('\n')
        }
    }
}
