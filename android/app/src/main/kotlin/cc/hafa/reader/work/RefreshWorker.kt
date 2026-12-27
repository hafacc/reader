package cc.hafa.reader.work

import android.content.Context
import android.os.Build
import androidx.work.Constraints
import androidx.work.CoroutineWorker
import androidx.work.ExistingWorkPolicy
import androidx.work.NetworkType
import androidx.work.OneTimeWorkRequestBuilder
import androidx.work.OutOfQuotaPolicy
import androidx.work.WorkInfo
import androidx.work.WorkManager
import androidx.work.WorkerParameters
import androidx.work.await
import cc.hafa.reader.readerApplication
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.flow.first

/**
 * Checks the feeds whose schedule says they are due, and those nearly due
 * along with them, then sets [RefreshAlarm] for the next run. Each run is one
 * job the alarm starts.
 */
class RefreshWorker(context: Context, parameters: WorkerParameters) : CoroutineWorker(context, parameters) {
    override suspend fun doWork(): Result {
        val model = applicationContext.readerApplication.model
        val startedAt = System.currentTimeMillis()
        var outcome = "failed"
        try {
            model.refreshDue()
            model.awaitWrites()
            outcome = "done"
        } catch (cancelled: CancellationException) {
            outcome = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) "stopped($stopReason)" else "stopped"
            throw cancelled
        } finally {
            RefreshAlarm.end()
            BackgroundRuns.record(
                applicationContext,
                BackgroundRun.fromData(inputData).copy(startedAt = startedAt, endedAt = System.currentTimeMillis(), outcome = outcome),
            )
        }
        RefreshAlarm.aim(applicationContext, afterRun = true)
        return Result.success()
    }

    companion object {
        private const val NAME = "refresh-feeds"
        private const val FINISH_NAME = "finish-refresh"

        // The periodic job earlier versions used.
        private const val OLD_NAME = "refresh-due"

        /**
         * Ask Android to keep the process working while checks a refresh left
         * to the background finish; they run in the app's scope either way.
         */
        fun finishInBackground(context: Context) {
            WorkManager.getInstance(context).enqueueUniqueWork(
                FINISH_NAME,
                ExistingWorkPolicy.KEEP,
                OneTimeWorkRequestBuilder<FinishChecksWorker>().build(),
            )
        }

        /** Stop the periodic job earlier versions left behind. */
        fun cancelOld(context: Context) {
            WorkManager.getInstance(context).cancelUniqueWork(OLD_NAME)
        }

        /**
         * Start the job for [run]. One under way is kept; one still waiting is
         * replaced, so it starts from this alarm's short allowance of network
         * instead of waiting on.
         */
        suspend fun start(context: Context, run: BackgroundRun) {
            val manager = WorkManager.getInstance(context)
            val waiting = manager.getWorkInfosForUniqueWorkFlow(NAME).first().firstOrNull { job -> job.state == WorkInfo.State.ENQUEUED }
            if (waiting != null) {
                BackgroundRuns.record(context, run.copy(outcome = "the job before was still waiting"))
            }
            val request = OneTimeWorkRequestBuilder<RefreshWorker>()
                .setConstraints(Constraints.Builder().setRequiredNetworkType(NetworkType.CONNECTED).build())
                .setInputData(run.toData())
            // Below Android 12 an expedited job must show a notification.
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                request.setExpedited(OutOfQuotaPolicy.RUN_AS_NON_EXPEDITED_WORK_REQUEST)
            }
            val policy = if (waiting == null) ExistingWorkPolicy.KEEP else ExistingWorkPolicy.REPLACE
            manager.enqueueUniqueWork(NAME, policy, request.build()).await()
        }
    }
}

/** Waits for the checks a refresh left to the background, so the process is not stopped while they run. */
class FinishChecksWorker(context: Context, parameters: WorkerParameters) : CoroutineWorker(context, parameters) {
    override suspend fun doWork(): Result {
        val model = applicationContext.readerApplication.model
        model.awaitChecks()
        model.awaitWrites()
        RefreshAlarm.aim(applicationContext)
        return Result.success()
    }
}
