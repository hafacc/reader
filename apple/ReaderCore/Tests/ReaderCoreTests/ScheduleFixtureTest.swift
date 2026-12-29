import Foundation
import Testing

@testable import ReaderCore

private let relativeTolerance = 1e-9
private let absoluteTolerance = 1e-12
private let intervalToleranceMs = 1000.0

private func numbers(_ value: Any?) -> [Double]? {
  (value as? [Any])?.map { item in (item as? NSNumber)?.doubleValue ?? .nan }
}

private func times(_ value: Any?) -> [Int64] {
  items(value).map { item in Int64((item as? NSNumber)?.doubleValue ?? 0) }
}

private func long(_ value: Any?) -> Int64 {
  Int64((value as? NSNumber)?.doubleValue ?? 0)
}

private func pattern(_ value: Any?) -> PostingPattern? {
  if let fields = value as? [String: Any] {
    return PostingPattern(
      hourOfDay: numbers(fields["hourOfDay"]) ?? [], dayOfWeek: numbers(fields["dayOfWeek"]) ?? [],
      dayOfMonth: numbers(fields["dayOfMonth"]) ?? [])
  } else {
    return nil
  }
}

private func model(_ value: Any?) -> FeedModel {
  let fields = members(value)
  return FeedModel(
    alpha: number(fields, "alpha"), beta: number(fields, "beta"),
    capacity: Int(number(fields, "capacity")), pattern: pattern(fields["pattern"]))
}

private func json(_ pattern: PostingPattern?) -> Any {
  if let pattern {
    [
      "hourOfDay": pattern.hourOfDay, "dayOfWeek": pattern.dayOfWeek,
      "dayOfMonth": pattern.dayOfMonth,
    ]
  } else {
    NSNull()
  }
}

private func json(_ model: FeedModel) -> Any {
  var fields: [String: Any] = [
    "alpha": model.alpha, "beta": model.beta, "capacity": model.capacity,
  ]
  if let pattern = model.pattern {
    fields["pattern"] = json(pattern)
  }
  return fields
}

/// One fed in to `planRefresh`, with its id.
private struct PlanFeed {
  let id: String
  let schedule: FeedSchedule
}

private func planFeeds(_ input: [String: Any]) -> [PlanFeed] {
  items(input["feeds"]).map { item in
    let fields = members(item)
    return PlanFeed(
      id: text(fields, "id"),
      schedule: FeedSchedule(
        model: model(fields["model"]), nextFetch: long(fields["nextFetch"]),
        lastChecked: long(fields["lastChecked"]), failures: Int(number(fields, "failures"))))
  }
}

private func isBoolean(_ value: Any) -> Bool {
  if let number = value as? NSNumber {
    CFGetTypeID(number) == CFBooleanGetTypeID()
  } else {
    false
  }
}

private func asDouble(_ value: Any) -> Double? {
  switch value {
  case let number as Double: number
  case let number as Int: Double(number)
  case let number as Int64: Double(number)
  case let number as NSNumber: number.doubleValue
  default: nil
  }
}

private func numbersMatch(_ expected: Double, _ actual: Double, _ absolute: Double) -> Bool {
  abs(expected - actual)
    <= max(absolute, relativeTolerance * max(abs(expected), abs(actual)))
}

/// Where `actual` differs from `expected`, or nil when they match.
private func difference(_ expected: Any, _ actual: Any, _ path: String, _ absolute: Double)
  -> String?
{
  if let wanted = expected as? [String: Any], let got = actual as? [String: Any] {
    if Set(wanted.keys) != Set(got.keys) {
      return "\(path): keys \(wanted.keys.sorted()) != \(got.keys.sorted())"
    } else {
      return wanted.keys.sorted().lazy.compactMap { key in
        difference(wanted[key] as Any, got[key] as Any, "\(path).\(key)", absolute)
      }.first
    }
  } else if let wanted = expected as? [Any], let got = actual as? [Any] {
    if wanted.count != got.count {
      return "\(path): length \(wanted.count) != \(got.count)"
    } else {
      return wanted.indices.lazy.compactMap { index in
        difference(wanted[index], got[index], "\(path)[\(index)]", absolute)
      }.first
    }
  } else if let wanted = expected as? String {
    return actual as? String == wanted ? nil : "\(path): \(wanted) != \(actual)"
  } else if expected is NSNull {
    return actual is NSNull ? nil : "\(path): null != \(actual)"
  } else if isBoolean(expected) {
    return (expected as? Bool) == (actual as? Bool) ? nil : "\(path): \(expected) != \(actual)"
  } else if let wanted = asDouble(expected), let got = asDouble(actual) {
    return numbersMatch(wanted, got, absolute) ? nil : "\(path): \(wanted) != \(got)"
  } else {
    return "\(path): \(expected) != \(actual)"
  }
}

