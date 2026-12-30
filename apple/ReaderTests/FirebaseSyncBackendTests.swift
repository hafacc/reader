import FirebaseCore
import FirebaseFirestore
import ReaderSync
import Testing

@testable import Reader

@MainActor
struct FirebaseSyncBackendTests {
  @Test("clearing the cache drops unsent writes, and the next account gets a working Firestore")
  func clearCache() async throws {
    let options = FirebaseOptions(
      googleAppID: "1:123456789012:ios:0123456789abcdef", gcmSenderID: "123456789012")
    options.apiKey = "AIzaSyA0000000000000000000000000000000"
    options.projectID = "demo-reader-tests"
    FirebaseApp.configure(name: "cache-tests", options: options)
    let app = try #require(FirebaseApp.app(name: "cache-tests"))
    let backend = FirebaseSyncBackend(app: app, network: NetworkMonitor())
    try await Firestore.firestore(app: app).disableNetwork()
    let before = backend.store(for: "alice")
    let write = Task {
      try await before.commit([
        .account(AccountDocument(retentionDays: 30, updatedAt: 1))
      ])
    }
    var landed = false
    let wait = Task {
      try await before.waitForPendingWrites()
      landed = true
    }
    try await Task.sleep(for: .milliseconds(300))
    #expect(!landed)

    try await backend.clearCache()
    await #expect(throws: FirestoreClosedError.self) { try await before.waitForPendingWrites() }
    // returns only because the write is gone
    try await backend.store(for: "alice").waitForPendingWrites()
    try await backend.clearCache()
    write.cancel()
    wait.cancel()
  }
}
