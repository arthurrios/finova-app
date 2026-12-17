package com.arthurrios.finova.data.db

import android.database.Cursor
import androidx.sqlite.db.SupportSQLiteDatabase
import java.lang.reflect.Proxy
import java.sql.Connection
import java.sql.DriverManager

/**
 * A real in-memory SQLite (sqlite-jdbc) behind the parts of `SupportSQLiteDatabase` that migrations
 * and the sync SQL use: `execSQL`, `query`, transactions. JVM unit tests have no Android SQLite,
 * so this runs the same SQL the phone runs. Any other method throws.
 */
class JdbcSupportDb : AutoCloseable {
    val connection: Connection = DriverManager.getConnection("jdbc:sqlite::memory:")

    val db: SupportSQLiteDatabase = Proxy.newProxyInstance(
        SupportSQLiteDatabase::class.java.classLoader, arrayOf(SupportSQLiteDatabase::class.java),
    ) { _, method, args ->
        when (method.name) {
            "execSQL" -> { exec(args[0] as String, (args.getOrNull(1) as? Array<*>)?.toList() ?: emptyList()); null }
            "query" -> when (val first = args[0]) {
                is String -> cursor(first, (args.getOrNull(1) as? Array<*>)?.toList() ?: emptyList())
                else -> error("query(${first?.javaClass}) is not supported")
            }
            "beginTransaction", "beginTransactionNonExclusive" -> { exec("SAVEPOINT t", emptyList()); null }
            "setTransactionSuccessful" -> { success = true; null }
            "endTransaction" -> { exec(if (success) "RELEASE t" else "ROLLBACK TO t", emptyList()); success = false; null }
            "inTransaction" -> !connection.autoCommit
            "isOpen" -> true
            "toString" -> "JdbcSupportDb"
            "hashCode" -> System.identityHashCode(this)
            "equals" -> args[0] === this
            else -> throw UnsupportedOperationException(method.name)
        }
    } as SupportSQLiteDatabase

    private var success = false

    fun exec(sql: String, args: List<Any?> = emptyList()) {
        connection.prepareStatement(sql).use { s ->
            args.forEachIndexed { i, a -> s.setObject(i + 1, if (a is Boolean) (if (a) 1 else 0) else a) }
            s.execute()
        }
    }

    /** Rows as lists of values (Long, Double, String, null). */
    fun rows(sql: String, vararg args: Any?): List<List<Any?>> = read(sql, args.toList()).second

    fun one(sql: String, vararg args: Any?): Any? = rows(sql, *args).firstOrNull()?.firstOrNull()

    private fun read(sql: String, args: List<Any?>): Pair<List<String>, List<List<Any?>>> =
        connection.prepareStatement(sql).use { s ->
            args.forEachIndexed { i, a -> s.setObject(i + 1, if (a is Boolean) (if (a) 1 else 0) else a) }
            val hasRows = s.execute()
            if (!hasRows) return emptyList<String>() to emptyList()
            s.resultSet.use { r ->
                val meta = r.metaData
                val names = (1..meta.columnCount).map { meta.getColumnLabel(it) }
                val out = mutableListOf<List<Any?>>()
                while (r.next()) out += (1..meta.columnCount).map { i ->
                    when (val v = r.getObject(i)) { is Int -> v.toLong(); else -> v }
                }
                names to out
            }
        }

    private fun cursor(sql: String, args: List<Any?>): Cursor {
        val (names, rows) = read(sql, args)
        var at = -1
        fun value(i: Int) = rows[at][i]
        return Proxy.newProxyInstance(Cursor::class.java.classLoader, arrayOf(Cursor::class.java)) { _, method, a ->
            when (method.name) {
                "moveToNext" -> if (at + 1 < rows.size) { at++; true } else { at = rows.size; false }
                "moveToFirst" -> if (rows.isNotEmpty()) { at = 0; true } else false
                "getCount" -> rows.size
                "getColumnIndex" -> names.indexOf(a[0] as String)
                "getColumnIndexOrThrow" -> names.indexOf(a[0] as String).also { require(it >= 0) }
                "getColumnName" -> names[a[0] as Int]
                "getColumnCount" -> names.size
                "isNull" -> value(a[0] as Int) == null
                "getString" -> value(a[0] as Int)?.toString()
                "getLong" -> (value(a[0] as Int) as? Number)?.toLong() ?: 0L
                "getInt" -> (value(a[0] as Int) as? Number)?.toInt() ?: 0
                "getDouble" -> (value(a[0] as Int) as? Number)?.toDouble() ?: 0.0
                "getType" -> when (value(a[0] as Int)) {
                    null -> Cursor.FIELD_TYPE_NULL
                    is Long, is Int -> Cursor.FIELD_TYPE_INTEGER
                    is Double, is Float -> Cursor.FIELD_TYPE_FLOAT
                    else -> Cursor.FIELD_TYPE_STRING
                }
                "close" -> null
                "isClosed" -> false
                "hashCode" -> rows.hashCode()
                "toString" -> "Cursor($sql)"
                else -> throw UnsupportedOperationException(method.name)
            }
        } as Cursor
    }

    override fun close() = connection.close()
}
