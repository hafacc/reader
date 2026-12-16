import Foundation
import Synchronization

extension Sequence {
  /// The elements ordered by `areInIncreasingOrder`, equal ones kept in their given order, as
  /// Kotlin's `sortedWith` keeps them.
  func stableSorted(by areInIncreasingOrder: (Element, Element) -> Bool) -> [Element] {
    enumerated()
      .sorted { first, second in
        if areInIncreasingOrder(first.element, second.element) {
          true
        } else if areInIncreasingOrder(second.element, first.element) {
          false
        } else {
          first.offset < second.offset
        }
      }
      .map { item in item.element }
  }

  /// The elements ordered by a comparison giving a negative, zero or positive number, equal ones
  /// kept in their given order, as Kotlin's `sortedWith` orders them.
  func sortedWith(_ compare: (Element, Element) -> Int) -> [Element] {
    stableSorted { first, second in compare(first, second) < 0 }
  }
}

extension String {
  /// Its length in UTF-16 code units, as Kotlin counts a string's length.
  var utf16Length: Int { utf16.count }

  /// Its first `count` UTF-16 code units, as Kotlin's `take` cuts a string.
  func prefixUTF16(_ count: Int) -> String {
    if utf16.count <= count {
      self
    } else {
      String(decoding: Array(utf16.prefix(count)), as: UTF16.self)
    }
  }
}

/// The order of two strings by their UTF-16 code units, as Kotlin's `compareTo` gives it.
func compareCodeUnits(_ first: String, _ second: String) -> Int {
  var firstUnits = first.utf16.makeIterator()
  var secondUnits = second.utf16.makeIterator()
  while true {
    switch (firstUnits.next(), secondUnits.next()) {
    case (nil, nil): return 0
    case (nil, _): return -1
    case (_, nil): return 1
    case (let firstUnit?, let secondUnit?):
      if firstUnit != secondUnit {
        return Int(firstUnit) - Int(secondUnit)
      }
    }
  }
}

/// The order of two names in the device's language, as a default `Collator` gives it.
func compareCollated(_ first: String, _ second: String) -> Int {
  switch first.compare(second, locale: Locale.current) {
  case .orderedAscending: -1
  case .orderedDescending: 1
  case .orderedSame: 0
  }
}

/// Something that happens once, which any number of tasks can wait for, like Kotlin's
/// `CompletableDeferred<Unit>`.
public final class Completion: Sendable {
  private let state = Mutex<(done: Bool, waiters: [CheckedContinuation<Void, Never>])>(
    (false, []))

  /// A completion that has not happened yet.
  public init() {}

  /// Whether it has happened.
  public var isCompleted: Bool {
    state.withLock { current in current.done }
  }

  /// Mark it as happened and wake every waiter; returns false when it already had.
  @discardableResult
  public func complete() -> Bool {
    let (changed, waiters) = state.withLock { current in
      if current.done {
        return (false, [CheckedContinuation<Void, Never>]())
      } else {
        current.done = true
        let woken = current.waiters
        current.waiters = []
        return (true, woken)
      }
    }
    for waiter in waiters {
      waiter.resume()
    }
    return changed
  }

  /// Wait until it has happened.
  public func wait() async {
    await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
      let ready = state.withLock { current in
        if current.done {
          return true
        } else {
          current.waiters.append(continuation)
          return false
        }
      }
      if ready {
        continuation.resume()
      }
    }
  }
}

/// A limit on how many tasks run a piece of work at once, like Kotlin's `Semaphore`.
final class AsyncSemaphore: Sendable {
  private let state: Mutex<(free: Int, waiters: [CheckedContinuation<Void, Never>])>

  /// A semaphore letting `permits` tasks through at once.
  init(permits: Int) {
    state = Mutex((permits, []))
  }

  /// Wait for a permit.
  func acquire() async {
    await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
      let granted = state.withLock { current in
        if current.free > 0 {
          current.free -= 1
          return true
        } else {
          current.waiters.append(continuation)
          return false
        }
      }
      if granted {
        continuation.resume()
      }
    }
  }

  /// Give a permit back, handing it to the longest waiter if there is one.
  func release() {
    let next = state.withLock { current in
      if current.waiters.isEmpty {
        current.free += 1
        return CheckedContinuation<Void, Never>?.none
      } else {
        return current.waiters.removeFirst()
      }
    }
    next?.resume()
  }

  /// Run `work` holding a permit.
  func withPermit<Result: Sendable>(_ work: () async throws -> Result) async rethrows -> Result {
    await acquire()
    defer { release() }
    return try await work()
  }
}
