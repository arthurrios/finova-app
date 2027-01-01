package com.arthurrios.finova.domain.sync

/**
 * The small JSON the Drive files need, written the way the iOS `JSONEncoder` with `.sortedKeys`
 * writes it, so both apps write the same bytes for the same change:
 * - keys sorted at every level (by UTF-16 code unit, like iOS for these ASCII keys);
 * - no spaces;
 * - `/` written as `\/`, `"` and `\` escaped, control characters as `\b \f \n \r \t` or `\u00XX`;
 * - any other character as it is (UTF-8).
 * Pure Kotlin: `org.json` is a stub in JVM unit tests.
 */
object SyncJson {
    fun write(value: Any?): String = StringBuilder().also { append(it, value) }.toString()

    private fun append(out: StringBuilder, value: Any?) {
        when (value) {
            null -> out.append("null")
            is Boolean -> out.append(if (value) "true" else "false")
            is Int, is Long -> out.append(value.toString())
            // Like Swift: a whole number has no ".0".
            is Double -> out.append(if (value == Math.rint(value) && Math.abs(value) < 1e15) value.toLong().toString() else value.toString())
            is String -> string(out, value)
            is Map<*, *> -> {
                out.append('{')
                value.entries.map { it.key as String to it.value }.sortedBy { it.first }.forEachIndexed { index, (key, item) ->
                    if (index > 0) out.append(',')
                    string(out, key)
                    out.append(':')
                    append(out, item)
                }
                out.append('}')
            }
            is List<*> -> {
                out.append('[')
                value.forEachIndexed { index, item ->
                    if (index > 0) out.append(',')
                    append(out, item)
                }
                out.append(']')
            }
            else -> error("unsupported JSON value ${value::class}")
        }
    }

    private fun string(out: StringBuilder, text: String) {
        out.append('"')
        for (char in text) {
            when (char) {
                '"' -> out.append("\\\"")
                '\\' -> out.append("\\\\")
                '/' -> out.append("\\/")
                '\n' -> out.append("\\n")
                '\r' -> out.append("\\r")
                '\t' -> out.append("\\t")
                '\b' -> out.append("\\b")
                '\u000C' -> out.append("\\f")
                else -> if (char < ' ') out.append("\\u%04x".format(char.code)) else out.append(char)
            }
        }
        out.append('"')
    }

    /** Parses one JSON value: Map, List, String, Long, Double, Boolean or null. Throws on bad input. */
    fun parse(text: String): Any? {
        val reader = Reader(text)
        val value = reader.value()
        reader.skipSpace()
        require(reader.atEnd()) { "trailing characters" }
        return value
    }

    private class Reader(val text: String) {
        var at = 0

        fun atEnd() = at >= text.length

        fun skipSpace() {
            while (at < text.length && text[at] in " \t\r\n") at++
        }

        fun value(): Any? {
            skipSpace()
            require(at < text.length) { "unexpected end" }
            return when (val c = text[at]) {
                '{' -> obj()
                '[' -> list()
                '"' -> string()
                't' -> literal("true", true)
                'f' -> literal("false", false)
                'n' -> literal("null", null)
                else -> if (c == '-' || c.isDigit()) number() else throw IllegalArgumentException("bad character $c")
            }
        }

        private fun literal(word: String, result: Any?): Any? {
            require(text.startsWith(word, at)) { "bad literal" }
            at += word.length
            return result
        }

        private fun obj(): Map<String, Any?> {
            at++
            val map = LinkedHashMap<String, Any?>()
            skipSpace()
            if (text[at] == '}') { at++; return map }
            while (true) {
                skipSpace()
                val key = string()
                skipSpace()
                require(text[at] == ':') { "expected :" }
                at++
                map[key] = value()
                skipSpace()
                when (text[at++]) {
                    ',' -> continue
                    '}' -> return map
                    else -> throw IllegalArgumentException("expected , or }")
                }
            }
        }

        private fun list(): List<Any?> {
            at++
            val items = mutableListOf<Any?>()
            skipSpace()
            if (text[at] == ']') { at++; return items }
            while (true) {
                items += value()
                skipSpace()
                when (text[at++]) {
                    ',' -> continue
                    ']' -> return items
                    else -> throw IllegalArgumentException("expected , or ]")
                }
            }
        }

        private fun string(): String {
            require(text[at] == '"') { "expected string" }
            at++
            val out = StringBuilder()
            while (true) {
                val c = text[at++]
                when (c) {
                    '"' -> return out.toString()
                    '\\' -> when (val e = text[at++]) {
                        '"' -> out.append('"')
                        '\\' -> out.append('\\')
                        '/' -> out.append('/')
                        'b' -> out.append('\b')
                        'f' -> out.append('\u000C')
                        'n' -> out.append('\n')
                        'r' -> out.append('\r')
                        't' -> out.append('\t')
                        'u' -> { out.append(text.substring(at, at + 4).toInt(16).toChar()); at += 4 }
                        else -> throw IllegalArgumentException("bad escape $e")
                    }
                    else -> out.append(c)
                }
            }
        }

        private fun number(): Any {
            val start = at
            if (text[at] == '-') at++
            while (at < text.length && (text[at].isDigit() || text[at] in ".eE+-")) at++
            val raw = text.substring(start, at)
            return raw.toLongOrNull() ?: raw.toDouble()
        }
    }
}
