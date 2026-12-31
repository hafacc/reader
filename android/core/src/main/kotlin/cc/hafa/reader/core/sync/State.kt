package cc.hafa.reader.core.sync

import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonArray
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.booleanOrNull
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.doubleOrNull
import kotlinx.serialization.json.put
import kotlinx.serialization.json.putJsonArray
import kotlinx.serialization.json.putJsonObject

/** What sync remembers on this device for one account. */
data class SyncState(
    /** Newest server write time the entry listener has seen, in milliseconds. */
    val cursor: Long = 0,
    /** Whether the first pass over the account's entries has finished. */
    val merged: Boolean = false,
    /** Where that pass stopped; null before its first page. */
    val page: PageCursor? = null,
    /** Ids of entries found here that still have to be uploaded. */
    val pending: List<String> = emptyList(),
    /** Ids of entries whose text is not yet known to be in the account. */
    val bodies: List<String> = emptyList(),
    /** The account's retention as last known here. */
    val account: AccountDocument = AccountDocument(0, 0),
    /** An unfinished pass applying a retention; null when none. */
    val restamp: Restamp? = null,
)

/**
 * What stays saved when sync stops for an account while this device keeps its
 * data, as when the sign-in ends by itself: nothing, except what the next
 * first pass would not find by itself. That is an unfinished retention pass,
 * without which entries keep an expiry the account no longer wants, and the
 * texts still to upload of entries the account already has.
 */
fun stateAfterStop(state: SyncState): SyncState? =
    if (state.restamp == null && state.bodies.isEmpty()) {
        null
    } else {
        SyncState(account = if (state.restamp == null) AccountDocument(0, 0) else state.account, restamp = state.restamp, bodies = state.bodies)
    }

/** Forget an account's sync progress on this device, all but what [stateAfterStop] keeps. */
fun forgetProgress(preferences: SyncPreferences, uid: String) {
    preferences.set(stateKey(uid), stateAfterStop(parseState(preferences.get(stateKey(uid))))?.toText())
}

/** A pass setting the expiry of the account's entries to a retention, in document id order. */
data class Restamp(
    /** The retention being applied, in days; 0 for forever. */
    val retentionDays: Int,
    /** When that retention was chosen, which tells it from the same one chosen again later; 0 in a pass saved before this was kept. */
    val chosenAt: Long,
    /** Id of the last entry done; empty before the first page. */
    val after: String,
)

/**
 * The pass due under an account's choice: [pass], the one under way, if that
 * choice is its own, one from the start in place of another choice's, whose
 * pages may carry the wrong expiry, or when the entries were last stamped with
 * another retention, as when the device that chose it stopped before
 * finishing; null when none is.
 */
fun dueRestamp(pass: Restamp?, account: AccountDocument): Restamp? =
    if (pass != null && pass.retentionDays == account.retentionDays && pass.chosenAt == account.updatedAt) {
        pass
    } else if (pass != null || needsRestamp(account)) {
        Restamp(account.retentionDays, account.updatedAt, after = "")
    } else {
        null
    }

/** Storage key of an account's sync state. */
fun stateKey(uid: String): String = "h-reader:sync:$uid"

/** Storage key of the account this device last synced with. */
const val ACCOUNT_KEY = "h-reader:sync-account"

// Set, to the account's id, from just before a sign-out until this device's data is gone.
private const val CLEAR_KEY = "h-reader:clear-due"

// Set, to the account's id, from just before a sign-out until it is done.
private const val SIGN_OUT_KEY = "h-reader:sign-out-due"

// Set after a sign-out until the store's own saved copy of the account is gone, or someone signs in.
private const val SAVED_KEY = "h-reader:saved-copy-due"

/**
 * What a sign-out still has to do, kept on this device so one cut short by
 * the app closing is finished at its next start: the reader clears what it
 * holds before loading it, and [SyncEngine] then signs out.
 */
class DueSignOut(private val preferences: SyncPreferences) {
    /** Whether this device's data still has to be cleared. */
    val clearDue: Boolean get() = preferences.get(CLEAR_KEY) != null

    /** The account still to sign out of; null for none. */
    val account: String? get() = preferences.get(SIGN_OUT_KEY)

    /** Whether the store's own saved copy of an account signed out of still has to be cleared. */
    val savedDue: Boolean get() = preferences.get(SAVED_KEY) != null

