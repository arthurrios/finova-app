package com.arthurrios.finova.data.groups

import androidx.room.RoomDatabase
import com.arthurrios.finova.domain.groups.GroupActivityNotifier
import com.arthurrios.finova.domain.sync.SyncJson
import com.google.android.gms.tasks.Tasks
import com.google.firebase.FirebaseApp
import com.google.firebase.appcheck.FirebaseAppCheck
import java.net.HttpURLConnection
import java.net.URL
import java.util.concurrent.TimeUnit

/**
 * One call to a callable relay function over HTTPS, with the App Check token and NO sign-in token
 * (iOS `GroupNoticeSender.call`). Region us-central1, the same project as the app.
 * Returns the HTTP status (0 = no answer) and the body.
 */
object NoticeRelayTransport {
    private const val REGION = "us-central1"

    fun call(name: String, data: Map<String, Any?>): Pair<Int, String?> {
        val project = runCatching { FirebaseApp.getInstance().options.projectId }.getOrNull() ?: return 0 to null
        val token = runCatching {
            Tasks.await(FirebaseAppCheck.getInstance().getAppCheckToken(false), 15, TimeUnit.SECONDS).token
        }.getOrNull() ?: return 0 to null
        val connection = URL("https://$REGION-$project.cloudfunctions.net/$name").openConnection() as HttpURLConnection
        return try {
            connection.requestMethod = "POST"
            connection.connectTimeout = 20_000
            connection.readTimeout = 20_000
            connection.doOutput = true
            connection.setRequestProperty("Content-Type", "application/json")
            connection.setRequestProperty("X-Firebase-AppCheck", token)
            connection.outputStream.use { it.write(SyncJson.write(mapOf("data" to data)).toByteArray()) }
            val status = connection.responseCode
            val body = runCatching { (if (status < 400) connection.inputStream else connection.errorStream)?.bufferedReader()?.use { it.readText() } }.getOrNull()
            status to body
        } catch (e: java.io.IOException) {
            0 to null
        } finally {
            connection.disconnect()
        }
    }
}

/**
 * The names a notice needs (iOS `GroupActivityNotifier.lookup`): wallets, cards and categories of
 * this phone. The notifier asks with the iOS table names.
 */
class RoomRowLookup(private val database: RoomDatabase) : GroupActivityNotifier.RowLookup {
    override fun row(table: String, column: String, value: String): Map<String, Any?>? {
        val local = TABLES[table] ?: return null
        if (column !in GroupActivityNotifier.LOOKUP_COLUMNS) return null
        return runCatching {
            database.openHelper.readableDatabase.query("SELECT * FROM $local WHERE $column = ? LIMIT 1", arrayOf(value)).use { c ->
                if (!c.moveToFirst()) return@use null
                (0 until c.columnCount).associate { i ->
                    c.getColumnName(i) to when (c.getType(i)) {
                        android.database.Cursor.FIELD_TYPE_NULL -> null
                        android.database.Cursor.FIELD_TYPE_INTEGER -> c.getLong(i)
                        android.database.Cursor.FIELD_TYPE_FLOAT -> c.getDouble(i)
                        else -> c.getString(i)
                    }
                }
            }
        }.getOrNull()
    }

    private companion object {
        val TABLES = mapOf("Wallets" to "wallets", "CreditCards" to "credit_cards", "Categories" to "categories",
            "WalletEntries" to "wallet_entries", "Transactions" to "transactions")
    }
}
