import FirebaseCore
import FirebaseFirestore
import Foundation
import ReaderSync

/// Firestore for each account, and whether the device has a network.
@MainActor
final class FirebaseSyncBackend: SyncBackend {
  private let database: Firestore

  /// Whether the device has a usable network path.
  let online: WatchedValue<Bool>

  /// Firestore of `app`, its listeners and callbacks on a queue of their own, so snapshots are
  /// parsed off the main thread; online as `network` says.
  init(app: FirebaseApp, network: NetworkMonitor) {
    database = Firestore.firestore(app: app)
    let settings = database.settings
    settings.dispatchQueue = DispatchQueue(label: "cc.hafa.reader.firestore")
    database.settings = settings
    online = network.online
  }

  /// The documents of account `uid`.
  func store(for uid: String) -> any AccountStore {
    FirestoreAccountStore(database: database, uid: uid)
  }
}
