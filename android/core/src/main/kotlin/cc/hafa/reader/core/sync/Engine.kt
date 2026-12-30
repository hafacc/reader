package cc.hafa.reader.core.sync

import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import kotlinx.coroutines.withTimeoutOrNull
import java.util.concurrent.atomic.AtomicBoolean
import java.util.logging.Level
import java.util.logging.Logger

/** Who is signed in, as the sign-in provider reports it. */
data class AuthState(
    /** Whether the provider has said yet; until then nobody is known. */
    val known: Boolean = false,
    /** The account's id; null when signed out. */
    val uid: String? = null,
    /** The account's email; empty when signed out, or when the sign-in gave none. */
    val email: String = "",
    /** Address of the account's photo; empty when it has none or is signed out. */
    val photoUrl: String = "",
    /** The account's name; empty when it gave none or is signed out. */
    val name: String = "",
    /** The sign-ins connected to the account; empty when signed out. */
    val providers: Set<AccountProvider> = emptySet(),
)

/** How a sign-in attempt ended. */
enum class SignInResult {
    /** Signed in. */
    SignedIn,

    /** The person closed the sign-in. */
    Closed,

    /** Its email belongs to an account that signs in another way, so nobody was signed in. */
    EmailInUse,
}

/** How connecting another sign-in to the account ended. */
enum class ConnectResult {
    /** Either sign-in opens the account now. */
    Connected,

    /** The person closed the sign-in. */
    Closed,

    /** It belongs to another account, so nothing changed. */
    InUse,

    /** Its email belongs to another account, so nothing changed. */
    EmailInUse,
}

/** What a sign-in page was opened for. */
enum class SignInPurpose {
    /** Signing in. */
    SignIn,

    /** Connecting another sign-in to the account. */
    Connect,

    /** Confirming that the account is to be deleted. */
    Confirm,
}

/** Google and Apple sign-in through Firebase Auth; the app implements it, tests fake it. */
interface AccountAuth {
    /** Who is signed in. */
    val state: StateFlow<AuthState>

    /** Ask the person to sign in with [provider]. */
    suspend fun signIn(provider: AccountProvider): SignInResult

    /** Ask the person to sign in with [provider] and connect it to the signed-in account; never touches another account. */
    suspend fun connect(provider: AccountProvider): ConnectResult

    /**
     * What Apple's page was open for when Android ended the app behind it; null
     * when none was. A sign-in or connection then ends with [finishSignIn] or
     * [finishConnect]; a deletion has not started, so it is left alone.
     */
    val interrupted: SignInPurpose?

    /** How the interrupted sign-in ended. */
    suspend fun finishSignIn(): SignInResult

    /** How the interrupted connection ended. */
    suspend fun finishConnect(): ConnectResult

    /** Read the account again, as after a sign-in was connected on another device. */
    suspend fun refresh()

    /** Sign out here; other devices stay signed in. */
    suspend fun signOut()

    /**
     * Have the person confirm deleting the account by signing in again with
     * [provider], which may be skipped for a recent Google sign-in; false when
     * they close it.
     */
    suspend fun confirm(provider: AccountProvider): Boolean

    /** Take back Apple's grant to the app, with what the last Apple [confirm] gave; needs the account still signed in. */
    suspend fun revokeApple()

    /** Delete the signed-in Firebase user; false when Firebase wants the person to [confirm] first, since they last did too long ago. */
    suspend fun deleteUser(): Boolean
}

/** Each account's Firestore documents, and whether the network is up. */
interface SyncBackend {
    /** Whether the device is online. */
    val online: StateFlow<Boolean>

    /** The documents of one account. */
    fun storeFor(uid: String): AccountStore

    /** Remove the saved copy of accounts' documents the store itself keeps on this device; stores given out before no longer work. */
    suspend fun clearSaved()
}

/** Why the last sign-in did not happen. */
enum class SignInProblem {
    /** It did not work. */
    Failed,

    /** Its email belongs to an account that signs in another way. */
    EmailInUse,
}

/** Why the last attempt to connect a sign-in changed nothing. */
enum class ConnectProblem {
    /** It did not work. */
    Failed,

