package cc.hafa.reader.sync

import android.app.Activity
import android.content.Context
import android.util.Log
import androidx.credentials.ClearCredentialStateRequest
import androidx.credentials.CredentialManager
import androidx.credentials.CustomCredential
import androidx.credentials.GetCredentialRequest
import androidx.credentials.exceptions.ClearCredentialException
import androidx.credentials.exceptions.GetCredentialCancellationException
import androidx.credentials.exceptions.NoCredentialException
import cc.hafa.reader.core.sync.AccountAuth
import cc.hafa.reader.core.sync.AccountProvider
import cc.hafa.reader.core.sync.AuthState
import cc.hafa.reader.core.sync.ConnectResult
import cc.hafa.reader.core.sync.SignInPurpose
import cc.hafa.reader.core.sync.SignInResult
import cc.hafa.reader.core.sync.SyncPreferences
import cc.hafa.reader.core.sync.connectedProviders
import com.google.android.gms.tasks.Task
import com.google.android.libraries.identity.googleid.GetGoogleIdOption
import com.google.android.libraries.identity.googleid.GetSignInWithGoogleOption
import com.google.android.libraries.identity.googleid.GoogleIdTokenCredential
import com.google.firebase.auth.AuthCredential
import com.google.firebase.auth.AuthResult
import com.google.firebase.auth.FirebaseAuth
import com.google.firebase.auth.FirebaseAuthException
import com.google.firebase.auth.FirebaseAuthRecentLoginRequiredException
import com.google.firebase.auth.FirebaseAuthUserCollisionException
import com.google.firebase.auth.FirebaseUser
import com.google.firebase.auth.GoogleAuthProvider
import com.google.firebase.auth.OAuthCredential
import com.google.firebase.auth.OAuthProvider
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.tasks.await

// How recent a sign-in Firebase accepts for deleting it, less a margin.
private const val RECENT_SIGN_IN_MS = 4 * 60 * 1000L

/** Where the purpose of Apple's page is kept while it is open; still there when the app starts only if Android ended it meanwhile. */
const val APPLE_PAGE_KEY = "h-reader:apple-page"

// what Firebase gives for closing the browser tab, and for canceling on Apple's page
private val CLOSED_CODES = setOf("ERROR_WEB_CONTEXT_CANCELED", "ERROR_USER_CANCELLED")

/**
 * Sign-in handed to Firebase Auth: Google through the system's Credential
 * Manager, Apple through Firebase's own flow in a browser tab. Both need the
 * screen on show, from [activity]. [auth] reads how an interrupted Apple page
 * ended only when it is created, so it must not be until Firebase's own screen
 * has closed.
 */
