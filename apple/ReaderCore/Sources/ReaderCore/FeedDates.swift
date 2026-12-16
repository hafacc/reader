import Foundation

private let zoneOffsets = [
  "CET": "+0100",
  "CEST": "+0200",
  "EET": "+0200",
  "EEST": "+0300",
  "WET": "+0000",
  "WEST": "+0100",
  "BST": "+0100",
  "MSK": "+0300",
  "JST": "+0900",
  "KST": "+0900",
  "AEST": "+1000",
  "AEDT": "+1100",
  "NZST": "+1200",
  "NZDT": "+1300",
  "HST": "-1000",
  "AKST": "-0900",
  "AKDT": "-0800",
]
private let zonePattern = Pattern("[ \\t\\n\\u000B\\f\\r]([A-Z]{3,4})[ \\t\\n\\u000B\\f\\r]*$")

// Zone words a browser's date parser knows by itself, in minutes east of UTC.
private let knownZones = [
  "ut": 0,
  "utc": 0,
  "gmt": 0,
  "z": 0,
  "est": -300,
  "edt": -240,
  "cst": -360,
  "cdt": -300,
  "mst": -420,
  "mdt": -360,
  "pst": -480,
  "pdt": -420,
]
private let months = [
  "jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec",
]
private let days = ["mon", "tue", "wed", "thu", "fri", "sat", "sun"]
private let isoPattern = Pattern(
  "^([+-][0-9]{6}|[0-9]{4})(?:-([0-9]{2})(?:-([0-9]{2}))?)?"
    + "(?:([Tt ])([0-9]{2}):([0-9]{2})(?::([0-9]{2})(?:[.,]([0-9]+))?)?)?"
    + "[ \\t\\n\\u000B\\f\\r]*(Z|z|[+-][0-9]{2}(?::?[0-9]{2})?)?$")
private let millisPerMinute: Int64 = 60_000
private let firstCenturyYear = 50

/// A date or time that cannot be: a field out of range, or past what milliseconds can hold.
private struct InvalidDate: Error {}

/// Milliseconds since the epoch for a feed date, or zero when it cannot be read.
///
/// Reads what a browser's `Date.parse` reads in feeds: ISO 8601 and RFC 822 forms and the looser
/// English forms, after common time zone names are turned into offsets. A date with a time but no
/// zone is taken in `zone`; an ISO date with no time is taken as UTC.
public func parseFeedDate(_ value: String, zone: TimeZone = .current) -> Int64 {
  let zoneName = zonePattern.firstMatch(in: value)?.group(1) ?? ""
  let offset = zoneOffsets[zoneName]
  let normalized =
    (offset.map { found in zonePattern.replacing(in: value, with: " \(found)") }
    ?? value).trimmingCharacters(in: .whitespacesAndNewlines)
  if normalized.isEmpty {
    return 0
  } else {
    do {
      return try parseIso(normalized, zone) ?? parseLoose(normalized, zone) ?? 0
    } catch {
      return 0
    }
  }
}

private func offsetMinutes(_ text: String) -> Int {
  let sign = text.hasPrefix("-") ? -1 : 1
  let digits = Array(text.dropFirst().replacingOccurrences(of: ":", with: ""))
  let hours = Int(String(digits.prefix(2))) ?? 0
  let minutes = digits.count > 2 ? Int(String(digits.dropFirst(2))) ?? 0 : 0
  return sign * (hours * 60 + minutes)
}

/// A date and time of day with no zone, checked as Java's `LocalDateTime.of` checks it.
private struct LocalDateTime {
  let year: Int64
  let month: Int64
  let day: Int64
  let hour: Int64
  let minute: Int64
  let second: Int64
  let nanos: Int64

  init(
    _ year: Int64, _ month: Int64, _ day: Int64, _ hour: Int64, _ minute: Int64,
    _ second: Int64, _ nanos: Int64
  ) throws {
    guard (-999_999_999...999_999_999).contains(year), (1...12).contains(month),
      (1...daysInMonth(year, month)).contains(day), (0...23).contains(hour),
      (0...59).contains(minute), (0...59).contains(second), (0...999_999_999).contains(nanos)
    else {
      throw InvalidDate()
    }
    self.year = year
    self.month = month
    self.day = day
    self.hour = hour
    self.minute = minute
    self.second = second
    self.nanos = nanos
  }

