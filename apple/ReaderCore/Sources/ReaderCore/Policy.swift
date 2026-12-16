import Foundation
import SwiftSoup

/// The site the policies are on, which their links by path point into.
public let readerSiteUrl = "https://reader.hafa.cc"

/// A stretch of a policy's text, a link to ``href`` when it has one.
public struct PolicyRun: Sendable, Hashable {
  /// The text.
  public var text: String
  /// Where the text links to, in full; empty for plain text.
  public var href: String

  /// A run of text.
  public init(text: String, href: String = "") {
    self.text = text
    self.href = href
  }
}

/// What a policy's text is made of, in order.
public enum PolicyBlock: Sendable, Hashable {
  /// A heading.
  case heading([PolicyRun])
  /// A paragraph, and whether it is the date the policy was last changed.
  case paragraph([PolicyRun], updated: Bool)
  /// An item of a bulleted list.
  case bullet([PolicyRun])

  /// The block's text.
  public var runs: [PolicyRun] {
    switch self {
    case .heading(let runs), .paragraph(let runs, _), .bullet(let runs): runs
    }
  }
}

/// The blocks of a policy written as HTML in `shared/policy`, as the web shows it: headings,
/// paragraphs and list items with their links, resolved against ``readerSiteUrl``, and runs of white
/// space as single spaces.
public func parsePolicy(_ html: String) -> [PolicyBlock] {
  onLargeStack { parsePolicyOnStack(html) }
}

/// The work of ``parsePolicy(_:)`` on the thread it runs on.
private func parsePolicyOnStack(_ html: String) -> [PolicyBlock] {
  if let body = try? parseBodyCapped(html, readerSiteUrl).body(),
    let elements = try? body.select("h2, p, li").array()
  {
    return elements.map { element in
      let runs = runsOf(element)
      switch element.tagName() {
      case "h2": return .heading(runs)
      case "li": return .bullet(runs)
      default: return .paragraph(runs, updated: element.hasClass("updated"))
      }
    }
  } else {
    return []
  }
}

private let whiteSpace = Pattern("[ \\t\\n\\u000B\\f\\r]+")

private func runsOf(_ element: Element) -> [PolicyRun] {
  var runs: [PolicyRun] = []
  func add(_ text: String, _ href: String) {
    if let last = runs.last, last.href == href {
      runs[runs.count - 1].text = last.text + text
    } else {
      runs.append(PolicyRun(text: text, href: href))
    }
  }
  var pending: [(node: Node, href: String)] = element.getChildNodes().reversed().map { child in
    (child, "")
  }
  while let (node, href) = pending.popLast() {
    if let text = node as? TextNode {
      add(whiteSpace.replacing(in: text.getWholeText(), with: " "), href)
    } else if let child = node as? Element {
      let link = child.tagName() == "a" ? (try? child.absUrl("href")) ?? "" : href
      pending += child.getChildNodes().reversed().map { grandchild in (grandchild, link) }
    }
  }
  if !runs.isEmpty {
    runs[0].text = String(runs[0].text.drop { character in character.isWhitespace })
    let last = runs.count - 1
    runs[last].text = String(
      runs[last].text.reversed().drop { character in character.isWhitespace }.reversed())
  }
  return runs.filter { run in !run.text.isEmpty }
}
