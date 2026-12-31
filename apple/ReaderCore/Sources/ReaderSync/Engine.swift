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

  /// Remove every account's documents and unsent writes kept on this device, once nobody is signed
  /// in; stores given out before must not be used again.
  func clearCache() async throws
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
  /// Whether an account signed in on a device with feeds of its own, which wait to be compared with
  /// the account's or for the person's answer; nothing is sent or removed until then.
  public var joining = false
  /// How many of this device's feeds the account that signed in lacks, for the person to add or
  /// remove; nil when there is nothing to ask.
  public var missingFeeds: Int?
  /// Whether signing out is under way.
  public var signingOut = false
  /// Whether signing out stopped to ask, since changes made here have not reached the account.
  public var unsent = false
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
    joining: Bool = false,
    missingFeeds: Int? = nil,
    signingOut: Bool = false,
    unsent: Bool = false,
    appleStillListed: Bool = false
  ) {
    self.report = report
    self.signInProblem = signInProblem
    self.connecting = connecting
    self.connectProblem = connectProblem
    self.deleting = deleting
    self.deleteFailed = deleteFailed
    self.joining = joining
    self.missingFeeds = missingFeeds
    self.signingOut = signingOut
    self.unsent = unsent
    self.appleStillListed = appleStillListed
  }

  /// Whether an account is signed in, or signing in.
  public var signedIn: Bool {
    report.signedIn || report.status == .connecting
  }
}

// Longest wait for changes to reach the server, at sign-out and when the app leaves the screen.
private let pendingWritesWaitMs: Int64 = 5_000

// Longest wait for the backend's own copy of an account to be removed, before going on without.
private let cacheClearWaitMs: Int64 = 3_000

