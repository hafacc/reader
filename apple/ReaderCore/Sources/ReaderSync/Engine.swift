/// Who is signed in, as the sign-in provider reports it.
public struct AuthState: Sendable, Equatable {
  /// Whether the provider has said yet; until then nobody is known.
  public var known = false
  /// The account's id; nil when signed out.
  public var uid: String?
  /// The account's email; empty when signed out, or when the sign-in gave none.
  public var email = ""
  /// Address of the account's photo; empty when it has none or is signed out.
  public var photoUrl = ""
  /// The account's name; empty when it gave none or is signed out.
  public var name = ""
  /// The sign-ins connected to the account; empty when signed out.
  public var providers: Set<AccountProvider> = []

  /// A state with the given fields; nobody known by default.
  public init(
    known: Bool = false, uid: String? = nil, email: String = "", photoUrl: String = "",
    name: String = "", providers: Set<AccountProvider> = []
  ) {
    self.known = known
    self.uid = uid
    self.email = email
    self.photoUrl = photoUrl
    self.name = name
    self.providers = providers
  }
}

/// How a sign-in attempt ended.
public enum SignInResult: Sendable, Equatable {
  /// Signed in.
  case signedIn

  /// The person closed the sign-in.
  case closed

  /// Its email belongs to an account that signs in another way, so nobody was signed in.
  case emailInUse
}

/// How connecting another sign-in to the account ended.
public enum ConnectResult: Sendable, Equatable {
  /// Either sign-in opens the account now.
  case connected

  /// The person closed the sign-in.
  case closed

  /// It belongs to another account, so nothing changed.
  case inUse

  /// Its email belongs to another account, so nothing changed.
  case emailInUse
}

/// Google and Apple sign-in through Firebase Auth; the app implements it, tests fake it.
@MainActor
public protocol AccountAuth: AnyObject {
  /// Who is signed in.
  var state: WatchedValue<AuthState> { get }

  /// Ask the person to sign in with `provider`.
  func signIn(with provider: AccountProvider) async throws -> SignInResult

  /// Ask the person to sign in with `provider` and connect it to the signed-in account; never
  /// touches another account.
  func connect(_ provider: AccountProvider) async throws -> ConnectResult

  /// Read the account again, as after a sign-in was connected on another device.
  func refresh() async throws

  /// Sign out here; other devices stay signed in.
  func signOut() async throws

  /// Have the person confirm deleting the account by signing in again with `provider`, which may
  /// be skipped for a recent Google sign-in; false when they close it.
  func confirm(with provider: AccountProvider) async throws -> Bool

  /// Take back Apple's grant to the app, with what the last Apple confirmation gave; needs the
  /// account still signed in.
  func revokeApple() async throws

  /// Delete the signed-in Firebase user; false when Firebase wants the person to confirm first,
  /// since they last did too long ago.
  func deleteUser() async throws -> Bool
}

/// Each account's Firestore documents, and whether the network is up.
@MainActor
public protocol SyncBackend: AnyObject {
  /// Whether the device is online.
  var online: WatchedValue<Bool> { get }

  /// The documents of one account.
  func store(for uid: String) -> any AccountStore
}

/// Why the last sign-in did not happen.
public enum SignInProblem: Sendable, Equatable {
  /// It did not work.
  case failed

  /// Its email belongs to an account that signs in another way.
  case emailInUse
}

/// Why the last attempt to connect a sign-in changed nothing.
public enum ConnectProblem: Sendable, Equatable {
  /// It did not work.
  case failed

  /// It belongs to another account.
  case inUse

  /// Its email belongs to another account.
  case emailInUse
}

/// Why deleting the account stopped.
private enum DeleteError: Error {
  /// The second sign-in, asked for because the first was too long ago, was closed.
  case confirmationClosed
  /// Firebase did not take the second sign-in as recent.
  case notRecent
}

