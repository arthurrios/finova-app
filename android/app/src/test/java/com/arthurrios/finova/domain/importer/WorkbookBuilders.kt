package com.arthurrios.finova.domain.importer

import java.io.ByteArrayOutputStream
import java.util.zip.ZipEntry
import java.util.zip.ZipOutputStream

/**
 * Tiny workbooks built in code, so each step-0 test states its own cells. All data is fake.
 *
 * XLSX: [Xlsx.build] takes rows of [Cell]s; a null cell is left ABSENT from the XML, as Excel does.
 * XLS: [Biff8] writes the records straight into a BIFF stream for [Biff.rows].
 */
sealed interface Cell {
    /** A shared-string text cell (`t="s"`). */
    data class Text(val value: String) : Cell
    /** A number cell. */
    data class Number(val value: Double) : Cell
    /** A number cell under the date style (style 1, numFmt 14). */
    data class Serial(val value: Double) : Cell
}

fun t(value: String) = Cell.Text(value)
fun n(value: Double) = Cell.Number(value)

object Xlsx {
    fun buildSheets(sheets: List<List<List<Cell?>>>, date1904: Boolean = false): ByteArray {
        val strings = mutableListOf<String>()
        fun stringIndex(value: String): Int = strings.indexOf(value).takeIf { it >= 0 } ?: strings.size.also { strings += value }

        val sheetXml = sheets.map { rows ->
            buildString {
                append("""<?xml version="1.0" encoding="UTF-8"?><worksheet><sheetData>""")
                rows.forEachIndexed { r, row ->
                    append("""<row r="${r + 1}">""")
                    row.forEachIndexed { c, cell ->
                        val ref = columnName(c) + (r + 1)
                        when (cell) {
                            null -> Unit
                            is Cell.Text -> append("""<c r="$ref" t="s"><v>${stringIndex(cell.value)}</v></c>""")
                            is Cell.Number -> append("""<c r="$ref"><v>${cell.value}</v></c>""")
                            is Cell.Serial -> append("""<c r="$ref" s="1"><v>${cell.value}</v></c>""")
                        }
                    }
                    append("</row>")
                }
                append("</sheetData></worksheet>")
            }
        }
        val shared = buildString {
            append("""<?xml version="1.0" encoding="UTF-8"?><sst>""")
            for (s in strings) append("<si><t>").append(s.replace("&", "&amp;").replace("<", "&lt;")).append("</t></si>")
            append("</sst>")
        }
        val styles = """<?xml version="1.0" encoding="UTF-8"?><styleSheet><cellXfs count="2"><xf numFmtId="0"/><xf numFmtId="14"/></cellXfs></styleSheet>"""
        val workbook = """<?xml version="1.0" encoding="UTF-8"?><workbook>${if (date1904) """<workbookPr date1904="1"/>""" else "<workbookPr/>"}<sheets/></workbook>"""

        val out = ByteArrayOutputStream()
        ZipOutputStream(out).use { zip ->
            fun put(name: String, text: String) {
                zip.putNextEntry(ZipEntry(name)); zip.write(text.toByteArray(Charsets.UTF_8)); zip.closeEntry()
            }
            put("[Content_Types].xml", """<?xml version="1.0" encoding="UTF-8"?><Types/>""")
            put("xl/workbook.xml", workbook)
            put("xl/styles.xml", styles)
            put("xl/sharedStrings.xml", shared)
            sheetXml.forEachIndexed { i, xml -> put("xl/worksheets/sheet${i + 1}.xml", xml) }
        }
        return out.toByteArray()
    }

    fun build(rows: List<List<Cell?>>, date1904: Boolean = false) = buildSheets(listOf(rows), date1904)

    private fun columnName(index: Int): String {
        var n = index + 1
        val sb = StringBuilder()
        while (n > 0) { val r = (n - 1) % 26; sb.insert(0, 'A' + r); n = (n - 1) / 26 }
        return sb.toString()
    }
}

/** A BIFF8 stream writer: records only, no compound document around it. */
class Biff8 {
    private val out = ByteArrayOutputStream()

    private fun le16(v: Int) = byteArrayOf((v and 0xFF).toByte(), ((v shr 8) and 0xFF).toByte())

    fun record(type: Int, body: ByteArray): Biff8 {
        out.write(le16(type)); out.write(le16(body.size)); out.write(body)
        return this
    }

