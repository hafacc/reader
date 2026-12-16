import Testing

@testable import ReaderCore

struct TopicRowsTest {
  @Test("items wrap when the next one would pass the available width")
  func itemsWrap() {
    #expect(rowCount(wrappedRows([], available: 100, gap: 8)) == 0)
    #expect(rowCount(wrappedRows([46, 46], available: 100, gap: 8)) == 1)
    #expect(rowCount(wrappedRows([46, 47], available: 100, gap: 8)) == 2)
    #expect(rowCount(wrappedRows([40, 40, 40, 40, 40], available: 100, gap: 8)) == 3)
  }

  @Test("positions give each item's row and left edge")
  func positions() {
    #expect(
      wrappedRows([40, 40, 40], available: 100, gap: 8) == [
        RowPosition(row: 0, left: 0), RowPosition(row: 0, left: 48), RowPosition(row: 1, left: 0),
      ])
  }

  @Test("an item wider than the space takes a row of its own")
  func wideItem() {
    #expect(
      wrappedRows([150, 20, 20], available: 100, gap: 8) == [
        RowPosition(row: 0, left: 0), RowPosition(row: 1, left: 0), RowPosition(row: 1, left: 28),
      ])
  }

  @Test("packed items each go at the end of the shortest row, the upper on a tie")
  func packedItems() {
    #expect(packedRows([], rows: 3, gap: 8) == [])
    let packed = packedRows([50, 30, 30, 20, 10, 40], rows: 3, gap: 8)
    #expect(
      packed == [
        RowPosition(row: 0, left: 0),
        RowPosition(row: 1, left: 0),
        RowPosition(row: 2, left: 0),
        RowPosition(row: 1, left: 38),
        RowPosition(row: 2, left: 38),
        RowPosition(row: 2, left: 56),
      ])
    #expect(rowCount(packed) == 3)
  }
}