/// What the sync section of the app shows.
public struct SyncUi: Sendable, Equatable {
  /// How sync is doing.
  public var report = SyncReport()
  /// Why the last sign-in did not happen; nil when it did, or was closed.
  public var signInProblem: SignInProblem?
  /// Whether another sign-in is being connected.
  public var connecting = false
  /// Why the last sign-in was not connected; nil when it was, or was closed.
  public var connectProblem: ConnectProblem?
  /// Whether the account is being deleted.
  public var deleting = false
  /// Whether the last attempt to delete the account failed; while signed out, its data is gone but
  /// the account itself is not.
  public var deleteFailed = false
  /// Whether the account was deleted while Apple kept listing the app, which the person can remove.
  public var appleStillListed = false

  /// A state with the given fields; signed out and idle by default.
  public init(
    report: SyncReport = SyncReport(),
    signInProblem: SignInProblem? = nil,
    connecting: Bool = false,
    connectProblem: ConnectProblem? = nil,
    deleting: Bool = false,
    deleteFailed: Bool = false,
    appleStillListed: Bool = false
  ) {
    self.report = report
    self.signInProblem = signInProblem
    self.connecting = connecting
    self.connectProblem = connectProblem
    self.deleting = deleting
    self.deleteFailed = deleteFailed
    self.appleStillListed = appleStillListed
  }

  /// Whether an account is signed in, or signing in.
  public var signedIn: Bool {
    report.signedIn || report.status == .connecting
  }
}

// Longest wait for written changes to reach the server, at sign-out (which it takes them only
// before) and when the app leaves the screen.
private let pendingWritesWaitMs: Int64 = 5_000

/// Optional sign-in with Google or Apple and Firestore sync, following the signed-in account; the
/// same rules as the web's `sync.svelte.ts` and `startFirebase`.
///
/// It starts following `AccountAuth.state` and `SyncBackend.online` as soon as it is made, and
/// shows how it is doing in `ui`. Made with `inBackground`, as in a process woken only to check
/// feeds, a session just sends this device's changes and uploads the entries it found;
/// `enterForeground()` adds the listeners and the pass over the account.
///
/// A different account than the one this device last synced with, while the device holds data,
/// waits for the person to choose: `replaceLocal()` replaces this device's data with that
/// account's, or `signOut()` cancels the sign-in. One account's data is never sent to another.
/// Changes made before anyone is known wait and go to the account that signs in.
///
/// ```swift
/// let engine = SyncEngine(
///   auth: auth, backend: backend, host: reader, preferences: preferences)
/// reader.sync = engine
/// for await shown in engine.ui.updates() {
///   print(shown.report.status)
/// }
/// ```
@MainActor
public final class SyncEngine: SyncSink {
  private let auth: any AccountAuth
  private let backend: any SyncBackend
  private let host: any SyncHost
  private let preferences: any SyncPreferences
  private let clock: any SyncClock
  private let timing: SyncTiming
  private let tasks = TaskSet()
  private var foreground: Bool
  private var session: Session?
  private var uid: String?
  private var waiting = false
  private var replacing = false
  // Changes made before the first answer about who is signed in.
  private var early: [LocalChange] = []
  // Whether that first answer has been handled.
  private var authHeard = false
  // Changes made while the account is being deleted, sent if that fails.
  private var heldForDelete: [LocalChange]?

  /// What the sync section shows.
  public let ui = WatchedValue(SyncUi(report: SyncReport(status: .connecting)))

  /// Sync for whoever `auth` says is signed in, writing to that account's store from `backend`;
  /// `inBackground` holds off the listeners until `enterForeground()`.
  public init(
    auth: any AccountAuth,
    backend: any SyncBackend,
    host: any SyncHost,
    preferences: any SyncPreferences,
    clock: any SyncClock = SystemSyncClock(),
    timing: SyncTiming = SyncTiming(),
    inBackground: Bool = false
  ) {
    self.auth = auth
    self.backend = backend
    self.host = host
    self.preferences = preferences
    self.clock = clock
    self.timing = timing
    foreground = !inBackground
    let authStates = auth.state.updates()
    tasks.launch { [weak self] in
      for await next in authStates {
        self?.onAuth(next)
      }
    }
    let onlineStates = backend.online.updates()
    tasks.launch { [weak self] in
      for await available in onlineStates {
        if available {
          self?.session?.retryCreates()
        }
        self?.report()
      }
    }
  }

