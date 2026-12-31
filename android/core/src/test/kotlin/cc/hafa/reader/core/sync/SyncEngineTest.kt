package cc.hafa.reader.core.sync

import cc.hafa.reader.core.DEFAULT_SETTINGS
import cc.hafa.reader.core.FakeFetcher
import cc.hafa.reader.core.Feed
import cc.hafa.reader.core.FetchOutcome
import cc.hafa.reader.core.MemoryPreferences
import cc.hafa.reader.core.MemoryStore
import cc.hafa.reader.core.ReaderModel
import cc.hafa.reader.core.Selection
import cc.hafa.reader.core.feedId
import cc.hafa.reader.core.rss
import kotlinx.coroutines.ExperimentalCoroutinesApi
import kotlinx.coroutines.awaitCancellation
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.test.StandardTestDispatcher
import kotlinx.coroutines.test.TestScope
import kotlinx.coroutines.test.advanceTimeBy
import kotlinx.coroutines.test.runCurrent
import kotlinx.coroutines.test.runTest
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertTrue

/** An account in memory that behaves like Firestore for sync's purposes. */
private class FakeAccount : AccountStore {
    val subscriptions = linkedMapOf<String, SubscriptionDocument>()
    val settings = linkedMapOf<String, SettingsDocument>()
    val entries = linkedMapOf<String, Pair<EntryDocument, Long>>()
    val bodies = linkedMapOf<String, String>()
    val bodyExpiries = linkedMapOf<String, Long?>()
    var account: AccountDocument? = null
    // Writes that changed only an entry's expiry.
    var expiryWrites = 0
    var commits = 0
    // How many of the next commits fail, as when offline or rejected.
    var failingCommits = 0
    private var serverTime = 1_000L
    private val subscriptionListeners = mutableListOf<(Listing<SubscriptionDocument>) -> Unit>()
    private val settingsListeners = mutableListOf<(Listing<SettingsDocument>, AccountCopy?) -> Unit>()
    private val entryListeners = mutableListOf<Pair<Long, (List<EntryChange>, Boolean) -> Unit>>()
    // Whether a new entry listener first hears only the device's cache, until [answerFromServer].
    var cacheFirst = false

    // Whether the account cannot be reached, so reads fail and writes wait.
    var unreachable = false

    override suspend fun followedFeeds(): Set<String> {
        check(!unreachable) { "no answer" }
        return subscriptions.filterValues { document -> !document.deleted }.keys.toSet()
    }

    override fun listenSubscriptions(
        reconciled: () -> Boolean,
        onListing: (Listing<SubscriptionDocument>) -> Unit,
        onError: (Throwable) -> Unit,
    ): Stop {
        subscriptionListeners.add(onListing)
        onListing(Listing(subscriptions.toList(), subscriptions.keys.toSet()))
        return Stop { subscriptionListeners.remove(onListing) }
    }

    override fun listenSettings(
        reconciled: () -> Boolean,
        onListing: (Listing<SettingsDocument>, AccountCopy?) -> Unit,
        onError: (Throwable) -> Unit,
    ): Stop {
        settingsListeners.add(onListing)
        settingsErrors.add(onError)
        onListing(Listing(settings.toList(), settings.keys.toSet()), AccountCopy(account))
        return Stop { settingsListeners.remove(onListing) }
    }

    override suspend fun newestEntrySyncedAt(): Long = entries.values.maxOfOrNull { (_, syncedAt) -> syncedAt } ?: 0

    override fun listenEntries(sinceMs: Long, onChanges: (List<EntryChange>, Boolean) -> Unit, onError: (Throwable) -> Unit): Stop {
        val listener = sinceMs to onChanges
        entryListeners.add(listener)
        val changes = entries.filter { (_, value) -> value.second > sinceMs }.map { (id, value) -> EntryChange(id, value.first, value.second) }
        onChanges(changes, !cacheFirst)
        return Stop { entryListeners.remove(listener) }
    }

    /** The server answers the entry listeners, with what changed since they began. */
    fun answerFromServer(changes: List<EntryChange> = emptyList()) {
        cacheFirst = false
        entryListeners.toList().forEach { (_, listener) -> listener(changes, true) }
    }

    // Whether reading the account's entries fails, so the first pass cannot go on.
    var pagesFail = false

    override suspend fun readEntriesPage(after: PageCursor?, limit: Int): List<Pair<String, EntryDocument>> {
        check(!pagesFail) { "page read failed" }
        val ordered = entries.map { (id, value) -> id to value.first }
            .sortedWith(compareByDescending<Pair<String, EntryDocument>> { (_, document) -> document.published }.thenByDescending { (id, _) -> id })
        val start = if (after == null) {
            0
        } else {
            ordered.indexOfFirst { (id, document) -> document.published < after.published || (document.published == after.published && id < after.id) }
                .let { index -> if (index == -1) ordered.size else index }
        }
        return ordered.drop(start).take(limit)
    }

    // How long a page read takes, as over a network.
    var expiryPageMs = 0L

    override suspend fun readExpiryPage(after: String, limit: Int): List<ExpiryRow> {
        delay(expiryPageMs)
        if (failingExpiryPages > 0) {
            failingExpiryPages -= 1
            error("page read failed")
        }
        return readExpiryRows(after, limit)
    }

    private fun readExpiryRows(after: String, limit: Int): List<ExpiryRow> =
        entries.keys.sorted().filter { id -> id > after }.take(limit).map { id ->
            val document = entries.getValue(id).first
            ExpiryRow(id, document, document.expireAt)
        }

    // Runs between a page of a retention pass being read and written.
    var onExpiryPage: () -> Unit = {}

    override suspend fun setExpiries(choice: AccountDocument, changes: List<Pair<String, ExpiryChange>>, finished: Boolean): Boolean {
        onExpiryPage()
        val same = account?.retentionDays == choice.retentionDays && account?.updatedAt == choice.updatedAt
        if (same) {
            stamp(changes)
            if (finished) {
                account = account?.copy(stampedDays = choice.retentionDays)
            }
        }
        return same
    }

    private fun stamp(changes: List<Pair<String, ExpiryChange>>) {
        for ((id, change) in changes) {
            val (document, syncedAt) = entries.getValue(id)
            val expireAt = when (change) {
                is ExpiryChange.At -> change.time
                ExpiryChange.Clear -> null
            }
            entries[id] = document.copy(expireAt = expireAt) to syncedAt
            expiryWrites += 1
        }
    }

    /** Another device chooses a retention. */
    fun chooseElsewhere(document: AccountDocument) {
        account = document
        tellSettings()
    }

    /** The settings listeners hear the account's settings as they are, or this device's saved copy of them. */
    fun tellSettings(fromServer: Boolean = true) {
        settingsListeners.toList().forEach { listener -> listener(Listing(emptyList(), null), AccountCopy(account, fromServer)) }
    }

    override suspend fun entriesWithIds(ids: List<String>): IdLookup {
        val found = ids.filter { id -> id in entries }
        return IdLookup(found.toSet(), found.map { id -> id to entries.getValue(id).first })
    }

    // Entry ids whose writes the rules refuse.
    val refusedEntries = mutableSetOf<String>()

    override suspend fun commit(writes: List<DocumentWrite>) {
        awaitReachable()
        if (failingCommits > 0) {
            failingCommits -= 1
            error("write failed")
        }
        if (writes.any { write -> write is DocumentWrite.Entry && write.id in refusedEntries }) {
            throw RefusedWriteException(IllegalStateException("permission denied"))
        }
        commits += 1
        val changedSubscriptions = mutableListOf<Pair<String, SubscriptionDocument>>()
        val changedSettings = mutableListOf<Pair<String, SettingsDocument>>()
        val changedEntries = mutableListOf<EntryChange>()
        var accountChanged = false
        for (write in writes) {
            serverTime += 1
            when (write) {
                is DocumentWrite.Subscription -> {
                    subscriptions[write.id] = write.document
                    changedSubscriptions.add(write.id to write.document)
                }
                is DocumentWrite.Settings -> {
                    settings[write.document.key] = write.document
                    changedSettings.add(write.document.key to write.document)
                }
                is DocumentWrite.Entry -> {
                    val before = entries[write.id]?.first
                    val document = if (write.merge && before != null) {
                        write.document.copy(bodyHash = write.document.bodyHash.ifEmpty { before.bodyHash })
                    } else {
                        write.document
                    }
                    entries[write.id] = document to serverTime
                    changedEntries.add(EntryChange(write.id, document, serverTime))
                }
                is DocumentWrite.Account -> {
                    account = write.document
                    accountChanged = true
                }
            }
        }
        // own writes come back, as Firestore listeners deliver them
        if (changedSubscriptions.isNotEmpty()) {
            subscriptionListeners.toList().forEach { listener -> listener(Listing(changedSubscriptions, null)) }
        }
        if (changedSettings.isNotEmpty() || accountChanged) {
            settingsListeners.toList().forEach { listener -> listener(Listing(changedSettings, null), AccountCopy(account)) }
        }
        if (changedEntries.isNotEmpty()) {
            entryListeners.toList().forEach { (_, listener) -> listener(changedEntries, true) }
        }
    }