class FirebaseAccountAuth(
    private val auth: FirebaseAuth,
    private val context: Context,
    private val webClientId: String,
    private val preferences: SyncPreferences,
    private val activity: () -> Activity?,
) : AccountAuth {
    private val mutableState = MutableStateFlow(AuthState())

    override val state: StateFlow<AuthState> = mutableState.asStateFlow()

    // The access token of the last Apple sign-in that confirmed a deletion; Firebase keeps none.
    private var appleToken: String? = null

    override val interrupted: SignInPurpose? =
        preferences.get(APPLE_PAGE_KEY)?.let { name -> SignInPurpose.entries.firstOrNull { purpose -> purpose.name == name } }

    init {
        auth.addAuthStateListener { current -> publish(current.currentUser) }
        preferences.set(APPLE_PAGE_KEY, null)
    }

    /** Report who is signed in; Firebase itself says nothing when only the account's sign-ins change. */
    private fun publish(user: FirebaseUser?) {
        val profiles = user?.providerData.orEmpty()
        mutableState.value = AuthState(
            known = true,
            uid = user?.uid,
            email = user?.email.orEmpty().ifEmpty { profiles.firstNotNullOfOrNull { profile -> profile.email?.ifEmpty { null } }.orEmpty() },
            photoUrl = (user?.photoUrl ?: profiles.firstNotNullOfOrNull { profile -> profile.photoUrl })?.toString().orEmpty(),
            name = user?.displayName.orEmpty().ifEmpty { profiles.firstNotNullOfOrNull { profile -> profile.displayName?.ifEmpty { null } }.orEmpty() },
            providers = connectedProviders(profiles.map { profile -> profile.providerId }),
        )
    }

    private fun screen(): Activity = activity() ?: throw IllegalStateException("no screen to sign in on")

    private fun signedInUser(): FirebaseUser = auth.currentUser ?: throw IllegalStateException("no account is signed in")

    /**
     * A Firebase credential for a Google account the person chooses; null when
     * they close the chooser. With [signedInEmail], to confirm the account
     * before deleting it, only accounts already used with the app are offered,
     * and a different one than that is refused.
     */
    private suspend fun googleCredential(signedInEmail: String? = null): AuthCredential? {
        val screen = screen()
        val option = if (signedInEmail == null) {
            GetSignInWithGoogleOption.Builder(webClientId).build()
        } else {
            GetGoogleIdOption.Builder().setServerClientId(webClientId).setFilterByAuthorizedAccounts(true).build()
        }
        val request = GetCredentialRequest.Builder()
            .addCredentialOption(option)
            .build()
        val result = try {
            CredentialManager.create(screen).getCredential(screen, request)
        } catch (_: GetCredentialCancellationException) {
            null
        } catch (missing: NoCredentialException) {
            throw IllegalStateException("no Google account to sign in with", missing)
        }
        val credential = result?.credential
        return if (credential == null) {
            null
        } else if (credential is CustomCredential && credential.type == GoogleIdTokenCredential.TYPE_GOOGLE_ID_TOKEN_CREDENTIAL) {
            val google = GoogleIdTokenCredential.createFrom(credential.data)
            if (signedInEmail != null && !google.email.equals(signedInEmail, ignoreCase = true)) {
                throw IllegalStateException("another account was chosen than the one signed in")
            }
            GoogleAuthProvider.getCredential(google.idToken, null)
        } else {
            throw IllegalStateException("unexpected credential ${credential.type}")
        }
    }

    /** How Apple's page, opened by [start] for [purpose], ended; null when the person closed it. */
    private suspend fun appleResult(purpose: SignInPurpose, start: (Activity, OAuthProvider) -> Task<AuthResult>): AuthResult? {
        val provider = OAuthProvider.newBuilder(AccountProvider.Apple.id, auth)
            .setScopes(listOf("email", "name"))
            .build()
        val screen = screen()
        preferences.set(APPLE_PAGE_KEY, purpose.name)
        return try {
            resultOf(start(screen, provider))
        } finally {
            preferences.set(APPLE_PAGE_KEY, null)
        }
    }

    /** What Apple's page gave; null when the person closed it. */
    private suspend fun resultOf(page: Task<AuthResult>): AuthResult? =
        try {
            page.await()
        } catch (failure: FirebaseAuthException) {
            if (failure.errorCode in CLOSED_CODES) null else throw failure
        }

    /** What the page interrupted by Android gave; null when it was closed, or Firebase kept nothing of it. */
    private suspend fun interruptedResult(): AuthResult? = auth.pendingAuthResult?.let { page -> resultOf(page) }

    /** Sign in with [provider]; null when the person closes it. */
    private suspend fun resultOfSignIn(provider: AccountProvider): AuthResult? =
        when (provider) {
            AccountProvider.Google -> googleCredential()?.let { credential -> auth.signInWithCredential(credential).await() }
            AccountProvider.Apple -> appleResult(SignInPurpose.SignIn, auth::startActivityForSignInWithProvider)
        }

    /** Connect [provider] to [user]; null when the person closes it. */
    private suspend fun resultOfConnect(user: FirebaseUser, provider: AccountProvider): AuthResult? =
        when (provider) {
            AccountProvider.Google -> googleCredential()?.let { credential -> user.linkWithCredential(credential).await() }
            AccountProvider.Apple -> appleResult(SignInPurpose.Connect, user::startActivityForLinkWithProvider)
        }

    override suspend fun signIn(provider: AccountProvider): SignInResult = signInEnd { resultOfSignIn(provider) }

    override suspend fun finishSignIn(): SignInResult = signInEnd(::interruptedResult)

    private suspend fun signInEnd(attempt: suspend () -> AuthResult?): SignInResult =
        try {
            if (attempt() == null) SignInResult.Closed else SignInResult.SignedIn
        } catch (_: FirebaseAuthUserCollisionException) {
            SignInResult.EmailInUse
        }

    override suspend fun connect(provider: AccountProvider): ConnectResult {
        val user = signedInUser()
        return connectEnd { resultOfConnect(user, provider) }
    }

    override suspend fun finishConnect(): ConnectResult = connectEnd(::interruptedResult)

    private suspend fun connectEnd(attempt: suspend () -> AuthResult?): ConnectResult =
        try {
            if (attempt() == null) {
                ConnectResult.Closed
            } else {
                publish(auth.currentUser)
                ConnectResult.Connected
            }
        } catch (collision: FirebaseAuthUserCollisionException) {
            if (collision.errorCode == "ERROR_EMAIL_ALREADY_IN_USE") ConnectResult.EmailInUse else ConnectResult.InUse
        }

    override suspend fun refresh() {
        auth.currentUser?.reload()?.await()
        publish(auth.currentUser)
    }

    override suspend fun signOut() {
        appleToken = null
        auth.signOut()
        try {
            CredentialManager.create(context).clearCredentialState(ClearCredentialStateRequest())
        } catch (failure: ClearCredentialException) {
            // signed out all the same; the chooser may only suggest the last account
            Log.w("Reader", "could not clear the credential state", failure)
        }
    }

    /** Sign in to the signed-in account again; Firebase refuses a different one. False when the person closes it. */
    private suspend fun reauthenticate(user: FirebaseUser, provider: AccountProvider): Boolean =
        when (provider) {
            AccountProvider.Google -> {
                val profile = user.providerData.firstOrNull { profile -> profile.providerId == AccountProvider.Google.id }
                val credential = googleCredential(profile?.email ?: user.email.orEmpty())
                credential?.let { chosen -> user.reauthenticate(chosen).await() }
                credential != null
            }
            AccountProvider.Apple -> {
                val result = appleResult(SignInPurpose.Confirm, user::startActivityForReauthenticateWithProvider)
                appleToken = (result?.credential as? OAuthCredential)?.accessToken
                result != null
            }
        }

    override suspend fun confirm(provider: AccountProvider): Boolean {
        val user = signedInUser()
        val lastSignIn = user.metadata?.lastSignInTimestamp ?: 0
        val recent = System.currentTimeMillis() - lastSignIn <= RECENT_SIGN_IN_MS
        // Apple always asks, for the token to revoke
        return (provider == AccountProvider.Google && recent) || reauthenticate(user, provider)
    }

    override suspend fun revokeApple() {
        val token = appleToken ?: throw IllegalStateException("Apple gave no access token")
        auth.revokeAccessToken(token).await()
        appleToken = null
    }

    override suspend fun deleteUser(): Boolean =
        try {
            auth.currentUser?.delete()?.await()
            true
        } catch (_: FirebaseAuthRecentLoginRequiredException) {
            false
        }
}
