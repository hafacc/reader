import Foundation
import Network
import ReaderSync
import Synchronization

/// Whether the device has a network, and whether it asks apps to save data (Low Data Mode).
final class NetworkMonitor: Sendable {
  private let monitor = NWPathMonitor()
  private let current = Mutex<(online: Bool, constrained: Bool)>((true, false))

  /// Whether the device is online, followed on the main actor.
  let online: WatchedValue<Bool>

  /// Start following the device's network.
  @MainActor
  init() {
    let online = WatchedValue(true)
    self.online = online
    monitor.pathUpdateHandler = { [weak self] path in
      let available = path.status == .satisfied
      self?.current.withLock { state in state = (available, path.isConstrained) }
      DispatchQueue.main.async {
        MainActor.assumeIsolated {
          online.value = available
        }
      }
    }
    monitor.start(queue: DispatchQueue(label: "cc.hafa.reader.network"))
  }

  deinit {
    monitor.cancel()
  }

  /// Whether the device is online now, from any thread.
  var isOnline: Bool { current.withLock { state in state.online } }

  /// Whether Low Data Mode is on now, from any thread.
  var savesData: Bool { current.withLock { state in state.constrained } }
}