    /** It belongs to another account. */
    InUse,

    /** Its email belongs to another account. */
    EmailInUse,
}

/** What the sync section of the app shows. */
data class SyncUi(
    /** How sync is doing. */
    val report: SyncReport = SyncReport(),
    /** Why the last sign-in did not happen; null when it did, or was closed. */
    val signInProblem: SignInProblem? = null,
    /** Whether an account is signed in but not synced yet, since this device has feeds the account may lack. */
    val undecided: Boolean = false,
    /** How many of this device's feeds the account lacks, for the person to say what to do with them; 0 while unknown or not asked. */
    val missingFeeds: Int = 0,
    /** Whether the person is signing out: what is left to send is being sent, or this device cleared. */
    val signingOut: Boolean = false,
    /** Whether signing out waits for the person, since changes here have not reached the account and would be lost. */
    val unsent: Boolean = false,
    /** Whether another sign-in is being connected. */
    val connecting: Boolean = false,
    /** Why the last sign-in was not connected; null when it was, or was closed. */
    val connectProblem: ConnectProblem? = null,
    /** Whether the account is being deleted. */
    val deleting: Boolean = false,
    /** Whether the last attempt to delete the account failed; while signed out, its data is gone but the account itself is not. */
    val deleteFailed: Boolean = false,
    /** Whether the account was deleted while Apple kept listing the app, which the person can remove. */
    val appleStillListed: Boolean = false,
) {
    /** Whether an account is signed in, or signing in. */
    val signedIn: Boolean get() = report.signedIn || report.status == SyncStatus.Connecting

    /** Whether the person has to choose before signing in or out goes on. */
    val asks: Boolean get() = missingFeeds > 0 || unsent
}

private val logger: Logger = Logger.getLogger("cc.hafa.reader.sync")

// Longest wait at sign-out for written changes to reach the server, which takes them only while signed in.
private const val SIGN_OUT_WAIT_MS = 5_000L

// Longest wait for the store's saved copy to be cleared, which a sign-in meanwhile waits for.
private const val CLEAR_SAVED_WAIT_MS = 5_000L

// Pause between looks at whether everything has been sent, at sign-out.
private const val SENT_CHECK_MS = 250L

/**
 * Optional sign-in with Google or Apple and Firestore sync, following the signed-in
 * account; the same rules as the web's `sync.svelte.ts` and `startFirebase`.
 *
 * Started [inBackground], as in a process woken only to check feeds, a
 * session just sends this device's changes and uploads the entries it
 * found; [enterForeground] adds the listeners and the pass over the account.
 *
 * On a device with feeds, an account other than the one it last synced with
 * is read first. If it lacks some of them, nothing is uploaded or removed
 * until the person says whether to add them to the account, remove them or
 * cancel the sign-in. Changes made before anyone is known wait and go to the
 * account that signs in.
 *
 * Signing out clears this device, once everything on it has reached the
 * account or the person accepts losing the rest. A sign-in that ends by
 * itself clears nothing.
 */
