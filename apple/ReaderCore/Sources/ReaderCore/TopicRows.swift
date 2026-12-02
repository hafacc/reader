/// The most rows of topics shown before the topics scroll sideways.
public let topicRows = 3

/// Where one item goes in ``wrappedRows(_:available:gap:)`` or ``packedRows(_:rows:gap:)``: its
/// ``row``, counted from zero, and its ``left`` edge.
public struct RowPosition: Sendable, Hashable {
  /// The row, counted from zero.
  public var row: Int
  /// The left edge.
  public var left: Int

  /// A position.
  public init(row: Int, left: Int) {
    self.row = row
    self.left = left
  }
}

/// Where items of these widths go when laid left to right and wrapped at `available`, with `gap`
/// between neighbors.
public func wrappedRows(_ widths: [Int], available: Int, gap: Int) -> [RowPosition] {
  var positions: [RowPosition] = []
  positions.reserveCapacity(widths.count)
  var row = -1
  var used = 0
  for width in widths {
    if row < 0 || used + gap + width > available {
      row += 1
      positions.append(RowPosition(row: row, left: 0))
      used = width
    } else {
      positions.append(RowPosition(row: row, left: used + gap))
      used += gap + width
    }
  }
  return positions
}

/// Where items of these widths go in `rows` rows that grow sideways without limit: each in turn
/// goes at the end of the row that is shortest so far (the upper one on a tie), `gap` after the
/// item before it.
public func packedRows(_ widths: [Int], rows: Int, gap: Int) -> [RowPosition] {
  // Where each row ends, counting a gap before its first item.
  var ends = [Int](repeating: -gap, count: rows)
  return widths.map { width in
    var row = 0
    for candidate in ends.indices where ends[candidate] < ends[row] {
      row = candidate
    }
    let left = ends[row] + gap
    ends[row] = left + width
    return RowPosition(row: row, left: left)
  }
}

/// The number of rows `positions` fill.
public func rowCount(_ positions: [RowPosition]) -> Int {
  positions.map { position in position.row + 1 }.max() ?? 0
}