  private func onAuth(_ next: AuthState) {
    if next.known && next.uid != uid {
      session?.stop()
      session = nil
      uid = next.uid
      if let signedIn = next.uid {
        waiting = needsChoice(
          lastUid: preferences.get(accountKey) ?? "", uid: signedIn,
          hasData: hasLocalData(host.local()))
        if !waiting {
          begin(signedIn, changes: [])
        }
      } else {
        waiting = false
      }
    }
    if next.known {
      // signed out, or waiting for a choice: early changes are dropped, as later ones would be
      if let session {
        for change in early {
          session.queue(change)
        }
      }
      early = []
      authHeard = true
    }
    report()
  }

  private func begin(_ account: String, changes: [LocalChange]) {
    preferences.set(accountKey, account)
    let started = Session(
      store: backend.store(for: account), uid: account, host: host, preferences: preferences,
      online: backend.online, clock: clock, onStatus: { [weak self] in self?.report() },
      timing: timing)
    session = started
    if foreground {
      started.start()
    } else {
      started.startUploads()
    }
    for change in changes {
      started.queue(change)
    }
  }

  /// The app is on screen: sync fully from now on, listening to the account.
  public func enterForeground() {
    foreground = true
    session?.startListening()
  }

  /// Stop following sign-in and the network and cancel all sync work, as when the engine is
  /// discarded; saved progress stays.
  public func close() {
    tasks.cancelAll()
    session?.cancelWork()
    session = nil
  }

  private func status() -> SyncStatus {
    let known = auth.state.value
    if !known.known {
      return .connecting
    } else if known.uid == nil {
      return .off
    } else if waiting {
      return .waiting
    } else if !backend.online.value {
      return .offline
    } else if session?.failed == true {
      return .error
    } else if session?.busy == true {
      return .syncing
    } else {
      return .synced
    }
  }

  private func report() {
    let known = auth.state.value
    ui.value.report = SyncReport(
      status: status(),
      email: known.uid == nil ? "" : known.email,
      loadingOlder: session?.loadingOlder ?? false,
      retention: session?.retention ?? nil,
      photoUrl: known.uid == nil ? "" : known.photoUrl,
      feedsKnown: session?.feedsKnown ?? false,
      caughtUp: session?.caughtUp ?? false,
      signedIn: known.uid != nil,
      name: known.uid == nil ? "" : known.name,
      providers: known.uid == nil ? [] : known.providers
    )
  }

  /// Sign in with `provider` and start syncing.
  public func signIn(with provider: AccountProvider) {
    ui.value.signInProblem = nil
    ui.value.connectProblem = nil
    ui.value.deleteFailed = false
    ui.value.appleStillListed = false
    tasks.launch {
      do {
        if try await self.auth.signIn(with: provider) == .emailInUse {
          self.ui.value.signInProblem = .emailInUse
        }
      } catch is CancellationError {
      } catch {
        syncLogger.warning("sign-in failed: \(error)")
        self.ui.value.signInProblem = .failed
      }
    }
  }

