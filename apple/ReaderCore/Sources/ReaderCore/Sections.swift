import Foundation
import Synchronization

/// One section chip: the words it shows and the place turning it off stores.
public struct SectionChip: Sendable, Hashable {
  /// The folders below those every article of the feed shares, or the site.
  public var label: String
  /// The site and every folder above and at the section, joined by `/`.
  public var place: String

  /// A chip.
  public init(label: String, place: String) {
    self.label = label
    self.place = place
  }
}

/// A section chip with how many articles it covers.
public struct CountedSection: Sendable, Hashable {
  /// The folders below those every article of the feed shares, or the site.
  public var label: String
  /// The site and every folder above and at the section, joined by `/`.
  public var place: String
  /// Articles of the view in the section.
  public var count: Int

  /// A counted chip.
  public init(label: String, place: String, count: Int) {
    self.label = label
    self.place = place
    self.count = count
  }
}

/// An entry of `offTopics` that holds a turned-off section's place rather than a topic.
public let sectionPrefix = "section:"

private let monthNames: Set<String> = [
  "jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "sept", "oct", "nov", "dec",
  "january", "february", "march", "april", "june", "july", "august", "september", "october",
  "november", "december",
]

/// Where an article sits: its site, then the folders of its address that can name a section.
private struct Place {
  let domain: String
  let parts: [String]
}

/// The address sections come from: the story's source when the feed names one, else its link.
public func sectionAddress(_ entry: some FilterEntry) -> String {
  entry.sourceUrl.isEmpty ? entry.url : entry.sourceUrl
}

private func withoutWww(_ host: String) -> String {
  host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
}

private func placeOf(_ address: String) -> Place {
  if let url = HttpUrl(address) {
    let segments = url.pathSegments.filter { segment in !segment.isEmpty }
    return Place(
      domain: withoutWww(url.host),
      parts: segments.dropLast()
        .map { part in part.lowercased() }
        .filter { part in
          !(part.unicodeScalars.contains { scalar in ("0"..."9").contains(scalar) }
            || monthNames.contains(part))
        }
    )
  } else {
    return Place(domain: "", parts: [])
  }
}

private func joined(_ place: Place) -> String {
  ([place.domain] + place.parts).joined(separator: "/")
}

/// Addresses kept before the cache starts over.
private let placeLimit = 100_000

/// Places already worked out, by address, since filters test every article.
private let places = Mutex<[String: String]>([:])

/// Where an article sits, as a turned-off section's place is stored: the host without `www.`,
/// then the folders of its address, leaving out its own name, any with a digit and month names;
/// empty when the address cannot be read.
public func articlePlace(_ entry: some FilterEntry) -> String {
  let address = sectionAddress(entry)
  if let known = places.withLock({ known in known[address] }) {
    return known
  } else {
    let found = placeOf(address)
    let place = found.domain.isEmpty ? "" : joined(found)
    places.withLock { known in
      if known.count >= placeLimit {
        known.removeAll()
      }
      known[address] = place
    }
    return place
  }
}

/// Whether `place` is `outer` or lies under it.
private func within(_ place: String, _ outer: String) -> Bool {
  place == outer || place.hasPrefix("\(outer)/")
}

/// Whether any of the `stored` places holds `place`.
public func placeHidden(_ stored: [String], _ place: String) -> Bool {
  !place.isEmpty && stored.contains { outer in within(place, outer) }
}

/// The places of the turned-off sections among a view's `offTopics`.
public func offPlaces(_ offTopics: [String]) -> [String] {
  offTopics.filter { topic in topic.hasPrefix(sectionPrefix) }
    .map { topic in String(topic.dropFirst(sectionPrefix.count)) }
}

/// Whether a section is off: it or a section above it was turned off.
public func sectionOff(_ offTopics: [String], _ place: String) -> Bool {
  placeHidden(offPlaces(offTopics), place)
}

/// The `offTopics` after tapping a section: an off section comes back on with every section above
/// it, and turning one off clears the sections below it.
public func toggledSection(_ offTopics: [String], _ place: String) -> [String] {
  let off = sectionOff(offTopics, place)
  let kept = offTopics.filter { topic in
    if topic.hasPrefix(sectionPrefix) {
      let stored = String(topic.dropFirst(sectionPrefix.count))
      return off ? !within(place, stored) : !within(stored, place)
    } else {
      return true
    }
  }
  return off ? kept : kept + ["\(sectionPrefix)\(place)"]
}

/// One folder in the tree of a feed's article folders.
private final class FolderNode {
  var articles: [Int] = []
  var childOrder: [String] = []
  var children: [String: FolderNode] = [:]

  func child(_ part: String) -> FolderNode {
    if let found = children[part] {
      return found
    } else {
      let made = FolderNode()
      children[part] = made
      childOrder.append(part)
      return made
    }
  }
}

private func folderTree(_ paths: [[String]]) -> FolderNode {
  let root = FolderNode()
  for (index, parts) in paths.enumerated() {
    root.articles.append(index)
    var node = root
    for part in parts {
      node = node.child(part)
      node.articles.append(index)
    }
  }
  return root
}

/// Each path cut at its first folder fewer than two articles share under the same parents.
private func sharedPaths(_ paths: [[String]]) -> [[String]] {
  let root = folderTree(paths)
  return paths.map { parts in
    var kept: [String] = []
    var node: FolderNode? = root
    for part in parts {
      node = node?.children[part]
      guard let found = node, found.articles.count >= 2 else {
        break
      }
      kept.append(part)
    }
    return kept
  }
}

