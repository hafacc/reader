package cc.hafa.reader.core

import cc.hafa.reader.core.sync.DueSignOut
import cc.hafa.reader.core.sync.FEED_TOMBSTONE
import cc.hafa.reader.core.sync.LocalChange
import cc.hafa.reader.core.sync.LocalData
import cc.hafa.reader.core.sync.RemoteChange
import cc.hafa.reader.core.sync.SETTINGS_TOMBSTONE
import cc.hafa.reader.core.sync.SavedSettings
import cc.hafa.reader.core.sync.SyncHost
import cc.hafa.reader.core.sync.SyncSink
import cc.hafa.reader.core.sync.bodyMayBeGone
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineDispatcher
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.Deferred
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.async
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.getAndUpdate
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull
import okhttp3.HttpUrl.Companion.toHttpUrlOrNull
import java.util.concurrent.ConcurrentHashMap
import java.util.logging.Level
import java.util.logging.Logger

/** Where the reader keeps feeds, articles, bodies and view settings. */
interface ReaderStore {
    /** Every feed. */
    suspend fun loadFeeds(): List<Feed>

    /** Every article, without bodies. */
    suspend fun loadEntries(): List<Entry>

    /** The saved settings of every feed, group and main view, by view key, with when each changed. */
    suspend fun loadSettings(): Map<String, SavedSettings>

    /** Save the settings for one view, changed at [updatedAt]. */
    suspend fun putSettings(key: String, settings: ViewSettings, updatedAt: Long)

    /** Remove the settings of one view. */
    suspend fun deleteSettings(key: String)

    /** Save feeds. */
    suspend fun putFeeds(feeds: List<Feed>)

    /** Remove a feed with all of its entries, bodies and settings. */
    suspend fun deleteFeed(feedId: String)

    /** Save new entries together with their bodies, by entry id. */
    suspend fun putEntries(entries: List<Entry>, bodies: Map<String, String>)

    /** Save changed entries, leaving their bodies alone. */
    suspend fun updateEntries(entries: List<Entry>)

    /** An article body, or an empty string if there is none. */
    suspend fun getBody(entryId: String): String

    /** When each removed feed or setting was removed, by tombstone key. */
    suspend fun loadTombstones(): Map<String, Long>

    /** Save removal times, by tombstone key. */
    suspend fun putTombstones(tombstones: Map<String, Long>)

    /** Forget removals, by tombstone key. */
    suspend fun deleteTombstones(keys: Collection<String>)

    /** Keep an article body, as one downloaded from the account. */
    suspend fun putBody(entryId: String, html: String)

    /** Remove every feed, entry, body, setting and tombstone. */
    suspend fun clear()

    /** Save checked feeds and the new entries they brought, with their bodies, together. */
    suspend fun putChecks(feeds: List<Feed>, entries: List<Entry>, bodies: Map<String, String>) {
        putFeeds(feeds)
        putEntries(entries, bodies)
    }
}

/** Small choices remembered on the device. */
interface ReaderPreferences {
    /** The unread-only switch. */
    var unreadOnly: Boolean

    /** Key of the last view shown; see [viewKey]. */
    var lastView: String

    /** The font for article text and titles on this device; not synced. */
    var readingFont: ReadingFont

    /** Whether a late check probably missed articles and the person has not been told; not synced. */
    var delayPending: Boolean
}

/** The font for article text and titles; the rest of the interface stays in Public Sans. */
enum class ReadingFont {
    /** Literata, the default. */
    Literata,

    /** Public Sans, the interface's own face. */
    PublicSans,
}

/** How an OPML import went. */
data class ImportResult(
    /** Feeds the file lists with a web address. */
    val found: Int,
    /** How many of them were new and added. */
    val added: Int,
    /** Plain http feeds left out because no https version was found. */
    val skipped: Int = 0,
)

/** A feed with the http problem when its address is plain http, and without it otherwise. */
fun markedHttp(feed: Feed): Feed =
    if (isPlainHttp(feed.url)) {
        feed.copy(error = FeedProblem.HttpFeed.code)
    } else if (feed.error == FeedProblem.HttpFeed.code) {
        feed.copy(error = "")
    } else {
        feed
    }

/** Time between checks of due feeds while the app is on screen, in milliseconds. */
const val DUE_CHECK_MS = 5 * 60_000L

// How far past its time limit, in milliseconds, a fetch must end to show the system froze it.
private const val FROZEN_MARGIN_MS = 10_000L

/** Shortest time the refreshing marks stay on, so a quick check is still seen. */
private const val MIN_REFRESH_MS = 700L
private const val MAX_DISCOVERY_TRIES = 12
private val SCHEME_PATTERN = Regex("^[a-z][a-z0-9+.-]*://", RegexOption.IGNORE_CASE)

/** Whether text starts with a scheme such as `https://`. */
fun hasScheme(text: String): Boolean = SCHEME_PATTERN.containsMatchIn(text)

/**
 * What a person typed or a file listed, as an address: https added when no
 * scheme is given, plain http kept as http (so it can be refused or tried
 * over https), and empty when it is not a web address; the same text the web
 * app makes of it, so feed ids match.
 */
fun normalizeUrl(input: String): String {
    val trimmed = jsTrim(input)
    return webAddress(if (hasScheme(trimmed)) trimmed else "https://$trimmed")
}

private val logger: Logger = Logger.getLogger("cc.hafa.reader")

/** Longest article body kept, in characters. */
const val MAX_STORED_BODY_CHARS = 500_000

/** Longest article title kept, in characters. */
const val MAX_TITLE_CHARS = 2_000

/** Longest article summary or excerpt kept, in characters. */
const val MAX_SUMMARY_CHARS = 20_000

/** An entry with its title, summary and excerpt cut to the lengths kept. */
fun cappedEntry(entry: Entry): Entry =
    if (entry.title.length <= MAX_TITLE_CHARS && entry.summary.length <= MAX_SUMMARY_CHARS && entry.excerpt.length <= MAX_SUMMARY_CHARS) {
        entry
    } else {
        entry.copy(
            title = entry.title.take(MAX_TITLE_CHARS),
            summary = entry.summary.take(MAX_SUMMARY_CHARS),
            excerpt = entry.excerpt.take(MAX_SUMMARY_CHARS),
        )
    }

private fun hostOf(address: String): String = address.toHttpUrlOrNull()?.host ?: address

/**
 * The reader: everything the screens show, and the actions that change it.
 *
 * State changes take effect at once in [state]; saving them runs in [scope],
 * one write at a time in the order they were made. Checking feeds goes
 * through one shared [CheckQueue], at most [PULL_CONCURRENCY] at once, with
 * conditional requests.
 *
 * Reading rules: opening an article does not mark it read, leaving it does;
 * a read article stays listed until the view changes or feeds are refreshed;
 * marking an open article unread by hand sticks when it is left. The sidebar
 * order is worked out at load and after each refresh, and held in between.
 * Articles and feeds that arrive in the background wait for the lists to be
 * settled (see [settle]), even in an empty list, so nothing moves or appears
 * under the person.
 *
 * [savingData] says whether the device asks to save data (Data Saver on
 * Android); then no neighbor's body is downloaded and no picture fetched ahead.
 * [online] says whether the device has a network, so opening does not wait
 * for checks that cannot answer. [dueSignOut] says whether a sign-out was cut
 * short, whose clearing is then finished before anything is loaded.
 */