/// Every case of `shared/fixtures/schedule.json`, which the TypeScript schedule produced.
struct ScheduleFixtureTest {
  private func compute(_ section: String, _ input: [String: Any]) -> Any? {
    switch section {
    case "bins":
      let time = long(input["timeMs"])
      return [
        "hourOfDay": hourOfDay(time), "dayOfWeek": dayOfWeek(time), "dayOfMonth": dayOfMonth(time),
      ]
    case "expectedActivity":
      return expectedActivity(
        model(input["model"]), fromMs: long(input["fromMs"]), toMs: long(input["toMs"]))
    case "newProbability":
      return newProbability(
        model(input["model"]), lastCheckedMs: long(input["lastCheckedMs"]),
        nowMs: long(input["nowMs"]))
    case "missProbability":
      return missProbability(
        model(input["model"]), days: number(input, "days"),
        capacity: Int(number(input, "capacity")))
    case "chooseInterval":
      return chooseInterval(model(input["model"]), nowMs: long(input["nowMs"]))
    case "planRefresh":
      let plan = planRefresh(planFeeds(input), nowMs: long(input["nowMs"])) { feed in feed.schedule
      }
      return [
        "ordered": plan.ordered.map(\.id), "probabilities": plan.probabilities,
        "foreground": plan.foreground,
      ]
    case "wakeBatch":
      return wakeBatch(planFeeds(input), nowMs: long(input["nowMs"])) { feed in feed.schedule }
        .map(\.id)
    case "hintFromHeaders":
      var headers: [String: String] = [:]
      for (name, value) in members(input["headers"]) {
        headers[name.lowercased()] = value as? String ?? "\(value)"
      }
      return hintFromHeaders({ name in headers[name.lowercased()] }, nowMs: long(input["nowMs"]))
    case "retryInterval":
      return retryInterval(Int(number(input, "failures")))
    case "observe":
      return json(
        observe(
          model(input["model"]), newItems: Int(number(input, "newItems")),
          fromMs: long(input["fromMs"]), toMs: long(input["toMs"]),
          windowSize: Int(number(input, "windowSize"))))
    case "observeWindow":
      return json(observeWindow(model(input["model"]), published: times(input["published"])))
    case "updatePattern":
      return json(
        updatePattern(
          pattern(input["pattern"]), published: times(input["published"]),
          elapsedMs: long(input["elapsedMs"])))
    case "learnPattern":
      return json(learnPattern(model(input["model"]), published: times(input["published"])))
    case "patternFactors":
      let factors = patternFactors(model(input["model"]))
      return [
        "hourOfDay": factors.hourOfDay, "dayOfWeek": factors.dayOfWeek,
        "dayOfMonth": factors.dayOfMonth,
      ]
    default:
      return nil
    }
  }

  @Test("every case matches the TypeScript")
  func everyCaseMatchesTheTypeScript() throws {
    let root = members(try fixtureJSON("schedule.json"))
    #expect(number(root, "version") == 1)
    // The app asks for its refresh its own way (nextRefreshAt).
    let sections = members(root["sections"]).filter { section in section.key != "nextWakeAt" }
    #expect(!sections.isEmpty)
    var failures: [String] = []
    var count = 0
    for (section, cases) in sections.sorted(by: { first, second in first.key < second.key }) {
      for (index, value) in items(cases).enumerated() {
        count += 1
        let fields = members(value)
        let path = "\(section)[\(index)]"
        if let actual = compute(section, members(fields["input"])) {
          let absolute = section == "chooseInterval" ? intervalToleranceMs : absoluteTolerance
          if let found = difference(fields["output"] as Any, actual, path, absolute) {
            failures.append(found)
          }
        } else {
          failures.append("\(path): unknown section")
        }
      }
    }
    #expect(count > 0)
    #expect(failures == [], "\(failures.count) of \(count) cases differ")
  }
}