/// Optional sign-in with Google or Apple and Firestore sync, following the signed-in account; the
/// same rules as the web's `sync.svelte.ts` and `startFirebase`.
///
/// It starts following `AccountAuth.state` and `SyncBackend.online` as soon as it is made, and
/// shows how it is doing in `ui`. Made with `inBackground`, as in a process woken only to check
/// feeds, a session just sends this device's changes and uploads the entries it found;
/// `enterForeground()` adds the listeners and the pass over the account.
///
/// An account other than the one this device last synced with, signing in while the device has
/// feeds, is compared first. When it follows feeds but lacks some of these, `SyncUi.missingFeeds`
/// asks the person to choose: `addLocal()` merges this device's data into the account,
/// `replaceLocal()` replaces it with the account's, and `cancelSignIn()` signs out. Until then
/// nothing is sent or removed. Changes made before anyone is known wait and go to the account that
/// is signed in.
///
/// `signOut()` clears this device once everything here has reached the account, and asks first when
/// it has not. A sign-in that ends in any other way leaves the device's data alone.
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
  // Reads which feeds the account follows while `joining`.
  private var asking: Task<Void, Never>?
  // The feeds it follows, once read, and whether what to do with the device's is decided.
  private var followed: Set<String>?
  private var decided = false
  // Whether the last such read failed.
  private var askFailed = false
  // The sign-out last under way, which the next sign-in waits for.
  private var leaving: Task<Void, Never>?
  // Changes made before the first answer about who is signed in.
  private var early: [LocalChange] = []
  // Whether that first answer has been handled.
  private var authHeard = false
  // Changes made while the account is being deleted or signed out, sent if that fails.
  private var held: [LocalChange]?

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
      await self?.finishLeaving()
      for await next in authStates {
        self?.onAuth(next)
      }
    }
    let onlineStates = backend.online.updates()
    tasks.launch { [weak self] in
      for await available in onlineStates {
        if available {
          self?.session?.retryCreates()
          self?.session?.retryBodies()
        }
        self?.report()
      }
    }
  }

  private func onAuth(_ next: AuthState) {
    if next.known && (next.uid != uid || !authHeard) {
      session?.stop()
      session = nil
      endJoining()
      ui.value.unsent = false
      uid = next.uid
      let last = preferences.get(accountKey)
      if let account = next.uid {
        let local = host.local()
        if last == account || (local.feeds.isEmpty && (last == nil || local.tombstones.isEmpty)) {
          begin(account, changes: [])
        } else if local.feeds.isEmpty {
          ui.value.joining = true
          merge(into: account)
        } else {
          join(account)
        }
      } else if let last {
        // nothing made here while signed out is noted, so the next sign-in compares everything
        forgetProgress(preferences, uid: last)
      }
    }
    if next.known {
      // signed out or joining: early changes are dropped, as later ones are; merging finds them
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

  /// Find out which of this device's feeds `account` lacks, trying until it answers, and ask about
  /// them, or start syncing when there is nothing to ask.
  private func join(_ account: String) {
    ui.value.joining = true
    askFailed = false
    followed = nil
    decided = false
    asking?.cancel()
    asking = tasks.launch {
      while self.followed == nil && !Task.isCancelled {
        do {
          let found = try await self.backend.store(for: account).followedFeeds()
          if !Task.isCancelled {
            self.followed = found
            self.compare(with: account)
          }
        } catch {
          if !Task.isCancelled {
            syncLogger.debug("could not read the account's feeds: \(error)")
            self.askFailed = true
            self.report()
            try? await waitToRetry(
              online: self.backend.online, milliseconds: self.timing.retryMs, clock: self.clock)
          }
        }
      }
    }
  }

  /// Ask about this device's feeds that `account` lacks, or merge when there are none.
  private func compare(with account: String) {
    if let followed, !decided {
      let missing = missingFeeds(host.local().feeds, followed: followed)
      if missing.isEmpty {
        merge(into: account)
      } else {
        ui.value.missingFeeds = missing.count
      }
      report()
    }
  }

  /// Sync `account` with what this device has, the feeds it lacks counting as changed now, so its
  /// old removals do not take them away.
  private func merge(into account: String) {
    let renewed = Set(host.local().feeds.map(\.id)).subtracting(followed ?? [])
    decided = true
    ui.value.missingFeeds = nil
    tasks.launch {
      if !renewed.isEmpty {
        await self.host.renewFeeds(renewed)
      }
      if self.preferences.get(accountKey) != nil {
        // removed under another account, so not for this one
        await self.host.forgetRemovals()
      }
      if self.uid == account && self.joining {
        self.endJoining()
        self.begin(account, changes: [])
      }
      self.report()
    }
  }

  private var joining: Bool { ui.value.joining }

  private func endJoining() {
    asking?.cancel()
    asking = nil
    askFailed = false
    followed = nil
    decided = false
    ui.value.joining = false
    ui.value.missingFeeds = nil
  }

  private func begin(_ account: String, changes: [LocalChange]) {
    if preferences.get(accountKey) != account {
      // saved progress is of data this device may no longer have
      preferences.set(stateKey(account), nil)
      preferences.set(accountKey, account)
    }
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
    if !known.known || !authHeard {
      return .connecting
    } else if known.uid == nil {
      return .off
    } else if ui.value.missingFeeds != nil {
      return .waiting
    } else if !backend.online.value {
      return .offline
    } else if joining {
      return askFailed ? .error : .connecting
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
      await self.leaving?.value
      do {
        try await self.clearDevice()
        if self.uid == nil {
          await self.clearCache()
        }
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

  /// Add this device's feeds and reading to the account that signed in, and sync it.
  public func addLocal() {
    if let account = uid, followed != nil, joining, !decided {
      merge(into: account)
      report()
    }
  }

  /// Replace this device's data with that of the account that signed in, and sync it.
  public func replaceLocal() {
    // the question goes at once, so a second tap does nothing
    if let account = uid, joining, !decided, let missing = ui.value.missingFeeds {
      decided = true
      ui.value.missingFeeds = nil
      tasks.launch {
        do {
          try await self.host.clear()
          // the account may have signed out meanwhile
          if self.uid == account && self.joining {
            self.endJoining()
            self.begin(account, changes: [])
          }
        } catch is CancellationError {
        } catch {
          syncLogger.warning("could not replace this device's data: \(error)")
          // asked again, so the person can try again
          if self.uid == account && self.joining {
            self.decided = false
            self.ui.value.missingFeeds = missing
          }
        }
        self.report()
      }
    }
  }

  /// Sign out of an account not joined to this device yet, leaving both as they were.
  public func cancelSignIn() {
    if let account = uid, joining, !decided {
      // still joining until signed out, so nothing is sent meanwhile
      asking?.cancel()
      decided = true
      ui.value.missingFeeds = nil
      tasks.launch {
        do {
          try await self.auth.signOut()
        } catch {
          syncLogger.warning("could not cancel the sign-in: \(error)")
          if self.uid == account && self.joining {
            self.join(account)
          }
        }
        self.report()
      }
    }
  }

  /// Sign out and clear this device, once everything made here has reached the account.
  ///
  /// Queued changes are sent first and given a few seconds to arrive. When some have not, the
  /// account stays signed in and syncing, and `SyncUi.unsent` asks for ``staySignedIn()`` or
  /// ``signOutAnyway()``.
  public func signOut() {
    if let account = uid, let session, !ui.value.signingOut, !ui.value.deleting {
      ui.value.signingOut = true
      ui.value.unsent = false
      leaving = tasks.launch {
        let landed = await session.land(within: pendingWritesWaitMs)
        // the sign-in may have ended by itself meanwhile, which clears nothing
        if self.session === session {
          if landed && session.nothingWaits {
            await self.leave(account)
          } else {
            self.ui.value.unsent = true
          }
        }
        self.ui.value.signingOut = false
        self.report()
      }
    }
  }

  /// Stay signed in after all, with changes still on their way.
  public func staySignedIn() {
    ui.value.unsent = false
  }

  /// Sign out and clear this device, losing the changes that have not reached the account.
  public func signOutAnyway() {
    if let account = uid, session != nil, ui.value.unsent {
      ui.value.unsent = false
      ui.value.signingOut = true
      leaving = tasks.launch {
        await self.leave(account)
        self.ui.value.signingOut = false
        self.report()
      }
    }
  }

  /// Sign out of `account`, then clear this device; it is remembered that clearing is due, so a
  /// process that ends in between finishes at its next start.
  private func leave(_ account: String) async {
    preferences.set(clearKey, account)
    session?.stop()
    session = nil
    held = []
    do {
      try await auth.signOut()
      held = nil
      uid = nil
      try await clearDevice()
    } catch {
      let changes = held ?? []
      held = nil
      if uid == account {
        syncLogger.warning("sign-out failed: \(error)")
        preferences.set(clearKey, nil)
        begin(account, changes: changes)
      } else {
        syncLogger.warning("this device is still to be cleared: \(error)")
      }
    }
  }

  /// Clear this device of the account it was signed out of, if that is due.
  private func clearDevice() async throws {
    if let account = preferences.get(clearKey) {
      try await host.clear()
      preferences.set(stateKey(account), nil)
      preferences.set(accountKey, nil)
      preferences.set(cacheKey, account)
      preferences.set(clearKey, nil)
      await clearCache()
    }
  }

  /// Remove the backend's own copy of an account signed out of, if that is due; it stays due when
  /// that fails.
  private func clearCache() async {
    if preferences.get(cacheKey) != nil {
      do {
        try await untilTimeout(milliseconds: cacheClearWaitMs, clock: clock) {
          try await self.backend.clearCache()
          // here, since running out of time ends the wait without an error
          self.preferences.set(cacheKey, nil)
        }
      } catch {
        syncLogger.warning("could not clear the saved copy of the account: \(error)")
      }
    }
  }

  /// Finish a sign-out that ended before this device or the backend's own copy of the account was
  /// cleared, before anyone is followed.
  private func finishLeaving() async {
    if let account = preferences.get(clearKey) {
      for await known in auth.state.updates() where known.known {
        break
      }
      do {
        if auth.state.value.uid == account {
          try await auth.signOut()
        }
      } catch {
        syncLogger.warning("sign-out failed: \(error)")
      }
      do {
        try await clearDevice()
      } catch {
        syncLogger.warning("this device is still to be cleared: \(error)")
      }
    } else if preferences.get(cacheKey) != nil {
      for await known in auth.state.updates() where known.known {
        break
      }
      if auth.state.value.uid == nil {
        await clearCache()
      } else {
        // it holds the changes of whoever signed in since too
        preferences.set(cacheKey, nil)
      }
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
  /// Shared article text stays, and so does everything on this device but the record of what was
  /// removed. Closing the sign-in that
  /// confirms it changes nothing.
  public func deleteAccount() {
    if let account = uid, !ui.value.signingOut {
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
            // before the account is forgotten, so they never reach the next one
            await self.host.forgetRemovals()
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
    let wasJoining = joining
    endJoining()
    // nothing may be written back while the account is emptied
    session?.stop()
    session = nil
    held = []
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
      held = nil
      return forgotten
    } catch {
      let changes = held ?? []
      held = nil
      // still signed in with the account intact: carry on syncing, so the status stays true
      if !emptied && uid == account && session == nil {
        if wasJoining {
          join(account)
        } else {
          begin(account, changes: changes)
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
    } else if held != nil {
      held?.append(change)
    } else if let account = uid, joining {
      // merging finds it on this device; it may change what is asked
      compare(with: account)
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
    if let account = uid, !hash.isEmpty, !joining {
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
