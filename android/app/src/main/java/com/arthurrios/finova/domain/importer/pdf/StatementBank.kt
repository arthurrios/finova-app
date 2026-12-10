package com.arthurrios.finova.domain.importer.pdf

/**
 * A bank the PDF importer knows (Arthur, 2026-12-09: detect it, let the user change it on the
 * review screen). iOS `StatementBank`. [id] is part of every PDF row's content fingerprint: never
 * rename one.
 */
data class StatementBank(
    val id: String,
    /** What the review screen shows. */
    val name: String,
    /** Folded text that names this bank: its name or its customer-service phone numbers. */
    val names: List<String>,
    /** A folded column-header line only this bank prints: all of its parts on one line. */
    val tableHeaders: List<List<String>> = emptyList(),
) {
    companion object {
        const val UNKNOWN = "unknown"

        /** In the order the review screen lists them. */
        val all = listOf(
            StatementBank("nubank", "Nubank", listOf("nu pagamentos", "nubank")),
            StatementBank(
                "bb", "Banco do Brasil", listOf("banco do brasil", "bb.com.br", "0800 729 0722", "4004 0001"),
                listOf(listOf("dia", "lote", "documento", "historico", "valor")),
            ),
            StatementBank(
                "caixa", "Caixa", listOf("caixa economica", "sac caixa", "0800 726 0101", "caixa.gov.br"),
                listOf(listOf("data", "nr. doc", "historico", "valor", "saldo")),
            ),
            StatementBank("c6", "C6 Bank", listOf("c6 bank", "banco c6", "no app do c6", "0800 660 6060", "3003 6116")),
            StatementBank("itau", "Itaú", listOf("itau unibanco", "itau")),
            StatementBank("bradesco", "Bradesco", listOf("bradesco")),
            StatementBank("santander", "Santander", listOf("santander")),
            StatementBank("inter", "Inter", listOf("banco inter")),
            StatementBank("btg", "BTG Pactual", listOf("btg")),
        )

        fun named(id: String?): StatementBank? = all.firstOrNull { it.id == id }
    }
}

/**
 * Which bank a statement comes from. Only the statement's FRAME is read: the lines before the
 * first row line and after the last one. The rows and the lines between them are never read, so
 * a Pix to "BANCO C6 S.A." inside a Banco do Brasil extrato does not make it a C6 statement.
 */
object StatementBankDetector {
    /**
     * @param pageOne the first page's lines before repeated headers and footers were dropped. Banco
     *   do Brasil repeats its whole header on every page, so only this copy has it.
     */
    fun detect(lines: List<StatementLine>, pageOne: List<StatementLine> = emptyList()): String {
        val frame = frameLines(lines) + frameLines(pageOne)
        val text = frame.joinToString("\n")
        var best: Pair<String, Int>? = null
        for (bank in StatementBank.all) {
            var score = bank.names.count { containsWord(text, it) } * 2
            for (header in bank.tableHeaders) if (frame.any { line -> header.all { it in line } }) score += 2
            if (score > 0 && score > (best?.second ?: 0)) best = bank.id to score
        }
        return best?.first ?: StatementBank.UNKNOWN
    }

    /** Folded lines before the first row line (a leading date and an amount) and after the last one. */
    fun frameLines(lines: List<StatementLine>): List<String> {
        // A page number such as "1/1" reads as a date, so a row line also needs an amount.
        val rows = lines.indices.filter {
            StatementText.leadingDate(lines[it].words.map { w -> w.text }) != null &&
                StatementText.trailingAmounts(lines[it].words).isNotEmpty()
        }
        val first = rows.firstOrNull() ?: lines.size
        val last = rows.lastOrNull() ?: lines.size
        return lines.indices.filter { it < first || it > last }.map { StatementText.fold(lines[it].text) }
    }

    /** A name found as whole words: "itau" in "itau unibanco", not in "itauna". */
    private fun containsWord(text: String, name: String): Boolean {
        var from = 0
        while (true) {
            val at = text.indexOf(name, from)
            if (at < 0) return false
            val before = text.getOrNull(at - 1)
            val after = text.getOrNull(at + name.length)
            if (before?.isLetter() != true && after?.isLetter() != true) return true
            from = at + 1
        }
    }
}
