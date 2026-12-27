package cc.hafa.reader.work

import android.content.Context
import android.util.Log
import androidx.core.content.edit
import androidx.work.Data
import androidx.work.workDataOf
import java.time.Instant

private const val TAG = "ReaderRuns"
private const val FILE = "background-runs"
private const val LINES_KEY = "lines"
private const val KEPT_RUNS = 50

private const val PLANNED_KEY = "planned"
private const val RANG_KEY = "rang"
private const val BUCKET_KEY = "bucket"
private const val IDLE_KEY = "idle"

/** What happened to one background run, kept on the device to learn why runs come late. */
data class BackgroundRun(
    /** When the alarm was set for, in milliseconds since the epoch. */
    val plannedAt: Long,
    /** When it rang. */
    val rangAt: Long,
    /** Android's standby bucket for the app then; zero if unknown. */
    val bucket: Int,
    /** Whether the phone was in its deep sleep (Doze) then. */
    val idle: Boolean,
    /** When the job started; zero if it had not. */
    val startedAt: Long = 0,
    /** When the job ended; zero if it had not. */
    val endedAt: Long = 0,
    /** How it ended. */
    val outcome: String = "",
) {
    /** The run as input for its job. */
    fun toData(): Data = workDataOf(PLANNED_KEY to plannedAt, RANG_KEY to rangAt, BUCKET_KEY to bucket, IDLE_KEY to idle)

    /** The run in one line. */
    fun toLine(): String {
        fun time(millis: Long) = if (millis == 0L) "never" else Instant.ofEpochMilli(millis).toString()
        return "planned=${time(plannedAt)} rang=${time(rangAt)} started=${time(startedAt)} ended=${time(endedAt)} " +
            "bucket=$bucket idle=$idle outcome=$outcome"
    }

    companion object {
        /** The run in a job's input. */
        fun fromData(data: Data): BackgroundRun =
            BackgroundRun(data.getLong(PLANNED_KEY, 0), data.getLong(RANG_KEY, 0), data.getInt(BUCKET_KEY, 0), data.getBoolean(IDLE_KEY, false))
    }
}

/** [lines] with [line] added, the oldest beyond the last 50 dropped. */
internal fun withRun(lines: List<String>, line: String): List<String> = (lines + line).takeLast(KEPT_RUNS)

/** The record of the last background runs; read through Logcat (tag `ReaderRuns`) only, and never synced. */
object BackgroundRuns {
    private fun lines(context: Context): List<String> =
        context.getSharedPreferences(FILE, Context.MODE_PRIVATE).getString(LINES_KEY, null)?.lines().orEmpty()

    /** Keep and log [run]. */
    @Synchronized
    fun record(context: Context, run: BackgroundRun) {
        val line = run.toLine()
        Log.i(TAG, line)
        val kept = withRun(lines(context), line)
        context.getSharedPreferences(FILE, Context.MODE_PRIVATE).edit { putString(LINES_KEY, kept.joinToString("\n")) }
    }

    /** Log every run kept. */
    @Synchronized
    fun log(context: Context) {
        for (line in lines(context)) {
            Log.i(TAG, "kept $line")
        }
    }
}