  /// Connect `provider` to the signed-in account, so either sign-in opens it.
  ///
  /// One that belongs to another account is left there: accounts are never merged.
  public func connect(_ provider: AccountProvider) {
    if uid != nil && !ui.value.connecting {
      ui.value.connecting = true
      ui.value.connectProblem = nil
      tasks.launch {
        do {
          switch try await self.auth.connect(provider) {
          case .inUse: self.ui.value.connectProblem = .inUse
          case .emailInUse: self.ui.value.connectProblem = .emailInUse
          case .connected, .closed: break
          }
        } catch is CancellationError {
        } catch {
          syncLogger.warning("could not connect a sign-in: \(error)")
          // it also fails when another device connected one already
          await self.readAccountAgain()
          if !self.auth.state.value.providers.contains(provider) {
            self.ui.value.connectProblem = .failed
          }
        }
        self.ui.value.connecting = false
        self.report()
      }
    }
  }

  /// Read which sign-ins the account has, as when its screen opens: another device may have
  /// connected one.
  public func refreshAccount() {
    if uid != nil {
      ui.value.connectProblem = nil
      tasks.launch {
        await self.readAccountAgain()
        self.report()
      }
    }
  }

  private func readAccountAgain() async {
    do {
      try await auth.refresh()
    } catch {
      syncLogger.debug("could not read the account again: \(error)")
    }
  }

  /// With a different account waiting, replace this device's data with that account's, and sync
  /// it.
  public func replaceLocal() {
    // taken at once, so a second tap does nothing
    if waiting, let account = uid, !replacing {
      replacing = true
      tasks.launch {
        do {
          try await self.host.clear()
          self.waiting = false
          // this account's saved progress belonged to data that is gone now; a retention pass
          // still has to finish
          forgetProgress(self.preferences, uid: account)
          // the account may have signed out meanwhile
          if self.uid == account && self.session == nil {
            self.begin(account, changes: [])
          }
        } catch is CancellationError {
        } catch {
          // still waiting, so the person can try again
          syncLogger.warning("could not replace this device's data: \(error)")
        }
        self.replacing = false
        self.report()
      }
    }
  }

  /// Sign out after sending what is queued, waiting a few seconds when online for it to reach the
  /// server, which takes it only while signed in; everything stays on this device.
  public func signOut() {
    waiting = false
    let account = uid
    session?.flushNow()
    session?.stop()
    session = nil
    tasks.launch {
      do {
        if let account, self.backend.online.value {
          try await self.awaitPendingWrites(account)
        }
        try await self.auth.signOut()
      } catch is CancellationError {
      } catch {
        syncLogger.warning("sign-out failed: \(error)")
      }
      self.report()
    }
  }

  private func awaitPendingWrites(_ account: String) async throws {
    do {
      let store = backend.store(for: account)
      try await untilTimeout(milliseconds: pendingWritesWaitMs, clock: clock) {
        try await store.waitForPendingWrites()
      }
    } catch let cancelled as CancellationError {
      throw cancelled
    } catch {
      syncLogger.debug("pending writes did not finish before signing out: \(error)")
    }
  }

  /// Delete the signed-in account: Apple's grant to the app when Apple is connected, its feeds,
  /// entries and settings in Firestore, this device's sync progress for it, and the sign-in
  /// itself, then sign out.
  ///
  /// Shared article text stays, and so does everything on this device. Closing the sign-in that
  /// confirms it changes nothing.
  public func deleteAccount() {
    if let account = uid {
      ui.value.deleting = true
      ui.value.deleteFailed = false
      ui.value.appleStillListed = false
      tasks.launch {
        do {
          // Apple may have been connected on another device, and then has a grant to take back
          await self.readAccountAgain()
          let provider = confirmingProvider(self.auth.state.value.providers)
          // before anything stops, so closing it leaves sync as it was
          if try await self.auth.confirm(with: provider) {
            let forgotten = try await self.emptyAccount(account, confirmedWith: provider)
            if self.preferences.get(accountKey) == account {
              self.preferences.set(accountKey, nil)
            }
            self.ui.value.appleStillListed = !forgotten
            await self.signOutAfterDelete()
          }
        } catch is CancellationError {
        } catch {
          syncLogger.warning("could not delete the account: \(error)")
          self.ui.value.deleteFailed = true
        }
        self.ui.value.deleting = false
        self.report()
      }
    }
  }

