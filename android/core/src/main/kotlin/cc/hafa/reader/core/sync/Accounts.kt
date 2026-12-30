package cc.hafa.reader.core.sync

/** A way to sign in to an account. */
enum class AccountProvider(
    /** The id Firebase knows it by. */
    val id: String,
) {
    /** A Google account. */
    Google("google.com"),

    /** An Apple Account. */
    Apple("apple.com"),
}

/** The sign-ins connected to an account, from Firebase's provider ids; ids of anything else are ignored. */
fun connectedProviders(ids: Iterable<String>): Set<AccountProvider> {
    val listed = ids.toSet()
    return AccountProvider.entries.filterTo(mutableSetOf()) { provider -> provider.id in listed }
}

/**
 * The sign-in that confirms deleting an account: Apple whenever it is
 * connected, since only a fresh Apple sign-in gives the token to revoke,
 * else Google.
 */
fun confirmingProvider(connected: Set<AccountProvider>): AccountProvider =
    if (AccountProvider.Apple in connected) AccountProvider.Apple else AccountProvider.Google

// Domains of the random addresses Apple makes for people who hide theirs.
private val HIDDEN_EMAIL_DOMAINS = listOf("@privaterelay.appleid.com", "@private.icloud.com")

/**
 * The letter on an account's badge: its email's first, or its name's when
 * Apple hides the email or gives none; empty when there is neither.
 */
fun accountInitial(email: String, name: String): String {
    val hidden = HIDDEN_EMAIL_DOMAINS.any { domain -> email.endsWith(domain, ignoreCase = true) }
    val source = if (hidden) name else email.ifBlank { name }
    return source.trim().take(1).uppercase()
}