    /** Note that [uid] is being signed out of and this device cleared; saved before it returns. */
    fun begin(uid: String) {
        preferences.set(SIGN_OUT_KEY, uid)
        preferences.setNow(CLEAR_KEY, uid)
    }

    /** Note that this device's data is gone, and forget the account it came from and how far its sync had got. */
    fun cleared() {
        setOfNotNull(preferences.get(CLEAR_KEY), preferences.get(ACCOUNT_KEY)).forEach { uid -> preferences.set(stateKey(uid), null) }
        preferences.set(ACCOUNT_KEY, null)
        preferences.setNow(CLEAR_KEY, null)
    }

    /** Note that the account is signed out of, which leaves the store's saved copy to clear. */
    fun signedOut() {
        preferences.set(SAVED_KEY, "due")
        preferences.setNow(SIGN_OUT_KEY, null)
    }

    /** Note that nothing is left to do: the saved copy is gone, or someone has signed in, whose changes it holds too. */
    fun finished() {
        preferences.set(SAVED_KEY, null)
        preferences.setNow(SIGN_OUT_KEY, null)
    }
}

/** Saved state as text. */
fun SyncState.toText(): String =
    buildJsonObject {
        put("cursor", cursor)
        put("merged", merged)
        val saved = page
        if (saved != null) {
            putJsonObject("page") {
                put("published", saved.published)
                put("id", saved.id)
            }
        }
        putJsonArray("pending") { pending.forEach { id -> add(JsonPrimitive(id)) } }
        putJsonArray("bodies") { bodies.forEach { id -> add(JsonPrimitive(id)) } }
        putJsonObject("account") {
            put("retentionDays", account.retentionDays)
            put("updatedAt", account.updatedAt)
            put("stampedDays", account.stampedDays)
        }
        val pass = restamp
        if (pass != null) {
            putJsonObject("restamp") {
                put("retentionDays", pass.retentionDays)
                put("chosenAt", pass.chosenAt)
                put("after", pass.after)
            }
        }
    }.toString()

private fun JsonObject.string(name: String): String? = (this[name] as? JsonPrimitive)?.takeIf { value -> value.isString }?.content

private fun JsonObject.long(name: String): Long? =
    (this[name] as? JsonPrimitive)?.takeIf { value -> !value.isString }?.doubleOrNull?.toLong()

private fun JsonObject.strings(name: String): List<String> =
    (this[name] as? JsonArray)
        ?.mapNotNull { item -> (item as? JsonPrimitive)?.takeIf { primitive -> primitive.isString }?.content }
        ?: emptyList()

/** Read saved state; anything unreadable starts over. */
fun parseState(raw: String?): SyncState {
    val value = try {
        raw?.let(Json::parseToJsonElement) as? JsonObject
    } catch (_: IllegalArgumentException) {
        null
    }
    return if (value == null) {
        SyncState()
    } else {
        val page = (value["page"] as? JsonObject)?.let { saved ->
            val published = saved.long("published")
            val id = (saved["id"] as? JsonPrimitive)?.takeIf { item -> item.isString }?.content
            if (published != null && id != null) PageCursor(published, id) else null
        }
        SyncState(
            cursor = value.long("cursor") ?: 0,
            merged = (value["merged"] as? JsonPrimitive)?.takeIf { item -> !item.isString }?.booleanOrNull ?: false,
            page = page,
            pending = value.strings("pending"),
            bodies = value.strings("bodies"),
            account = (value["account"] as? JsonObject)?.let { saved ->
                val days = saved.long("retentionDays")
                val updatedAt = saved.long("updatedAt")
                if (days != null && updatedAt != null) AccountDocument(days.toInt(), updatedAt, saved.long("stampedDays")?.toInt() ?: 0) else null
            } ?: AccountDocument(0, 0),
            restamp = (value["restamp"] as? JsonObject)?.let { saved ->
                val days = saved.long("retentionDays")
                val after = saved.string("after")
                if (days != null && after != null) Restamp(days.toInt(), saved.long("chosenAt") ?: 0, after) else null
            },
        )
    }
}

/** When the entry listener starts: the cursor less an overlap for clock skew; 0 for no cursor. */
fun listenFrom(cursor: Long, overlap: Long): Long = if (cursor > 0) maxOf(0, cursor - overlap) else 0
