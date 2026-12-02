import Foundation
import Synchronization

@testable import ReaderCore

/// A JSON object's members, from `fixtureJSON`.
func members(_ value: Any?) -> [String: Any] {
  value as? [String: Any] ?? [:]
}

/// A JSON array's items, from `fixtureJSON`.
func items(_ value: Any?) -> [Any] {
  value as? [Any] ?? []
}

/// A JSON string member's text; empty when missing.
func text(_ object: [String: Any], _ name: String) -> String {
  object[name] as? String ?? ""
}

/// A JSON array member's strings.
func texts(_ object: [String: Any], _ name: String) -> [String] {
  items(object[name]).compactMap { item in item as? String }
}

/// A JSON number member as a double.
func number(_ object: [String: Any], _ name: String) -> Double {
  (object[name] as? NSNumber)?.doubleValue ?? 0
}

/// A JSON boolean member.
func flag(_ object: [String: Any], _ name: String) -> Bool {
  (object[name] as? NSNumber)?.boolValue ?? false
}

/// Milliseconds since the epoch of an ISO 8601 time with a zone.
func millis(_ iso: String) -> Int64 {
  let formatter = ISO8601DateFormatter()
  formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
  let date =
    formatter.date(from: iso) ?? ISO8601DateFormatter().date(from: iso)
    ?? Date(timeIntervalSince1970: 0)
  return Int64((date.timeIntervalSince1970 * 1000).rounded())
}

/// Milliseconds since the epoch of a UTC date and hour.
func utc(_ year: Int, _ month: Int, _ date: Int, _ hours: Int = 0) -> Int64 {
  daysFromCivil(Int64(year), Int64(month), Int64(date)) * 86_400_000 + Int64(hours) * 3_600_000
}

/// Answers by address; anything unknown does not answer.
final class FakeFetcher: FeedFetcher {
  private struct State {
    var answers: [String: FetchOutcome] = [:]
    var requests: [String] = []
  }

  private let state = Mutex(State())

  /// Answer `url` with `outcome`.
  func answer(_ url: String, _ outcome: FetchOutcome) {
    state.withLock { current in current.answers[url] = outcome }
  }

  /// The addresses fetched, in order.
  var requests: [String] { state.withLock { current in current.requests } }

  func fetch(_ url: String, etag: String, lastModified: String, timeoutMs: Int64) async
    -> FetchOutcome
  {
    state.withLock { current in
      current.requests.append(url)
      return current.answers[url] ?? HttpUrl(url).flatMap { parsed in
        current.answers[parsed.description]
      } ?? FetchOutcome(status: 0)
    }
  }
}
