import FirebaseFirestore
import Foundation
import ReaderSync

// Errors the rules or the data give, which no retry fixes.
private let refusals: Set<FirestoreErrorCode.Code> = [
  .permissionDenied, .invalidArgument, .failedPrecondition,
]

private func timestamp(_ millis: Int64) -> Timestamp {
  let (seconds, remainder) = millis.quotientAndRemainder(dividingBy: 1000)
  // floor division, so a time before 1970 keeps its nanoseconds positive
  return remainder < 0
    ? Timestamp(seconds: seconds - 1, nanoseconds: Int32((remainder + 1000) * 1_000_000))
    : Timestamp(seconds: seconds, nanoseconds: Int32(remainder * 1_000_000))
}

private func millis(_ value: Timestamp?) -> Int64 {
  if let value {
    value.seconds * 1000 + Int64(value.nanoseconds / 1_000_000)
  } else {
    0
  }
}

private func syncedAt(_ document: DocumentSnapshot) -> Int64 {
  millis(document.get("syncedAt") as? Timestamp)
}

/// Run `work` on the main actor after what is already queued there, keeping snapshots in order.
private func onMain(_ work: @escaping @MainActor @Sendable () -> Void) {
  DispatchQueue.main.async {
    MainActor.assumeIsolated(work)
  }
}

/// The parsed account copies in a listener snapshot, skipping this device's own unsent writes.
///
/// The first snapshot from the server after `reconciled` was false lists every document, and
/// `present` then names them all.
@MainActor
private func readSnapshot<Remote>(
  _ snapshot: QuerySnapshot,
  reconciled: Bool,
  parse: (QueryDocumentSnapshot) -> (key: String, document: Remote)?
) -> Listing<Remote> {
  let complete = !(reconciled || snapshot.metadata.isFromCache)
  let documents =
    complete
    ? snapshot.documents
    : snapshot.documentChanges.filter { change in change.type != .removed }.map(\.document)
  var remote: [(key: String, document: Remote)] = []
  var present: Set<String> = []
  for document in documents {
    if let parsed = parse(document) {
      present.insert(parsed.key)
      if !document.metadata.hasPendingWrites {
        remote.append(parsed)
      }
    }
  }
  return Listing(remote: remote, present: complete ? present : nil)
}

/// Whether the entry listener has passed on its first changes, and its first from the server.
@MainActor
private final class EntryListenerProgress {
  var heard = false
  var heardServer = false
}

/// The app's Firestore, replaced by a new one when its cache is cleared.
@MainActor
final class FirestoreHandle {
  private var database: Firestore?

  /// Hold `opened`, once there is one.
  func fill(_ opened: Firestore) {
    database = opened
  }

  /// The Firestore, or an error before it is opened or once it is closed, since a closed one ends the app when used.
  func open() throws -> Firestore {
    if let database {
      return database
    } else {
      throw FirestoreClosedError()
    }
  }

  /// Give the Firestore up for closing; nil when it already was.
  func take() -> Firestore? {
    defer { database = nil }
    return database
  }
}

/// Firestore is closed, as after a sign-out, or not open again yet.
struct FirestoreClosedError: Error {}

/// One account's documents in Firestore, under `users/{uid}`, and the shared `bodies`; the same
/// reads and writes as Android's `FirestoreAccountStore`.
///
/// Listener snapshots arrive on Firestore's own queue (see ``FirebaseSyncBackend``) and are passed
/// on in order on the main actor. Once the Firestore it was given is closed, reads and writes throw
/// and listeners hear an error.
@MainActor
final class FirestoreAccountStore: AccountStore {
  private let handle: FirestoreHandle
  private let uid: String

  /// The documents of account `uid` in the Firestore of `handle`.
  init(handle: FirestoreHandle, uid: String) {
    self.handle = handle
    self.uid = uid
  }

  private func collection(_ name: String) throws -> CollectionReference {
    try handle.open().collection("users").document(uid).collection(name)
  }

  private var entries: CollectionReference {
    get throws { try collection("entries") }
  }

  /// Start a listener on what `query` makes of the collection `name`; when the Firestore is
  /// closed, `onError` hears so instead.
  private func listen(
    _ name: String, query: (CollectionReference) -> Query = { whole in whole },
    onError: @escaping @MainActor @Sendable (any Error) -> Void,
    onSnapshot: @escaping @Sendable (QuerySnapshot?, (any Error)?) -> Void
  ) -> Stop {
    do {
      nonisolated(unsafe) let registration = try query(collection(name)).addSnapshotListener(
        includeMetadataChanges: true, listener: onSnapshot)
      return Stop { registration.remove() }
    } catch {
      onMain { onError(error) }
      return Stop {}
    }
  }

  func followedFeeds() async throws -> Set<String> {
    let listed = try await collection("subscriptions").getDocuments(source: .server).documents
    return Set(
      listed.filter { document in parseSubscription(document.data())?.deleted == false }
        .map(\.documentID))
  }