    /** Another device changes an entry. */
    fun writeElsewhere(id: String, document: EntryDocument) {
        serverTime += 1
        entries[id] = document to serverTime
        entryListeners.toList().forEach { (_, listener) -> listener(listOf(EntryChange(id, document, serverTime)), true) }
    }

    override suspend fun deleteEntriesOfFeed(feedId: String) {
        entries.entries.removeIf { (_, value) -> value.first.feedId == feedId }
    }

    // Bodies looked up on the server.
    var bodyLookups = 0

    override suspend fun bodyExists(hash: String): Boolean {
        check(!unreachable) { "no answer" }
        bodyLookups += 1
        return hash in bodies
    }

    // Whether the rules refuse new bodies.
    var bodyRefused = false

    // Whether uploading a body fails.
    var bodyFails = false

    override suspend fun createBody(hash: String, text: String, expireAt: Long?) {
        check(!bodyFails) { "upload failed" }
        if (bodyRefused) {
            throw RefusedWriteException(IllegalStateException("permission denied"))
        }
        bodies[hash] = text
        bodyExpiries[hash] = expireAt
    }

    // How long a body takes to download.
    var bodyReadMs = 0L

    override suspend fun readBody(hash: String): String {
        delay(bodyReadMs)
        return bodies[hash] ?: ""
    }

    // Whether emptying the account fails, as when offline.
    var deleteDataFails = false
    // Told when the account is emptied, to see it in order with the sign-in's steps.
    var onEmpty: () -> Unit = {}
    // How many of the next pages of a retention pass fail to read.
    var failingExpiryPages = 0
    private val settingsErrors = mutableListOf<(Throwable) -> Unit>()

    /** The settings listener stops with an error, as Firestore listeners do, and is never called again. */
    fun breakSettingsListener() {
        val failing = settingsErrors.toList()
        settingsListeners.clear()
        settingsErrors.clear()
        failing.forEach { onError -> onError(IllegalStateException("listener failed")) }
    }

    /** Listeners now running: subscriptions, settings and entries. */
    val listenerCount: Int get() = subscriptionListeners.size + settingsListeners.size + entryListeners.size

    // Whether a write from an earlier run of the app is still on its way.
    var earlierWrite = false

    override suspend fun waitForPendingWrites() {
        while (earlierWrite) {
            delay(10)
        }
    }

    private suspend fun awaitReachable() {
        while (unreachable) {
            delay(10)
        }
    }

    override suspend fun deleteAccountData() {
        check(!deleteDataFails) { "could not empty the account" }
        onEmpty()
        subscriptions.clear()
        settings.clear()
        entries.clear()
    }
}

private class FakeAuth(signedIn: String? = null, override val interrupted: SignInPurpose? = null) : AccountAuth {
    override val state = MutableStateFlow(AuthState(known = true, uid = signedIn, email = signedIn?.let { uid -> "$uid@example.com" } ?: ""))
    var deleted = false
    var nextUid = "alice"
    var chooserClosed = false
    var deleteFails = false
    var revokeFails = false

    // whether deleting wants a more recent sign-in the first time, and closing that one
    var tooOld = false
    var secondChooserClosed = false

    // what the sign-in gives, and how signing in and connecting end when not as asked
    var nextEmail: String? = null
    var signInEnds = SignInResult.SignedIn
    var connectEnds = ConnectResult.Connected
    var connectFails = false

    // sign-ins connected on another device, seen on the next refresh
    var connectedElsewhere = emptySet<AccountProvider>()
    val steps = mutableListOf<String>()

    override suspend fun signIn(provider: AccountProvider): SignInResult {
        if (signInEnds == SignInResult.SignedIn) {
            val photo = if (provider == AccountProvider.Google) "https://lh3.googleusercontent.com/a/$nextUid=s96-c" else ""
            state.value = AuthState(known = true, uid = nextUid, email = nextEmail ?: "$nextUid@example.com", photoUrl = photo, providers = setOf(provider))
        }
        return signInEnds
    }

    override suspend fun connect(provider: AccountProvider): ConnectResult {
        check(!connectFails) { "could not connect" }
        if (connectEnds == ConnectResult.Connected) {
            state.value = state.value.copy(providers = state.value.providers + provider)
        }
        return connectEnds
    }

    override suspend fun finishSignIn() = signIn(AccountProvider.Apple)

    override suspend fun finishConnect() = connect(AccountProvider.Apple)

    override suspend fun refresh() {
        state.value = state.value.copy(providers = state.value.providers + connectedElsewhere)
    }

    // Runs as the sign-out begins.
    var onSignOut: () -> Unit = {}

    /** The sign-in ends without anyone signing out, as when it expires. */
    fun expire() {
        state.value = AuthState(known = true)
    }

    override suspend fun signOut() {
        onSignOut()
        state.value = AuthState(known = true)
    }

    override suspend fun confirm(provider: AccountProvider): Boolean {
        steps.add("confirm ${provider.id}")
        return !chooserClosed
    }

    override suspend fun revokeApple() {
        steps.add("revoke")
        check(!revokeFails) { "could not revoke" }
    }

    override suspend fun deleteUser(): Boolean {
        steps.add("delete")
        check(!deleteFails) { "could not delete the sign-in" }
        if (tooOld) {
            tooOld = false
            chooserClosed = secondChooserClosed
        } else {
            deleted = true
        }
        return deleted
    }
}

private class MemorySyncPreferences : SyncPreferences {
    val values = mutableMapOf<String, String>()

    override fun get(key: String) = values[key]

    override fun set(key: String, value: String?) {
        if (value == null) values.remove(key) else values[key] = value
    }

    override fun setNow(key: String, value: String?) = set(key, value)
}

private class Backend(val accounts: Map<String, FakeAccount>) : SyncBackend {
    override val online = MutableStateFlow(true)

    // Times the saved copy was cleared.
    var clears = 0

    override fun storeFor(uid: String): AccountStore = accounts.getValue(uid)

    // Whether clearing it fails, or never ends.
    var clearFails = false
    var clearHangs = false

    override suspend fun clearSaved() {
        clears += 1
        check(!clearFails) { "could not clear" }
        if (clearHangs) {
            awaitCancellation()
        }
    }
}

@OptIn(ExperimentalCoroutinesApi::class)
class SyncEngineTest {
    private val store = MemoryStore()
    private val fetcher = FakeFetcher()
    private val alice = FakeAccount()
    private val bob = FakeAccount()
    private var auth = FakeAuth()
    private val syncPreferences = MemorySyncPreferences()
    private val backend = Backend(mapOf("alice" to alice, "bob" to bob))
    private val timing = SyncTiming(flushDelayMs = 100, retryMs = 1000, olderPauseMs = 10, overlapMs = 0)

    private var now = 1_800_000_000_000L

    private fun TestScope.reader(): ReaderModel =
        ReaderModel(
            store,
            MemoryPreferences(),
            fetcher,
            backgroundScope,
            clock = { now },
            workDispatcher = StandardTestDispatcher(testScheduler),
            minRefreshMillis = 0,
            dueSignOut = DueSignOut(syncPreferences),
        )

    private fun TestScope.engine(model: ReaderModel, signIn: AccountAuth = auth): SyncEngine =
        SyncEngine(signIn, backend, model.syncHost, syncPreferences, backgroundScope, timing = timing)
            .also { engine -> model.sync = engine }

    private fun TestScope.settle() {
        advanceTimeBy(5_000)
        runCurrent()
    }

    private suspend fun ReaderModel.addWithItems(address: String, vararg items: String) {
        fetcher.answers[address] = FetchOutcome(status = 200, text = rss(address, *items))
        addFeed(address)
    }