  /// Stop syncing, take back Apple's grant when `provider` is Apple, whose code for that lasts
  /// five minutes, then delete the account's documents and its sign-in. Returns whether Apple no
  /// longer lists the app.
  ///
  /// On a failure before the documents are gone sync carries on for the account; after, it signs
  /// out instead, so the next full pass does not upload this device's data back into the emptied
  /// account.
  private func emptyAccount(
    _ account: String, confirmedWith provider: AccountProvider
  ) async throws -> Bool {
    var emptied = false
    let wasWaiting = waiting
    waiting = false
    // nothing may be written back while the account is emptied
    session?.stop()
    session = nil
    heldForDelete = []
    do {
      var forgotten = try await revokeApple(confirmedWith: provider)
      try await backend.store(for: account).deleteAccountData()
      emptied = true
      preferences.set(stateKey(account), nil)
      if try await !auth.deleteUser() {
        guard try await auth.confirm(with: provider) else {
          throw DeleteError.confirmationClosed
        }
        // signing in with Apple again granted access again
        forgotten = try await revokeApple(confirmedWith: provider)
        guard try await auth.deleteUser() else {
          throw DeleteError.notRecent
        }
      }
      heldForDelete = nil
      return forgotten
    } catch {
      let held = heldForDelete ?? []
      heldForDelete = nil
      // still signed in with the account intact: carry on syncing, so the status stays true
      if !emptied && uid == account && session == nil {
        waiting = wasWaiting
        if !waiting {
          begin(account, changes: held)
        }
      }
      if emptied {
        await signOutAfterDelete()
      }
      throw error
    }
  }

  // Deleting goes on when this fails: the person asked for the account to go, and can remove the
  // app at Apple themselves.
  private func revokeApple(confirmedWith provider: AccountProvider) async throws -> Bool {
    do {
      if provider == .apple {
        try await auth.revokeApple()
      }
      return true
    } catch let cancelled as CancellationError {
      throw cancelled
    } catch {
      syncLogger.warning("could not revoke the Apple sign-in: \(error)")
      return false
    }
  }

  private func signOutAfterDelete() async {
    do {
      try await auth.signOut()
    } catch {
      syncLogger.warning("could not sign out after deleting: \(error)")
    }
  }

  /// Choose how long the signed-in account keeps entries; ignored when signed out.
  public func setRetention(_ retention: RetentionDays) {
    session?.setRetention(retention)
  }

  /// Write queued changes now, as when the app goes to the background.
  public func flushNow() {
    session?.flushNow()
  }

  /// Write queued changes now and wait, a few seconds at most, for them to reach the server, as
  /// when the app leaves the screen; returns at once when signed out or offline.
  public func flushAndWait() async {
    let account = uid
    session?.flushNow()
    if let account, backend.online.value {
      try? await awaitPendingWrites(account)
    }
  }

  /// Send local changes when signed in; ignored otherwise.
  public func queue(_ change: LocalChange) {
    if !authHeard {
      early.append(change)
    } else if heldForDelete != nil {
      heldForDelete?.append(change)
    } else {
      session?.queue(change)
    }
  }

  /// Upload a body this device holds if the account no longer has it, as after it expired there;
  /// ignored when signed out.
  public func restoreBody(hash: String, text: String) {
    session?.restoreBody(hash: hash, text: text)
  }

  /// Download an article body shared under a hash; empty when not signed in, not found or not
  /// matching.
  public func fetchBody(hash: String) async -> String {
    var text = ""
    if let account = uid, !hash.isEmpty, !waiting {
      do {
        text = try await backend.store(for: account).readBody(hash: hash)
      } catch {
        syncLogger.debug("body download failed: \(error)")
      }
    }
    let found = matches(hash: hash, body: text)
    if found {
      session?.bodyPresent(hash)
    }
    return found ? text : ""
  }
}
