import Foundation
import Synchronization

@testable import ReaderCore

/// A canned answer from ``StubProtocol``.
struct StubAnswer: Sendable {
  var status = 200
  var headers: [String: String] = [:]
  var body: [UInt8] = []

  /// An answer with `text` as its body.
  static func text(_ text: String, status: Int = 200) -> StubAnswer {
    StubAnswer(status: status, body: Array(text.utf8))
  }

  /// A redirect to `location`.
  static func redirect(_ location: String, status: Int = 302) -> StubAnswer {
    StubAnswer(status: status, headers: ["Location": location])
  }
}

/// Answers requests from queues kept per host, standing in for a server, and records every
/// request; a host with nothing queued cannot be reached. Each test uses its own hosts, so tests
/// can run at once.
final class StubProtocol: URLProtocol, @unchecked Sendable {
  private struct State {
    var answers: [String: [StubAnswer]] = [:]
    var requests: [String: [URLRequest]] = [:]
  }

  private static let state = Mutex(State())

  /// Queue `answer` for the next request to `host`.
  static func enqueue(_ host: String, _ answer: StubAnswer) {
    state.withLock { current in current.answers[host, default: []].append(answer) }
  }

  /// The requests `host` has received, in order.
  static func requests(_ host: String) -> [URLRequest] {
    state.withLock { current in current.requests[host] ?? [] }
  }

  /// A session configuration that sends every request here.
  static var configuration: URLSessionConfiguration {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [StubProtocol.self]
    return configuration
  }

  override class func canInit(with request: URLRequest) -> Bool { true }

  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

  override func startLoading() {
    guard let url = request.url, let host = url.host else {
      client?.urlProtocol(self, didFailWithError: URLError(.badURL))
      return
    }
    let request = self.request
    let answer = Self.state.withLock { current -> StubAnswer? in
      current.requests[host, default: []].append(request)
      if current.answers[host]?.isEmpty ?? true {
        return nil
      } else {
        return current.answers[host]?.removeFirst()
      }
    }
    guard let answer,
      let response = HTTPURLResponse(
        url: url, statusCode: answer.status, httpVersion: "HTTP/1.1",
        headerFields: answer.headers.merging(["Content-Length": "\(answer.body.count)"]) {
          first, _ in first
        })
    else {
      client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost))
      return
    }
    if (300..<400).contains(answer.status), let location = answer.headers["Location"],
      let target = URL(string: location, relativeTo: url)?.absoluteURL
    {
      var next = request
      next.url = target
      client?.urlProtocol(self, wasRedirectedTo: next, redirectResponse: response)
    } else {
      client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
      client?.urlProtocol(self, didLoad: Data(answer.body))
      client?.urlProtocolDidFinishLoading(self)
    }
  }

  override func stopLoading() {}
}
