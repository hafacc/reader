package cc.hafa.reader

import android.app.Activity
import android.app.Application
import android.content.Context
import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import android.os.Bundle
import android.util.Log
import cc.hafa.reader.core.DUE_CHECK_MS
import cc.hafa.reader.core.HttpFeedFetcher
import cc.hafa.reader.core.ReaderModel
import cc.hafa.reader.core.ReaderPreferences
import cc.hafa.reader.core.sync.DueSignOut
import cc.hafa.reader.core.sync.SyncEngine
import cc.hafa.reader.core.sync.SyncPreferences
import cc.hafa.reader.data.ReaderDatabase
import cc.hafa.reader.data.RoomReaderStore
import cc.hafa.reader.data.SharedReaderPreferences
import cc.hafa.reader.sync.APPLE_PAGE_KEY
import cc.hafa.reader.sync.AndroidSyncBackend
import cc.hafa.reader.sync.FirebaseAccountAuth
import cc.hafa.reader.sync.SharedSyncPreferences
import cc.hafa.reader.sync.SyncConfig
import cc.hafa.reader.work.BackgroundRuns
import cc.hafa.reader.work.RefreshAlarm
import cc.hafa.reader.work.RefreshWorker
import com.google.firebase.FirebaseApp
import com.google.firebase.auth.FirebaseAuth
import com.google.firebase.firestore.FirebaseFirestore
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineExceptionHandler
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.launch
import okhttp3.OkHttpClient
import java.lang.ref.WeakReference
import java.util.concurrent.atomic.AtomicBoolean

// A failure in background reader work is logged rather than ending the app.
private val logFailures = CoroutineExceptionHandler { _, failure ->
    Log.w("Reader", "background work failed", failure)
}