    @Test
    fun `the first sign-in uploads this device's feeds, entries, settings and bodies`() = runTest {
        val model = reader()
        val engine = engine(model)
        model.addWithItems("https://a.example/feed", "one", "two")
        model.changeSettings { settings -> settings.copy(hideWords = listOf("x")) }
        model.awaitWrites()
        engine.signIn(AccountProvider.Google)
        settle()
        val id = feedId("https://a.example/feed")
        assertEquals("https://a.example/feed", alice.subscriptions.getValue(id).url)
        assertEquals(2, alice.entries.size)
        assertEquals(listOf("x"), alice.settings.getValue("feed:$id").hideWords)
        assertEquals(2, alice.bodies.size)
        assertEquals(SyncStatus.Synced, engine.ui.value.report.status)
        assertEquals("alice@example.com", engine.ui.value.report.email)
        assertEquals("https://lh3.googleusercontent.com/a/alice=s96-c", engine.ui.value.report.photoUrl)
    }

    @Test
    fun `a mark made on another device arrives and is not sent back`() = runTest {
        val model = reader()
        val engine = engine(model)
        model.addWithItems("https://a.example/feed", "one")
        engine.signIn(AccountProvider.Google)
        settle()
        val (id, pair) = alice.entries.entries.single().toPair()
        val commits = alice.commits
        alice.writeElsewhere(id, pair.first.copy(read = true, starred = true, updatedAt = pair.first.updatedAt + 1_000_000))
        settle()
        val entry = model.state.value.entries.single()
        assertTrue(entry.read)
        assertTrue(entry.starred)
        assertEquals(commits, alice.commits)
    }

    @Test
    fun `the account is caught up only once its entries come from the server`() = runTest {
        val model = reader()
        val engine = engine(model)
        model.addWithItems("https://a.example/feed", "one")
        engine.signIn(AccountProvider.Google)
        settle()
        engine.signOut()
        settle()
        alice.cacheFirst = true
        engine.signIn(AccountProvider.Google)
        settle()
        assertFalse(engine.ui.value.report.caughtUp)
        alice.answerFromServer()
        settle()
        assertTrue(engine.ui.value.report.caughtUp)
    }

    @Test
    fun `marks and unsubscribes made here go to the account`() = runTest {
        val model = reader()
        val engine = engine(model)
        model.addWithItems("https://a.example/feed", "one")
        engine.signIn(AccountProvider.Google)
        settle()
        model.toggleStarFor(model.state.value.entries.single().id)
        settle()
        assertTrue(alice.entries.values.single().first.starred)
        model.removeFeed(feedId("https://a.example/feed"))
        settle()
        assertTrue(alice.subscriptions.values.single().deleted)
        assertTrue(alice.entries.isEmpty())
    }

    @Test
    fun `a new device takes the account's feeds and entries`() = runTest {
        val first = reader()
        val firstEngine = engine(first)
        first.addWithItems("https://a.example/feed", "one")
        firstEngine.signIn(AccountProvider.Google)
        settle()
        firstEngine.signOut()
        settle()
        val secondStore = MemoryStore()
        val second = ReaderModel(secondStore, MemoryPreferences(), fetcher, backgroundScope, workDispatcher = StandardTestDispatcher(testScheduler), minRefreshMillis = 0)
        second.load()
        val secondPreferences = MemorySyncPreferences()
        val secondEngine = SyncEngine(auth, Backend(mapOf("alice" to alice)), second.syncHost, secondPreferences, backgroundScope, timing = timing)
        second.sync = secondEngine
        secondEngine.signIn(AccountProvider.Google)
        settle()
        assertEquals(listOf("https://a.example/feed"), second.state.value.feeds.map { feed -> feed.url })
        assertEquals(1, second.state.value.entries.size)
        second.open(second.state.value.entries.single().id)
        settle()
        assertTrue("About one" in second.state.value.body)
    }

    @Test
    fun `deleting the account empties it, deletes the sign-in and keeps this device's data`() = runTest {
        val model = reader()
        val engine = engine(model)
        model.addWithItems("https://a.example/feed", "one")
        engine.signIn(AccountProvider.Google)
        settle()
        engine.deleteAccount()
        settle()
        assertTrue(alice.subscriptions.isEmpty())
        assertTrue(alice.entries.isEmpty())
        assertTrue(auth.deleted)
        assertEquals(SyncStatus.Off, engine.ui.value.report.status)
        assertFalse(model.state.value.feeds.isEmpty())
        assertFalse(engine.ui.value.deleting)
    }

    @Test
    fun `a change made before sync has started still reaches the account`() = runTest {
        val model = reader()
        val engine = engine(model)
        model.addWithItems("https://a.example/feed", "one")
        engine.signIn(AccountProvider.Google)
        settle()
        // the app starts again, still signed in: the reader loads before sync is ready
        val restarted = ReaderModel(store, MemoryPreferences(), fetcher, backgroundScope, workDispatcher = StandardTestDispatcher(testScheduler), minRefreshMillis = 0)
        restarted.load()
        restarted.toggleStarFor(restarted.state.value.entries.single().id)
        val restartedEngine = SyncEngine(FakeAuth("alice"), Backend(mapOf("alice" to alice)), restarted.syncHost, syncPreferences, backgroundScope, timing = timing)
        restarted.sync = restartedEngine
        settle()
        assertTrue(alice.entries.values.single().first.starred)
    }

    @Test
    fun `an account delete that fails before emptying it keeps syncing`() = runTest {
        val model = reader()
        val engine = engine(model)
        model.addWithItems("https://a.example/feed", "one")
        engine.signIn(AccountProvider.Google)
        settle()
        alice.deleteDataFails = true
        engine.deleteAccount()
        model.toggleStarFor(model.state.value.entries.single().id)
        settle()
        assertTrue(engine.ui.value.deleteFailed)
        assertFalse(auth.deleted)
        assertEquals(SyncStatus.Synced, engine.ui.value.report.status)
        assertEquals("alice@example.com", engine.ui.value.report.email)
        assertTrue(alice.entries.values.single().first.starred)
    }

    @Test
    fun `an account delete that fails after emptying it signs out without uploading again`() = runTest {
        val model = reader()
        val engine = engine(model)
        model.addWithItems("https://a.example/feed", "one")
        engine.signIn(AccountProvider.Google)
        settle()
        auth.deleteFails = true
        engine.deleteAccount()
        settle()
        assertTrue(engine.ui.value.deleteFailed)
        assertFalse(auth.deleted)
        assertEquals(SyncStatus.Off, engine.ui.value.report.status)
        assertTrue(alice.entries.isEmpty())
        assertTrue(alice.subscriptions.isEmpty())
        assertFalse(model.state.value.entries.isEmpty())
    }

    @Test
    fun `closing the chooser before an account delete leaves the account alone`() = runTest {
        val model = reader()
        val engine = engine(model)
        model.addWithItems("https://a.example/feed", "one")
        engine.signIn(AccountProvider.Google)
        settle()
        auth.chooserClosed = true
        engine.deleteAccount()
        settle()
        assertFalse(engine.ui.value.deleteFailed)
        assertFalse(engine.ui.value.deleting)
        assertFalse(auth.deleted)
        assertEquals(1, alice.subscriptions.size)
        assertEquals(1, alice.entries.size)
        model.toggleStarFor(model.state.value.entries.single().id)
        settle()
        assertEquals(SyncStatus.Synced, engine.ui.value.report.status)
        assertTrue(alice.entries.values.single().first.starred)
    }

    @Test
    fun `a failed write is tried again`() = runTest {
        val model = reader()
        val engine = engine(model)
        model.addWithItems("https://a.example/feed", "one")
        engine.signIn(AccountProvider.Google)
        settle()
        alice.failingCommits = 1
        model.toggleStarFor(model.state.value.entries.single().id)
        advanceTimeBy(500)
        runCurrent()
        assertFalse(alice.entries.values.single().first.starred)
        assertEquals(SyncStatus.Error, engine.ui.value.report.status)
        settle()
        assertTrue(alice.entries.values.single().first.starred)
        assertEquals(SyncStatus.Synced, engine.ui.value.report.status)
    }

    @Test
    fun `a feed's account entries stay until its unsubscribe is written`() = runTest {
        val model = reader()
        val engine = engine(model)
        model.addWithItems("https://a.example/feed", "one")
        engine.signIn(AccountProvider.Google)
        settle()
        alice.failingCommits = 1
        model.removeFeed(feedId("https://a.example/feed"))
        advanceTimeBy(500)
        runCurrent()
        assertFalse(alice.subscriptions.values.single().deleted)
        assertEquals(1, alice.entries.size)
        settle()
        assertTrue(alice.subscriptions.values.single().deleted)
        assertTrue(alice.entries.isEmpty())
    }

