/// What the article pager does next.
public enum PageMove: Sendable, Hashable {
  /// Nothing.
  case stay
  /// Show the page of the open article, by its id.
  case show(String)
  /// Open the article with this id, which the person turned to.
  case open(String)
}

/// Keeps the article pager and the reader on one article. The reader alone says which article is
/// open: the pager opens another only when the person's own swipe ends on one, and otherwise goes
/// where the reader is. What the pager draws can be older than the reader, so nothing is followed
/// until the two name the same open article; answering an old one is how a pager and a reader come
/// to chase each other.
public struct PageTurns: Sendable {
  // The page shown when the pager was last at rest.
  private var rested = ""
  // The open article when the swipe under way began; nil at rest.
  private var from: String?

  /// A pager not laid out yet.
  public init() {}

  /// The move to make now that something changed: whether the pager is `scrolling` by the person's
  /// hand, the article it has `shown`, its `rows`, the open article they were `drawn` with, and the
  /// one `open` in the reader, empty when none is or it is closing.
  public mutating func next(
    scrolling: Bool, shown: String, rows: [String], drawn: String, open: String
  ) -> PageMove {
    if open.isEmpty {
      from = nil
      rested = shown
      return .stay
    } else if scrolling {
      from = from ?? open
      return .stay
    } else {
      // An article opened from elsewhere during the swipe wins over where the swipe ended.
      let turned = from == open && shown != rested && shown != open && rows.contains(shown)
      from = nil
      rested = shown
      if turned {
        return .open(shown)
      } else if drawn == open && shown != open && rows.contains(open) {
        return .show(open)
      } else {
        return .stay
      }
    }
  }
}
