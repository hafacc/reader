import Foundation

/// Time a fetch gets, in milliseconds, unless a refresh is waiting for it.
public let fetchTimeoutMs: Int64 = 20_000

/// Reads an address over the network.
public protocol FeedFetcher: Sendable {
  /// Fetch `url`, sending `etag` and `lastModified` so an unchanged answer is a 304, giving up
  /// after `timeoutMs`.
  func fetch(_ url: String, etag: String, lastModified: String, timeoutMs: Int64) async
    -> FetchOutcome
}

extension FeedFetcher {
  /// Fetch with the usual time allowed.
  public func fetch(_ url: String, etag: String, lastModified: String) async -> FetchOutcome {
    await fetch(url, etag: etag, lastModified: lastModified, timeoutMs: fetchTimeoutMs)
  }
}

/// A ``FeedFetcher`` that runs a function, for fakes and adapters.
public struct FunctionFeedFetcher: FeedFetcher {
  private let function: @Sendable (String, String, String, Int64) async -> FetchOutcome

  /// A fetcher calling `function` with the address, validators and time limit.
  public init(_ function: @escaping @Sendable (String, String, String, Int64) async -> FetchOutcome)
  {
    self.function = function
  }

  /// Call the function.
  public func fetch(_ url: String, etag: String, lastModified: String, timeoutMs: Int64) async
    -> FetchOutcome
  {
    await function(url, etag, lastModified, timeoutMs)
  }
}

/// Sent as the browser the web app's extension fetches through would, since some sites (Reddit,
/// sites behind Cloudflare) refuse unknown clients.
public let userAgent =
  "Mozilla/5.0 (Linux; Android 15) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/141.0.0.0 "
  + "Mobile Safari/537.36"

/// Largest answer read, in bytes.
public let maxBodyBytes: Int64 = 10 * 1024 * 1024

/// Whether a request can carry a header value: printable ASCII and tabs only, as OkHttp allows.
private func isSendable(_ value: String) -> Bool {
  value.unicodeScalars.allSatisfy { scalar in
    scalar == "\t" || (0x20...0x7E).contains(scalar.value)
  }
}

/// Follows a redirect off https at its https address, so no plain http request is ever sent.
private final class RedirectUpgrader: NSObject, URLSessionTaskDelegate {
  func urlSession(
    _ session: URLSession, task: URLSessionTask,
    willPerformHTTPRedirection response: HTTPURLResponse,
    newRequest request: URLRequest
  ) async -> URLRequest? {
    if let target = request.url, let parsed = HttpUrl(target.absoluteString), !parsed.isHttps {
      if let upgraded = URL(string: upgradedUrl(parsed).description) {
        var secure = request
        secure.url = upgraded
        return secure
      } else {
        return nil
      }
    } else {
      return request
    }
  }
}

/// The outcome of reading one answer.
private enum Reading {
  case answer(FetchOutcome)
  case timedOut
}

/// A ``FeedFetcher`` over `URLSession`; a failed request has status zero, and an answer over
/// ``maxBodyBytes`` has no text. Plain http addresses are refused unless `httpsOnly` is off,
/// which only tests against a local server do. A redirect from https to plain http is followed at
/// its https address instead, as the web's extension does, so no plain http request is ever sent.
public final class HttpFeedFetcher: FeedFetcher {
  private let session: URLSession
  private let httpsOnly: Bool

  /// A fetcher with its own session made from `configuration`.
  public init(configuration: URLSessionConfiguration = .ephemeral, httpsOnly: Bool = true) {
    let copied = configuration.copy() as? URLSessionConfiguration ?? .ephemeral
    // Each call's own deadline is its only limit, as the extension's fetch has.
    copied.timeoutIntervalForRequest = Double(fetchTimeoutMs) / 1000
    copied.timeoutIntervalForResource = 7 * 24 * 60 * 60
    copied.httpShouldSetCookies = false
    copied.urlCache = nil
    copied.requestCachePolicy = .reloadIgnoringLocalCacheData
    session = URLSession(
      configuration: copied, delegate: httpsOnly ? RedirectUpgrader() : nil, delegateQueue: nil)
    self.httpsOnly = httpsOnly
  }