    @Test
    fun `an Apple account with no email or name counts as signed in and syncs`() = runTest {
        val model = reader()
        val engine = engine(model)
        model.addWithItems("https://a.example/feed", "one")
        auth.nextEmail = ""
        engine.signIn(AccountProvider.Apple)
        settle()
        assertTrue(engine.ui.value.signedIn)
        assertTrue(engine.ui.value.report.signedIn)
        assertEquals("", engine.ui.value.report.email)
        assertEquals(setOf(AccountProvider.Apple), engine.ui.value.report.providers)
        assertEquals(1, alice.entries.size)
    }

    @Test
    fun `a closed sign-in is no problem, and one whose email is taken says so`() = runTest {
        val engine = engine(reader())
        auth.signInEnds = SignInResult.Closed
        engine.signIn(AccountProvider.Apple)
        settle()
        assertEquals(null, engine.ui.value.signInProblem)
        auth.signInEnds = SignInResult.EmailInUse
        engine.signIn(AccountProvider.Google)
        settle()
        assertEquals(SignInProblem.EmailInUse, engine.ui.value.signInProblem)
        assertFalse(engine.ui.value.signedIn)
    }

    @Test
    fun `connecting the other sign-in keeps the account and its data`() = runTest {
        val model = reader()
        val engine = engine(model)
        model.addWithItems("https://a.example/feed", "one")
        engine.signIn(AccountProvider.Google)
        settle()
        engine.connect(AccountProvider.Apple)
        settle()
        assertEquals(setOf(AccountProvider.Google, AccountProvider.Apple), engine.ui.value.report.providers)
        assertEquals(null, engine.ui.value.connectProblem)
        assertFalse(engine.ui.value.connecting)
        assertEquals("alice", auth.state.value.uid)
        assertEquals(1, alice.entries.size)
    }

    @Test
    fun `a sign-in of another account is not connected, and nothing changes in either`() = runTest {
        val model = reader()
        val engine = engine(model)
        model.addWithItems("https://a.example/feed", "one")
        engine.signIn(AccountProvider.Google)
        settle()
        auth.connectEnds = ConnectResult.InUse
        engine.connect(AccountProvider.Apple)
        settle()
        assertEquals(ConnectProblem.InUse, engine.ui.value.connectProblem)
        assertEquals("alice", auth.state.value.uid)
        assertEquals(setOf(AccountProvider.Google), engine.ui.value.report.providers)
        assertEquals(1, alice.entries.size)
        assertTrue(bob.entries.isEmpty())
        // opening the account again starts clean
        engine.refreshAccount()
        settle()
        assertEquals(null, engine.ui.value.connectProblem)
    }

    @Test
    fun `closing the connecting sign-in is no problem, and a failed one says so`() = runTest {
        val engine = engine(reader())
        engine.signIn(AccountProvider.Google)
        settle()
        auth.connectEnds = ConnectResult.Closed
        engine.connect(AccountProvider.Apple)
        settle()
        assertEquals(null, engine.ui.value.connectProblem)
        auth.connectFails = true
        engine.connect(AccountProvider.Apple)
        settle()
        assertEquals(ConnectProblem.Failed, engine.ui.value.connectProblem)
        assertFalse(engine.ui.value.connecting)
    }

    @Test
    fun `deleting an account with Apple connected confirms with Apple and revokes it before anything is deleted`() = runTest {
        val engine = engine(reader())
        alice.onEmpty = { auth.steps.add("empty") }
        engine.signIn(AccountProvider.Google)
        settle()
        // connected on another device since
        auth.connectedElsewhere = setOf(AccountProvider.Apple)
        engine.deleteAccount()
        settle()
        assertEquals(listOf("confirm apple.com", "revoke", "empty", "delete"), auth.steps)
        assertFalse(engine.ui.value.appleStillListed)
        assertFalse(engine.ui.value.signedIn)
    }

    @Test
    fun `a deletion too long after confirming signs in again and revokes that Apple sign-in too`() = runTest {
        val engine = engine(reader())
        engine.signIn(AccountProvider.Apple)
        settle()
        auth.tooOld = true
        engine.deleteAccount()
        settle()
        assertEquals(listOf("confirm apple.com", "revoke", "delete", "confirm apple.com", "revoke", "delete"), auth.steps)
        assertTrue(auth.deleted)
        assertFalse(engine.ui.value.deleteFailed)
        assertFalse(engine.ui.value.signedIn)
    }

    @Test
    fun `a deletion whose second sign-in is closed fails and says so signed out, without Apple's notice`() = runTest {
        val engine = engine(reader())
        engine.signIn(AccountProvider.Apple)
        settle()
        auth.tooOld = true
        auth.secondChooserClosed = true
        auth.revokeFails = true
        engine.deleteAccount()
        settle()
        assertFalse(auth.deleted)
        assertTrue(engine.ui.value.deleteFailed)
        assertFalse(engine.ui.value.appleStillListed)
        assertFalse(engine.ui.value.signedIn)
        // the account still exists, so this device stays its own
        assertEquals("alice", syncPreferences.get(ACCOUNT_KEY))
        // the next sign-in clears it
        engine.signIn(AccountProvider.Apple)
        settle()
        assertFalse(engine.ui.value.deleteFailed)
    }

    @Test
    fun `an Apple sign-in Android interrupted signs in when the app starts again`() = runTest {
        val model = reader()
        model.addWithItems("https://a.example/feed", "one")
        val interrupted = FakeAuth(interrupted = SignInPurpose.SignIn)
        val engine = engine(model, interrupted)
        settle()
        assertTrue(engine.ui.value.signedIn)
        assertEquals(1, alice.entries.size)
        assertEquals(null, engine.ui.value.signInProblem)
    }

    @Test
    fun `an interrupted Apple sign-in that was refused says why`() = runTest {
        val interrupted = FakeAuth(interrupted = SignInPurpose.SignIn)
        interrupted.signInEnds = SignInResult.EmailInUse
        val engine = engine(reader(), interrupted)
        settle()
        assertEquals(SignInProblem.EmailInUse, engine.ui.value.signInProblem)
    }

    @Test
    fun `an interrupted connection says why until the account screen has shown it once`() = runTest {
        for ((end, problem) in listOf(ConnectResult.InUse to ConnectProblem.InUse, ConnectResult.EmailInUse to ConnectProblem.EmailInUse)) {
            val interrupted = FakeAuth("alice", SignInPurpose.Connect)
            interrupted.connectEnds = end
            val engine = engine(reader(), interrupted)
            settle()
            assertEquals(problem, engine.ui.value.connectProblem)
            assertFalse(engine.ui.value.connecting)
            engine.refreshAccount()
            settle()
            assertEquals(problem, engine.ui.value.connectProblem)
            engine.refreshAccount()
            settle()
            assertEquals(null, engine.ui.value.connectProblem)
        }
    }

    @Test
    fun `an interrupted confirmation deletes nothing`() = runTest {
        val interrupted = FakeAuth("alice", SignInPurpose.Confirm)
        val engine = engine(reader(), interrupted)
        settle()
        assertTrue(interrupted.steps.isEmpty())
        assertTrue(engine.ui.value.signedIn)
    }

    @Test
    fun `a sign-in whose email is another account's is told apart from one in use`() = runTest {
        val engine = engine(reader())
        engine.signIn(AccountProvider.Google)
        settle()
        auth.connectEnds = ConnectResult.EmailInUse
        engine.connect(AccountProvider.Apple)
        settle()
        assertEquals(ConnectProblem.EmailInUse, engine.ui.value.connectProblem)
    }

    @Test
    fun `deleting a Google account asks Apple for nothing`() = runTest {
        val engine = engine(reader())
        engine.signIn(AccountProvider.Google)
        settle()
        engine.deleteAccount()
        settle()
        assertEquals(listOf("confirm google.com", "delete"), auth.steps)
    }

    @Test
    fun `an account is deleted even when Apple cannot be revoked, and that is said`() = runTest {
        val model = reader()
        val engine = engine(model)
        model.addWithItems("https://a.example/feed", "one")
        engine.signIn(AccountProvider.Apple)
        settle()
        auth.revokeFails = true
        engine.deleteAccount()
        settle()
        assertTrue(auth.deleted)
        assertTrue(alice.entries.isEmpty())
        assertTrue(engine.ui.value.appleStillListed)
        assertFalse(engine.ui.value.deleteFailed)
        assertFalse(engine.ui.value.signedIn)
    }

    @Test
    fun `signing out right after a change still sends it`() = runTest {
        val model = reader()
        val engine = engine(model)
        model.addWithItems("https://a.example/feed", "one")
        engine.signIn(AccountProvider.Google)
        settle()
        model.toggleStarFor(model.state.value.entries.single().id)
        engine.signOut()
        settle()
        assertTrue(alice.entries.values.single().first.starred)
        assertEquals("", engine.ui.value.report.photoUrl)
    }

