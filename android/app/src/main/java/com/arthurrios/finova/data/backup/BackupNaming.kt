package com.arthurrios.finova.data.backup

/**
 * Backup file names, kept free of Android so plain unit tests can check them.
 * A backup is `Finova-<tag>-<unix seconds>.db`. The tag says why it was made and may hold hyphens.
 */
object BackupNaming {
    const val MANUAL = "manual"
    const val IMPORTED = "imported"
    const val PRE_RESTORE = "pre-restore"
    /** Made before the app migrates the database to a newer schema. Listed as an automatic backup. */
    const val PRE_MIGRATION = "pre-migration"

    /** Backups kept per tag. The oldest go first. */
    const val KEEP_PER_TAG = 5

    private val pattern = Regex("""^Finova-([a-z0-9-]+)-(\d+)\.db$""")

    data class Parsed(val tag: String, val epochSeconds: Long)

    fun fileName(tag: String, epochSeconds: Long): String {
        require(tag.matches(Regex("[a-z0-9-]+"))) { "Bad backup tag: $tag" }
        return "Finova-$tag-$epochSeconds.db"
    }

    /** Null for any name that is not a backup, so other files in the folder are left alone. */
    fun parse(name: String): Parsed? {
        val match = pattern.matchEntire(name) ?: return null
        val seconds = match.groupValues[2].toLongOrNull() ?: return null
        return Parsed(match.groupValues[1], seconds)
    }

    /** The restore marker names a file in the backups folder. Anything else (a path, "..") is refused. */
    fun isSafeMarkerTarget(name: String): Boolean =
        !name.contains('/') && !name.contains('\\') && !name.contains("..") && parse(name) != null

    /** The names to delete so each tag keeps only its [keep] newest backups. */
    fun pruneCandidates(names: List<String>, keep: Int = KEEP_PER_TAG): List<String> =
        names.mapNotNull { name -> parse(name)?.let { name to it } }
            .groupBy { it.second.tag }
            .values
            .flatMap { group -> group.sortedByDescending { it.second.epochSeconds }.drop(keep).map { it.first } }
}