  func listenSubscriptions(
    reconciled: @escaping @MainActor @Sendable () -> Bool,
    onListing: @escaping @MainActor @Sendable (Listing<SubscriptionDocument>) -> Void,
    onError: @escaping @MainActor @Sendable (any Error) -> Void
  ) -> Stop {
    listen("subscriptions", onError: onError) { snapshot, error in
      onMain {
        if let error {
          onError(error)
        } else if let snapshot {
          onListing(
            readSnapshot(snapshot, reconciled: reconciled()) { document in
              parseSubscription(document.data()).map { parsed in (document.documentID, parsed) }
            })
        }
      }
    }
  }

  func listenSettings(
    reconciled: @escaping @MainActor @Sendable () -> Bool,
    onListing: @escaping @MainActor @Sendable (Listing<SettingsDocument>, AccountCopy?) -> Void,
    onError: @escaping @MainActor @Sendable (any Error) -> Void
  ) -> Stop {
    listen("settings", onError: onError) { snapshot, error in
      onMain {
        if let error {
          onError(error)
        } else if let snapshot {
          let views = readSnapshot(snapshot, reconciled: reconciled()) { document in
            document.documentID == accountSettingsId
              ? nil : parseSettings(document.data()).map { parsed in (parsed.key, parsed) }
          }
          onListing(views, Self.accountCopy(snapshot))
        }
      }
    }
  }

  /// The account settings in a snapshot; nil while unknown: only cached and missing, or this
  /// device's write still unsent.
  private static func accountCopy(_ snapshot: QuerySnapshot) -> AccountCopy? {
    let document = snapshot.documents.first { item in item.documentID == accountSettingsId }
    let known = document != nil || !snapshot.metadata.isFromCache
    return if known && document?.metadata.hasPendingWrites != true {
      AccountCopy(
        document: document.flatMap { found in parseAccount(found.data()) },
        fromServer: !snapshot.metadata.isFromCache)
    } else {
      nil
    }
  }

  func newestEntrySyncedAt() async throws -> Int64 {
    let newest = try await entries.order(by: "syncedAt", descending: true).limit(to: 1)
      .getDocuments(source: .server)
    return newest.documents.first.map(syncedAt) ?? 0
  }

  func listenEntries(
    sinceMs: Int64,
    onChanges: @escaping @MainActor @Sendable ([EntryChange], Bool) -> Void,
    onError: @escaping @MainActor @Sendable (any Error) -> Void
  ) -> Stop {
    // The first snapshot, and the first from the server, are passed on even when empty, so sync
    // knows when the listener has caught up; the first can come from the cache, with marks the
    // account has since changed.
    let progress = EntryListenerProgress()
    let since = timestamp(sinceMs)
    let newer = { (all: CollectionReference) in all.whereField("syncedAt", isGreaterThan: since) }
    return listen("entries", query: newer, onError: onError) { snapshot, error in
      // parsed here, on Firestore's queue, since a first snapshot can hold thousands
      let changes = (snapshot?.documentChanges ?? [])
        .filter { change in change.type != .removed && !change.document.metadata.hasPendingWrites }
        .map { change in
          EntryChange(
            id: change.document.documentID, document: parseEntry(change.document.data()),
            syncedAt: syncedAt(change.document))
        }
      let fromServer = snapshot.map { taken in !taken.metadata.isFromCache } ?? false
      onMain {
        if let error {
          onError(error)
        } else if snapshot != nil {
          let first = !progress.heard
          let firstFromServer = fromServer && !progress.heardServer
          progress.heard = true
          progress.heardServer = progress.heardServer || fromServer
          if !changes.isEmpty || first || firstFromServer {
            onChanges(changes, fromServer)
          }
        }
      }
    }
  }

  func readEntriesPage(after: PageCursor?, limit: Int) async throws -> [(
    id: String, document: EntryDocument
  )] {
    let ordered = try entries.order(by: "published", descending: true)
      .order(by: FieldPath.documentID(), descending: true)
    let page =
      after.map { cursor in ordered.start(after: [cursor.published, cursor.id]) } ?? ordered
    let snapshot = try await page.limit(to: limit).getDocuments(source: .server)
    return await Self.parseEntries(snapshot)
  }

  /// The readable entries of a snapshot, parsed off the main actor.
  @concurrent
  private nonisolated static func parseEntries(_ snapshot: QuerySnapshot) async -> [(
    id: String, document: EntryDocument
  )] {
    snapshot.documents.compactMap { document in
      parseEntry(document.data()).map { parsed in (document.documentID, parsed) }
    }
  }

  func readExpiryPage(after: String, limit: Int) async throws -> [ExpiryRow] {
    let ordered = try entries.order(by: FieldPath.documentID())
    let page = after.isEmpty ? ordered : ordered.start(after: [after])
    let snapshot = try await page.limit(to: limit).getDocuments(source: .server)
    return snapshot.documents.map { document in
      ExpiryRow(
        id: document.documentID, document: parseEntry(document.data()),
        expireAt: (document.get("expireAt") as? Timestamp).map(millis))
    }
  }