    @Test
    fun `feeds, entries and settings too long for the account stay on this device`() = runTest {
        val model = reader()
        val engine = engine(model)
        model.load()
        engine.signIn(AccountProvider.Google)
        settle()
        val longUrl = "https://a.example/" + "x".repeat(9000)
        val feed = Feed(feedId(longUrl), longUrl, "Long", "", "", renamed = false, folder = "", error = "", updatedAt = 1)
        val longGuid = "g".repeat(9000)
        model.syncHost.apply(RemoteChange(feeds = listOf(feed)))
        model.sync?.queue(LocalChange(feeds = listOf(feed), entries = listOf(sampleEntry().copy(guid = longGuid))))
        model.sync?.queue(LocalChange(settings = mapOf("folder:" + "k".repeat(1200) to SavedSettings(DEFAULT_SETTINGS, 1))))
        settle()
        assertTrue(alice.subscriptions.isEmpty())
        assertTrue(alice.entries.isEmpty())
        assertTrue(alice.settings.isEmpty())
    }

    @Test
    fun `a feed's own new name is kept here and not sent`() = runTest {
        val model = reader()
        val engine = engine(model)
        val address = "https://a.example/feed"
        model.addWithItems(address, "one")
        engine.signIn(AccountProvider.Google)
        settle()
        val id = feedId(address)
        val before = model.state.value.feeds.single()
        fetcher.answers[address] = FetchOutcome(status = 200, text = rss("Renamed by the site", "one", "two"))
        model.refresh()
        settle()
        val after = model.state.value.feeds.single()
        assertEquals("Renamed by the site", after.title)
        assertEquals(before.updatedAt, after.updatedAt)
        assertEquals(address, alice.subscriptions.getValue(id).title)
        assertEquals(2, alice.entries.size)
    }

    @Test
    fun `choosing a retention saves it and stamps the account's entries, starred ones excepted`() = runTest {
        val model = reader()
        val engine = engine(model)
        model.addWithItems("https://a.example/feed", "one", "two")
        engine.signIn(AccountProvider.Google)
        settle()
        val starred = model.state.value.entries.first()
        model.toggleStarFor(starred.id)
        settle()
        val syncedBefore = alice.entries.mapValues { (_, value) -> value.second }
        engine.setRetention(30)
        settle()
        assertEquals(30, alice.account?.retentionDays)
        assertEquals(30, engine.ui.value.report.retention)
        for (entry in model.state.value.entries) {
            val expected = if (entry.id == starred.id) null else entry.addedAt + 30L * 24 * 60 * 60 * 1000
            assertEquals(expected, alice.entries.getValue(entry.id).first.expireAt)
        }
        assertEquals(1, alice.expiryWrites)
        // only the expiry changed, so other devices download nothing again
        assertEquals(syncedBefore, alice.entries.mapValues { (_, value) -> value.second })
        assertEquals(null, parseState(syncPreferences.get(stateKey("alice"))).restamp)
        engine.setRetention(null)
        settle()
        assertTrue(alice.entries.values.all { (document, _) -> document.expireAt == null })
        assertEquals(0, alice.account?.retentionDays)
    }

    @Test
    fun `starring clears an entry's expiry and unstarring sets it again`() = runTest {
        val model = reader()
        val engine = engine(model)
        model.addWithItems("https://a.example/feed", "one")
        engine.signIn(AccountProvider.Google)
        settle()
        engine.setRetention(90)
        settle()
        val entry = model.state.value.entries.single()
        val expiry = entry.addedAt + 90L * 24 * 60 * 60 * 1000
        assertEquals(expiry, alice.entries.getValue(entry.id).first.expireAt)
        model.toggleStarFor(entry.id)
        settle()
        assertEquals(null, alice.entries.getValue(entry.id).first.expireAt)
        model.toggleStarFor(entry.id)
        settle()
        assertEquals(expiry, alice.entries.getValue(entry.id).first.expireAt)
    }

    @Test
    fun `a newer retention from another device is taken up, and uploads follow it`() = runTest {
        val model = reader()
        val engine = engine(model)
        engine.signIn(AccountProvider.Google)
        settle()
        alice.chooseElsewhere(AccountDocument(365, 5, stampedDays = 365))
        settle()
        assertEquals(365, engine.ui.value.report.retention)
        model.addWithItems("https://a.example/feed", "one")
        settle()
        val entry = model.state.value.entries.single()
        assertEquals(entry.addedAt + 365L * 24 * 60 * 60 * 1000, alice.entries.getValue(entry.id).first.expireAt)
        assertTrue(alice.bodyExpiries.values.all { expiry -> expiry != null })
        // the other device made no pass of its own here
        assertEquals(0, alice.expiryWrites)
    }

    @Test
    fun `an older retention in the account is replaced by this device's`() = runTest {
        val model = reader()
        val engine = engine(model)
        engine.signIn(AccountProvider.Google)
        settle()
        engine.setRetention(30)
        settle()
        val chosen = alice.account
        alice.chooseElsewhere(AccountDocument(90, 1, stampedDays = 90))
        settle()
        assertEquals(chosen, alice.account)
        assertEquals(30, engine.ui.value.report.retention)
    }

    /** Sign in, upload one article, sign in again, let its body expire from the account, then open it [age] after it was added. */
    private suspend fun TestScope.lookupsAfterOpening(age: Long): ReaderModel {
        val model = reader()
        val engine = engine(model)
        model.addWithItems("https://a.example/feed", "one")
        engine.signIn(AccountProvider.Google)
        settle()
        auth.expire()
        settle()
        engine.signIn(AccountProvider.Google)
        settle()
        alice.bodies.clear()
        alice.bodyLookups = 0
        now += age
        model.open(model.state.value.entries.single().id)
        settle()
        return model
    }

    @Test
    fun `opening an article older than a body can last uploads this device's copy again`() = runTest {
        lookupsAfterOpening((365L + 7) * 24 * 60 * 60 * 1000 + 60_000)
        assertEquals(1, alice.bodyLookups)
        assertEquals(1, alice.bodies.size)
    }

    @Test
    fun `a newer article's body cannot have expired, so nothing is looked up`() = runTest {
        lookupsAfterOpening((365L + 7) * 24 * 60 * 60 * 1000 - 60_000)
        assertEquals(0, alice.bodyLookups)
        assertTrue(alice.bodies.isEmpty())
    }

    @Test
    fun `a retention pass cut short by signing out finishes after signing in again`() = runTest {
        val model = reader()
        val engine = engine(model)
        model.addWithItems("https://a.example/feed", "one")
        engine.signIn(AccountProvider.Google)
        settle()
        alice.failingExpiryPages = 1
        engine.setRetention(30)
        runCurrent()
        engine.signOut()
        settle()
        assertEquals(30, alice.account?.retentionDays)
        assertEquals(0, alice.account?.stampedDays)
        assertEquals(null, syncPreferences.get(stateKey("alice")))
        assertTrue(alice.entries.values.all { (document, _) -> document.expireAt == null })
        engine.signIn(AccountProvider.Google)
        settle()
        val entry = model.state.value.entries.single()
        assertEquals(entry.addedAt + 30L * 24 * 60 * 60 * 1000, alice.entries.getValue(entry.id).first.expireAt)
        assertEquals(null, parseState(syncPreferences.get(stateKey("alice"))).restamp)
    }

    @Test
    fun `a device finishes a pass another device left, and records it in the account`() = runTest {
        val model = reader()
        val engine = engine(model)
        model.addWithItems("https://a.example/feed", "one")
        engine.signIn(AccountProvider.Google)
        settle()
        assertEquals(0, alice.expiryWrites)
        // another device chose 90 days and stopped before stamping this entry
        alice.chooseElsewhere(AccountDocument(90, 5, stampedDays = 0))
        settle()
        val entry = model.state.value.entries.single()
        assertEquals(entry.addedAt + 90L * 24 * 60 * 60 * 1000, alice.entries.getValue(entry.id).first.expireAt)
        assertEquals(90, alice.account?.stampedDays)
        assertEquals(null, parseState(syncPreferences.get(stateKey("alice"))).restamp)
    }

