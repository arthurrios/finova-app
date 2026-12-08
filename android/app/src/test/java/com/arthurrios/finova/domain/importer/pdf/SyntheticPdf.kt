package com.arthurrios.finova.domain.importer.pdf

import com.tom_roush.pdfbox.pdmodel.PDDocument
import com.tom_roush.pdfbox.pdmodel.PDPage
import com.tom_roush.pdfbox.pdmodel.PDPageContentStream
import com.tom_roush.pdfbox.pdmodel.common.PDRectangle
import com.tom_roush.pdfbox.pdmodel.encryption.AccessPermission
import com.tom_roush.pdfbox.pdmodel.encryption.StandardProtectionPolicy
import com.tom_roush.pdfbox.pdmodel.font.PDType1Font
import java.io.ByteArrayOutputStream

/** PDFs built in code with a standard font and made-up values. */
object SyntheticPdf {
    /** A run of text: [x] from the left, [baseline] from the TOP of the page, in points. */
    data class Run(val x: Float, val baseline: Float, val text: String, val size: Float = 10f)

    /** A page from text lines, one per [lineGap] points, starting 60 pt down, at x = 40. */
    fun lines(vararg lines: String, lineGap: Float = 14f) = lines.mapIndexed { i, text -> Run(40f, 60f + i * lineGap, text) }

    fun build(pages: List<List<Run>>, userPassword: String? = null): ByteArray {
        val doc = PDDocument()
        for (runs in pages) {
            val page = PDPage(PDRectangle.A4)
            doc.addPage(page)
            val height = page.mediaBox.height
            PDPageContentStream(doc, page).use { stream ->
                for (run in runs) {
                    stream.beginText()
                    stream.setFont(PDType1Font.HELVETICA, run.size)
                    stream.newLineAtOffset(run.x, height - run.baseline)
                    stream.showText(run.text)
                    stream.endText()
                }
            }
        }
        if (userPassword != null) {
            val policy = StandardProtectionPolicy("owner-$userPassword-x", userPassword, AccessPermission())
            policy.encryptionKeyLength = 128
            doc.protect(policy)
        }
        val out = ByteArrayOutputStream()
        doc.save(out)
        doc.close()
        return out.toByteArray()
    }
}
