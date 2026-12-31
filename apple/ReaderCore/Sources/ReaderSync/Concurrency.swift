import Foundation
import Observation

/// The time and the waits sync uses; tests replace it so they never sleep for real.
@MainActor
public protocol SyncClock {
  /// The time now, in milliseconds since the epoch.
  func now() -> Int64

  /// Wait this many milliseconds; throws `CancellationError` when the task is cancelled.
  func sleep(milliseconds: Int64) async throws
}

/// The device's own clock and real waits.
public struct SystemSyncClock: SyncClock {
  /// A clock that reads the system time.
  public init() {}

  /// The system time, in milliseconds since the epoch.
  public func now() -> Int64 {
    Int64((Date().timeIntervalSince1970 * 1000).rounded(.down))
  }

  /// Sleep for real.
  public func sleep(milliseconds: Int64) async throws {
    try await Task.sleep(for: .milliseconds(milliseconds))
  }
}

/// A value that changes over time: read it now, observe it from SwiftUI, or follow its changes.
@MainActor
@Observable
public final class WatchedValue<Value: Sendable & Equatable> {
  /// The current value; setting it to a different one tells every follower.
  public var value: Value {
    didSet {
      if value != oldValue {
        for continuation in followers.values {
          continuation.yield(value)
        }
      }
    }
  }

  @ObservationIgnored private var followers: [Int: AsyncStream<Value>.Continuation] = [:]
  @ObservationIgnored private var nextFollower = 0

  /// A value starting at `initial`.
  public init(_ initial: Value) {
    value = initial
  }

  /// The current value, then each change; a slow follower sees only the latest.
  public func updates() -> AsyncStream<Value> {
    let (stream, continuation) = AsyncStream.makeStream(
      of: Value.self, bufferingPolicy: .bufferingNewest(1))
    let follower = nextFollower
    nextFollower += 1
    followers[follower] = continuation
    continuation.onTermination = { [weak self] _ in
      Task { @MainActor in
        self?.followers[follower] = nil
      }
    }
    continuation.yield(value)
    return stream
  }
}

/// Tasks started for one owner, all cancelled together, as a coroutine scope's are.
@MainActor
final class TaskSet {
  private var running: [Int: Task<Void, Never>] = [:]
  private var nextTask = 0
  private var cancelled = false

  /// Start work on the main actor; once cancelled, new work starts cancelled and does not run.
  @discardableResult
  func launch(_ work: @escaping @MainActor () async -> Void) -> Task<Void, Never> {
    if cancelled {
      let task = Task<Void, Never> {}
      task.cancel()
      return task
    } else {
      let taskId = nextTask
      nextTask += 1
      let task = Task { @MainActor [weak self] in
        await work()
        self?.running[taskId] = nil
      }
      running[taskId] = task
      return task
    }
  }

  /// Cancel every task started here, and any started later.
  func cancelAll() {
    cancelled = true
    for task in running.values {
      task.cancel()
    }
    running = [:]
  }
}

/// The two sides of a race between some work and a timer; the first to finish wins.
@MainActor
private final class Race {
  private var continuation: CheckedContinuation<Void, any Error>?
  private var work: Task<Void, Never>?
  private var timer: Task<Void, Never>?

  /// Start both sides and wait for the first to finish.
  func run(
    milliseconds: Int64,
    clock: any SyncClock,
    operation: @escaping @MainActor () async throws -> Void
  ) async throws {
    try await withCheckedThrowingContinuation {
      (continuation: CheckedContinuation<Void, any Error>) in
      // cancelled before the race began, so the cancellation handler found nothing to end
      if Task.isCancelled {
        continuation.resume(throwing: CancellationError())
      } else {
        self.continuation = continuation
        work = Task { @MainActor in
          do {
            try await operation()
            self.finish(.success(()))
          } catch {
            self.finish(.failure(error))
          }
        }
        timer = Task { @MainActor in
          if (try? await clock.sleep(milliseconds: milliseconds)) != nil {
            self.finish(.success(()))
          }
        }
      }
    }
  }

  /// End the race with `result`, unless it has ended already.
  func finish(_ result: Result<Void, any Error>) {
    continuation?.resume(with: result)
    continuation = nil
    work?.cancel()
    timer?.cancel()
  }
}

/// Wait until the network is back, or, with one already, until `milliseconds` pass; at most that
/// long either way.
@MainActor
func waitToRetry(online: WatchedValue<Bool>, milliseconds: Int64, clock: any SyncClock) async throws
{
  if online.value {
    try await clock.sleep(milliseconds: milliseconds)
  } else {
    try await untilTimeout(milliseconds: milliseconds, clock: clock) {
      for await available in online.updates() where available {
        break
      }
    }
  }
}

/// Run `operation` until it finishes or `milliseconds` pass, whichever is first; its error is thrown.
///
/// Unlike a task group, this does not wait for an operation that ignores cancellation.
@MainActor
func untilTimeout(
  milliseconds: Int64,
  clock: any SyncClock,
  _ operation: @escaping @MainActor () async throws -> Void
) async throws {
  let race = Race()
  try await withTaskCancellationHandler {
    try await race.run(milliseconds: milliseconds, clock: clock, operation: operation)
  } onCancel: {
    Task { @MainActor in
      race.finish(.failure(CancellationError()))
    }
  }
}