class ReaderModel(
    private val store: ReaderStore,
    private val preferences: ReaderPreferences,
    private val fetcher: FeedFetcher,
    private val scope: CoroutineScope,
    private val clock: () -> Long = System::currentTimeMillis,
    private val workDispatcher: CoroutineDispatcher = Dispatchers.Default,
    private val minRefreshMillis: Long = MIN_REFRESH_MS,
    private val onBackgroundWork: () -> Unit = {},
    private val savingData: () -> Boolean = { false },
    private val online: () -> Boolean = { true },
    private val dueSignOut: DueSignOut? = null,
) {
    private val mutableState = MutableStateFlow(ReaderState())

    /** Everything the reader holds. */
    val state: StateFlow<ReaderState> = mutableState.asStateFlow()

    private val mutableDelayPending = MutableStateFlow(preferences.delayPending)

    /** Whether a late check probably missed articles and the person has not been told (see [takeDelayPrompt]). */
    val delayPending: StateFlow<Boolean> = mutableDelayPending.asStateFlow()

    /** Whether the device asks to save data, so no picture is fetched ahead. */
    fun savesData(): Boolean = savingData()

    // When a check last found the device without a network, in milliseconds since the epoch.
    @Volatile
    private var offlineAt = 0L

    private val loadLock = Mutex()
    private val writes = Channel<suspend () -> Unit>(Channel.UNLIMITED)
    private val iconsTried: MutableSet<String> = ConcurrentHashMap.newKeySet()
    // Plain http feeds tried over https since the reader started with a definite answer, or being tried, by id.
    private val httpTried: MutableSet<String> = ConcurrentHashMap.newKeySet()
    // Tries of each plain http feed's https address that got no definite answer since the reader started, by id.
    private val httpMisses = ConcurrentHashMap<String, Int>()
    private val applyLock = Mutex()
    // Held around every change to the feeds and the save it queues, so edits and check results never overwrite each other.
    private val feedEdits = Any()

    @Volatile
    private var lastView: Pair<ReaderState, ReaderView>? = null

    // Loads the open article's body, then its neighbors'; replaced on each open and close.
    @Volatile
    private var openJob: Job? = null
    // Bodies being downloaded from the account, by entry id.
    private val bodyDownloads = ConcurrentHashMap<String, Deferred<String>>()
    // Guards syncSink and earlyChanges, and keeps changes in the order they were made.
    private val syncLock = Any()

    @Volatile
    private var syncSink: SyncSink? = null

    // Changes made before sync is set, handed to it then; null once set.
    private var earlyChanges: MutableList<LocalChange>? = mutableListOf()

    /**
     * Where changes made here are sent; null until sync has started. Changes
     * made before it is set are kept and handed to it when it is, so the
     * signed-in account still gets them; setting null, as when sync cannot
     * start, drops them.
     */
    var sync: SyncSink?
        get() = syncSink
        set(value) {
            synchronized(syncLock) {
                syncSink = value
                val waiting = earlyChanges
                earlyChanges = null
                if (value != null) {
                    waiting?.forEach(value::queue)
                }
            }
        }

    /** Send a change made here to sync, or keep it until sync is set. */
    private fun sendToSync(change: LocalChange) {
        synchronized(syncLock) {
            val target = syncSink
            if (target != null) {
                target.queue(change)
            } else {
                earlyChanges?.add(change)
            }
        }
    }

    /** What sync reads and writes on this device. */
    val syncHost: SyncHost = object : SyncHost {
        override fun local(): LocalData {
            val current = state.value
            return LocalData(
                feeds = current.feeds,
                entries = current.entries,
                settings = current.settings.mapValues { (key, settings) -> SavedSettings(settings, current.settingsTimes[key] ?: 0) },
                tombstones = current.tombstones,
            )
        }

        override suspend fun apply(change: RemoteChange) = applyRemote(change)

        override suspend fun body(entryId: String): String = store.getBody(entryId)

        override suspend fun renewFeeds(ids: Set<String>) {
            changeFeeds({ feed -> feed.id in ids }) { feed -> feed }
            awaitWrites()
        }

        override suspend fun forgetRemovals() {
            forget(state.value.tombstones.keys)
            awaitWrites()
        }

        override suspend fun clear() = clearLocal()
    }

    private val queue = CheckQueue(
        scope,
        clock,
        ::entryFeed,
        ::checkFeed,
        ::applyChecks,
        onBusy = { busy -> update { current -> current.copy(checking = busy) } },
    )

    init {
        scope.launch {
            for (write in writes) {
                try {
                    write()
                } catch (cancelled: CancellationException) {
                    throw cancelled
                } catch (failure: Exception) {
                    // One failed save must not stop the ones after it.
                    logger.log(Level.WARNING, "saving failed", failure)
                }
            }
        }
    }

    /** Read the stored feeds, articles and settings once; later calls do nothing. */
    suspend fun load() {
        loadLock.withLock {
            if (!state.value.loaded) {
                if (dueSignOut?.clearDue == true) {
                    store.clear()
                    dueSignOut.cleared()
                }
                val stored = store.loadFeeds()
                val feeds = stored.map(::markedHttp)
                val remarked = feeds.filterIndexed { index, feed -> feed != stored[index] }
                if (remarked.isNotEmpty()) {
                    persist { store.putFeeds(remarked) }
                }
                val entries = store.loadEntries()
                val saved = store.loadSettings()
                val settings = saved.mapValues { (_, item) -> item.settings }
                val tombstones = store.loadTombstones()
                update { current ->
                    current.copy(
                        feeds = feeds,
                        entries = entries,
                        settings = settings,
                        settingsTimes = saved.mapValues { (_, item) -> item.updatedAt },
                        tombstones = tombstones,
                        unreadOnly = preferences.unreadOnly,
                        frozenRank = frozenRankOf(feeds, entries, settings),
                        loaded = true,
                    )
                }
                clearViewFilters()
                select(selectionFromKey(preferences.lastView))
            }
        }
    }

    /** Wait until every change made so far is saved. */
    suspend fun awaitWrites() {
        val done = CompletableDeferred<Unit>()
        writes.send { done.complete(Unit) }
        done.await()
    }

    /** What the screens show now. */
    fun view(): ReaderView = viewOf(state.value)

    /** What the screens show for [state], worked out once per state. */
    fun viewOf(state: ReaderState): ReaderView {
        val cached = lastView
        return if (cached != null && sameView(cached.first, state)) {
            cached.second
        } else {
            deriveView(state).also { derived -> lastView = state to derived }
        }
    }

    /** Whether two states show the same view: only the body, refresh count or busy marks differ. */
    private fun sameView(first: ReaderState, second: ReaderState): Boolean =
        first === second || (
            first.entries === second.entries && first.feeds === second.feeds &&
                first.settings === second.settings && first.pinned === second.pinned &&
                first.heldTopics === second.heldTopics && first.frozenRank === second.frozenRank &&
                first.heldEntries === second.heldEntries && first.heldFeeds === second.heldFeeds &&
                first.frozenList === second.frozenList && first.selection == second.selection && first.unreadOnly == second.unreadOnly &&
                first.showFiltered == second.showFiltered &&
                first.currentId == second.currentId
            )

    /** Show a feed, a group or one of the main lists, and remember the choice. */
    fun select(selection: Selection) {
        val before = state.value
        val chosen = if (isValid(before, selection)) selection else Selection.All
        update { current -> current.copy(selection = chosen) }
        if (viewKey(chosen) != viewKey(before.selection)) {
            if (before.currentId.isNotEmpty()) {
                close()
            }
            update { current ->
                current.copy(
                    pinned = emptySet(),
                    heldTopics = emptyMap(),
                    showFiltered = false,
                    heldEntries = current.heldEntries?.let { current.entryIds() },
                    frozenList = null,
                )
            }
        }
        preferences.lastView = viewKey(chosen)
    }

    /** List the articles the filters hide too, or hide them again. */
    fun setShowFiltered(next: Boolean) {
        update { current ->
            current.copy(
                showFiltered = next,
                heldEntries = current.heldEntries?.let { current.entryIds() },
                frozenList = null,
            )
        }
    }

    /** Turn the unread-only switch on or off, and remember it; turning it on closes an open article already read. */
    fun setUnreadOnly(next: Boolean) {
        update { current ->
            current.copy(
                unreadOnly = next,
                pinned = emptySet(),
                heldTopics = emptyMap(),
                heldEntries = current.heldEntries?.let { current.entryIds() },
                heldFeeds = current.heldFeeds?.let { current.feedIds() },
                frozenList = null,
            )
        }
        if (next && entryById(state.value.currentId)?.read == true) {
            close()
        }
        preferences.unreadOnly = next
    }

    /**
     * Let everything that has arrived into the lists, as when the loading
     * screen lets the person in and after a refresh: the article list and the
     * sidebar take in new articles and feeds, and the sidebar's order is
     * worked out again.
     */
    fun settle() {
        update { current -> current.settled() }
    }

    /**
     * Settle the lists as the loading screen lets the person in, dropping
     * read articles: ones read elsewhere while it was up were never seen.
     */
    fun letIn() {
        update { current -> current.settled().copy(pinned = emptySet(), letIns = current.letIns + 1) }
    }

    /** This state with everything that has arrived let into the lists and the sidebar's order worked out again. */
    private fun ReaderState.settled(): ReaderState = copy(
        frozenRank = frozenRankOf(feeds, entries, settings),
        heldEntries = entryIds(),
        heldFeeds = feedIds(),
    )

    private fun ReaderState.entryIds(): Set<String> = entries.mapTo(HashSet()) { entry -> entry.id }

    private fun ReaderState.feedIds(): Set<String> = feeds.mapTo(HashSet()) { feed -> feed.id }

    /**
     * [next], which adds what arrived in the background to [current], with the
     * lists held: the articles wait for the list to be next settled, even
     * while it shows nothing, and a feed the sidebar does not list now stays
     * out until then too, while a sidebar that listed nothing takes it in.
     */
    private fun heldArrival(current: ReaderState, next: ReaderState): ReaderState {
        val unread = unreadCounts(current.entries, current.feeds, current.settings).byFeed
        val listedNow = current.feeds.filter { feed -> feedListed(current, unread, feed) }
        val sidebarEmpty = listedNow.isEmpty()
        return next.copy(
            heldFeeds = if (current.heldFeeds == null) {
                null
            } else if (sidebarEmpty) {
                next.feedIds()
            } else {
                listedNow.mapTo(HashSet()) { feed -> feed.id }
            },
            frozenRank = if (current.heldFeeds != null && sidebarEmpty) frozenRankOf(next.feeds, next.entries, next.settings) else next.frozenRank,
        )
    }

    /** Show what the person just added: the list takes in every article that has arrived, and the sidebar lists the feed. */
    private fun reveal(feedId: String) {
        update { current ->
            current.copy(
                heldEntries = current.heldEntries?.let { current.entryIds() },
                heldFeeds = current.heldFeeds?.let { held -> held + feedId },
            )
        }
    }

    /** Change the current view's settings and save them. */
    fun changeSettings(change: (ViewSettings) -> ViewSettings) {
        changeSettingsOf(viewKey(state.value.selection), change)
    }

    /** Change one view's settings and save them. */
    private fun changeSettingsOf(key: String, change: (ViewSettings) -> ViewSettings) {
        val next = change(state.value.settings[key] ?: DEFAULT_SETTINGS)
        val now = clock()
        update { current -> current.copy(settings = current.settings + (key to next), settingsTimes = current.settingsTimes + (key to now)) }
        persist { store.putSettings(key, next, now) }
        forget(listOf("$SETTINGS_TOMBSTONE$key"))
        sendToSync(LocalChange(settings = mapOf(key to SavedSettings(next, now))))
    }

    /**
     * Turn a topic off in the feeds [ids], or back on when it is off in all of
     * them, in every view they appear in. From an article the list keeps its
     * rows until the next refresh or view change; from the settings screen
     * everything takes effect at once.
     */
    fun toggleTopic(ids: List<String>, topic: String, fromArticle: Boolean) {
        val turnOff = topicState(state.value.settings, ids, topic) != FilterState.Off
        for (id in ids) {
            if (topicOff(feedSettings(state.value.settings, id), topic) != turnOff) {
                changeOffTopics(id, fromArticle) { offTopics ->
                    if (turnOff) offTopics + topic else offTopics.filter { known -> !known.equals(topic, ignoreCase = true) }
                }
            }
        }
    }

    /**
     * Turn a section off in the feeds [ids], with every section under it, or
     * back on with every section above it when it is off in all of them; from
     * an article the list holds as it does for a topic.
     */
    fun toggleSection(ids: List<String>, place: String, fromArticle: Boolean) {
        val turnOff = sectionState(state.value.settings, ids, place) != FilterState.Off
        for (id in ids) {
            if (sectionOff(feedSettings(state.value.settings, id).offTopics, place) != turnOff) {
                changeOffTopics(id, fromArticle) { offTopics -> toggledSection(offTopics, place) }
            }
        }
    }

    /** Add a word to each of the current view's feeds whose [list] lacks it. */
    fun addWord(list: WordList, word: String) {
        for (id in view().filterFeedIds) {
            val words = list.of(feedSettings(state.value.settings, id))
            if (words.none { known -> known.equals(word, ignoreCase = true) }) {
                changeSettingsOf("feed:$id") { current -> list.with(current, words + word) }
            }
        }
    }

    /** Remove a word from each of the current view's feeds whose [list] has it. */
    fun removeWord(list: WordList, word: String) {
        for (id in view().filterFeedIds) {
            val words = list.of(feedSettings(state.value.settings, id))
            val kept = words.filter { known -> !known.equals(word, ignoreCase = true) }
            if (kept.size != words.size) {
                changeSettingsOf("feed:$id") { current -> list.with(current, kept) }
            }
        }
    }

    /** Delete the words and filters older versions stored for a group or All items, which only feeds have now. */
    private fun clearViewFilters() {
        for ((key, saved) in state.value.settings) {
            if (!key.startsWith("feed:") && (saved.hideWords.isNotEmpty() || saved.onlyWords.isNotEmpty() || saved.offTopics.isNotEmpty())) {
                changeSettingsOf(key) { current -> current.copy(hideWords = emptyList(), onlyWords = emptyList(), offTopics = emptyList()) }
            }
        }
    }

    private fun changeOffTopics(feedId: String, fromArticle: Boolean, change: (List<String>) -> List<String>) {
        val key = "feed:$feedId"
        val before = state.value.settings[key] ?: DEFAULT_SETTINGS
        update { current ->
            current.copy(
                heldTopics = if (fromArticle) {
                    if (key in current.heldTopics) current.heldTopics else current.heldTopics + (key to before.offTopics)
                } else {
                    emptyMap()
                },
            )
        }
        changeSettingsOf(key) { current -> current.copy(offTopics = change(current.offTopics)) }
    }

    /**
     * Open an entry. The one that was open is marked read now, since it has been
     * left; the new one is marked only when it is left in turn, so an article
     * that fails to show is never counted as read.
     *
     * Once its body shows, the bodies and first pictures of the entries on
     * both sides are made ready, downloaded from the account when this device
     * lacks them and data is not being saved. What is ready, the entry just
     * left included, is kept while it is at most [KEEP_DISTANCE] away, so
     * going back shows it at once.
     */
    fun open(id: String) {
        val before = state.value
        val previousId = if (before.currentId == id) "" else before.currentId
        openJob?.cancel()
        update { current ->
            val kept = if (current.bodyId.isEmpty()) current.aheadBodies else current.aheadBodies + (current.bodyId to current.body)
            val ready = kept[id]
            current.copy(currentId = id, body = ready ?: "", bodyId = if (ready == null) "" else id, aheadBodies = kept)
        }
        if (previousId.isNotEmpty()) {
            leave(previousId)
        }
        val entry = state.value.entries.firstOrNull { candidate -> candidate.id == id }
        if (entry != null) {
            openJob = scope.launch {
                awaitWrites()
                val html = bodyOf(entry, download = true)
                if (html.isNotEmpty() && entry.bodyHash.isNotEmpty() && bodyMayBeGone(entry.addedAt, clock())) {
                    sync?.restoreBody(entry.bodyHash, html)
                }
                val body = shownBody(entry, html)
                update { current -> if (current.currentId == id) current.copy(body = body, bodyId = id) else current }
                prepareNeighbors(id)
            }
        }
    }

    /** Close the open entry, marking it read. */
    fun close() {
        val previousId = state.value.currentId
        openJob?.cancel()
        update { current ->
            current.copy(currentId = "", body = "", bodyId = "", aheadBodies = emptyMap(), aheadPictures = emptyMap())
        }
        if (previousId.isNotEmpty()) {
            leave(previousId)
        }
    }

    /** An entry's stored body, else, when [download] is set, the one the account shares under its hash (then kept); empty when there is none. */
    private suspend fun bodyOf(entry: Entry, download: Boolean): String {
        val html = try {
            store.getBody(entry.id)
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (failure: Exception) {
            // A body the store cannot read (such as one too large for it) falls back to the summary.
            logger.log(Level.WARNING, "reading a body failed", failure)
            ""
        }
        return if (download && html.isEmpty() && entry.bodyHash.isNotEmpty()) downloadedBody(entry) else html
    }

    /** The body the account shares under an entry's hash, stored; one download serves everyone asking, and goes on when they leave. */
    private suspend fun downloadedBody(entry: Entry): String {
        val download = bodyDownloads.computeIfAbsent(entry.id) {
            // Lazy, so it cannot end, and take itself out, before it is in.
            scope.async(start = CoroutineStart.LAZY) {
                try {
                    val shared = sync?.fetchBody(entry.bodyHash) ?: ""
                    if (shared.isNotEmpty()) {
                        persist {
                            // the device may have been cleared meanwhile
                            if (entryById(entry.id) != null) {
                                store.putBody(entry.id, shared)
                            }
                        }
                        awaitWrites()
                    }
                    shared
                } finally {
                    bodyDownloads.remove(entry.id)
                }
            }
        }
        return download.await()
    }

    /** An entry's body as the article shows it: sanitized, or its summary when it has none. */
    private suspend fun shownBody(entry: Entry, html: String): String {
        val base = entry.url.ifEmpty { entryFeed(entry.feedId)?.url ?: "" }
        return withContext(workDispatcher) {
            if (html.isEmpty()) plainBody(entry.summary.ifEmpty { entry.excerpt }) else sanitize(html, base)
        }
    }

    /** Drop what is ready but out of reach of the open entry, and ready the entries on either side of it. */
    private suspend fun prepareNeighbors(id: String) {
        val rows = view().visible
        val reach = withinReach(rows, id)
        if (reach != null) {
            update { current ->
                if (current.currentId == id) {
                    current.copy(
                        aheadBodies = current.aheadBodies.filterKeys { key -> key in reach },
                        aheadPictures = current.aheadPictures.filterKeys { key -> key in reach },
                    )
                } else {
                    current
                }
            }
        }
        coroutineScope {
            neighborsOf(rows, id).forEach { neighbor -> launch { prepareNeighbor(id, neighbor) } }
        }
    }

    /** Ready one neighbor of the open entry [openId]: its body and, unless data is being saved, its first pictures. */
    private suspend fun prepareNeighbor(openId: String, entry: Entry) {
        val saving = savingData()
        val before = state.value
        if (entry.id !in before.aheadBodies || !(saving || entry.id in before.aheadPictures)) {
            val html = bodyOf(entry, download = !saving)
            val shown = shownBody(entry, html)
            val pictures = if (saving) null else withContext(workDispatcher) { aheadPictures(entry.imageUrl, shown) }
            // A summary shows ahead only when no body will replace it, so the page does not change under the reader.
            val ready = html.isNotEmpty() || entry.bodyHash.isEmpty() || !saving
            update { current ->
                if (current.currentId == openId) {
                    current.copy(
                        aheadBodies = if (ready) current.aheadBodies + (entry.id to shown) else current.aheadBodies,
                        aheadPictures = if (pictures == null) current.aheadPictures else current.aheadPictures + (entry.id to pictures),
                    )
                } else {
                    current
                }
            }
        }
    }

    /** Flip the starred mark on the open entry. */
    fun toggleStar() {
        toggleStarFor(state.value.currentId)
    }

    /** Flip the read mark the open entry shows; see [ReaderState.shownRead]. */
    fun toggleRead() {
        val entry = entryById(state.value.currentId)
        if (entry != null) {
            toggleOpenRead(entry)
        }
    }

    /** Flip the starred mark on one entry. */
    fun toggleStarFor(id: String) {
        val entry = entryById(id)
        if (entry != null) {
            val changed = entry.copy(starred = !entry.starred, updatedAt = clock())
            update { current -> current.copy(entries = current.entries.map { item -> if (item.id == id) changed else item }) }
            persist { store.updateEntries(listOf(changed)) }
            sendToSync(LocalChange(entries = listOf(changed)))
        }
    }

    /** Flip the read mark on one entry. */
    fun toggleReadFor(id: String) {
        val entry = entryById(id)
        if (entry != null) {
            if (id == state.value.currentId) {
                toggleOpenRead(entry)
            } else {
                setRead(listOf(id), !entry.read)
            }
        }
    }

    /** Mark everything in the current view as read: what it lists and what its unread count includes. */
    fun markAllRead() {
        val current = state.value
        val view = viewOf(current)
        val shown = view.visible.mapTo(HashSet()) { entry -> entry.id }
        val marked = view.baseEntries.filter { entry -> markedByMarkAllRead(current, shown, entry) }.map { entry -> entry.id }
        if (marked.isNotEmpty()) {
            setRead(marked, true)
        }
    }

    /** Give a feed its own name; a blank name is ignored. */
    fun renameFeed(id: String, name: String) {
        val title = name.trim()
        if (title.isNotEmpty()) {
            changeFeeds({ feed -> feed.id == id }) { feed -> feed.copy(title = title, renamed = true) }
        }
    }

    /** Rename a group; if the name is taken, the two groups become one. */
    fun renameFolder(from: String, name: String) {
        val target = name.trim()
        if (target.isNotEmpty() && target != from) {
            changeFeeds({ feed -> feed.folder == from }) { feed -> feed.copy(folder = target) }
            // The renamed group keeps its sidebar place until the next refresh.
            update { current ->
                val rank = current.frozenRank
                val place = rank?.get("folder:$from")
                if (rank != null && place != null && "folder:$target" !in rank) {
                    current.copy(frozenRank = rank + ("folder:$target" to place))
                } else {
                    current
                }
            }
            val settings = state.value.settings
            val old = settings["folder:$from"]
            if (old != null && settings["folder:$target"] == null) {
                val now = clock()
                update { current ->
                    current.copy(
                        settings = current.settings + ("folder:$target" to old),
                        settingsTimes = current.settingsTimes + ("folder:$target" to now),
                    )
                }
                persist { store.putSettings("folder:$target", old, now) }
                forget(listOf("${SETTINGS_TOMBSTONE}folder:$target"))
                sendToSync(LocalChange(settings = mapOf("folder:$target" to SavedSettings(old, now))))
            }
            removeSettings("folder:$from")
            select(Selection.Folder(target))
        }
    }

    /** Delete a group: its feeds stay, but belong to no group. */
    fun deleteFolder(name: String) {
        changeFeeds({ feed -> feed.folder == name }) { feed -> feed.copy(folder = "") }
        removeSettings("folder:$name")
        select(Selection.All)
    }

    /** Move a feed into a group; an empty name takes it out of any group. */
    fun setFolder(id: String, folder: String) {
        changeFeeds({ feed -> feed.id == id }) { feed -> feed.copy(folder = folder.trim()) }
        select(state.value.selection)
    }

    /** Remove a feed and everything stored for it. */
    fun removeFeed(id: String) {
        val now = clock()
        val hadSettings = "feed:$id" in state.value.settings
        dropFeed(id, now)
        val removedSettings = if (hadSettings) {
            remember(mapOf("${SETTINGS_TOMBSTONE}feed:$id" to now))
            mapOf("feed:$id" to now)
        } else {
            emptyMap()
        }
        sendToSync(LocalChange(removedFeeds = mapOf(id to now), removedSettings = removedSettings))
    }

    /** Remove a feed, its entries and its settings here, leaving a tombstone. */
    private fun dropFeed(id: String, removedAt: Long) {
        synchronized(feedEdits) {
            update { current ->
                current.copy(
                    settings = current.settings - "feed:$id",
                    settingsTimes = current.settingsTimes - "feed:$id",
                    feeds = current.feeds.filter { feed -> feed.id != id },
                    entries = current.entries.filter { entry -> entry.feedId != id },
                )
            }
            persist { store.deleteFeed(id) }
        }
        remember(mapOf("$FEED_TOMBSTONE$id" to removedAt))
        select(state.value.selection)
    }

    /** Remove a view's settings, leaving a tombstone so the removal syncs. */
    private fun removeSettings(key: String) {
        if (key in state.value.settings) {
            val now = clock()
            update { current -> current.copy(settings = current.settings - key, settingsTimes = current.settingsTimes - key) }
            persist { store.deleteSettings(key) }
            remember(mapOf("$SETTINGS_TOMBSTONE$key" to now))
            sendToSync(LocalChange(removedSettings = mapOf(key to now)))
        }
    }

    private fun remember(tombstones: Map<String, Long>) {
        update { current -> current.copy(tombstones = current.tombstones + tombstones) }
        persist { store.putTombstones(tombstones) }
    }

    private fun forget(keys: Collection<String>) {
        val present = keys.filter { key -> key in state.value.tombstones }
        if (present.isNotEmpty()) {
            update { current -> current.copy(tombstones = current.tombstones - present.toSet()) }
            persist { store.deleteTombstones(present) }
        }
    }

    /**
     * Check feeds now whatever their schedule says. With no ids, every feed.
     * Requests are still conditional, so unchanged feeds cost little. The
     * list keeps the rows it shows, read ones included (see
     * [ReaderState.frozenList]), until the last refresh under way ends, when
     * in one change the lists take in everything that arrived and drop read
     * articles and held topics, the sidebar order is worked out again and the
     * list goes back to its top.
     * What the checks it did not wait for bring after that, even into an
     * empty list, waits for the list to be next settled.
     */
    suspend fun refresh(feedIds: List<String> = emptyList()) {
        load()
        // Held before the article below closes, so its row stays too.
        update { current ->
            current.copy(
                refreshCount = current.refreshCount + 1,
                frozenList = current.frozenList
                    ?: FrozenList(viewKey(current.selection), viewOf(current).visible.map { entry -> entry.id }),
            )
        }
        val open = state.value
        if (open.unreadOnly && open.selection != Selection.Starred && entryById(open.currentId)?.read == true) {
            close()
        }
        if (state.value.feeds.any { feed -> isPlainHttp(feed.url) && feed.id !in httpTried }) {
            scope.launch { upgradeHttpFeeds() }
        }
        val started = clock()
        try {
            checkNow(feedIds)
        } finally {
            try {
                val remaining = minRefreshMillis - (clock() - started)
                if (remaining > 0) {
                    delay(remaining)
                }
            } finally {
                update { current ->
                    val left = current.refreshCount - 1
                    if (left > 0) {
                        current.copy(refreshCount = left)
                    } else {
                        current.settled().copy(
                            refreshCount = 0,
                            // the list goes back to its top, so read articles go with what it held
                            pinned = emptySet(),
                            heldTopics = emptyMap(),
                            frozenList = null,
                            refreshesEnded = current.refreshesEnded + 1,
                        )
                    }
                }
            }
        }
    }

    /**
     * Check feeds now (every feed when [feedIds] is empty) and wait for the
     * first ones (see [planRefresh]), showing nothing while they are checked.
     */
    private suspend fun checkNow(feedIds: List<String>) {
        val now = clock()
        // a plain http feed is never fetched; its https address is tried apart from the schedule
        val chosen = state.value.feeds.filter { feed -> (feedIds.isEmpty() || feed.id in feedIds) && !isPlainHttp(feed.url) }
        val requests = if (chosen.size <= SMALL_REFRESH) {
            chosen.map { feed -> CheckRequest(feed.id, 1.0, foreground = true, timeoutMs = FOREGROUND_TIMEOUT_MS) }
        } else {
            val plan = planRefresh(chosen, now) { feed -> feed.schedule }
            plan.ordered.mapIndexed { index, feed ->
                val waited = index < plan.foreground
                CheckRequest(
                    feed.id,
                    plan.probabilities[index],
                    foreground = waited,
                    timeoutMs = if (waited) FOREGROUND_TIMEOUT_MS else FETCH_TIMEOUT_MS,
                )
            }
        }
        val checks = queue.enqueue(requests)
        checks.filter { (_, request) -> request.foreground }.forEach { (check, _) -> check.settled.await() }
        if (queue.busy()) {
            onBackgroundWork()
        }
    }

    /** Check the feeds in the current view now. */
    suspend fun refreshView() {
        refresh(view().viewFeedIds)
    }

    /**
     * Start the checks the app makes when it opens: load, try plain http
     * feeds over https, and queue a check of every feed, those past their due
     * time first and waited for, the rest after, likelier ones first. Returns
     * once the feeds past due are saved or [waitMs] has passed, whichever is
     * first, and at once when the device is offline. The other checks go on in
     * the background. Nothing shows as refreshing, the list keeps its rows, or
     * stays empty, and the sidebar keeps the order worked out at load.
     */
    suspend fun openChecks(waitMs: Long = OPENING_WAIT_MS) {
        load()
        if (state.value.feeds.any { feed -> isPlainHttp(feed.url) && feed.id !in httpTried }) {
            scope.launch { upgradeHttpFeeds() }
        }
        val now = clock()
        // a plain http feed is never fetched; its https address is tried apart from the schedule
        val requests = state.value.feeds
            .filter { feed -> !isPlainHttp(feed.url) }
            .map { feed ->
                CheckRequest(
                    feed.id,
                    refreshProbability(feed.schedule, now),
                    foreground = feed.schedule.nextFetch <= now,
                    timeoutMs = FETCH_TIMEOUT_MS,
                )
            }
        val checks = queue.enqueue(requests)
        if (queue.busy()) {
            onBackgroundWork()
        }
        if (online()) {
            withTimeoutOrNull(waitMs) {
                checks.filter { (_, request) -> request.foreground }.forEach { (check, _) -> check.stored.await() }
            }
        }
    }

    /**
     * Queue background checks of the feeds whose schedule says they are due,
     * without waiting for them, as the extension's timer does while the web
     * app is open; nothing before the stored data is loaded.
     */
    suspend fun queueDue() {
        if (state.value.loaded) {
            val now = clock()
            queue.enqueue(backgroundRequests(scheduledFeeds().filter { feed -> feed.schedule.nextFetch <= now }, now))
            if (queue.busy()) {
                onBackgroundWork()
            }
        }
    }

    /**
     * Check the feeds whose schedule says they are due, and those that may go
     * along with them (see [wakeBatch]), through the same queue, and wait until
     * they are saved.
     */
    suspend fun refreshDue() {
        val now = clock()
        fun batch(feeds: List<Feed>) = wakeBatch(feeds.filter { feed -> !isPlainHttp(feed.url) }, now) { feed -> feed.schedule }
        if (state.value.loaded || batch(store.loadFeeds()).isNotEmpty()) {
            load()
            queue.enqueue(backgroundRequests(batch(state.value.feeds), now)).forEach { (check, _) -> check.stored.await() }
        }
    }

    /** The feeds on the schedule; plain http ones never are. */
    private fun scheduledFeeds(): List<Feed> = state.value.feeds.filter { feed -> !isPlainHttp(feed.url) }

    /** When to set the background alarm, now set for [setFor] if it is (see [nextAlarmAt]); null with no feeds. */
    suspend fun nextAlarm(setFor: Long? = null): Long? {
        load()
        return nextAlarmAt(scheduledFeeds().map { feed -> feed.schedule }, clock(), setFor)
    }

    /**
     * Whether to tell the person that the system holds back checks and articles
     * were probably missed: once per [delayPending], and never while the system
     * does not hold the app back, which [restricted] says.
     */
    fun takeDelayPrompt(restricted: Boolean): Boolean {
        val pending = mutableDelayPending.getAndUpdate { false }
        if (pending) {
            preferences.delayPending = false
        }
        return pending && restricted
    }

    /** Background checks of [feeds], those likeliest to have lost articles first. */
    private fun backgroundRequests(feeds: List<Feed>, now: Long): List<CheckRequest> =
        feeds.map { feed ->
            CheckRequest(feed.id, lossProbability(feed.schedule, now), foreground = false, timeoutMs = FETCH_TIMEOUT_MS)
        }

    /**
     * Wait until every queued check, including those a refresh left to the
     * background, is saved, and an empty list takes in what arrives again.
     */
    suspend fun awaitChecks() {
        queue.awaitIdle()
    }

    /**
     * Subscribe to a feed by address. The address may also be a web page or a
     * profile on a service with feeds; its feed is found and used. Throws
     * [FeedProblemException] with the reason on failure.
     */
    suspend fun addFeed(input: String) {
        load()
        update { current -> current.copy(adding = true) }
        try {
            val start = normalizeUrl(input)
            if (isPlainHttp(start)) {
                throw FeedProblemException(FeedProblem.HttpRefused)
            } else if (start.toHttpUrlOrNull()?.isHttps != true) {
                throw FeedProblemException(FeedProblem.NotWebAddress)
            }
            val found = discover(start)
            val id = feedId(found.url)
            val addresses = listOf(found.url)
            val existing = followed(state.value.feeds, id, addresses)
            val plain = plainAddress(found.url)
            // a feed followed at the plain http form of this address moves here when it is the same feed; a different one stays as it is
            val atHttp = state.value.feeds.firstOrNull { feed -> feed.url == plain && sameFeed(knownOf(feed), found.parsed) }
            if (existing != null) {
                select(Selection.FeedView(existing.id))
            } else if (atHttp != null) {
                moveToHttps(listOf(atHttp to HttpsMatch(found.url, found.parsed, found.outcome)))
                select(Selection.FeedView(atHttp.id))
            } else {
                val feed = Feed(
                    id = id,
                    url = found.url,
                    title = found.parsed.title.ifEmpty { hostOf(found.url) },
                    siteUrl = found.parsed.siteUrl,
                    icon = found.parsed.iconUrl.ifEmpty { findIcon(found.parsed.siteUrl.ifEmpty { found.url }) },
                    renamed = false,
                    folder = "",
                    error = "",
                    updatedAt = clock(),
                )
                // The same feed may have come from the account while the site was being looked up.
                val added = synchronized(feedEdits) {
                    var fresh = false
                    update { current ->
                        fresh = followed(current.feeds, id, addresses) == null
                        if (fresh) current.copy(feeds = current.feeds + feed) else current
                    }
                    if (fresh) {
                        persist { store.putFeeds(listOf(feed)) }
                    }
                    fresh
                }
                if (added) {
                    forget(listOf("$FEED_TOMBSTONE$id"))
                    sendToSync(LocalChange(feeds = listOf(feed)))
                    val now = clock()
                    val result = withContext(workDispatcher) { checkOutcome(feed.schedule, feed.url, found.outcome, now) }
                    // the sidebar keeps its order, with the new feed last, until the next refresh
                    applyChecks(listOf(FinishedCheck(feed, result, now)))
                }
                select(Selection.FeedView(followed(state.value.feeds, id, addresses)?.id ?: id))
            }
            val shown = state.value.selection
            if (shown is Selection.FeedView) {
                reveal(shown.id)
            }
        } finally {
            update { current -> current.copy(adding = false) }
        }
    }

    /**
     * Subscribe to every feed in an OPML file and start checking them: into
     * [group] when given (empty for no group), else into the file's own
     * folders. A plain http feed is tried over https and added there when it
     * serves the same feed; otherwise it is left out. Returns how many feeds
     * the file lists, how many of them were new, and how many http feeds were
     * left out.
     */
    suspend fun importOpml(source: String, group: String? = null): ImportResult {
        load()
        update { current -> current.copy(adding = true) }
        try {
            val listed = withContext(workDispatcher) {
                parseOpml(source).mapNotNull { item -> normalizeUrl(item.url).ifEmpty { null }?.let { url -> item.copy(url = url) } }
            }
            val following = state.value.feeds.mapTo(HashSet()) { feed -> feed.url }
            val resolved = mapConcurrently(listed, PROBE_CONCURRENCY) { item ->
                val secure = upgradedAddress(item.url)
                val url = if (isPlainHttp(item.url) && item.url !in following && secure !in following) {
                    probe(KnownFeed(item.url, item.title, item.siteUrl)).match?.url ?: ""
                } else {
                    secure
                }
                item to url
            }
            return importResolved(resolved, group)
        } finally {
            update { current -> current.copy(adding = false) }
        }
    }

    /** Add listed feeds, each with the https address it resolved to (empty when none was found). */
    private fun importResolved(items: List<Pair<OpmlFeed, String>>, group: String?): ImportResult {
        val usable = items.filter { (_, url) -> url.toHttpUrlOrNull()?.isHttps == true }
        val feeds = state.value.feeds
        val added = mutableListOf<Feed>()
        for ((item, url) in usable) {
            val id = feedId(url)
            if (followed(feeds, id, listOf(url, item.url)) == null && added.none { feed -> feed.id == id }) {
                added.add(
                    Feed(
                        id = id,
                        url = url,
                        title = item.title.ifEmpty { hostOf(url) },
                        siteUrl = upgradedAddress(item.siteUrl),
                        icon = faviconFor(url),
                        renamed = false,
                        folder = (group ?: item.folder).trim(),
                        error = "",
                        updatedAt = clock(),
                    ),
                )
            }
        }
        synchronized(feedEdits) {
            update { current ->
                val present = current.feeds.mapTo(HashSet()) { feed -> feed.id }
                current.copy(feeds = current.feeds + added.filter { feed -> feed.id !in present })
            }
            persist { store.putFeeds(added) }
        }
        forget(added.map { feed -> "$FEED_TOMBSTONE${feed.id}" })
        sendToSync(LocalChange(feeds = added))
        if (added.isNotEmpty()) {
            // The loading screen holds the person until the new feeds' first check is in.
            update { current -> current.copy(importing = current.importing + 1) }
            scope.launch {
                try {
                    checkNow(added.map { feed -> feed.id })
                } finally {
                    update { current -> current.copy(importing = current.importing - 1) }
                }
            }
        }
        return ImportResult(found = items.size, added = added.size, skipped = items.size - usable.size)
    }

    /**
     * Search Feedly for feeds about [query]; empty when nothing is found or it
     * does not answer. A plain http result is shown at its https address only
     * when that serves the same feed, and left out otherwise.
     */
    suspend fun searchFeeds(query: String): List<FeedHit> {
        update { current -> current.copy(adding = true) }
        try {
            val outcome = fetcher.fetch(feedSearchAddress(query), "", "")
            val found = if (outcome.status == 200) withContext(workDispatcher) { parseFeedSearch(outcome.text) } else emptyList()
            val checked = mapConcurrently(found, PROBE_CONCURRENCY) { hit ->
                if (isPlainHttp(hit.url)) hit.copy(url = probe(KnownFeed(hit.url, hit.title, hit.siteUrl)).match?.url ?: "") else hit
            }
            return checked.filter { hit -> hit.url.isNotEmpty() }.distinctBy { hit -> hit.url }
        } finally {
            update { current -> current.copy(adding = false) }
        }
    }

    /** What one try of a plain http feed at its https address found. */
    private data class Probe(
        /** The https address found to serve the same feed; null when none. */
        val match: HttpsMatch?,
        /** Whether the answer settles the question, so a failure that does not is tried again later. */
        val settled: Boolean,
    )

    /** Try a plain http feed at its https address. */
    private suspend fun probe(known: KnownFeed): Probe = withContext(workDispatcher) {
        var answer: FetchOutcome? = null
        val match = probeHttps(known) { url, etag, lastModified, timeoutMs ->
            fetcher.fetch(url, etag, lastModified, timeoutMs).also { outcome -> answer = outcome }
        }
        // an address that may not be tried never will be, so there is nothing to wait for
        Probe(match, match != null || !probeAllowed(known.url) || settledAnswer(answer))
    }

    /** What is known of a followed feed to tell it from another; a name the person gave is not the feed's own. */
    private fun knownOf(feed: Feed): KnownFeed {
        val held = state.value.entries.filter { entry -> entry.feedId == feed.id }
        return KnownFeed(feed.url, if (feed.renamed) "" else feed.title, feed.siteUrl, held.map { entry -> entry.guid }, held.map { entry -> entry.url })
    }

    /**
     * Try each plain http feed, once while the reader runs, at its https
     * address; one whose try got no definite answer (offline, a timeout, a
     * failing server) is tried again on the next refresh, up to
     * [UNSETTLED_TRIES] tries. One that serves the
     * same feed moves there (see [moveToHttps]). One that does not, or whose
     * https address is already followed, keeps the http problem.
     */
    private suspend fun upgradeHttpFeeds() {
        val waiting = state.value.feeds.filter { feed -> isPlainHttp(feed.url) && httpTried.add(feed.id) }
        val matches = mapConcurrently(waiting, PROBE_CONCURRENCY) { feed ->
            val probe = probe(knownOf(feed))
            val misses = httpMisses.merge(feed.id, if (probe.settled) 0 else 1, Int::plus) ?: 0
            if (!probe.settled && misses < UNSETTLED_TRIES) {
                httpTried.remove(feed.id)
            }
            probe.match?.let { match -> feed to match }
        }.filterNotNull()
        if (matches.isNotEmpty()) {
            moveToHttps(matches)
        }
    }

    /**
     * Move plain http feeds to the https addresses found to serve them: same
     * id, articles, marks and group, with the new address saved and sent like
     * a person's change, so other devices move too, and the answer taken as
     * its first check. A feed whose address changed meanwhile, or whose https
     * address is already followed, stays.
     */
    private suspend fun moveToHttps(matches: List<Pair<Feed, HttpsMatch>>) {
        val found = matches.associate { (feed, match) -> feed.id to Triple(feed.url, match, feedId(match.url)) }
        val now = clock()
        val moved = mutableListOf<Pair<Feed, HttpsMatch>>()
        synchronized(feedEdits) {
            update { current ->
                moved.clear()
                val ids = current.feeds.mapTo(HashSet()) { feed -> feed.id }
                val idsByUrl = current.feeds.groupBy({ feed -> feed.url }, { feed -> feed.id })
                val feeds = current.feeds.map { feed ->
                    val candidate = found[feed.id]?.takeIf { (triedUrl, _, _) -> triedUrl == feed.url }
                    if (candidate == null) {
                        feed
                    } else {
                        val (_, match, newId) = candidate
                        val taken = (newId != feed.id && newId in ids) ||
                            idsByUrl[match.url].orEmpty().any { id -> id != feed.id }
                        if (taken) {
                            feed
                        } else {
                            val schedule = feed.schedule.copy(etag = "", lastModified = "", hash = "", nextFetch = 0)
                            feed.copy(url = match.url, error = "", schedule = schedule, updatedAt = now).also { updated -> moved.add(updated to match) }
                        }
                    }
                }
                if (moved.isEmpty()) current else current.copy(feeds = feeds)
            }
            if (moved.isNotEmpty()) {
                val feeds = moved.map { (feed, _) -> feed }
                persist { store.putFeeds(feeds) }
                sendToSync(LocalChange(feeds = feeds))
            }
        }
        if (moved.isNotEmpty()) {
            val checks = withContext(workDispatcher) {
                moved.map { (feed, match) -> FinishedCheck(feed, checkOutcome(feed.schedule, feed.url, match.outcome, now), now) }
            }
            applyChecks(checks)
        }
    }

    /** A feed among [feeds] with this id or one of these addresses. */
    private fun followed(feeds: List<Feed>, id: String, urls: List<String>): Feed? =
        feeds.firstOrNull { feed -> feed.id == id || feed.url in urls }

    /**
     * A feed's picture would not load: look once for the one its site
     * announces, and use it; nothing changes when the site names none. The new
     * picture stays on this device, like the details a check finds.
     */
    suspend fun refreshIcon(id: String) {
        val feed = entryFeed(id)
        if (feed != null && iconsTried.add(id)) {
            val icon = siteIcon(feed.siteUrl.ifEmpty { feed.url })
            if (icon != null && icon != feed.icon) {
                synchronized(feedEdits) {
                    var changed: Feed? = null
                    update { current ->
                        current.copy(
                            feeds = current.feeds.map { candidate ->
                                if (candidate.id == id) candidate.copy(icon = icon).also { updated -> changed = updated } else candidate
                            },
                        )
                    }
                    changed?.let { updated -> persist { store.putFeeds(listOf(updated)) } }
                }
            }
        }
    }

    private fun entryFeed(id: String): Feed? = state.value.feeds.firstOrNull { feed -> feed.id == id }

    private fun entryById(id: String): Entry? =
        if (id.isEmpty()) null else state.value.entries.firstOrNull { entry -> entry.id == id }

    private fun update(change: (ReaderState) -> ReaderState) {
        while (true) {
            val before = mutableState.value
            if (mutableState.compareAndSet(before, change(before))) {
                return
            }
        }
    }

    private fun persist(write: suspend () -> Unit) {
        writes.trySend(write)
    }

    private fun changeFeeds(which: (Feed) -> Boolean, change: (Feed) -> Feed) {
        val now = clock()
        synchronized(feedEdits) {
            val changed = state.value.feeds.filter(which).map { feed -> change(feed).copy(updatedAt = now) }
            val byId = changed.associateBy { feed -> feed.id }
            update { current -> current.copy(feeds = current.feeds.map { feed -> byId[feed.id] ?: feed }) }
            if (changed.isNotEmpty()) {
                persist { store.putFeeds(changed) }
                sendToSync(LocalChange(feeds = changed))
            }
        }
    }

    private fun isValid(state: ReaderState, selection: Selection): Boolean =
        when (selection) {
            is Selection.FeedView -> state.feeds.any { feed -> feed.id == selection.id }
            is Selection.Folder -> selection.name in foldersOf(state.feeds)
            else -> true
        }

    private fun leave(id: String) {
        val entry = entryById(id)
        if (entry != null && !(entry.read || id in state.value.keptUnread)) {
            setRead(listOf(id), true)
        }
        keepUnread(id, false)
    }

    /**
     * Flip the read mark the open entry shows. An unread one waiting to be
     * marked read on leaving stops waiting and saves nothing; one that has
     * stopped is marked read now; a read one is marked unread and stays so on
     * leaving.
     */
    private fun toggleOpenRead(entry: Entry) {
        if (entry.read) {
            keepUnread(entry.id, true)
            setRead(listOf(entry.id), false)
        } else if (entry.id in state.value.keptUnread) {
            keepUnread(entry.id, false)
            setRead(listOf(entry.id), true)
        } else {
            keepUnread(entry.id, true)
        }
    }

    private fun keepUnread(id: String, kept: Boolean) {
        update { current ->
            when {
                (id in current.keptUnread) == kept -> current
                kept -> current.copy(keptUnread = current.keptUnread + id)
                else -> current.copy(keptUnread = current.keptUnread - id)
            }
        }
    }

    private fun setRead(ids: List<String>, read: Boolean) {
        val wanted = ids.toSet()
        val now = clock()
        val changed = state.value.entries
            .filter { entry -> entry.id in wanted }
            .map { entry -> entry.copy(read = read, updatedAt = now) }
        val byId = changed.associateBy { entry -> entry.id }
        update { current ->
            current.copy(
                entries = current.entries.map { entry -> byId[entry.id] ?: entry },
                pinned = if (read) current.pinned + wanted else current.pinned,
            )
        }
        if (changed.isNotEmpty()) {
            persist { store.updateEntries(changed) }
            sendToSync(LocalChange(entries = changed))
        }
    }

    /**
     * Store changes from the account; nothing here is sent back. New articles
     * and feeds wait for the lists to be settled.
     */
    private suspend fun applyRemote(change: RemoteChange) {
        for ((id, removedAt) in change.removedFeeds) {
            dropFeed(id, removedAt)
        }
        val forgotten = mutableListOf<String>()
        if (change.feeds.isNotEmpty()) {
            val incoming = change.feeds.map(::markedHttp)
            val byId = incoming.associateBy { feed -> feed.id }
            synchronized(feedEdits) {
                update { current ->
                    val known = current.feeds.mapTo(HashSet()) { feed -> feed.id }
                    heldArrival(current, current.copy(feeds = current.feeds.map { feed -> byId[feed.id] ?: feed } + incoming.filter { feed -> feed.id !in known }))
                }
                persist { store.putFeeds(incoming) }
            }
            forgotten.addAll(change.feeds.map { feed -> "$FEED_TOMBSTONE${feed.id}" })
        }
        if (change.entries.isNotEmpty()) {
            val incoming = change.entries.map(::cappedEntry)
            val byId = incoming.associateBy { entry -> entry.id }
            update { current ->
                val known = current.entries.mapTo(HashSet()) { entry -> entry.id }
                val shown = viewOf(current).visible.mapTo(HashSet()) { entry -> entry.id }
                // An article read elsewhere stays listed until the view changes, as one read here does.
                val readElsewhere = incoming.filter { entry -> entry.read && entry.id in shown }.map { entry -> entry.id }
                heldArrival(
                    current,
                    current.copy(
                        entries = current.entries.map { entry -> byId[entry.id] ?: entry } + incoming.filter { entry -> entry.id !in known },
                        pinned = if (readElsewhere.isEmpty()) current.pinned else current.pinned + readElsewhere,
                    ),
                )
            }
            persist { store.updateEntries(incoming) }
        }
        for ((key, saved) in change.settings) {
            update { current ->
                current.copy(settings = current.settings + (key to saved.settings), settingsTimes = current.settingsTimes + (key to saved.updatedAt))
            }
            persist { store.putSettings(key, saved.settings, saved.updatedAt) }
            forgotten.add("$SETTINGS_TOMBSTONE$key")
        }
        for ((key, removedAt) in change.removedSettings) {
            update { current -> current.copy(settings = current.settings - key, settingsTimes = current.settingsTimes - key) }
            persist { store.deleteSettings(key) }
            remember(mapOf("$SETTINGS_TOMBSTONE$key" to removedAt))
        }
        forget(forgotten)
        clearViewFilters()
        if (change.feeds.isNotEmpty()) {
            select(state.value.selection)
        }
        awaitWrites()
    }

    /** Remove every feed, entry, body, setting and tombstone on this device, and with the feeds their background checks; throws when the store could not. */
    private suspend fun clearLocal() {
        val cleared = CompletableDeferred<Unit>()
        openJob?.cancel()
        // one cut off by the sign-out may never answer, and would hold up the same article later
        bodyDownloads.values.forEach { download -> download.cancel() }
        bodyDownloads.clear()
        // under the lock, so the save of a check under way is queued before the clearing, not after
        synchronized(feedEdits) {
            update { current ->
                current.copy(
                    keptUnread = emptySet(),
                    feeds = emptyList(),
                    entries = emptyList(),
                    settings = emptyMap(),
                    settingsTimes = emptyMap(),
                    tombstones = emptyMap(),
                    pinned = emptySet(),
                    heldTopics = emptyMap(),
                    currentId = "",
                    body = "",
                    bodyId = "",
                    aheadBodies = emptyMap(),
                    aheadPictures = emptyMap(),
                    frozenRank = emptyMap(),
                    heldEntries = null,
                    heldFeeds = null,
                    frozenList = null,
                )
            }
            persist {
                try {
                    store.clear()
                    cleared.complete(Unit)
                } catch (failure: Exception) {
                    cleared.completeExceptionally(failure)
                    throw failure
                }
            }
        }
        select(Selection.All)
        cleared.await()
    }

    /** Fetch and judge one feed; null when the fetch ran out of a time shorter than the full one. */
    private suspend fun checkFeed(feed: Feed, timeoutMs: Long): FinishedCheck? {
        val startedAt = clock()
        val outcome = try {
            fetcher.fetch(feed.url, feed.schedule.etag, feed.schedule.lastModified, timeoutMs)
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (failure: Exception) {
            // Counted as no answer, as the extension counts any fetch that throws, so the feed backs off and shows its problem.
            logger.log(Level.WARNING, "fetching a feed failed", failure)
            FetchOutcome(status = 0)
        }
        return if (outcome.timedOut && timeoutMs < FETCH_TIMEOUT_MS) {
            null
        } else {
            val now = clock()
            val unanswered = outcome.status == 0 && !outcome.insecure
            // With no network, or frozen by the system partway, the site was not at fault, so the feed stays due rather
            // than backing off.
            val result = if (unanswered && !online()) {
                offlineAt = now
                CheckResult(feed.schedule, null)
            } else if (unanswered && now - startedAt > timeoutMs + FROZEN_MARGIN_MS) {
                CheckResult(feed.schedule, null)
            } else {
                withContext(workDispatcher) { checkOutcome(feed.schedule, feed.url, outcome, now) }
            }
            FinishedCheck(feed, result, now)
        }
    }

    /** New articles a check found, before they are saved. */
    private class Pulled(val feedId: String, val entries: List<Entry>, val bodies: Map<String, String>)

    /** Save checks: each feed's schedule, any new articles, its name and picture, and its status, in one write. */
    private suspend fun applyChecks(batch: List<FinishedCheck>) {
        applyLock.withLock {
            if (batch.any { finished -> wasDelayed(finished.feed.schedule, finished.result, finished.checkedAt, offlineAt) }) {
                preferences.delayPending = true
                mutableDelayPending.value = true
            }
            val known = state.value.entries.mapTo(HashSet()) { entry -> entry.id }
            val pulled = withContext(workDispatcher) {
                batch.mapNotNull { finished ->
                    finished.result.pulled?.let { parsed -> newEntries(finished.feed.id, parsed, finished.checkedAt, known) }
                }
            }
            synchronized(feedEdits) {
                var savedFeeds = emptyList<Feed>()
                var savedEntries = emptyList<Entry>()
                update { current ->
                    val ids = current.entries.mapTo(HashSet()) { entry -> entry.id }
                    val byId = current.feeds.associateBy { feed -> feed.id }.toMutableMap()
                    val changed = mutableListOf<Feed>()
                    val added = mutableListOf<Entry>()
                    for (finished in batch) {
                        val latest = byId[finished.feed.id]
                        if (latest != null && latest.url == finished.feed.url) {
                            pulled.filter { found -> found.feedId == latest.id }
                                .forEach { found -> found.entries.filterTo(added) { entry -> ids.add(entry.id) } }
                            val updated = describe(latest, finished)
                            byId[latest.id] = updated
                            changed.add(updated)
                        }
                    }
                    savedFeeds = changed
                    savedEntries = added
                    val next = current.copy(
                        feeds = current.feeds.map { feed -> byId[feed.id] ?: feed },
                        entries = if (added.isEmpty()) current.entries else current.entries + added,
                    )
                    if (added.isEmpty()) next else heldArrival(current, next)
                }
                val bodies = pulled.flatMap { found -> found.bodies.entries }.associate { (id, html) -> id to html }
                if (savedFeeds.isNotEmpty() || savedEntries.isNotEmpty()) {
                    val feeds = savedFeeds
                    val entries = savedEntries
                    persist {
                        try {
                            store.putChecks(feeds, entries, entries.associate { entry -> entry.id to (bodies[entry.id] ?: "") })
                        } catch (cancelled: CancellationException) {
                            throw cancelled
                        } catch (failure: Exception) {
                            forgetUnsaved(feeds, entries)
                            throw failure
                        }
                    }
                }
                if (savedEntries.isNotEmpty()) {
                    sendToSync(LocalChange(added = savedEntries))
                }
            }
        }
    }

    /**
     * Undo a batch the store could not save: its new entries leave memory, so
     * they are not taken as known, and its feeds are sent whole on their next check.
     */
    private fun forgetUnsaved(feeds: List<Feed>, entries: List<Entry>) {
        val lost = entries.mapTo(HashSet()) { entry -> entry.id }
        val reset = feeds.mapTo(HashSet()) { feed -> feed.id }
        synchronized(feedEdits) {
            update { current ->
                current.copy(
                    entries = current.entries.filter { entry -> entry.id !in lost },
                    feeds = current.feeds.map { feed ->
                        if (feed.id in reset) feed.copy(schedule = feed.schedule.copy(hash = "", nextFetch = 0)) else feed
                    },
                )
            }
        }
    }

    /**
     * A feed after a check: its schedule and status, and the name, site and
     * picture the feed now gives. Those stay on this device: they keep
     * `updatedAt` and are not sent, so they never outweigh a person's change on
     * another device, and every device reads them from the feed itself.
     */
    private fun describe(latest: Feed, finished: FinishedCheck): Feed {
        val pulled = finished.result.pulled
        val described = latest.copy(
            title = if (pulled != null && !latest.renamed) pulled.title.ifEmpty { latest.title } else latest.title,
            siteUrl = pulled?.siteUrl?.ifEmpty { null } ?: latest.siteUrl,
            icon = pulled?.iconUrl?.ifEmpty { null } ?: latest.icon,
        )
        return described.copy(
            schedule = finished.result.schedule,
            error = shownProblem(finished.result.schedule),
        )
    }

    /** The articles of a pulled feed not in [known], with their bodies. */
    private fun newEntries(feedId: String, parsed: ParsedFeed, now: Long, known: Set<String>): Pulled {
        val added = mutableListOf<Entry>()
        val bodies = mutableMapOf<String, String>()
        for ((index, item) in parsed.entries.withIndex()) {
            val id = entryId(feedId, item.guid)
            if (id !in known && id !in bodies) {
                added.add(
                    Entry(
                        id = id,
                        feedId = feedId,
                        guid = item.guid,
                        title = item.title,
                        url = item.url,
                        published = if (item.published == 0L) now else item.published,
                        dated = item.published != 0L,
                        author = item.author,
                        imageUrl = item.imageUrl,
                        excerpt = item.summary.ifEmpty { excerpt(item.html) },
                        summary = item.summary,
                        categories = item.categories,
                        categorySchemes = item.categorySchemes,
                        sourceUrl = item.sourceUrl,
                        read = false,
                        starred = false,
                        addedAt = now,
                        bodyHash = if (item.html.isEmpty()) "" else sha256Hex(item.html.take(MAX_STORED_BODY_CHARS)),
                        position = index,
                        // Marks never set here, so any an account already has will win.
                        updatedAt = 0,
                    ),
                )
                bodies[id] = item.html.take(MAX_STORED_BODY_CHARS)
            }
        }
        return Pulled(feedId, added.map(::cappedEntry), bodies)
    }

    /** A feed found from what someone pasted. */
    private data class Found(val url: String, val outcome: FetchOutcome, val parsed: ParsedFeed)

    private suspend fun discover(start: String): Found {
        val queue = ArrayDeque(listOf(start))
        val tried = mutableSetOf<String>()
        // What went wrong with the address as given; the usual feed paths tried after it mostly answer 404, which says less.
        var failure: FeedProblem = FeedProblem.NoAnswer
        while (queue.isNotEmpty() && tried.size < MAX_DISCOVERY_TRIES) {
            val url = queue.removeFirst()
            if (tried.add(url)) {
                val outcome = fetcher.fetch(url, "", "")
                val parsed = if (outcome.status == 200) {
                    try {
                        withContext(workDispatcher) { parseFeed(outcome.text, outcome.url.ifEmpty { url }) }
                    } catch (_: NotAFeedException) {
                        null
                    }
                } else {
                    null
                }
                if (parsed != null) {
                    return Found(url, outcome, parsed)
                }
                if (tried.size == 1) {
                    failure = if (outcome.status == 200) {
                        FeedProblem.NotAFeed
                    } else if (outcome.insecure) {
                        FeedProblem.NotHttps
                    } else if (outcome.status != 0) {
                        FeedProblem.Status(outcome.status)
                    } else {
                        FeedProblem.NoAnswer
                    }
                    val page = if (outcome.status == 200) outcome.text else ""
                    queue.addAll(withContext(workDispatcher) { feedCandidates(outcome.url.ifEmpty { url }, page) })
                }
            }
        }
        throw FeedProblemException(failure)
    }

    /** The picture a site announces, or else the usual favicon address. */
    private suspend fun findIcon(address: String): String = siteIcon(address) ?: faviconFor(address)

    /** The picture a site's home page announces; null when it could not be read or names none. */
    private suspend fun siteIcon(address: String): String? {
        val outcome = fetcher.fetch(siteAddress(address), "", "")
        return if (outcome.status == 200) {
            withContext(workDispatcher) { discoverIconLinks(outcome.text, address).firstOrNull() }
        } else {
            null
        }
    }
}