/** The app: one reader shared by the screens and the background worker, and sync. */
class ReaderApplication : Application() {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Default + logFailures)

    private var shownActivity = WeakReference<Activity>(null)

    private val mutableSync = MutableStateFlow<SyncEngine?>(null)

    private val mutableSyncBroken = MutableStateFlow(false)

    // Set once a screen shows, so sync listens to the account; a process started only to check feeds just uploads.
    private val onScreen = AtomicBoolean(false)

    // Done once the reader's own screen shows, by when Firebase's, if Android ended the app behind Apple's page, has closed.
    private val readerShown = CompletableDeferred<Unit>()

    // Activities started and not stopped; touched only on the main thread.
    private var startedActivities = 0

    // Checks due feeds while a screen shows, as the extension's timer does; null while none shows.
    private var dueTimer: Job? = null

    /** The reader's small choices on this device. */
    val preferences: ReaderPreferences by lazy { SharedReaderPreferences(this) }

    private val syncPreferences: SyncPreferences by lazy { SharedSyncPreferences(this) }

    /** Everything the reader holds, for the whole process. */
    val model: ReaderModel by lazy {
        ReaderModel(
            store = RoomReaderStore(ReaderDatabase.open(this).dao()),
            preferences = preferences,
            fetcher = HttpFeedFetcher(OkHttpClient()),
            scope = scope,
            onBackgroundWork = { RefreshWorker.finishInBackground(this) },
            // Data Saver, as the web's saveData: nothing is fetched ahead while it is on.
            savingData = {
                getSystemService(ConnectivityManager::class.java)?.restrictBackgroundStatus ==
                    ConnectivityManager.RESTRICT_BACKGROUND_STATUS_ENABLED
            },
            online = {
                val connectivity = getSystemService(ConnectivityManager::class.java)
                connectivity?.getNetworkCapabilities(connectivity.activeNetwork)
                    ?.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET) == true
            },
            dueSignOut = DueSignOut(syncPreferences),
        )
    }

    /** Sign-in and sync, once the reader has loaded; null until then. */
    val sync: StateFlow<SyncEngine?> = mutableSync.asStateFlow()

    /** Whether sync could not start, so signing in cannot work. */
    val syncBroken: StateFlow<Boolean> = mutableSyncBroken.asStateFlow()

    override fun onCreate() {
        super.onCreate()
        // here, since Firebase's screen for Apple needs it as soon as it opens, also in a process started just for that
        val firebase = try {
            FirebaseApp.initializeApp(this, SyncConfig.firebaseOptions())
        } catch (failure: Exception) {
            Log.w("Reader", "Firebase could not start", failure)
            null
        }
        RefreshAlarm.restore(this)
        RefreshWorker.cancelOld(this)
        scope.launch { BackgroundRuns.log(this@ReaderApplication) }
        registerActivityLifecycleCallbacks(ShownActivityTracker())
        scope.launch { aimAsFeedsChange() }
        scope.launch {
            var started = false
            try {
                // Sync compares against what the device holds, so it starts once that is loaded;
                // the model keeps changes made until then.
                model.load()
                checkNotNull(firebase) { "Firebase could not start" }
                // FirebaseAuth reads how Apple's page ended once, when created, and Firebase's screen writes it just before closing
                if (syncPreferences.get(APPLE_PAGE_KEY) != null) {
                    readerShown.await()
                }
                val engine = SyncEngine(
                    auth = FirebaseAccountAuth(FirebaseAuth.getInstance(firebase), this@ReaderApplication, SyncConfig.WEB_CLIENT_ID, syncPreferences) {
                        shownActivity.get()
                    },
                    backend = AndroidSyncBackend(this@ReaderApplication) { FirebaseFirestore.getInstance(firebase) },
                    host = model.syncHost,
                    preferences = syncPreferences,
                    scope = scope,
                    inBackground = true,
                )
                model.sync = engine
                mutableSync.value = engine
                if (onScreen.get()) {
                    engine.enterForeground()
                }
                started = true
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (failure: Exception) {
                Log.w("Reader", "sync could not start", failure)
            } finally {
                // Whatever stopped it, empty Firebase settings included, signing in then fails at once.
                if (!started) {
                    // drops the changes kept for sync
                    model.sync = null
                    mutableSyncBroken.value = true
                }
            }
        }
    }

    /** Set the background alarm once the stored feeds are loaded and each time feeds are added, moved or removed. */
    private suspend fun aimAsFeedsChange() {
        model.load()
        model.state
            .map { state -> state.feeds }
            .distinctUntilChanged { before, after -> before === after }
            .map { feeds -> feeds.map { feed -> feed.id to feed.url } }
            .distinctUntilChanged()
            .collect {
                RefreshAlarm.aim(this)
            }
    }

    /** Keeps the activity on show, which the Google account chooser opens over. */
    private inner class ShownActivityTracker : ActivityLifecycleCallbacks {
        override fun onActivityResumed(activity: Activity) {
            shownActivity = WeakReference(activity)
            if (activity is MainActivity) {
                readerShown.complete(Unit)
            }
        }

        override fun onActivityPaused(activity: Activity) = Unit

        override fun onActivityCreated(activity: Activity, savedInstanceState: Bundle?) = Unit

        override fun onActivityStarted(activity: Activity) {
            // Coming back to a running app checks what fell due meanwhile, since Android may have held back the
            // background worker; the first start leaves that to the checks the screen makes when it opens.
            val returning = onScreen.getAndSet(true)
            mutableSync.value?.enterForeground()
            startedActivities += 1
            if (dueTimer == null) {
                dueTimer = scope.launch {
                    if (!returning) {
                        delay(DUE_CHECK_MS)
                    }
                    while (true) {
                        try {
                            model.queueDue()
                        } catch (cancelled: CancellationException) {
                            throw cancelled
                        } catch (failure: Exception) {
                            Log.w("Reader", "checking due feeds failed", failure)
                        }
                        delay(DUE_CHECK_MS)
                    }
                }
            }
        }

        override fun onActivityStopped(activity: Activity) {
            startedActivities -= 1
            // A rotation or theme switch stops the activity and starts its replacement at once; the timer runs on.
            if (startedActivities <= 0 && !activity.isChangingConfigurations) {
                startedActivities = 0
                dueTimer?.cancel()
                dueTimer = null
                scope.launch { RefreshAlarm.aim(this@ReaderApplication) }
            }
        }

        override fun onActivitySaveInstanceState(activity: Activity, outState: Bundle) = Unit

        override fun onActivityDestroyed(activity: Activity) {
            if (shownActivity.get() === activity) {
                shownActivity = WeakReference(null)
            }
        }
    }
}

/** The process's app object. */
val Context.readerApplication: ReaderApplication
    get() = applicationContext as ReaderApplication