  func setExpiries(
    choice: AccountDocument, _ changes: [(id: String, change: ExpiryChange)], finished: Bool
  ) async throws -> Bool {
    let settings = try collection("settings").document(accountSettingsId)
    let entries = try entries
    nonisolated(unsafe) let database = try handle.open()
    // A transaction, so no other device's choice comes between the check and the writes.
    let same = try await database.runTransaction { @Sendable transaction, failure in
      do {
        let current = try transaction.getDocument(settings).data().flatMap { found in
          parseAccount(found)
        }
        let same =
          current?.retentionDays == choice.retentionDays && current?.updatedAt == choice.updatedAt
        if same {
          for (id, change) in changes {
            let value: Any =
              switch change {
              case .at(let time): timestamp(time)
              case .clear: FieldValue.delete()
              }
            transaction.updateData(["expireAt": value], forDocument: entries.document(id))
          }
          if finished {
            transaction.updateData(
              [
                "stampedDays": Int64(choice.retentionDays),
                "syncedAt": FieldValue.serverTimestamp(),
              ], forDocument: settings)
          }
        }
        return same
      } catch {
        failure?.pointee = error as NSError
        return nil
      }
    }
    return same as? Bool ?? false
  }

  func entriesWithIds(_ ids: [String]) async throws -> IdLookup {
    let found = try await entries.whereField(FieldPath.documentID(), in: ids)
      .getDocuments(source: .server).documents
    return IdLookup(
      known: Set(found.map(\.documentID)),
      documents: found.compactMap { document in
        parseEntry(document.data()).map { parsed in (document.documentID, parsed) }
      })
  }

  func commit(_ writes: [DocumentWrite]) async throws {
    let batch = try handle.open().batch()
    let subscriptions = try collection("subscriptions")
    let settings = try collection("settings")
    let entries = try entries
    let stamp = FieldValue.serverTimestamp()
    for write in writes {
      switch write {
      case .subscription(let id, let document):
        var fields = document.toFields()
        fields["syncedAt"] = stamp
        batch.setData(fields, forDocument: subscriptions.document(id))
      case .settings(let document):
        var fields = document.toFields()
        fields["syncedAt"] = stamp
        batch.setData(
          fields, forDocument: settings.document(settingsDocumentId(document.key)))
      case .account(let document):
        batch.setData(
          [
            "retentionDays": Int64(document.retentionDays),
            "updatedAt": document.updatedAt,
            "stampedDays": Int64(document.stampedDays),
            "syncedAt": stamp,
          ], forDocument: settings.document(accountSettingsId))
      case .entry(let id, let document, let merge):
        var fields = document.toFields()
        if let expiry = document.expireAt {
          fields["expireAt"] = timestamp(expiry)
        } else if merge {
          // a merge leaves fields it does not name, so an expiry that should be gone is removed
          fields["expireAt"] = FieldValue.delete()
        }
        fields["syncedAt"] = stamp
        batch.setData(fields, forDocument: entries.document(id), merge: merge)
      }
    }
    do {
      // started before the first suspension, so a wait for pending writes right after sees it
      try await withCheckedThrowingContinuation {
        (continuation: CheckedContinuation<Void, any Error>) in
        batch.commit { error in
          if let error {
            continuation.resume(throwing: error)
          } else {
            continuation.resume()
          }
        }
      }
    } catch let failure as FirestoreErrorCode where refusals.contains(failure.code) {
      throw RefusedWriteError(cause: failure)
    }
  }

  func deleteEntriesOfFeed(_ feedId: String) async throws {
    let found = try await entries.whereField("feedId", isEqualTo: feedId)
      .getDocuments(source: .server).documents
    for start in stride(from: 0, to: found.count, by: batchLimit) {
      let batch = try handle.open().batch()
      for document in found[start..<min(start + batchLimit, found.count)] {
        batch.deleteDocument(document.reference)
      }
      try await batch.commit()
    }
  }

  func bodyExists(hash: String) async throws -> Bool {
    try await handle.open().collection(bodiesCollection).document(hash).getDocument(source: .server)
      .exists
  }

  func createBody(hash: String, text: String, expireAt: Int64?) async throws {
    var fields: [String: Any] = ["text": text]
    if let expireAt {
      fields["expireAt"] = timestamp(expireAt)
    }
    do {
      try await handle.open().collection(bodiesCollection).document(hash).setData(fields)
    } catch let failure as FirestoreErrorCode where refusals.contains(failure.code) {
      throw RefusedWriteError(cause: failure)
    }
  }

  func readBody(hash: String) async throws -> String {
    try await handle.open().collection(bodiesCollection).document(hash).getDocument()
      .get("text") as? String ?? ""
  }

  func waitForPendingWrites() async throws {
    try await handle.open().waitForPendingWrites()
  }

  func deleteAccountData() async throws {
    for name in ["subscriptions", "entries", "settings"] {
      let firstPage = try collection(name).limit(to: batchLimit)
      var page = try await firstPage.getDocuments(source: .server)
      while !page.isEmpty {
        let batch = try handle.open().batch()
        for document in page.documents {
          batch.deleteDocument(document.reference)
        }
        try await batch.commit()
        page = try await firstPage.getDocuments(source: .server)
      }
    }
  }
}