    @Test
    fun `a pass saved before the account's choice changed gives no entry an expiry`() = runTest {
        val model = reader()
        val engine = engine(model)
        model.addWithItems("https://a.example/feed", "one")
        engine.signIn(AccountProvider.Google)
        settle()
        alice.failingExpiryPages = 1
        engine.setRetention(30)
        runCurrent()
        // the app closes here, which leaves more behind than signing out
        val left = syncPreferences.get(stateKey("alice"))
        engine.signOut()
        settle()
        syncPreferences.set(stateKey("alice"), left)
        // meanwhile another device finished that pass, then chose forever and finished that too
        val chosen = checkNotNull(alice.account)
        alice.account = AccountDocument(0, chosen.updatedAt + 1, stampedDays = 0)
        // the choice arrives while the pass reads its first page
        alice.expiryPageMs = 50
        engine.signIn(AccountProvider.Google)
        settle()
        assertTrue(alice.entries.values.all { (document, _) -> document.expireAt == null })
        assertEquals(0, engine.ui.value.report.retention ?: 0)
        assertEquals(null, parseState(syncPreferences.get(stateKey("alice"))).restamp)
    }

    @Test
    fun `an entry a stale pass stamped is put right once the account's choice is known`() = runTest {
        val model = reader()
        val engine = engine(model)
        model.addWithItems("https://a.example/feed", "one")
        engine.signIn(AccountProvider.Google)
        settle()
        alice.failingExpiryPages = 1
        engine.setRetention(30)
        runCurrent()
        // the app closes here, which leaves more behind than signing out
        val left = syncPreferences.get(stateKey("alice"))
        engine.signOut()
        settle()
        syncPreferences.set(stateKey("alice"), left)
        val (id, entry) = alice.entries.entries.single()
        alice.entries[id] = entry.first.copy(expireAt = 1) to entry.second
        alice.account = AccountDocument(0, checkNotNull(alice.account).updatedAt + 1, stampedDays = 0)
        engine.signIn(AccountProvider.Google)
        settle()
        assertEquals(null, alice.entries.getValue(id).first.expireAt)
    }

    @Test
    fun `a page read before the choice changed elsewhere is not written`() = runTest {
        val model = reader()
        val engine = engine(model)
        model.addWithItems("https://a.example/feed", "one")
        engine.signIn(AccountProvider.Google)
        settle()
        alice.onExpiryPage = { alice.account = AccountDocument(0, now + 1, stampedDays = 0) }
        engine.setRetention(30)
        settle()
        assertEquals(0, alice.expiryWrites)
        alice.onExpiryPage = {}
        alice.tellSettings(fromServer = false)
        settle()
        assertEquals(0, alice.expiryWrites)
        alice.tellSettings()
        settle()
        assertEquals(0, alice.expiryWrites)
        assertEquals(null, parseState(syncPreferences.get(stateKey("alice"))).restamp)
    }

    @Test
    fun `a choice taken back before its pass ended is still due for every device`() = runTest {
        val model = reader()
        val engine = engine(model)
        engine.signIn(AccountProvider.Google)
        settle()
        alice.failingExpiryPages = 2
        engine.setRetention(30)
        runCurrent()
        engine.setRetention(null)
        runCurrent()
        assertEquals(0, alice.account?.retentionDays)
        assertEquals(30, alice.account?.stampedDays)
        settle()
        assertEquals(0, alice.account?.stampedDays)
    }

    @Test
    fun `an account whose entries carry its retention runs no pass`() = runTest {
        val model = reader()
        val engine = engine(model)
        model.addWithItems("https://a.example/feed", "one")
        alice.account = AccountDocument(30, 5, stampedDays = 30)
        engine.signIn(AccountProvider.Google)
        settle()
        assertEquals(0, alice.expiryWrites)
    }

    @Test
    fun `signing out sends a change whose write failed, without waiting for its retry`() = runTest {
        val model = reader()
        val engine = engine(model)
        model.addWithItems("https://a.example/feed", "one")
        engine.signIn(AccountProvider.Google)
        settle()
        alice.failingCommits = 1
        model.toggleStarFor(model.state.value.entries.single().id)
        advanceTimeBy(timing.flushDelayMs + 1)
        runCurrent()
        assertFalse(alice.entries.values.single().first.starred)
        engine.signOut()
        runCurrent()
        assertTrue(alice.entries.values.single().first.starred)
    }

    @Test
    fun `entries found here are uploaded again after a failed try`() = runTest {
        val model = reader()
        val engine = engine(model)
        engine.signIn(AccountProvider.Google)
        settle()
        alice.failingCommits = 1
        model.addWithItems("https://a.example/feed", "one")
        settle()
        assertEquals(1, alice.entries.size)
    }

    @Test
    fun `a listener that fails and comes back leaves no error behind`() = runTest {
        val model = reader()
        val engine = engine(model)
        engine.signIn(AccountProvider.Google)
        settle()
        alice.breakSettingsListener()
        runCurrent()
        assertEquals(SyncStatus.Error, engine.ui.value.report.status)
        settle()
        assertEquals(SyncStatus.Synced, engine.ui.value.report.status)
    }

    @Test
    fun `in the background only changes are sent, until the app is on screen`() = runTest {
        val model = reader()
        val engine = SyncEngine(auth, Backend(mapOf("alice" to alice, "bob" to bob)), model.syncHost, syncPreferences, backgroundScope, timing = timing, inBackground = true)
            .also { started -> model.sync = started }
        engine.signIn(AccountProvider.Google)
        settle()
        model.addWithItems("https://a.example/feed", "one")
        settle()
        assertEquals(1, alice.entries.size)
        assertEquals(0, alice.listenerCount)
        assertFalse(engine.ui.value.report.feedsKnown)
        engine.enterForeground()
        settle()
        assertEquals(3, alice.listenerCount)
        assertTrue(engine.ui.value.report.feedsKnown)
    }

    @Test
    fun `a write the rules refuse is dropped and the rest of its batch still lands`() = runTest {
        val model = reader()
        val engine = engine(model)
        model.addWithItems("https://a.example/feed", "one", "two")
        engine.signIn(AccountProvider.Google)
        settle()
        val (refused, kept) = model.state.value.entries
        alice.refusedEntries.add(refused.id)
        model.toggleStarFor(refused.id)
        model.toggleStarFor(kept.id)
        settle()
        assertTrue(alice.entries.getValue(kept.id).first.starred)
        assertFalse(alice.entries.getValue(refused.id).first.starred)
        assertEquals(SyncStatus.Synced, engine.ui.value.report.status)
        val commits = alice.commits
        settle()
        assertEquals(commits, alice.commits)
    }

    /** A device with one uploaded article of `a.example`, signed in to alice. */
    private suspend fun TestScope.signedIn(): Pair<ReaderModel, SyncEngine> {
        val model = reader()
        val engine = engine(model)
        model.addWithItems("https://a.example/feed", "one")
        engine.signIn(AccountProvider.Google)
        settle()
        return model to engine
    }

    /** The app started again on the same store, with [uid] still signed in. */
    private suspend fun TestScope.restarted(uid: String?): Triple<ReaderModel, SyncEngine, FakeAuth> {
        val model = reader()
        model.load()
        val signIn = FakeAuth(uid)
        return Triple(model, engine(model, signIn), signIn)
    }

    private fun assertCleared(model: ReaderModel) {
        assertTrue(model.state.value.feeds.isEmpty())
        assertTrue(model.state.value.entries.isEmpty())
        assertTrue(store.feeds.isEmpty())
        assertTrue(store.entries.isEmpty())
        assertTrue(store.bodies.isEmpty())
        assertTrue(store.settings.isEmpty())
        assertTrue(store.tombstones.isEmpty())
    }

    @Test
    fun `signing out clears the device and leaves the account whole`() = runTest {
        val (model, engine) = signedIn()
        model.changeSettings { settings -> settings.copy(hideWords = listOf("x")) }
        engine.signOut()
        settle()
        assertCleared(model)
        assertEquals(SyncStatus.Off, engine.ui.value.report.status)
        assertFalse(engine.ui.value.signingOut)
        assertEquals(1, alice.subscriptions.values.count { document -> !document.deleted })
        assertEquals(1, alice.entries.size)
        assertEquals(1, alice.settings.size)
        assertEquals(1, backend.clears)
        assertEquals(null, syncPreferences.get(ACCOUNT_KEY))
        assertEquals(null, syncPreferences.get(stateKey("alice")))
        // no feed is left for a background check
        assertEquals(null, model.nextAlarm())
        engine.signIn(AccountProvider.Google)
        settle()
        assertFalse(engine.ui.value.asks)
        assertEquals(1, model.state.value.entries.size)
        assertEquals(1, alice.subscriptions.size)
    }

    @Test
    fun `signing out offline with nothing pending clears the device`() = runTest {
        val (model, engine) = signedIn()
        backend.online.value = false
        alice.unreachable = true
        engine.signOut()
        runCurrent()
        assertCleared(model)
        assertFalse(engine.ui.value.signedIn)
    }