class SyncEngine(
    private val auth: AccountAuth,
    private val backend: SyncBackend,
    private val host: SyncHost,
    private val preferences: SyncPreferences,
    private val scope: CoroutineScope,
    private val clock: () -> Long = System::currentTimeMillis,
    private val timing: SyncTiming = SyncTiming(),
    inBackground: Boolean = false,
) : SyncSink {
    @Volatile
    private var foreground = !inBackground

    private val mutableUi = MutableStateFlow(SyncUi(SyncReport(SyncStatus.Connecting)))

    /** What the sync section shows. */
    val ui: StateFlow<SyncUi> = mutableUi.asStateFlow()

    @Volatile
    private var session: Session? = null

    @Volatile
    private var uid: String? = null

    // Whether the account waits to be synced until its feeds are read and the person has answered, if asked.
    @Volatile
    private var undecided = false

    // The feeds that account follows; null until read.
    @Volatile
    private var accountFeeds: Set<String>? = null

    // Whether the last try at reading them failed.
    @Volatile
    private var readFailed = false

    // Reads them.
    @Volatile
    private var reading: Job? = null

    // Whether this device's data is being joined with the account's, after an answer or without a question.
    private val answering = AtomicBoolean(false)

    private val dueSignOut = DueSignOut(preferences)

    // Clears the store's saved copy after a sign-out; no account syncs until it ends.
    @Volatile
    private var clearingSaved: Job? = null

    // Whether a sign-out the person pressed is under way.
    private val leaving = AtomicBoolean(false)

    // Guards early, authHeard, heldForDelete, and starting and ending a session, and keeps queued changes in the order they were made.
    private val changesLock = Any()

    // Changes made before the first answer about who is signed in.
    private val early = mutableListOf<LocalChange>()

    // Whether that first answer has been handled.
    private var authHeard = false

    // Changes made while the account is being deleted, sent if that fails.
    private var heldForDelete: MutableList<LocalChange>? = null

    // Whether connectProblem is from a connection Android interrupted, so the account screen has yet to open and show it.
    @Volatile
    private var problemUnseen = false

    init {
        scope.launch { auth.state.collect(::onAuth) }
        scope.launch {
            backend.online.collect { available ->
                if (available) {
                    session?.retryCreates()
                    session?.retryBodies()
                }
                report()
            }
        }
        when (auth.interrupted) {
            SignInPurpose.SignIn -> attemptSignIn(auth::finishSignIn)
            SignInPurpose.Connect -> {
                problemUnseen = true
                attemptConnect(AccountProvider.Apple, auth::finishConnect)
            }
            SignInPurpose.Confirm, null -> Unit
        }
    }

    private suspend fun onAuth(heard: AuthState) {
        val next = if (heard.known && dueSignOut.account != null && !leaving.get()) finishSignOut(heard) else heard
        if (next.known && next.uid == null && !authHeard && dueSignOut.savedDue) {
            // left by a sign-out before this start
            startClearingSaved()
        } else if (next.uid != null) {
            clearingSaved?.join()
        }
        if (next.known && next.uid != uid) {
            synchronized(changesLock) {
                session?.stop()
                session = null
                uid = next.uid
                reading?.cancel()
                accountFeeds = null
                readFailed = false
                next.uid?.let(::arrive)
            }
            mutableUi.update { current -> current.copy(unsent = false) }
        }
        if (next.known && next.uid == null) {
            undecided = false
            // changes made from now on are not queued, so the next sign-in to the account looks at everything again
            preferences.get(ACCOUNT_KEY)?.let { last -> forgetProgress(preferences, last) }
        }
        if (next.known) {
            synchronized(changesLock) {
                // signed out, or not decided yet: early changes are dropped, as later ones would be; the first pass finds them
                session?.let { current -> early.forEach(current::queue) }
                early.clear()
                authHeard = true
            }
        }
        report()
    }

    // Sync an account that just signed in, or first find out which of this device's feeds it lacks; called with changesLock held.
    private fun arrive(account: String) {
        val last = preferences.get(ACCOUNT_KEY)
        val local = host.local()
        undecided = last != account && (local.feeds.isNotEmpty() || local.tombstones.isNotEmpty())
        if (!undecided) {
            begin(account, emptyList())
        } else if (local.feeds.isEmpty()) {
            reading = scope.launch { join(account) }
        } else {
            readAccount(account)
        }
    }

    /**
     * Merge what this device has into the account signing in, unless that
     * ended meanwhile. Feeds the account lacks count as changed now, so its
     * older removals do not take them away.
     */
    private suspend fun join(account: String) {
        val last = preferences.get(ACCOUNT_KEY)
        if (last != null && last != account) {
            // removed under another account, so not for this one
            host.forgetRemovals()
        }
        val followed = accountFeeds.orEmpty()
        val lacking = host.local().feeds.map { feed -> feed.id }.filterTo(HashSet()) { id -> id !in followed }
        if (last != account && lacking.isNotEmpty()) {
            host.renewFeeds(lacking)
        }
        synchronized(changesLock) {
            if (uid == account && undecided) {
                begin(account, emptyList())
            }
        }
        report()
    }

    /** Finish a sign-out the app was closed in the middle of; who is signed in after it. */
    private suspend fun finishSignOut(heard: AuthState): AuthState {
        val same = heard.uid == dueSignOut.account
        if (same) {
            signOutOfAuth()
        }
        dueSignOut.signedOut()
        return if (same) AuthState(known = true) else heard
    }

    /** Read which feeds the account follows, trying until it works, then ask or sync. */
    private fun readAccount(account: String) {
        reading = scope.launch {
            var followed: Set<String>? = null
            while (followed == null) {
                try {
                    followed = backend.storeFor(account).followedFeeds()
                } catch (cancelled: CancellationException) {
                    throw cancelled
                } catch (failure: Exception) {
                    logger.log(Level.FINE, "could not read the account's feeds", failure)
                    readFailed = true
                    report()
                    awaitRetry(backend.online, timing.retryMs)
                }
            }
            synchronized(changesLock) {
                if (uid == account && undecided) {
                    readFailed = false
                    accountFeeds = followed
                }
            }
            decide()
        }
    }

    // This device's feeds the account lacks; 0 for an account with none at all, which takes them without asking.
    private fun missingFeeds(): Int {
        val followed = accountFeeds.orEmpty()
        return if (followed.isEmpty()) 0 else host.local().feeds.count { feed -> feed.id !in followed }
    }

    /** Sync the account when it lacks none of this device's feeds, else show how many it lacks. */
    private suspend fun decide() {
        val account = uid
        if (undecided && account != null && accountFeeds != null && missingFeeds() == 0 && answering.compareAndSet(false, true)) {
            try {
                join(account)
            } finally {
                answered(account)
            }
        } else {
            report()
        }
    }

    /** Note that joining [account] is over; another one that signed in meanwhile was held up by it. */
    private suspend fun answered(account: String) {
        answering.set(false)
        if (uid != account) {
            decide()
        } else {
            report()
        }
    }

    // Called with changesLock held.
    private fun begin(account: String, changes: List<LocalChange>) {
        undecided = false
        if (preferences.get(ACCOUNT_KEY) != account) {
            // progress saved for it earlier says nothing about what this device holds now
            forgetProgress(preferences, account)
        }
        dueSignOut.finished()
        preferences.set(ACCOUNT_KEY, account)
        val started = Session(backend.storeFor(account), account, host, preferences, scope, backend.online, clock, ::report, timing)
        session = started
        if (foreground) {
            started.start()
        } else {
            started.startUploads()
        }
        changes.forEach(started::queue)
    }

    /** The app is on screen: sync fully from now on, listening to the account. */
    fun enterForeground() {
        foreground = true
        session?.startListening()
    }

    private fun status(): SyncStatus {
        val known = auth.state.value
        val current = session
        return if (!known.known) {
            SyncStatus.Connecting
        } else if (known.uid == null) {
            SyncStatus.Off
        } else if (undecided && accountFeeds != null) {
            SyncStatus.Waiting
        } else if (!backend.online.value) {
            SyncStatus.Offline
        } else if (undecided) {
            if (readFailed) SyncStatus.Error else SyncStatus.Connecting
        } else if (current?.failed == true) {
            SyncStatus.Error
        } else if (current?.busy == true) {
            SyncStatus.Syncing
        } else {
            SyncStatus.Synced
        }
    }

    private fun report() {
        val known = auth.state.value
        mutableUi.update { current ->
            current.copy(
                report = SyncReport(
                    status(),
                    if (known.uid == null) "" else known.email,
                    session?.loadingOlder ?: false,
                    session?.retention,
                    if (known.uid == null) "" else known.photoUrl,
                    session?.feedsKnown ?: false,
                    session?.caughtUp ?: false,
                    signedIn = known.uid != null,
                    name = if (known.uid == null) "" else known.name,
                    providers = if (known.uid == null) emptySet() else known.providers,
                ),
                undecided = undecided,
                missingFeeds = if (undecided) missingFeeds() else 0,
            )
        }
    }

    /** Sign in with [provider] and start syncing; ignored while signing out. */
    fun signIn(provider: AccountProvider) {
        if (!leaving.get()) {
            attemptSignIn { auth.signIn(provider) }
        }
    }

    private fun attemptSignIn(attempt: suspend () -> SignInResult) {
        mutableUi.update { current -> current.copy(signInProblem = null, connectProblem = null, deleteFailed = false, appleStillListed = false) }
        scope.launch {
            try {
                if (attempt() == SignInResult.EmailInUse) {
                    mutableUi.update { current -> current.copy(signInProblem = SignInProblem.EmailInUse) }
                }
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (failure: Exception) {
                logger.log(Level.WARNING, "sign-in failed", failure)
                mutableUi.update { current -> current.copy(signInProblem = SignInProblem.Failed) }
            }
        }
    }

    /**
     * Connect [provider] to the signed-in account, so either sign-in opens
     * it. One that belongs to another account is left there: accounts are
     * never merged.
     */
    fun connect(provider: AccountProvider) {
        if (uid != null && !mutableUi.value.connecting) {
            attemptConnect(provider) { auth.connect(provider) }
        }
    }

    private fun attemptConnect(provider: AccountProvider, attempt: suspend () -> ConnectResult) {
        mutableUi.update { current -> current.copy(connecting = true, connectProblem = null) }
        scope.launch {
            var problem: ConnectProblem? = null
            try {
                problem = when (attempt()) {
                    ConnectResult.InUse -> ConnectProblem.InUse
                    ConnectResult.EmailInUse -> ConnectProblem.EmailInUse
                    ConnectResult.Connected, ConnectResult.Closed -> null
                }
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (failure: Exception) {
                logger.log(Level.WARNING, "could not connect a sign-in", failure)
                // it also fails when another device connected one already
                readAccountAgain()
                problem = if (provider in auth.state.value.providers) null else ConnectProblem.Failed
            } finally {
                mutableUi.update { current -> current.copy(connecting = false, connectProblem = problem) }
                report()
            }
        }
    }

    /** Read which sign-ins the account has, as when its screen opens: another device may have connected one. */
    fun refreshAccount() {
        if (uid != null) {
            if (!problemUnseen) {
                mutableUi.update { current -> current.copy(connectProblem = null) }
            }
            problemUnseen = false
            scope.launch {
                readAccountAgain()
                report()
            }
        }
    }

    private suspend fun readAccountAgain() {
        try {
            auth.refresh()
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (failure: Exception) {
            logger.log(Level.FINE, "could not read the account again", failure)
        }
    }

    /** Asked about feeds the account lacks, add them to it: merge what this device holds with the account, and sync. */
    fun addLocal() {
        answer {}
    }

    /** Asked about feeds the account lacks, replace this device's data with the account's, and sync it. */
    fun replaceLocal() {
        answer { host.clear() }
    }

    /** Carry out the person's answer about this device's feeds: [change] what is stored, then sync. */
    private fun answer(change: suspend () -> Unit) {
        val account = uid
        // taken at once, so a second tap does nothing
        if (undecided && accountFeeds != null && account != null && answering.compareAndSet(false, true)) {
            scope.launch {
                try {
                    change()
                    join(account)
                } catch (cancelled: CancellationException) {
                    throw cancelled
                } catch (failure: Exception) {
                    // still waiting, so the person can try again
                    logger.log(Level.WARNING, "could not change this device's data", failure)
                } finally {
                    answered(account)
                }
            }
        }
    }

    /** Before the account syncs, sign out of it again; this device keeps everything and the account gets nothing. */
    fun cancelSignIn() {
        if (undecided) {
            scope.launch {
                signOutOfAuth()
                report()
            }
        }
    }

    /**
     * Sign out and clear this device, after sending what is queued and
     * waiting a few seconds for everything to reach the account, which takes
     * it only while signed in. If it does not, the account stays signed in
     * and [SyncUi.unsent] asks: [staySignedIn] or [signOutAnyway].
     */
    fun signOut() {
        signOut { account, current ->
            val sent = current == null || endOnceSent(account, current)
            if (!sent && uid == account) {
                mutableUi.update { state -> state.copy(unsent = true) }
            }
            sent
        }
    }

    /** Asked about unsent changes, carry on syncing. */
    fun staySignedIn() {
        mutableUi.update { current -> current.copy(unsent = false) }
    }

    /** Asked about unsent changes, sign out and clear this device, losing them. */
    fun signOutAnyway() {
        if (mutableUi.value.unsent) {
            signOut { account, _ ->
                synchronized(changesLock) {
                    val same = uid == account
                    if (same) {
                        session = null
                    }
                    same
                }
            }
        }
    }

    /** Sign out and clear this device if [end], given the account and its session, has ended that session. */
    private fun signOut(end: suspend (String, Session?) -> Boolean) {
        val account = uid
        if (account != null && !undecided && !mutableUi.value.deleting && leaving.compareAndSet(false, true)) {
            mutableUi.update { current -> current.copy(signingOut = true, unsent = false) }
            scope.launch {
                try {
                    val current = session
                    if (end(account, current)) {
                        current?.stopAndJoin()
                        leave(account)
                    }
                } finally {
                    leaving.set(false)
                    mutableUi.update { current -> current.copy(signingOut = false) }
                    report()
                }
            }
        }
    }

    /** End [current] once everything has reached the account; false, with it still syncing, when that takes too long. */
    private suspend fun endOnceSent(account: String, current: Session): Boolean =
        withTimeoutOrNull(SIGN_OUT_WAIT_MS) {
            var ended = false
            // the sign-in may end by itself meanwhile
            while (!ended && session === current) {
                current.resend()
                ended = current.sent && writesLanded(account) && endIfSent(current)
                if (!ended) {
                    delay(SENT_CHECK_MS)
                }
            }
            ended
        } ?: false

    // Under the lock changes are queued with, so none made since the last look is lost.
    private fun endIfSent(current: Session): Boolean =
        synchronized(changesLock) {
            val ends = session === current && current.sent
            if (ends) {
                session = null
            }
            ends
        }

    /** Wait for the writes handed to the store, in earlier runs of the app too, to reach the account; false when that fails. */
    private suspend fun writesLanded(account: String): Boolean =
        try {
            backend.storeFor(account).waitForPendingWrites()
            true
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (failure: Exception) {
            logger.log(Level.FINE, "pending writes did not finish before signing out", failure)
            false
        }

    /** Sign out of [account] and clear this device; cut short, both are finished when the app next starts. */
    private suspend fun leave(account: String) {
        dueSignOut.begin(account)
        signOutOfAuth()
        try {
            host.clear()
            dueSignOut.cleared()
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (failure: Exception) {
            logger.log(Level.WARNING, "could not clear this device, trying again at the next start", failure)
        }
        dueSignOut.signedOut()
        startClearingSaved()
    }

    /** Clear the store's saved copy of the account signed out of; one that fails or takes too long is tried again at the next start. */
    private fun startClearingSaved() {
        clearingSaved = scope.launch {
            try {
                val cleared = withTimeoutOrNull(CLEAR_SAVED_WAIT_MS) {
                    backend.clearSaved()
                    true
                }
                if (cleared == true) {
                    dueSignOut.finished()
                }
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (failure: Exception) {
                logger.log(Level.WARNING, "could not clear the store's saved copy", failure)
            }
        }
    }

    private suspend fun signOutOfAuth() {
        try {
            auth.signOut()
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (failure: Exception) {
            logger.log(Level.WARNING, "could not sign out", failure)
        }
    }

    /**
     * Delete the signed-in account: Apple's grant to the app when Apple is
     * connected, its feeds, entries and settings in Firestore, this device's
     * sync progress for it, and the sign-in itself, then sign out. Shared
     * article text stays, and so does everything on this device. Closing the
     * sign-in that confirms it changes nothing.
     */
    fun deleteAccount() {
        val account = uid
        if (account != null && !leaving.get()) {
            mutableUi.update { current -> current.copy(deleting = true, deleteFailed = false, appleStillListed = false) }
            scope.launch {
                try {
                    // Apple may have been connected on another device, and then has a grant to take back
                    readAccountAgain()
                    val provider = confirmingProvider(auth.state.value.providers)
                    // before anything stops, so closing it leaves sync as it was
                    if (auth.confirm(provider)) {
                        val forgotten = emptyAccount(account, provider)
                        if (preferences.get(ACCOUNT_KEY) == account) {
                            preferences.set(ACCOUNT_KEY, null)
                            // made under this account, so not for the next one
                            host.forgetRemovals()
                        }
                        mutableUi.update { current -> current.copy(appleStillListed = !forgotten) }
                        signOutOfAuth()
                    }
                } catch (cancelled: CancellationException) {
                    throw cancelled
                } catch (failure: Exception) {
                    logger.log(Level.WARNING, "could not delete the account", failure)
                    mutableUi.update { current -> current.copy(deleteFailed = true) }
                } finally {
                    mutableUi.update { current -> current.copy(deleting = false) }
                    report()
                }
            }
        }
    }

    /**
     * Stop syncing, take back Apple's grant when [confirmedWith] is Apple, whose
     * code for that lasts five minutes, then delete the account's documents and
     * its sign-in. Returns whether Apple no longer lists the app. On a failure
     * before the documents are gone sync carries on for the account;
     * after, it signs out instead, so the next full pass does not upload this
     * device's data back into the emptied account.
     */
    private suspend fun emptyAccount(account: String, confirmedWith: AccountProvider): Boolean {
        var emptied = false
        val wasUndecided = undecided
        synchronized(changesLock) {
            undecided = false
            // nothing may be written back while the account is emptied
            session?.stop()
            session = null
            heldForDelete = mutableListOf()
        }
        try {
            var forgotten = revokeApple(confirmedWith)
            backend.storeFor(account).deleteAccountData()
            emptied = true
            preferences.set(stateKey(account), null)
            if (!auth.deleteUser()) {
                check(auth.confirm(confirmedWith)) { "sign-in for deleting was closed" }
                // signing in with Apple again granted access again
                forgotten = revokeApple(confirmedWith)
                check(auth.deleteUser()) { "the sign-in for deleting was not taken as recent" }
            }
            synchronized(changesLock) { heldForDelete = null }
            return forgotten
        } catch (failure: Exception) {
            synchronized(changesLock) {
                val held = heldForDelete.orEmpty()
                heldForDelete = null
                // still signed in with the account intact: carry on syncing, so the status stays true
                if (!emptied && uid == account && session == null) {
                    undecided = wasUndecided
                    if (!undecided) {
                        begin(account, held)
                    }
                }
            }
            if (emptied) {
                signOutOfAuth()
            }
            throw failure
        }
    }

    // Deleting goes on when this fails: the person asked for the account to go, and can remove the app at Apple themselves.
    private suspend fun revokeApple(confirmedWith: AccountProvider): Boolean =
        try {
            if (confirmedWith == AccountProvider.Apple) {
                auth.revokeApple()
            }
            true
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (failure: Exception) {
            logger.log(Level.WARNING, "could not revoke the Apple sign-in", failure)
            false
        }

    /** Choose how long the signed-in account keeps entries; ignored when signed out. */
    fun setRetention(retention: RetentionDays) {
        session?.setRetention(retention)
    }

    /** Write queued changes now, as when the app goes to the background. */
    fun flushNow() {
        session?.flushNow()
    }

    override fun queue(change: LocalChange) {
        synchronized(changesLock) {
            val held = heldForDelete
            if (!authHeard) {
                early.add(change)
            } else if (held != null) {
                held.add(change)
            } else {
                session?.queue(change)
            }
        }
        // the question names how many feeds the account lacks
        if (undecided && (change.feeds.isNotEmpty() || change.removedFeeds.isNotEmpty())) {
            scope.launch { decide() }
        }
    }

    override fun restoreBody(hash: String, text: String) {
        session?.restoreBody(hash, text)
    }

    override suspend fun fetchBody(hash: String): String {
        val account = uid
        val text = if (account != null && hash.isNotEmpty() && !undecided) {
            try {
                backend.storeFor(account).readBody(hash)
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (failure: Exception) {
                logger.log(Level.FINE, "body download failed", failure)
                ""
            }
        } else {
            ""
        }
        val found = matches(hash, text)
        if (found) {
            session?.bodyPresent(hash)
        }
        return if (found) text else ""
    }
}