/// How many leading folders every path has in common.
private func commonDepth(_ paths: [[String]]) -> Int {
  var depth = 0
  while !paths.isEmpty && paths.allSatisfy({ parts in parts.count > depth })
    && Set(paths.map { parts in parts[depth] }).count == 1
  {
    depth += 1
  }
  return depth
}

/// Section chips by folder, for articles that share one site.
private func folderSections(_ domain: String, _ paths: [[String]]) -> [[SectionChip]] {
  var result = paths.map { _ in [SectionChip]() }
  let common = commonDepth(paths)
  func walk(_ node: FolderNode, _ depth: Int, _ trail: [String]) {
    let stops = node.articles.contains { index in paths[index].count == depth }
    let splits = node.children.count > 1 || (stops && node.children.count == 1)
    for part in node.childOrder {
      guard let child = node.children[part] else {
        continue
      }
      let here = trail + [part]
      if splits && depth >= common {
        let chip = SectionChip(
          label: here.dropFirst(common).joined(separator: "/"),
          place: ([domain] + here).joined(separator: "/"))
        for index in child.articles {
          result[index].append(chip)
        }
      }
      walk(child, depth + 1, here)
    }
  }
  walk(folderTree(paths), 0, [])
  return result
}

/// The site of `address` without `www.`; empty when it cannot be read.
private func siteOf(_ address: String) -> String {
  HttpUrl(address).map { url in withoutWww(url.host) } ?? ""
}

/// The feed's own site among its articles' sites: the feed's site when an article is on it, else
/// the site of more than half the articles; empty for none.
private func homeSite(_ domains: [String], _ siteUrl: String) -> String {
  let feedSite = siteOf(siteUrl)
  if !feedSite.isEmpty && domains.contains(feedSite) {
    return feedSite
  } else {
    var order: [String] = []
    var counts: [String: Int] = [:]
    for domain in domains {
      if counts[domain] == nil {
        order.append(domain)
      }
      counts[domain, default: 0] += 1
    }
    return order.first { domain in (counts[domain] ?? 0) * 2 > domains.count } ?? ""
  }
}

/// Each article's section chips, outermost first, worked out from all the articles of one feed.
///
/// The feed's own site is its `siteUrl` when an article is on it, else the site of more than half
/// the articles. An article elsewhere gets its site as its only section. Sections of articles on
/// the feed's own site come from the folders of their addresses (``articlePlace(_:)``): a folder
/// counts only when two of those articles have it under the same parents, folders all of them
/// share are skipped, and each folder that splits them gives a chip, so `/us/politics/` gives `us`
/// and `us/politics`.
public func feedSections(_ entries: [some FilterEntry], siteUrl: String = "") -> [[SectionChip]] {
  let found = entries.map { entry in placeOf(sectionAddress(entry)) }
  let home = homeSite(found.map(\.domain).filter { domain in !domain.isEmpty }, siteUrl)
  var result = found.map { place in
    place.domain.isEmpty || place.domain == home
      ? [] : [SectionChip(label: place.domain, place: place.domain)]
  }
  let kept = found.indices.filter { index in
    !found[index].domain.isEmpty && found[index].domain == home
  }
  let chips = folderSections(home, sharedPaths(kept.map { index in found[index].parts }))
  for (position, index) in kept.enumerated() {
    result[index] = chips[position]
  }
  return result
}

/// The shorter label, then the first in code-unit order, so every device names a place alike.
private func preferredLabel(_ first: String, _ second: String) -> String {
  second.utf16Length < first.utf16Length
    || (second.utf16Length == first.utf16Length && compareCodeUnits(second, first) < 0)
    ? second : first
}

/// The nearest section above `place` among the `counted` ones.
private func parentPlace(_ place: String, _ counted: [String: CountedSection]) -> String? {
  var outer = place
  var parent: String?
  while parent == nil, let slash = outer.lastIndex(of: "/") {
    outer = String(outer[..<slash])
    parent = counted[outer] != nil ? outer : nil
  }
  return parent
}

/// A view's section chips with how many of its articles each covers, from each article's chips
/// (``feedSections(_:siteUrl:)``): the most articles first, then by name, each followed by the
/// sections under it in the same order.
public func sectionCounts(_ articles: some Collection<[SectionChip]>) -> [CountedSection] {
  var order: [String] = []
  var counted: [String: CountedSection] = [:]
  for chips in articles {
    var byPlace: [String: SectionChip] = [:]
    var placeOrder: [String] = []
    for chip in chips {
      if byPlace[chip.place] == nil {
        placeOrder.append(chip.place)
      }
      byPlace[chip.place] = chip
    }
    for place in placeOrder {
      guard let chip = byPlace[place] else {
        continue
      }
      if let known = counted[place] {
        counted[place] = CountedSection(
          label: preferredLabel(known.label, chip.label), place: place, count: known.count + 1)
      } else {
        order.append(place)
        counted[place] = CountedSection(label: chip.label, place: place, count: 1)
      }
    }
  }
  var children: [String?: [CountedSection]] = [:]
  for place in order {
    if let section = counted[place] {
      children[parentPlace(place, counted), default: []].append(section)
    }
  }
  var ordered: [CountedSection] = []
  func add(_ parent: String?) {
    let sorted = (children[parent] ?? []).sortedWith { first, second in
      let byCount = second.count - first.count
      return byCount != 0 ? byCount : compareNames(first.label, second.label)
    }
    for section in sorted {
      ordered.append(section)
      add(section.place)
    }
  }
  add(nil)
  return ordered
}