    @Test
    fun `unsent changes ask before signing out, and staying sends them and later ones`() = runTest {
        val (model, engine) = signedIn()
        backend.online.value = false
        alice.unreachable = true
        model.toggleStarFor(model.state.value.entries.single().id)
        engine.signOut()
        assertTrue(engine.ui.value.signingOut)
        settle()
        runCurrent()
        assertTrue(engine.ui.value.unsent)
        assertFalse(engine.ui.value.signingOut)
        assertTrue(engine.ui.value.signedIn)
        assertEquals(1, model.state.value.feeds.size)
        model.changeSettings { settings -> settings.copy(hideWords = listOf("x")) }
        engine.staySignedIn()
        assertFalse(engine.ui.value.unsent)
        alice.unreachable = false
        backend.online.value = true
        settle()
        assertTrue(alice.entries.values.single().first.starred)
        assertEquals(1, alice.settings.size)
        assertEquals(SyncStatus.Synced, engine.ui.value.report.status)
        assertEquals(1, model.state.value.feeds.size)
    }

    @Test
    fun `signing out anyway clears the device and loses the changes, in the next account too`() = runTest {
        val (model, engine) = signedIn()
        backend.online.value = false
        alice.unreachable = true
        model.toggleStarFor(model.state.value.entries.single().id)
        engine.signOut()
        settle()
        runCurrent()
        engine.signOutAnyway()
        settle()
        assertCleared(model)
        assertFalse(engine.ui.value.signedIn)
        assertFalse(engine.ui.value.unsent)
        backend.online.value = true
        auth.nextUid = "bob"
        engine.signIn(AccountProvider.Google)
        settle()
        assertEquals(0, bob.commits)
        assertEquals(SyncStatus.Synced, engine.ui.value.report.status)
    }

    @Test
    fun `a write from an earlier run still on its way asks`() = runTest {
        val (model, engine) = signedIn()
        alice.earlierWrite = true
        engine.signOut()
        settle()
        runCurrent()
        assertTrue(engine.ui.value.unsent)
        assertEquals(1, model.state.value.feeds.size)
    }

    @Test
    fun `an article whose text has not been uploaded asks`() = runTest {
        val (model, engine) = signedIn()
        val address = "https://b.example/feed"
        // the entry lands, then the network goes before its text does
        alice.bodyFails = true
        model.addWithItems(address, "two")
        settle()
        assertEquals(2, alice.entries.size)
        engine.signOut()
        settle()
        runCurrent()
        assertTrue(engine.ui.value.unsent)
        engine.staySignedIn()
        alice.bodyFails = false
        engine.signOut()
        settle()
        assertEquals(2, alice.bodies.size)
        assertCleared(model)
    }

    @Test
    fun `a first upload in progress asks`() = runTest {
        val model = reader()
        val engine = engine(model)
        model.addWithItems("https://a.example/feed", "one")
        alice.pagesFail = true
        engine.signIn(AccountProvider.Google)
        settle()
        engine.signOut()
        settle()
        runCurrent()
        assertTrue(engine.ui.value.unsent)
        assertFalse(model.state.value.feeds.isEmpty())
    }

    @Test
    fun `a sign-in that ends by itself keeps the device, also while signing out or asking`() = runTest {
        val (model, engine) = signedIn()
        auth.expire()
        settle()
        assertEquals(1, model.state.value.feeds.size)
        assertEquals("alice", syncPreferences.get(ACCOUNT_KEY))
        engine.signIn(AccountProvider.Google)
        settle()
        assertFalse(engine.ui.value.asks)
        assertEquals(SyncStatus.Synced, engine.ui.value.report.status)
        alice.unreachable = true
        model.toggleStarFor(model.state.value.entries.single().id)
        engine.signOut()
        runCurrent()
        auth.expire()
        settle()
        assertFalse(engine.ui.value.unsent)
        assertEquals(1, model.state.value.feeds.size)
        assertEquals(1, store.feeds.size)
        assertEquals(0, backend.clears)
    }

    @Test
    fun `a sign-out the app closed in is finished at the next start, before anything loads`() = runTest {
        val (_, engine) = signedIn()
        var left = emptyMap<String, String>()
        auth.onSignOut = { left = syncPreferences.values.toMap() }
        val feeds = store.feeds.toMap()
        val entries = store.entries.toMap()
        engine.signOut()
        settle()
        for (uid in listOf("alice", null)) {
            // as it was when the app closed, before or after the sign-in was gone
            syncPreferences.values.clear()
            syncPreferences.values.putAll(left)
            store.feeds.putAll(feeds)
            store.entries.putAll(entries)
            backend.clears = 0
            val commits = alice.commits
            val (model, second, signIn) = restarted(uid)
            assertCleared(model)
            settle()
            assertCleared(model)
            assertEquals(null, signIn.state.value.uid)
            assertFalse(second.ui.value.signedIn)
            assertEquals(1, backend.clears)
            assertEquals(commits, alice.commits)
            assertEquals(null, syncPreferences.get(ACCOUNT_KEY))
            assertEquals(null, DueSignOut(syncPreferences).account)
            // a feed added since is kept at the start after
            model.addWithItems("https://b.example/feed", "two")
            model.awaitWrites()
            assertEquals(1, restarted(null).first.state.value.feeds.size)
            // that start is over before the next round
            settle()
            store.clear()
        }
    }

    @Test
    fun `text downloaded for an article as the device is cleared is not stored`() = runTest {
        val (first, firstEngine) = signedIn()
        firstEngine.signOut()
        settle()
        firstEngine.signIn(AccountProvider.Google)
        settle()
        alice.bodyReadMs = 1_000
        first.open(first.state.value.entries.single().id)
        runCurrent()
        firstEngine.signOut()
        settle()
        assertCleared(first)
    }

    @Test
    fun `a check under way as the device is cleared stores nothing`() = runTest {
        val (model, engine) = signedIn()
        fetcher.answers["https://a.example/feed"] = FetchOutcome(status = 200, text = rss("a", "one", "two"))
        engine.signOut()
        val refresh = backgroundScope.launch { model.refresh() }
        settle()
        refresh.join()
        model.awaitChecks()
        model.awaitWrites()
        assertCleared(model)
    }

    /** A device with `a.example` and `b.example`, signing in to bob, who follows only `a.example`. */
    private suspend fun TestScope.asked(): Pair<ReaderModel, SyncEngine> {
        val model = reader()
        val engine = engine(model)
        model.addWithItems("https://a.example/feed", "one")
        bob.subscriptions[feedId("https://a.example/feed")] = subscriptionDocument(model.state.value.feeds.single())
        bob.subscriptions["other"] = subscriptionDocument(model.state.value.feeds.single().copy(id = "other", url = "https://c.example/feed"))
        model.addWithItems("https://b.example/feed", "two")
        auth.nextUid = "bob"
        engine.signIn(AccountProvider.Google)
        settle()
        return model to engine
    }

    @Test
    fun `feeds the account lacks are asked about, and nothing is uploaded or removed before the answer`() = runTest {
        val (model, engine) = asked()
        assertEquals(SyncStatus.Waiting, engine.ui.value.report.status)
        assertEquals(1, engine.ui.value.missingFeeds)
        model.toggleStarFor(model.state.value.entries.first().id)
        model.addWithItems("https://d.example/feed", "three")
        settle()
        assertEquals(2, engine.ui.value.missingFeeds)
        assertEquals(0, bob.commits)
        assertEquals(3, model.state.value.feeds.size)
        assertEquals(null, syncPreferences.get(ACCOUNT_KEY))
        // signing out here is canceling, which the sign-out press does not do
        engine.signOut()
        settle()
        assertEquals(3, model.state.value.feeds.size)
        // the app starts again and asks again
        model.awaitWrites()
        val (_, second, _) = restarted("bob")
        settle()
        assertEquals(2, second.ui.value.missingFeeds)
        assertEquals(0, bob.commits)
    }

    @Test
    fun `adding this device's feeds merges them with the account`() = runTest {
        val (model, engine) = asked()
        engine.addLocal()
        settle()
        assertEquals(3, model.state.value.feeds.size)
        assertEquals(3, bob.subscriptions.size)
        assertEquals(2, bob.entries.size)
        assertEquals(SyncStatus.Synced, engine.ui.value.report.status)
        assertFalse(engine.ui.value.asks)
        assertEquals("bob", syncPreferences.get(ACCOUNT_KEY))
    }

    @Test
    fun `removing this device's feeds takes only the account's`() = runTest {
        val (model, engine) = asked()
        engine.replaceLocal()
        settle()
        assertEquals(setOf("https://a.example/feed", "https://c.example/feed"), model.state.value.feeds.map { feed -> feed.url }.toSet())
        assertEquals(2, bob.subscriptions.size)
        assertTrue(bob.entries.isEmpty())
        assertEquals(SyncStatus.Synced, engine.ui.value.report.status)
    }

