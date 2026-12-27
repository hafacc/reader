package cc.hafa.reader.work

import android.app.AlarmManager
import android.app.PendingIntent
import android.app.usage.UsageStatsManager
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.SharedPreferences
import android.os.Build
import android.os.PowerManager
import android.util.Log
import androidx.core.content.edit
import cc.hafa.reader.core.restoredAlarmAt
import cc.hafa.reader.readerApplication
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import java.util.concurrent.atomic.AtomicBoolean

/**
 * The one timer behind background checks: the only place that says when the
 * next run starts. It is a single inexact alarm that also rings while the phone
 * sleeps, and starts [RefreshWorker] through [RefreshReceiver].
 */
object RefreshAlarm {
    private const val REQUEST_CODE = 1
    private const val PLANNED_KEY = "planned"
    private const val FILE = "refresh-alarm"
    private const val SET_FOR_KEY = "set-for"

    // Wait before the alarm rings again when a run never got to set the next one.
    private const val FALLBACK_MS = 60L * 60 * 1000

    // Whether a run started by this process is waiting or under way; it sets the alarm when it ends.
    private val running = AtomicBoolean(false)

    private fun stored(context: Context): SharedPreferences = context.getSharedPreferences(FILE, Context.MODE_PRIVATE)

    // The time is kept because Android forgets alarms on a restart and does not say what is set.
    private fun setFor(context: Context): Long? = stored(context).getLong(SET_FOR_KEY, 0).takeIf { time -> time > 0 }

    private fun set(context: Context, at: Long) {
        stored(context).edit { putLong(SET_FOR_KEY, at) }
        context.getSystemService(AlarmManager::class.java)
            ?.setAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, at, pendingIntent(context, at))
    }

    private fun pendingIntent(context: Context, at: Long): PendingIntent =
        PendingIntent.getBroadcast(
            context,
            REQUEST_CODE,
            Intent(context, RefreshReceiver::class.java).putExtra(PLANNED_KEY, at),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
        )

    /**
     * Set the alarm again as it was when the process starts, before the feeds
     * are loaded; soon if its time has passed (see [restoredAlarmAt]).
     */
    fun restore(context: Context) {
        restoredAlarmAt(setFor(context), System.currentTimeMillis())?.let { at -> set(context, at) }
    }

    /**
     * Set the alarm for the reader's feeds, or clear it when there are none;
     * [afterRun] when a run has just ended, so the time it fell back on does
     * not count. Does nothing while a run is waiting or under way.
     */
    suspend fun aim(context: Context, afterRun: Boolean = false) {
        val at = context.readerApplication.model.nextAlarm(if (afterRun) null else setFor(context))
        if (!running.get()) {
            if (at == null) {
                stored(context).edit { remove(SET_FOR_KEY) }
                context.getSystemService(AlarmManager::class.java)?.cancel(pendingIntent(context, 0))
            } else {
                set(context, at)
            }
        }
    }

    /** Note that a run is starting and set the alarm it falls back on; returns when the alarm that started it was set for. */
    internal fun begin(context: Context, intent: Intent): Long {
        running.set(true)
        set(context, System.currentTimeMillis() + FALLBACK_MS)
        return intent.getLongExtra(PLANNED_KEY, 0)
    }

    /** Note that the run is over, so the alarm may be set again. */
    internal fun end() {
        running.set(false)
    }
}

/** Runs [block] past the end of `onReceive`, logging a failure, and ends the broadcast after it. */
private fun BroadcastReceiver.finishLater(block: suspend () -> Unit) {
    val pending = goAsync()
    CoroutineScope(Dispatchers.Default).launch {
        try {
            block()
        } catch (failure: Exception) {
            Log.w("Reader", "a background broadcast failed", failure)
        } finally {
            pending.finish()
        }
    }
}

/** Starts a background run when the alarm rings. */
class RefreshReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val run = BackgroundRun(
            plannedAt = RefreshAlarm.begin(context, intent),
            rangAt = System.currentTimeMillis(),
            bucket = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                context.getSystemService(UsageStatsManager::class.java)?.appStandbyBucket ?: 0
            } else {
                0
            },
            idle = context.getSystemService(PowerManager::class.java)?.isDeviceIdleMode == true,
        )
        finishLater { RefreshWorker.start(context, run) }
    }
}

/** Sets the alarm again after a restart or an update of the app, both of which clear it. */
class RestoreReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action == Intent.ACTION_BOOT_COMPLETED || intent.action == Intent.ACTION_MY_PACKAGE_REPLACED) {
            finishLater { RefreshAlarm.aim(context) }
        }
    }
}
