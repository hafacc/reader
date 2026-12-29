import ReaderCore
import Testing

/// A pager and a reader whose snapshots arrive late, one per ``arrive(scrolling:)``.
private struct Pages {
  private(set) var opened: [String] = []
  private(set) var open: String
  private(set) var shown: String
  private var rows: [String]
  private var drawn: String
  private var waiting: [(rows: [String], open: String)] = []
  private var turns = PageTurns()

  init(_ rows: [String], open: String, drawn: String? = nil) {
    self.rows = rows
    self.open = open
    self.drawn = drawn ?? open
    shown = drawn ?? open
    if self.drawn != open {
      waiting.append((rows, open))
    }
    settle()
  }

  mutating func openElsewhere(_ id: String, scrolling: Bool = false) {
    open = id
    waiting.append((rows, id))
    settle(scrolling: scrolling)
  }

  mutating func change(_ changed: [String]) {
    waiting.append((changed, open))
  }

  mutating func drag(_ id: String) {
    settle(scrolling: true)
    shown = id
    settle(scrolling: true)
  }

  mutating func rest() {
    settle()
  }

  mutating func arrive(scrolling: Bool = false) {
    (rows, drawn) = waiting.removeFirst()
    settle(scrolling: scrolling)
  }

  /// Let every snapshot arrive; false when they never stop.
  mutating func finish() -> Bool {
    var turns = 0
    while !waiting.isEmpty && turns < 20 {
      arrive()
      turns += 1
    }
    return waiting.isEmpty
  }

  private mutating func settle(scrolling: Bool = false) {
    switch turns.next(scrolling: scrolling, shown: shown, rows: rows, drawn: drawn, open: open) {
    case .stay: break
    case .show(let id):
      shown = id
      settle()
    case .open(let id):
      opened.append(id)
      openElsewhere(id)
    }
  }
}

struct PageTurnsTest {
  private let rows = ["a", "b", "c", "d"]

  @Test("an article opened while the pager still draws another is shown and stays open")
  func openedWhileBehind() {
    var pages = Pages(rows, open: "c", drawn: "a")
    let ended = pages.finish()
    #expect(ended)
    #expect(pages.shown == "c")
    #expect(pages.open == "c")
    #expect(pages.opened == [])
  }

  @Test("a swipe opens the article it ends on once")
  func swipeOpensOnce() {
    var pages = Pages(rows, open: "b")
    pages.drag("c")
    #expect(pages.open == "b")
    pages.rest()
    pages.drag("d")
    pages.rest()
    let ended = pages.finish()
    #expect(ended)
    #expect(pages.opened == ["c", "d"])
    #expect(pages.shown == "d")
  }

  @Test("a swipe that springs back opens nothing")
  func swipeSpringsBack() {
    var pages = Pages(rows, open: "c", drawn: "a")
    pages.drag("b")
    pages.drag("a")
    pages.rest()
    let ended = pages.finish()
    #expect(ended)
    #expect(pages.opened == [])
    #expect(pages.shown == "c")
  }

  @Test("an article opened elsewhere during a swipe wins")
  func openedElsewhereWins() {
    var pages = Pages(rows, open: "a")
    pages.drag("b")
    pages.openElsewhere("d", scrolling: true)
    pages.arrive(scrolling: true)
    pages.rest()
    let ended = pages.finish()
    #expect(ended)
    #expect(pages.opened == [])
    #expect(pages.shown == "d")
  }

  @Test("rows changing under the pager never open an article")
  func rowsChange() {
    var pages = Pages(rows, open: "c")
    pages.change(["new", "a", "c", "d"])
    pages.change(["a", "b"])
    pages.change(rows)
    let ended = pages.finish()
    #expect(ended)
    #expect(pages.opened == [])
    #expect(pages.shown == "c")
  }

  @Test("a closing article opens and follows nothing, and the next one is shown")
  func closing() {
    var pages = Pages(rows, open: "b")
    pages.drag("c")
    pages.openElsewhere("", scrolling: true)
    pages.rest()
    var ended = pages.finish()
    #expect(ended)
    #expect(pages.opened == [])
    pages.openElsewhere("a")
    ended = pages.finish()
    #expect(ended)
    #expect(pages.shown == "a")
    #expect(pages.open == "a")
  }
}