    @Test
    fun `canceling the sign-in keeps the device and the account as they were`() = runTest {
        val (model, engine) = asked()
        engine.cancelSignIn()
        settle()
        assertFalse(engine.ui.value.signedIn)
        assertFalse(engine.ui.value.undecided)
        assertEquals(2, model.state.value.feeds.size)
        assertEquals(2, store.feeds.size)
        assertEquals(0, bob.commits)
        assertEquals(0, backend.clears)
    }

    @Test
    fun `an account that has every feed of the device, or none at all, is merged without asking`() = runTest {
        val (model, engine) = signedIn()
        auth.expire()
        settle()
        bob.subscriptions.putAll(alice.subscriptions)
        auth.nextUid = "bob"
        engine.signIn(AccountProvider.Google)
        settle()
        assertFalse(engine.ui.value.asks)
        assertEquals(1, bob.entries.size)
        auth.expire()
        settle()
        // back to alice, emptied: this device's progress with her says nothing anymore
        alice.subscriptions.clear()
        alice.entries.clear()
        auth.nextUid = "alice"
        engine.signIn(AccountProvider.Google)
        settle()
        assertFalse(engine.ui.value.asks)
        assertEquals(1, alice.subscriptions.size)
        assertEquals(1, alice.entries.size)
        assertEquals(1, model.state.value.feeds.size)
    }

    @Test
    fun `an account that cannot be read waits, can be canceled, and is asked about once it can`() = runTest {
        bob.unreachable = true
        backend.online.value = false
        val (model, engine) = asked()
        assertEquals(SyncStatus.Offline, engine.ui.value.report.status)
        assertTrue(engine.ui.value.undecided)
        assertFalse(engine.ui.value.asks)
        engine.cancelSignIn()
        settle()
        assertFalse(engine.ui.value.signedIn)
        assertEquals(2, model.state.value.feeds.size)
        engine.signIn(AccountProvider.Google)
        settle()
        engine.addLocal()
        engine.replaceLocal()
        settle()
        assertTrue(engine.ui.value.undecided)
        assertEquals(2, model.state.value.feeds.size)
        bob.unreachable = false
        backend.online.value = true
        settle()
        assertEquals(1, engine.ui.value.missingFeeds)
        assertEquals(0, bob.commits)
    }

    @Test
    fun `a device that cannot be cleared is cleared at the next start`() = runTest {
        val (_, engine) = signedIn()
        store.failingClears = 1
        engine.signOut()
        settle()
        assertFalse(engine.ui.value.signedIn)
        assertFalse(store.feeds.isEmpty())
        assertCleared(restarted(null).first)
    }

    @Test
    fun `texts still to upload are remembered across a restart, and signing out asks`() = runTest {
        val (model, _) = signedIn()
        alice.bodyFails = true
        model.addWithItems("https://b.example/feed", "two")
        settle()
        model.awaitWrites()
        assertEquals(1, alice.bodies.size)
        val (second, engine, _) = restarted("alice")
        settle()
        engine.signOut()
        settle()
        runCurrent()
        assertTrue(engine.ui.value.unsent)
        assertEquals(2, second.state.value.feeds.size)
        engine.staySignedIn()
        alice.bodyFails = false
        engine.signOut()
        settle()
        assertEquals(2, alice.bodies.size)
        assertCleared(second)
    }

    @Test
    fun `a text the account refuses does not hold up signing out`() = runTest {
        val (model, engine) = signedIn()
        alice.bodyRefused = true
        model.addWithItems("https://b.example/feed", "two")
        settle()
        engine.signOut()
        settle()
        assertFalse(engine.ui.value.unsent)
        assertCleared(model)
    }

    @Test
    fun `removals made under one account do not reach the next`() = runTest {
        for (deleted in listOf(false, true)) {
            for (feedsLeft in listOf(false, true)) {
                // a new sign-in service, so the engines of the rounds before hear nothing
                auth = FakeAuth()
                store.clear()
                syncPreferences.values.clear()
                alice.deleteAccountData()
                val (model, engine) = signedIn()
                val address = "https://b.example/feed"
                model.addWithItems(address, "two")
                val removed = model.state.value.feeds.first { feed -> feed.url == address }
                now += 1_000
                model.removeFeed(removed.id)
                bob.subscriptions.clear()
                bob.subscriptions[removed.id] = subscriptionDocument(removed)
                if (feedsLeft) {
                    val kept = model.state.value.feeds.single()
                    bob.subscriptions[kept.id] = subscriptionDocument(kept)
                } else {
                    model.removeFeed(model.state.value.feeds.single().id)
                }
                settle()
                if (deleted) {
                    engine.deleteAccount()
                } else {
                    auth.expire()
                }
                settle()
                auth.nextUid = "bob"
                engine.signIn(AccountProvider.Google)
                settle()
                assertFalse(engine.ui.value.asks)
                assertFalse(bob.subscriptions.getValue(removed.id).deleted)
                assertTrue(model.state.value.feeds.any { feed -> feed.id == removed.id })
                assertTrue(model.state.value.tombstones.isEmpty())
                auth.expire()
                settle()
            }
        }
    }

    @Test
    fun `an older removal in the account does not take away a feed added to it`() = runTest {
        val model = reader()
        val engine = engine(model)
        model.addWithItems("https://a.example/feed", "one")
        val id = feedId("https://a.example/feed")
        now += 2_000
        bob.subscriptions[id] = subscriptionTombstone(now - 1_000)
        bob.subscriptions["other"] = subscriptionDocument(model.state.value.feeds.single().copy(id = "other", url = "https://c.example/feed"))
        auth.nextUid = "bob"
        engine.signIn(AccountProvider.Google)
        settle()
        assertEquals(1, engine.ui.value.missingFeeds)
        engine.addLocal()
        settle()
        assertEquals(2, model.state.value.feeds.size)
        assertFalse(bob.subscriptions.getValue(id).deleted)
    }

    @Test
    fun `an account with only old removals takes this device's feeds without asking or deleting them`() = runTest {
        val model = reader()
        val engine = engine(model)
        model.addWithItems("https://a.example/feed", "one")
        val id = feedId("https://a.example/feed")
        now += 2_000
        bob.subscriptions[id] = subscriptionTombstone(now - 1_000)
        auth.nextUid = "bob"
        engine.signIn(AccountProvider.Google)
        settle()
        assertFalse(engine.ui.value.asks)
        assertEquals(SyncStatus.Synced, engine.ui.value.report.status)
        assertEquals(listOf(id), model.state.value.feeds.map { feed -> feed.id })
        assertFalse(bob.subscriptions.getValue(id).deleted)
        assertEquals(1, bob.entries.size)
    }

    @Test
    fun `a saved copy that could not be cleared is tried at each start until it is`() = runTest {
        val (_, engine) = signedIn()
        backend.clearFails = true
        engine.signOut()
        settle()
        assertEquals(1, backend.clears)
        assertFalse(engine.ui.value.signedIn)
        backend.clearFails = false
        backend.clearHangs = true
        val (_, second, _) = restarted(null)
        runCurrent()
        // the start does not wait for it
        assertEquals(SyncStatus.Off, second.ui.value.report.status)
        assertEquals(2, backend.clears)
        settle()
        runCurrent()
        backend.clearHangs = false
        restarted(null)
        settle()
        assertEquals(3, backend.clears)
        restarted(null)
        settle()
        assertEquals(3, backend.clears)
    }

    @Test
    fun `a sign-in goes on when the saved copy cannot be cleared, which is then kept`() = runTest {
        val (_, engine) = signedIn()
        backend.clearHangs = true
        engine.signOut()
        runCurrent()
        engine.signIn(AccountProvider.Google)
        settle()
        settle()
        assertEquals(SyncStatus.Synced, engine.ui.value.report.status)
        assertEquals(1, alice.subscriptions.size)
        restarted("alice")
        settle()
        restarted(null)
        settle()
        assertEquals(1, backend.clears)
    }

    @Test
    fun `changes made after the sign-in ended while the app was closed reach the account later`() = runTest {
        val (first, _) = signedIn()
        first.awaitWrites()
        val (model, engine, signIn) = restarted(null)
        settle()
        now += 1_000
        model.toggleStarFor(model.state.value.entries.single().id)
        signIn.nextUid = "alice"
        engine.signIn(AccountProvider.Google)
        settle()
        assertTrue(alice.entries.values.single().first.starred)
    }
}