  deinit {
    session.finishTasksAndInvalidate()
  }

  /// Fetch `url` over https, within `timeoutMs`.
  public func fetch(_ url: String, etag: String, lastModified: String, timeoutMs: Int64) async
    -> FetchOutcome
  {
    if let address = HttpUrl(url), let target = URL(string: address.description) {
      if httpsOnly && !address.isHttps {
        return FetchOutcome(status: 0, insecure: true)
      } else {
        return await fetch(target, etag: etag, lastModified: lastModified, timeoutMs: timeoutMs)
      }
    } else {
      return FetchOutcome(status: 0)
    }
  }

  /// Fetch `target`, within `timeoutMs`.
  private func fetch(_ target: URL, etag: String, lastModified: String, timeoutMs: Int64) async
    -> FetchOutcome
  {
    var request = URLRequest(url: target)
    request.timeoutInterval = max(0.001, Double(timeoutMs) / 1000)
    request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
    request.setValue("*/*", forHTTPHeaderField: "Accept")
    // A stored validator a request cannot carry (such as non-ASCII text) is left out, so the fetch
    // is simply unconditional.
    if !etag.isEmpty && isSendable(etag) {
      request.setValue(etag, forHTTPHeaderField: "If-None-Match")
    }
    if !lastModified.isEmpty && isSendable(lastModified) {
      request.setValue(lastModified, forHTTPHeaderField: "If-Modified-Since")
    }
    let session = self.session
    let prepared = request
    let reading = await withTaskGroup(of: Reading?.self) { group in
      group.addTask {
        do {
          return .answer(try await HttpFeedFetcher.read(session, prepared))
        } catch let error as URLError where error.code == .timedOut {
          return .timedOut
        } catch {
          return Task.isCancelled ? nil : .answer(FetchOutcome(status: 0))
        }
      }
      group.addTask {
        try? await Task.sleep(for: .milliseconds(timeoutMs))
        return Task.isCancelled ? nil : .timedOut
      }
      let first = await group.first { result in result != nil } ?? nil
      group.cancelAll()
      return first ?? .answer(FetchOutcome(status: 0))
    }
    switch reading {
    case .answer(let outcome): return outcome
    case .timedOut: return FetchOutcome(status: 0, timedOut: true)
    }
  }

  /// What an answer says; a body over the limit is left unread, so it counts as no readable feed.
  private static func read(_ session: URLSession, _ request: URLRequest) async throws
    -> FetchOutcome
  {
    let (bytes, response) = try await session.bytes(for: request)
    if let http = response as? HTTPURLResponse {
      return try await read(bytes, http)
    } else {
      bytes.task.cancel()
      return FetchOutcome(status: 0)
    }
  }

  /// What `http`'s answer says, read from `bytes`.
  private static func read(_ bytes: URLSession.AsyncBytes, _ http: HTTPURLResponse) async throws
    -> FetchOutcome
  {
    func header(_ name: String) -> String? {
      http.value(forHTTPHeaderField: name)
    }
    var text = ""
    if http.statusCode == 200 {
      if http.expectedContentLength > maxBodyBytes {
        bytes.task.cancel()
      } else {
        var body: [UInt8] = []
        var tooLarge = false
        for try await byte in bytes {
          if body.count >= maxBodyBytes {
            tooLarge = true
            break
          }
          body.append(byte)
        }
        if tooLarge {
          bytes.task.cancel()
        } else {
          text = decodeBody(body, contentType: header("Content-Type") ?? "")
        }
      }
    } else {
      bytes.task.cancel()
    }
    return FetchOutcome(
      status: http.statusCode,
      text: text,
      etag: header("ETag") ?? "",
      lastModified: header("Last-Modified") ?? "",
      hint: hintFromHeaders(header),
      url: http.url.flatMap { found in HttpUrl(found.absoluteString)?.description } ?? ""
    )
  }
}

