import ReaderSync

/// Sign-in is not available in this build: ``SyncConfig`` is not filled in.
struct SyncUnavailableError: Error {}

/// Sync's stand-ins while ``SyncConfig`` is not filled in: always signed out, and signing in
/// fails at once, so the engine shows sync as off and never asks for an account's documents.
@MainActor
final class UnavailableSync: AccountAuth, SyncBackend {
  /// Signed out, and known to be.
  let state = WatchedValue(AuthState(known: true))

  /// Online, which matters to nothing while signed out.
  let online = WatchedValue(true)

  /// Sync without Firebase.
  init() {}

  func signIn(with provider: AccountProvider) async throws -> SignInResult {
    throw SyncUnavailableError()
  }

  func signOut() async throws {}

  func connect(_ provider: AccountProvider) async throws -> ConnectResult {
    throw SyncUnavailableError()
  }

  func refresh() async throws {}

  func confirm(with provider: AccountProvider) async throws -> Bool {
    throw SyncUnavailableError()
  }

  func revokeApple() async throws {
    throw SyncUnavailableError()
  }

  func deleteUser() async throws -> Bool {
    throw SyncUnavailableError()
  }

  func store(for uid: String) -> any AccountStore {
    // nobody signs in, so the engine never asks
    preconditionFailure("sync is not set up")
  }

  func clearCache() async throws {}
}
