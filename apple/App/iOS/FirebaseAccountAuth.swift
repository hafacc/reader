import FirebaseAuth
import FirebaseCore
import Foundation
import ReaderSync

// How recent a sign-in Firebase accepts for deleting it, less a margin.
private let recentSignIn: TimeInterval = 4 * 60

/// A sign-in for confirming the account was closed, so it cannot be deleted.
struct ReauthenticationClosedError: Error {}

/// Google sign-in in the system's sign-in sheet (``GoogleSignIn``), handed to Firebase Auth.
@MainActor
final class FirebaseAccountAuth: AccountAuth {
  private let auth: Auth
  private let google: GoogleSignIn
  private var listener: (any NSObjectProtocol)?

  /// Who is signed in, as Firebase reports it.
  let state = WatchedValue(AuthState())

  /// Sign-in for Firebase `app`, with Google tokens from `google`.
  init(app: FirebaseApp, google: GoogleSignIn = GoogleSignIn()) {
    auth = Auth.auth(app: app)
    self.google = google
    let state = state
    // Firebase calls this on the main thread
    listener = auth.addStateDidChangeListener { @Sendable _, user in
      let current = AuthState(
        known: true, uid: user?.uid, email: user?.email ?? "",
        photoUrl: user?.photoURL?.absoluteString ?? "")
      MainActor.assumeIsolated {
        state.value = current
      }
    }
  }

  /// A Firebase credential for a Google account the person chooses; nil when they close the
  /// sheet.
  private func googleCredential() async throws -> AuthCredential? {
    do {
      let tokens = try await google.signIn()
      return GoogleAuthProvider.credential(
        withIDToken: tokens.idToken, accessToken: tokens.accessToken)
    } catch GoogleSignInError.canceled {
      return nil
    }
  }

  func signIn() async throws -> SignInResult {
    if let credential = try await googleCredential() {
      _ = try await auth.signIn(with: credential)
      return .signedIn
    } else {
      return .closed
    }
  }

  func signOut() async throws {
    try auth.signOut()
  }

  /// Ask for the signed-in account again; Firebase refuses a different one.
  private func reauthenticate() async throws {
    guard let credential = try await googleCredential() else {
      throw ReauthenticationClosedError()
    }
    if let user = auth.currentUser {
      _ = try await user.reauthenticate(with: credential)
    }
  }

  func ensureRecentSignIn() async throws {
    if let user = auth.currentUser {
      let lastSignIn = user.metadata.lastSignInDate ?? .distantPast
      if Date().timeIntervalSince(lastSignIn) > recentSignIn {
        try await reauthenticate()
      }
    }
  }

  func deleteUser() async throws {
    if let user = auth.currentUser {
      do {
        try await user.delete()
      } catch let failure as NSError
        where failure.domain == AuthErrorDomain
        && failure.code == AuthErrorCode.requiresRecentLogin.rawValue
      {
        // Firebase wants a recent sign-in before deleting; ask for the account again
        try await reauthenticate()
        try await auth.currentUser?.delete()
      }
    }
  }
}