  /// Milliseconds since the epoch were this time in UTC.
  func utcMillis() throws -> Int64 {
    let days = daysFromCivil(year, month, day)
    let seconds = hour * 3600 + minute * 60 + second
    let (dayMillis, dayOverflow) = days.multipliedReportingOverflow(by: 86_400_000)
    let (total, totalOverflow) = dayMillis.addingReportingOverflow(
      seconds * 1000 + nanos / 1_000_000)
    guard !dayOverflow, !totalOverflow else {
      throw InvalidDate()
    }
    return total
  }
}

private func isLeapYear(_ year: Int64) -> Bool {
  year % 4 == 0 && (year % 100 != 0 || year % 400 == 0)
}

private func daysInMonth(_ year: Int64, _ month: Int64) -> Int64 {
  switch month {
  case 2: isLeapYear(year) ? 29 : 28
  case 4, 6, 9, 11: 30
  default: 31
  }
}

/// Days since 1970-01-01 of a date in the proleptic Gregorian calendar.
func daysFromCivil(_ year: Int64, _ month: Int64, _ day: Int64) -> Int64 {
  let shiftedYear = month <= 2 ? year - 1 : year
  let era = (shiftedYear >= 0 ? shiftedYear : shiftedYear - 399) / 400
  let yearOfEra = shiftedYear - era * 400
  let dayOfYear = (153 * ((month + 9) % 12) + 2) / 5 + day - 1
  let dayOfEra = yearOfEra * 365 + yearOfEra / 4 - yearOfEra / 100 + dayOfYear
  return era * 146_097 + dayOfEra - 719_468
}

/// The date, in the proleptic Gregorian calendar, of a count of days since 1970-01-01.
func civilFromDays(_ count: Int64) -> (year: Int64, month: Int64, day: Int64) {
  let shifted = count + 719_468
  let era = (shifted >= 0 ? shifted : shifted - 146_096) / 146_097
  let dayOfEra = shifted - era * 146_097
  let yearOfEra = (dayOfEra - dayOfEra / 1460 + dayOfEra / 36524 - dayOfEra / 146_096) / 365
  let dayOfYear = dayOfEra - (365 * yearOfEra + yearOfEra / 4 - yearOfEra / 100)
  let monthIndex = (5 * dayOfYear + 2) / 153
  let day = dayOfYear - (153 * monthIndex + 2) / 5 + 1
  let month = monthIndex < 10 ? monthIndex + 3 : monthIndex - 9
  let year = yearOfEra + era * 400 + (month <= 2 ? 1 : 0)
  return (year, month, day)
}

/// The seconds `zone` is ahead of UTC at a millisecond instant.
private func zoneOffsetMillis(_ zone: TimeZone, _ instant: Int64) -> Int64 {
  Int64(zone.secondsFromGMT(for: Date(timeIntervalSince1970: Double(instant) / 1000))) * 1000
}

private func toMillis(_ local: LocalDateTime, _ offsetMinutes: Int?, _ zone: TimeZone) throws
  -> Int64
{
  let utc = try local.utcMillis()
  if let offsetMinutes {
    return utc - Int64(offsetMinutes) * millisPerMinute
  } else {
    // As Java's atZone: in an overlap the earlier offset wins, and a time in a gap moves later by
    // the gap's length.
    let earlier = zoneOffsetMillis(zone, utc - 86_400_000)
    let later = zoneOffsetMillis(zone, utc + 86_400_000)
    for offset in [earlier, later] where zoneOffsetMillis(zone, utc - offset) == offset {
      return utc - offset
    }
    return utc - earlier
  }
}

