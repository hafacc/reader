import FirebaseCore
import FirebaseFirestore
import Foundation
import ReaderSync

/// Firestore for each account, and whether the device has a network.
@MainActor
final class FirebaseSyncBackend: SyncBackend {
  private let app: FirebaseApp
  private var handle = FirestoreHandle()

  /// Whether the device has a usable network path.
  let online: WatchedValue<Bool>

  /// Firestore of `app`, its listeners and callbacks on a queue of their own, so snapshots are
  /// parsed off the main thread; online as `network` says.
  init(app: FirebaseApp, network: NetworkMonitor) {
    self.app = app
    online = network.online
    openFirestore()
  }

  private func openFirestore() {
    let database = Firestore.firestore(app: app)
    let settings = database.settings
    settings.dispatchQueue = DispatchQueue(label: "cc.hafa.reader.firestore")
    database.settings = settings
    handle.fill(database)
  }

  /// The documents of account `uid`.
  func store(for uid: String) -> any AccountStore {
    FirestoreAccountStore(handle: handle, uid: uid)
  }

  /// Close Firestore, delete its files and open a new one; throws while another call is at it.
  ///
  /// Stores given out meanwhile work once the new one is open.
  func clearCache() async throws {
    if let closing = handle.take() {
      handle = FirestoreHandle()
      defer { openFirestore() }
      try await closing.terminate()
      try await closing.clearPersistence()
    } else {
      throw FirestoreClosedError()
    }
  }
}