    fun bof() = record(0x0809, ByteArray(16))
    fun eof() = record(0x000A, ByteArray(0))
    fun dateMode1904() = record(0x0022, le16(1))

    /** XF 0 general, XF 1 a date (built-in format 14). */
    fun xfs(): Biff8 {
        record(0x00E0, ByteArray(20))
        record(0x00E0, ByteArray(20).also { it[2] = 14 })
        return this
    }

    /** An 8-bit LABEL cell. */
    fun label(row: Int, col: Int, text: String): Biff8 {
        val bytes = text.toByteArray(Charsets.ISO_8859_1)
        return record(0x0204, le16(row) + le16(col) + le16(0) + le16(bytes.size) + byteArrayOf(0) + bytes)
    }

    fun number(row: Int, col: Int, value: Double, xf: Int = 0): Biff8 {
        val bits = java.lang.Double.doubleToRawLongBits(value)
        val v = ByteArray(8) { ((bits ushr (8 * it)) and 0xFF).toByte() }
        return record(0x0203, le16(row) + le16(col) + le16(xf) + v)
    }

    /** A FORMULA cell whose cached result is a string, followed by its STRING record. */
    fun formulaText(row: Int, col: Int, text: String): Biff8 {
        val result = byteArrayOf(0, 0, 0, 0, 0, 0, 0xFF.toByte(), 0xFF.toByte())
        record(0x0006, le16(row) + le16(col) + le16(0) + result + ByteArray(6))
        val bytes = text.toByteArray(Charsets.ISO_8859_1)
        return record(0x0207, le16(bytes.size) + byteArrayOf(0) + bytes)
    }

    fun bytes(): ByteArray = out.toByteArray()
}

/** A minimal OLE2 compound file holding one stream (padded to 4096 bytes, so no mini stream). */
object Ole2Writer {
    private const val END = 0xFFFFFFFEL
    private const val FREE = 0xFFFFFFFFL

    fun single(name: String, content: ByteArray): ByteArray {
        val stream = if (content.size >= 4096) content else content.copyOf(4096)
        val streamSectors = (stream.size + 511) / 512
        val total = 512 * (1 + 2 + streamSectors)
        val out = ByteArray(total)
        fun put32(offset: Int, value: Long) { for (i in 0 until 4) out[offset + i] = ((value ushr (8 * i)) and 0xFF).toByte() }
        fun put16(offset: Int, value: Int) { out[offset] = (value and 0xFF).toByte(); out[offset + 1] = ((value shr 8) and 0xFF).toByte() }

        byteArrayOf(0xD0.toByte(), 0xCF.toByte(), 0x11, 0xE0.toByte(), 0xA1.toByte(), 0xB1.toByte(), 0x1A, 0xE1.toByte()).copyInto(out)
        put16(24, 0x3E); put16(26, 3); put16(28, 0xFFFE); put16(30, 9); put16(32, 6)
        put32(44, 1) // one FAT sector
        put32(48, 1) // directory at sector 1
        put32(56, 4096)
        put32(60, END); put32(64, 0); put32(68, END); put32(72, 0)
        put32(76, 0) // FAT at sector 0
        for (i in 1 until 109) put32(76 + i * 4, FREE)

        // Sector n lives at 512 * (n + 1).
        val fat = 512
        for (i in 0 until 128) put32(fat + i * 4, FREE)
        put32(fat, 0xFFFFFFFDL)
        put32(fat + 4, END)
        for (s in 0 until streamSectors) put32(fat + (2 + s) * 4, if (s == streamSectors - 1) END else (3 + s).toLong())

        val dir = 512 * 2
        fun entry(index: Int, entryName: String, type: Int, start: Long, size: Int) {
            val base = dir + index * 128
            val utf16 = (entryName + "\u0000").toByteArray(Charsets.UTF_16LE)
            utf16.copyInto(out, base)
            put16(base + 64, utf16.size)
            out[base + 66] = type.toByte()
            put32(base + 68, FREE); put32(base + 72, FREE); put32(base + 76, if (index == 0) 1 else FREE)
            put32(base + 116, start)
            put32(base + 120, size.toLong())
        }
        entry(0, "Root Entry", 5, END, 0)
        entry(1, name, 2, 2, stream.size)
        stream.copyInto(out, 512 * 3)
        return out
    }
}