private func parseIso(_ text: String, _ zone: TimeZone) throws -> Int64? {
  if let match = isoPattern.firstMatch(in: text) {
    func number(_ index: Int, _ fallback: Int64) -> Int64 {
      let group = match.group(index)
      return group.isEmpty
        ? fallback : Int64(group.hasPrefix("+") ? String(group.dropFirst()) : group) ?? 0
    }
    let fraction = String(match.group(8).prefix(9))
    let nanos = Int64(fraction.padding(toLength: 9, withPad: "0", startingAt: 0)) ?? 0
    let hasTime = !match.group(4).isEmpty
    let zoneText = match.group(9)
    let local = try LocalDateTime(
      number(1, 0), number(2, 1), number(3, 1), number(5, 0), number(6, 0), number(7, 0), nanos)
    let offset: Int? =
      if zoneText.lowercased() == "z" {
        0
      } else if !zoneText.isEmpty {
        offsetMinutes(zoneText)
      } else if hasTime {
        nil
      } else {
        0
      }
    return try toMillis(local, offset, zone)
  } else {
    return nil
  }
}

/// A piece of a loose date.
private enum Token: Equatable {
  /// A run of digits, its value from at most its first nine.
  case number(value: Int, length: Int)
  /// A run of letters, in lower case.
  case word(String)
  /// A `+` or `-` before a digit.
  case sign(negative: Bool)
  /// Any other character.
  case symbol(Unicode.Scalar)
}

private func isDigit(_ scalar: Unicode.Scalar) -> Bool {
  scalar.properties.numericType == .decimal
}

private func isLetter(_ scalar: Unicode.Scalar) -> Bool {
  switch scalar.properties.generalCategory {
  case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter: true
  default: false
  }
}

private func tokenize(_ text: String) -> [Token] {
  let characters = Array(text.unicodeScalars)
  var tokens: [Token] = []
  var index = 0
  while index < characters.count {
    let character = characters[index]
    if character.properties.isWhitespace || character == "," {
      index += 1
    } else if character == "(" {
      let close = characters[index...].firstIndex(of: ")")
      index = close.map { found in found + 1 } ?? characters.count
    } else if isDigit(character) {
      let start = index
      while index < characters.count && isDigit(characters[index]) {
        index += 1
      }
      let value = characters[start..<min(index, start + 9)].reduce(0) { total, digit in
        total * 10 + Int(digit.properties.numericValue ?? 0)
      }
      tokens.append(.number(value: value, length: index - start))
    } else if isLetter(character) {
      let start = index
      while index < characters.count && isLetter(characters[index]) {
        index += 1
      }
      let word = String(String.UnicodeScalarView(characters[start..<index]))
      tokens.append(.word(word.lowercased()))
    } else if (character == "+" || character == "-") && index + 1 < characters.count
      && isDigit(characters[index + 1])
    {
      tokens.append(.sign(negative: character == "-"))
      index += 1
    } else {
      tokens.append(.symbol(character))
      index += 1
    }
  }
  return tokens
}

/// What the loose parser has gathered so far.
private struct LooseDate {
  var numbers: [(value: Int, length: Int)] = []
  var month: Int?
  var hour: Int?
  var minute = 0
  var second = 0
  var millis = 0
  var meridiem: String?
  var offset: Int?
  var sawNumber = false
}

private func token(_ tokens: [Token], _ index: Int) -> Token? {
  index < tokens.count ? tokens[index] : nil
}

private func numberToken(_ tokens: [Token], _ index: Int) -> (value: Int, length: Int)? {
  if case .number(let value, let length) = token(tokens, index) {
    (value, length)
  } else {
    nil
  }
}

private func readTime(_ tokens: [Token], _ start: Int, _ date: inout LooseDate) throws -> Int {
  var index = start
  date.hour = numberToken(tokens, index)?.value
  index += 2
  guard let minute = numberToken(tokens, index) else {
    throw InvalidDate()
  }
  date.minute = minute.value
  index += 1
  if token(tokens, index) == .symbol(":") {
    guard let second = numberToken(tokens, index + 1) else {
      throw InvalidDate()
    }
    date.second = second.value
    index += 2
    if token(tokens, index) == .symbol(".") {
      guard let fraction = numberToken(tokens, index + 1) else {
        throw InvalidDate()
      }
      let digits = String(fraction.value)
      let padded = String(repeating: "0", count: max(0, fraction.length - digits.count)) + digits
      date.millis =
        Int(String(padded.prefix(3)).padding(toLength: 3, withPad: "0", startingAt: 0)) ?? 0
      index += 2
    }
  }
  return index
}