/// What one check of a feed found.
public struct CheckResult: Sendable, Hashable {
  /// The schedule after the check.
  public var schedule: FeedSchedule
  /// The feed's contents, when they changed since the last check.
  public var pulled: ParsedFeed?
  /// Whether it overlaps the check before too little (see ``overlapShare``), so articles may have
  /// been missed.
  public var gap: Bool

  /// A result.
  public init(schedule: FeedSchedule, pulled: ParsedFeed?, gap: Bool = false) {
    self.schedule = schedule
    self.pulled = pulled
    self.gap = gap
  }
}

/// Share of the items two checks in a row could both show, below which they overlap too little and
/// the next check comes sooner.
public let overlapShare = 0.5

/// Longest wait, in milliseconds, after a changed check that overlaps the one before it too
/// little: the shortest wait when nothing is left of it, half the time between the two when under
/// ``overlapShare`` is; nil for no limit. Compared with the shorter of the two lists, so a feed
/// that only shows fewer items is left alone.
private func overlapLimit(_ schedule: FeedSchedule, _ parsed: ParsedFeed, _ now: Int64) -> Int64? {
  let before = Set(schedule.guids)
  let shown = Set(parsed.entries.map(\.guid))
  let comparable = min(before.count, shown.count)
  let kept = shown.intersection(before).count
  if comparable == 0 || Double(kept) >= Double(comparable) * overlapShare {
    return nil
  } else if kept == 0 {
    return minIntervalMs
  } else {
    return max(minIntervalMs, (now - schedule.lastChecked) / 2)
  }
}

/// Where the time since the last check starts; a first look starts now.
private func lastCheckOr(_ schedule: FeedSchedule, _ now: Int64) -> Int64 {
  schedule.lastChecked == 0 ? now : schedule.lastChecked
}

/// Whether a check found none of the last one's items, of more than one. How much was missed is
/// then unknown, so what the feed was thought to do was wrong or is out of date.
private func lostTrack(_ schedule: FeedSchedule, _ parsed: ParsedFeed) -> Bool {
  let known = Set(schedule.guids)
  return known.count > 1 && parsed.entries.count > 1
    && !parsed.entries.contains { entry in known.contains(entry.guid) }
}

/// The feed's model after a changed check, begun again on a first look and when track was lost.
private func learn(_ schedule: FeedSchedule, _ parsed: ParsedFeed, _ now: Int64) -> FeedModel {
  if schedule.lastChecked == 0 || lostTrack(schedule, parsed) {
    let published = parsed.entries.map(\.published)
    return learnPattern(observeWindow(prior, published: published), published: published)
  } else {
    let known = Set(schedule.guids)
    let added = parsed.entries.filter { entry in !known.contains(entry.guid) }
    let observed = observe(
      schedule.model, newItems: added.count, fromMs: lastCheckOr(schedule, now), toMs: now,
      windowSize: parsed.entries.count)
    return learnPattern(observed, published: added.map(\.published))
  }
}

private func succeeded(_ schedule: FeedSchedule, _ now: Int64, _ model: FeedModel, _ hint: Int64)
  -> FeedSchedule
{
  var updated = schedule
  updated.model = model
  updated.lastChecked = now
  updated.nextFetch = now + max(Int64(chooseInterval(model, nowMs: now)), hint)
  updated.failures = 0
  updated.problem = ""
  return updated
}

private func failed(_ schedule: FeedSchedule, _ now: Int64, _ problem: FeedProblem, _ hint: Int64)
  -> FeedSchedule
{
  var updated = schedule
  updated.failures = schedule.failures + 1
  updated.nextFetch = now + max(retryInterval(schedule.failures), hint)
  updated.problem = problem.code
  return updated
}

