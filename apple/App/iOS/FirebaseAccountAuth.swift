import FirebaseAuth
import FirebaseCore
import Foundation
import ReaderSync

// How recent a sign-in Firebase accepts for deleting it, less a margin.
private let recentSignIn: TimeInterval = 4 * 60

/// Why the account could not be confirmed or revoked.
enum AccountAuthError: Error {
  /// Nobody is signed in.
  case signedOut
  /// No Apple sign-in gave a code to revoke with.
  case noAppleCode
}

/// Sign-in handed to Firebase Auth: Apple in the system's sheet (``AppleSignIn``), Google in the
/// system's web sign-in sheet (``GoogleSignIn``).
@MainActor
final class FirebaseAccountAuth: AccountAuth {
  private let auth: Auth
  private let apple = AppleSignIn()
  private let google: GoogleSignIn
  private var listener: (any NSObjectProtocol)?
  // The code of the last Apple sign-in that confirmed a deletion; Firebase keeps none.
  private var appleCode: String?

  /// Who is signed in, as Firebase reports it.
  let state = WatchedValue(AuthState())

  /// Sign-in for Firebase `app`, with Google tokens from `google`.
  init(app: FirebaseApp, google: GoogleSignIn = GoogleSignIn()) {
    auth = Auth.auth(app: app)
    self.google = google
    let state = state
    // Firebase calls this on the main thread
    listener = auth.addStateDidChangeListener { @Sendable _, user in
      let current = authState(of: user)
      MainActor.assumeIsolated {
        state.value = current
      }
    }
  }

  /// A Firebase credential from the person signing in with `provider`; nil when they close the
  /// sheet. Apple is asked for a name and email address only when `asksForProfile`.
  private func credential(
    from provider: AccountProvider, asksForProfile: Bool = true
  ) async throws -> AuthCredential? {
    do {
      switch provider {
      case .apple:
        let tokens = try await apple.signIn(asksForProfile: asksForProfile)
        appleCode = tokens.authorizationCode
        return OAuthProvider.appleCredential(
          withIDToken: tokens.idToken, rawNonce: tokens.nonce, fullName: tokens.fullName)
      case .google:
        let tokens = try await google.signIn()
        return GoogleAuthProvider.credential(
          withIDToken: tokens.idToken, accessToken: tokens.accessToken)
      }
    } catch GoogleSignInError.canceled {
      return nil
    } catch AppleSignInError.canceled {
      return nil
    }
  }

  func signIn(with provider: AccountProvider) async throws -> SignInResult {
    if let credential = try await credential(from: provider) {
      do {
        _ = try await auth.signIn(with: credential)
        return .signedIn
      } catch  where belongsElsewhere(error) {
        return .emailInUse
      }
    } else {
      return .closed
    }
  }

  func connect(_ provider: AccountProvider) async throws -> ConnectResult {
    guard let user = auth.currentUser else {
      throw AccountAuthError.signedOut
    }
    if let credential = try await credential(from: provider) {
      do {
        _ = try await user.link(with: credential)
        // Firebase says nothing when only the account's sign-ins change
        state.value = authState(of: auth.currentUser)
        return .connected
      } catch  where isAuthError(error, .emailAlreadyInUse) {
        return .emailInUse
      } catch  where belongsElsewhere(error) {
        return .inUse
      }
    } else {
      return .closed
    }
  }

  func refresh() async throws {
    try await auth.currentUser?.reload()
    state.value = authState(of: auth.currentUser)
  }

  func signOut() async throws {
    appleCode = nil
    try auth.signOut()
  }

  /// Ask for the signed-in account again, false when the person closes it; Firebase refuses a
  /// different one.
  private func reauthenticate(with provider: AccountProvider) async throws -> Bool {
    guard let user = auth.currentUser else {
      throw AccountAuthError.signedOut
    }
    if let credential = try await credential(from: provider, asksForProfile: false) {
      _ = try await user.reauthenticate(with: credential)
      return true
    } else {
      return false
    }
  }

  func confirm(with provider: AccountProvider) async throws -> Bool {
    guard let user = auth.currentUser else {
      throw AccountAuthError.signedOut
    }
    let lastSignIn = user.metadata.lastSignInDate ?? .distantPast
    // Apple always asks, for the code to revoke
    if provider == .google && Date().timeIntervalSince(lastSignIn) <= recentSignIn {
      return true
    } else {
      return try await reauthenticate(with: provider)
    }
  }

  func revokeApple() async throws {
    guard let code = appleCode else {
      throw AccountAuthError.noAppleCode
    }
    appleCode = nil
    try await auth.revokeToken(withAuthorizationCode: code)
  }

  func deleteUser() async throws -> Bool {
    do {
      try await auth.currentUser?.delete()
      return true
    } catch  where isAuthError(error, .requiresRecentLogin) {
      return false
    }
  }
}

/// Who `user` is; Apple can leave out the email address and name, which another connected sign-in
/// may have.
private func authState(of user: User?) -> AuthState {
  let profiles = user?.providerData ?? []
  let firstText = { (own: String?, others: [String?]) in
    ([own] + others).compactMap(\.self).first { text in !text.isEmpty } ?? ""
  }
  return AuthState(
    known: true, uid: user?.uid,
    email: firstText(user?.email, profiles.map(\.email)),
    photoUrl: (user?.photoURL ?? profiles.compactMap(\.photoURL).first)?.absoluteString ?? "",
    name: firstText(user?.displayName, profiles.map(\.displayName)),
    providers: connectedProviders(profiles.map(\.providerID)))
}

/// Whether Firebase refused a sign-in because it, or its email address, belongs to another account.
private func belongsElsewhere(_ error: any Error) -> Bool {
  isAuthError(
    error, .accountExistsWithDifferentCredential, .credentialAlreadyInUse, .emailAlreadyInUse)
}

/// Whether `error` is Firebase's, with one of `codes`.
private func isAuthError(_ error: any Error, _ codes: AuthErrorCode...) -> Bool {
  let failure = error as NSError
  return failure.domain == AuthErrorDomain && codes.map(\.rawValue).contains(failure.code)
}