private func readOffset(_ tokens: [Token], _ start: Int, _ date: inout LooseDate) -> Int {
  if case .sign(let negative) = token(tokens, start),
    let number = numberToken(tokens, start + 1)
  {
    var index = start + 2
    let minutes: Int
    if number.length >= 3 {
      minutes = number.value / 100 * 60 + number.value % 100
    } else if token(tokens, index) == .symbol(":"), let after = numberToken(tokens, index + 1) {
      index += 2
      minutes = number.value * 60 + after.value
    } else {
      minutes = number.value * 60
    }
    date.offset = negative ? -minutes : minutes
    return index
  } else {
    return start + 1
  }
}

private func readWord(_ word: String, _ date: inout LooseDate) -> Bool {
  let prefix = String(word.prefix(3))
  let monthIndex = word.count >= 3 ? months.firstIndex(of: prefix) : nil
  let zone = knownZones[word]
  let isDay = word.count >= 3 && days.contains(prefix)
  // Like a browser, an unknown word is ignored before the first number and spoils the date after
  // it.
  if let monthIndex, date.month == nil {
    date.month = monthIndex + 1
    return true
  } else if word == "am" || word == "pm" {
    date.meridiem = word
    return true
  } else if let zone {
    date.offset = zone
    return true
  } else if isDay || word == "t" {
    return true
  } else {
    return !date.sawNumber
  }
}

private func parseLoose(_ text: String, _ zone: TimeZone) throws -> Int64? {
  let tokens = tokenize(text)
  var date = LooseDate()
  var index = 0
  var valid = true
  while valid && index < tokens.count {
    let current = tokens[index]
    let next = token(tokens, index + 1)
    if case .number = current, next == .symbol(":"), date.hour == nil {
      date.sawNumber = true
      index = try readTime(tokens, index, &date)
    } else if case .sign = current, date.hour != nil || date.offset != nil,
      numberToken(tokens, index + 1) != nil
    {
      index = readOffset(tokens, index, &date)
    } else if case .number(let value, let length) = current {
      date.sawNumber = true
      date.numbers.append((value, length))
      index += 1
    } else if case .word(let word) = current {
      valid = readWord(word, &date)
      index += 1
    } else {
      index += 1
    }
  }
  return valid ? try build(date, zone) : nil
}

private func fullYear(_ number: (value: Int, length: Int)) -> Int {
  if number.length <= 2 {
    number.value < firstCenturyYear ? 2000 + number.value : 1900 + number.value
  } else {
    number.value
  }
}

private func build(_ date: LooseDate, _ zone: TimeZone) throws -> Int64? {
  let numbers = date.numbers
  var year: Int?
  var monthNumber = date.month
  var day: Int?
  if date.month != nil && numbers.count == 2 {
    let (first, second) = (numbers[0], numbers[1])
    if first.length >= 3 || first.value > 31 {
      year = fullYear(first)
      day = second.value
    } else {
      day = first.value
      year = fullYear(second)
    }
  } else if date.month == nil && numbers.count == 3 {
    let (first, second, third) = (numbers[0], numbers[1], numbers[2])
    if first.length >= 3 || first.value > 31 {
      year = fullYear(first)
      monthNumber = second.value
      day = third.value
    } else {
      monthNumber = first.value
      day = second.value
      year = fullYear(third)
    }
  }
  if let year, let monthNumber, let day {
    var hour = date.hour ?? 0
    if date.meridiem == "am" && hour == 12 {
      hour = 0
    } else if date.meridiem == "pm" && hour < 12 {
      hour += 12
    }
    let local = try LocalDateTime(
      Int64(year), Int64(monthNumber), Int64(day), Int64(hour), Int64(date.minute),
      Int64(date.second), Int64(date.millis) * 1_000_000)
    return try toMillis(local, date.offset, zone)
  } else {
    return nil
  }
}