private func quiet(_ schedule: FeedSchedule, _ now: Int64, _ outcome: FetchOutcome)
  -> FeedSchedule
{
  succeeded(
    schedule, now,
    observe(
      schedule.model, newItems: 0, fromMs: lastCheckOr(schedule, now), toMs: now, windowSize: 0),
    outcome.hint)
}

private func feedDetails(_ parsed: ParsedFeed) -> String {
  [parsed.title, parsed.siteUrl, parsed.iconUrl].joined(separator: "\n")
}

private func changed(
  _ schedule: FeedSchedule, _ outcome: FetchOutcome, _ parsed: ParsedFeed, _ now: Int64,
  _ hash: String
) -> CheckResult {
  let known = Set(schedule.guids)
  let details = feedDetails(parsed)
  let added = parsed.entries.count { entry in !known.contains(entry.guid) }
  let news = schedule.hash.isEmpty || details != schedule.details || added > 0
  var updated = succeeded(schedule, now, learn(schedule, parsed, now), outcome.hint)
  let limit = overlapLimit(schedule, parsed, now)
  if let limit {
    updated.nextFetch = min(updated.nextFetch, now + max(limit, outcome.hint))
  }
  updated.hash = hash
  updated.etag = outcome.etag
  updated.lastModified = outcome.lastModified
  updated.guids = parsed.entries.map(\.guid)
  updated.details = details
  return CheckResult(schedule: updated, pulled: news ? parsed : nil, gap: limit != nil)
}

/// Fold one fetch of a feed into its schedule.
///
/// A 304 or an unchanged body adds a quiet check and keeps the answer's validators. A changed body
/// is parsed against the address it came from, its new items are counted, and it is handed on
/// only when it has a new item, new details, or the feed was reset. Anything else is a failure,
/// retried after the longer of the doubling backoff and the site's requested wait.
public func checkOutcome(_ schedule: FeedSchedule, url: String, outcome: FetchOutcome, now: Int64)
  -> CheckResult
{
  if outcome.status == 304 {
    return CheckResult(schedule: quiet(schedule, now, outcome), pulled: nil)
  } else if outcome.status == 200 {
    let hash = sha256Hex(outcome.text)
    if hash == schedule.hash {
      var unchanged = quiet(schedule, now, outcome)
      unchanged.etag = outcome.etag
      unchanged.lastModified = outcome.lastModified
      return CheckResult(schedule: unchanged, pulled: nil)
    } else {
      // Any failure to parse counts as an unreadable feed, as on the web, rather than leaving the
      // feed due unseen.
      if let parsed = try? parseFeed(
        outcome.text, feedUrl: outcome.url.isEmpty ? url : outcome.url)
      {
        return changed(schedule, outcome, parsed, now, hash)
      } else {
        return CheckResult(
          schedule: failed(schedule, now, .unreadable, outcome.hint), pulled: nil)
      }
    }
  } else {
    let problem: FeedProblem =
      if outcome.insecure {
        .notHttps
      } else if outcome.status == 0 {
        .noAnswer
      } else {
        .status(outcome.status)
      }
    return CheckResult(schedule: failed(schedule, now, problem, outcome.hint), pulled: nil)
  }
}

/// Whether a check of a feed on `schedule` came so late that articles were probably missed: more
/// than ``overdueMs`` after the feed was due, leaving a gap since the check before. One that fell
/// due by `offlineAt`, when the device was last seen without a network, does not count.
public func wasDelayed(
  _ schedule: FeedSchedule, _ result: CheckResult, checkedAt: Int64, offlineAt: Int64
) -> Bool {
  result.gap && schedule.nextFetch > offlineAt && checkedAt - schedule.nextFetch > overdueMs
}

/// Failures in a row before a feed shows as failing.
public let failuresShown = 2

/// The problem shown for a feed: only after ``failuresShown`` failures in a row.
public func shownProblem(_ schedule: FeedSchedule) -> String {
  schedule.failures >= failuresShown ? schedule.problem : ""
}
