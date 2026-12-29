package cc.hafa.reader.core.sync

import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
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
}

private val logger: Logger = Logger.getLogger("cc.hafa.reader.sync")

// Longest wait at sign-out for written changes to reach the server, which takes them only while signed in.
private const val SIGN_OUT_WAIT_MS = 5_000L

/**
 * Optional sign-in with Google or Apple and Firestore sync, following the signed-in
 * account; the same rules as the web's `sync.svelte.ts` and `startFirebase`.
 *
 * Started [inBackground], as in a process woken only to check feeds, a
 * session just sends this device's changes and uploads the entries it
 * found; [enterForeground] adds the listeners and the pass over the account.
 *
 * A different account than the one this device last synced with, while the
 * device holds data, waits for the person to choose: replace this device's
 * data with that account's, or cancel the sign-in. One account's data is
 * never sent to another. Changes made before anyone is known wait and go to
 * the account that signs in.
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

    @Volatile
    private var waiting = false

    private val replacing = AtomicBoolean(false)

    // Guards early, authHeard and heldForDelete, and keeps queued changes in the order they were made.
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

    private fun onAuth(next: AuthState) {
        if (next.known && next.uid != uid) {
            session?.stop()
            session = null
            uid = next.uid
            val signedIn = next.uid
            waiting = signedIn != null && needsChoice(preferences.get(ACCOUNT_KEY) ?: "", signedIn, hasLocalData(host.local()))
            if (signedIn != null && !waiting) {
                synchronized(changesLock) { begin(signedIn, emptyList()) }
            }
        }
        if (next.known) {
            synchronized(changesLock) {
                // signed out, or waiting for a choice: early changes are dropped, as later ones would be
                session?.let { current -> early.forEach(current::queue) }
                early.clear()
                authHeard = true
            }
        }
        report()
    }

    private fun begin(account: String, changes: List<LocalChange>) {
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
        } else if (waiting) {
            SyncStatus.Waiting
        } else if (!backend.online.value) {
            SyncStatus.Offline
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
            )
        }
    }

    /** Sign in with [provider] and start syncing. */
    fun signIn(provider: AccountProvider) {
        attemptSignIn { auth.signIn(provider) }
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

    /** With a different account waiting, replace this device's data with that account's, and sync it. */
    fun replaceLocal() {
        val account = uid
        // taken at once, so a second tap does nothing
        if (waiting && account != null && replacing.compareAndSet(false, true)) {
            scope.launch {
                try {
                    host.clear()
                    waiting = false
                    // this account's saved progress belonged to data that is gone now; a retention pass still has to finish
                    forgetProgress(preferences, account)
                    // the account may have signed out meanwhile
                    if (uid == account && session == null) {
                        synchronized(changesLock) { begin(account, emptyList()) }
                    }
                } catch (cancelled: CancellationException) {
                    throw cancelled
                } catch (failure: Exception) {
                    // still waiting, so the person can try again
                    logger.log(Level.WARNING, "could not replace this device's data", failure)
                } finally {
                    replacing.set(false)
                    report()
                }
            }
        }
    }

    /**
     * Sign out after sending what is queued, waiting a few seconds when online
     * for it to reach the server, which takes it only while signed in;
     * everything stays on this device.
     */
    fun signOut() {
        waiting = false
        val account = uid
        session?.flushNow()
        session?.stop()
        session = null
        scope.launch {
            try {
                if (account != null && backend.online.value) {
                    awaitPendingWrites(account)
                }
                auth.signOut()
            } finally {
                report()
            }
        }
    }

    private suspend fun awaitPendingWrites(account: String) {
        try {
            withTimeoutOrNull(SIGN_OUT_WAIT_MS) { backend.storeFor(account).waitForPendingWrites() }
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (failure: Exception) {
            logger.log(Level.FINE, "pending writes did not finish before signing out", failure)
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
        if (account != null) {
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
                        }
                        mutableUi.update { current -> current.copy(appleStillListed = !forgotten) }
                        signOutAfterDelete()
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
        val wasWaiting = waiting
        synchronized(changesLock) {
            waiting = false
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
                    waiting = wasWaiting
                    if (!waiting) {
                        begin(account, held)
                    }
                }
            }
            if (emptied) {
                signOutAfterDelete()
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

    private suspend fun signOutAfterDelete() {
        try {
            auth.signOut()
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (failure: Exception) {
            logger.log(Level.WARNING, "could not sign out after deleting", failure)
        }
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
    }

    override fun restoreBody(hash: String, text: String) {
        session?.restoreBody(hash, text)
    }

    override suspend fun fetchBody(hash: String): String {
        val account = uid
        val text = if (account != null && hash.isNotEmpty() && !waiting) {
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
