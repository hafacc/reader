import ReaderCore
import SwiftUI

private let chipGap: CGFloat = 8

/// Chips laid left to right in up to three rows; when they need more, in three rows that scroll
/// sideways together, each chip at the end of the row that is shortest so far (ReaderCore's
/// `wrappedRows` and `packedRows`). Every list of words is shown this way.
struct ChipRows<Content: View>: View {
  /// The chips, in order.
  @ViewBuilder let content: () -> Content

  @State private var available: CGFloat = 0

  var body: some View {
    ScrollView(.horizontal) {
      ChipRowsLayout(available: available) {
        content()
      }
    }
    .fixedSize(horizontal: false, vertical: true)
    .scrollIndicators(.hidden)
    .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
    .onGeometryChange(for: CGFloat.self) { proxy in
      proxy.size.width
    } action: { width in
      available = width
    }
  }
}

/// Places chips as ``ChipRows`` describes, given the `available` width.
private struct ChipRowsLayout: Layout {
  let available: CGFloat

  private func positions(_ subviews: Subviews) -> (places: [CGPoint], size: CGSize) {
    let sizes = subviews.map { subview in subview.sizeThatFits(.unspecified) }
    let widths = sizes.map { size in Int(size.width.rounded(.up)) }
    let wrapped = wrappedRows(widths, available: Int(available), gap: Int(chipGap))
    let rows =
      rowCount(wrapped) <= topicRows
      ? wrapped : packedRows(widths, rows: topicRows, gap: Int(chipGap))
    var rowHeights = [CGFloat](repeating: 0, count: rowCount(rows))
    for (index, position) in rows.enumerated() {
      rowHeights[position.row] = max(rowHeights[position.row], sizes[index].height)
    }
    var rowTops: [CGFloat] = [0]
    for height in rowHeights {
      rowTops.append((rowTops.last ?? 0) + height)
    }
    let places = rows.map { position in
      CGPoint(x: CGFloat(position.left), y: rowTops[position.row])
    }
    let width = zip(places, sizes).map { place, size in place.x + size.width }.max() ?? 0
    return (places, CGSize(width: width, height: rowTops.last ?? 0))
  }

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    positions(subviews).size
  }

  func placeSubviews(
    in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
  ) {
    let (places, _) = positions(subviews)
    for (subview, place) in zip(subviews, places) {
      subview.place(
        at: CGPoint(x: bounds.minX + place.x, y: bounds.minY + place.y), proposal: .unspecified)
    }
  }
}

/// A chip's outline: a capsule, dashed when the chip is set in only some feeds.
private struct ChipOutline: View {
  let dashed: Bool

  var body: some View {
    Capsule()
      .strokeBorder(
        dashed ? Color.secondary : Color(.separator),
        style: StrokeStyle(lineWidth: 1, dash: dashed ? [4, 3] : []))
  }
}

/// A topic or, led by a link symbol, a section as a filter chip: struck through while off, dashed
/// while off in only some feeds, with `count` after it when given. Taps land anywhere in a
/// 44-point-tall band around its smaller outline.
struct FilterChip: View {
  /// The words it shows.
  let label: String
  /// Articles it covers; not shown when nil.
  var count: Int?
  /// Whether it is on, off, or off in only some feeds.
  let state: FilterState
  /// Whether it is a section rather than a topic.
  var section = false
  /// Turns it off or back on.
  let onToggle: () -> Void

  var body: some View {
    let off = state == .off
    Button(action: onToggle) {
      HStack(spacing: 5) {
        if section {
          Image(systemName: "link")
            .font(.caption2.weight(.semibold))
            .foregroundStyle(.secondary)
        }
        Text(label)
          .strikethrough(off)
          .foregroundStyle(off ? Color.readTitle : state == .mixed ? .secondary : .primary)
        if let count {
          Text(count, format: .number)
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
        }
      }
      .font(.subheadline)
      .lineLimit(1)
      .padding(.horizontal, 12)
      .padding(.vertical, 6)
      .background {
        if !off {
          Capsule().fill(Color(.tertiarySystemFill))
        }
      }
      .overlay { ChipOutline(dashed: state == .mixed) }
      .padding(.vertical, 6)
      .contentShape(.rect)
    }
    .buttonStyle(.plain)
    .accessibilityLabel(count.map { shown in "\(label), \(shown)" } ?? label)
    .accessibilityValue(state == .mixed ? Copy.filterMixed : "")
    .accessibilityAddTraits(state == .on ? [.isToggle, .isSelected] : .isToggle)
  }
}

/// A word of a view, with how many articles it matches and a button that removes it; dashed when
/// in only some feeds' lists.
struct WordChip: View {
  /// The word.
  let word: String
  /// Articles it matches.
  let count: Int
  /// Whether only some of the view's feeds have it.
  let mixed: Bool
  /// Removes it.
  let onRemove: () -> Void

  var body: some View {
    Button(action: onRemove) {
      HStack(spacing: 6) {
        Text(word)
          .foregroundStyle(mixed ? .secondary : .primary)
        Text(count, format: .number)
          .font(.caption.monospacedDigit())
          .foregroundStyle(.secondary)
        Image(systemName: "xmark")
          .font(.caption2.weight(.bold))
          .foregroundStyle(.secondary)
      }
      .font(.subheadline)
      .lineLimit(1)
      .padding(.horizontal, 12)
      .padding(.vertical, 6)
      .background(Capsule().fill(Color(.tertiarySystemFill)))
      .overlay { ChipOutline(dashed: mixed) }
      .padding(.vertical, 6)
      .contentShape(.rect)
    }
    .buttonStyle(.plain)
    .accessibilityLabel(Copy.removeWord(word))
    .accessibilityValue(count.formatted())
  }
}

/// One chip of a filter row.
struct FilterChipItem: Identifiable {
  /// Tells the chip apart within its row.
  let id: String
  /// The words it shows.
  let label: String
  /// Articles it covers; not shown when nil.
  let count: Int?
  /// Whether it is on, off, or off in only some feeds.
  let state: FilterState
  /// Turns it off or back on.
  let onToggle: () -> Void
}

/// One line of chips that scrolls sideways, its ends fading where more chips lie.
struct FilterRow: View {
  /// What the row holds, for VoiceOver.
  let label: String
  /// Its chips.
  let chips: [FilterChipItem]
  /// Whether they are sections.
  var section = false
  /// How far the row runs past its box's sides, into the padding.
  var edge: CGFloat = 20

  @State private var fadeStart = false
  @State private var fadeEnd = false

  var body: some View {
    ScrollView(.horizontal) {
      LazyHStack(spacing: chipGap) {
        ForEach(uniqueChips) { chip in
          FilterChip(
            label: chip.label, count: chip.count, state: chip.state, section: section,
            onToggle: chip.onToggle)
        }
      }
      .padding(.horizontal, edge)
    }
    .fixedSize(horizontal: false, vertical: true)
    .scrollIndicators(.hidden)
    .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
    .onScrollGeometryChange(for: [Bool].self) { geometry in
      let offset = geometry.contentOffset.x + geometry.contentInsets.leading
      return [
        offset > 1,
        offset + geometry.containerSize.width < geometry.contentSize.width - 1,
      ]
    } action: { _, ends in
      fadeStart = ends[0]
      fadeEnd = ends[1]
    }
    .mask {
      HStack(spacing: 0) {
        LinearGradient(
          colors: [fadeStart ? .clear : .black, .black], startPoint: .leading,
          endPoint: .trailing
        )
        .frame(width: 28)
        Color.black
        LinearGradient(
          colors: [.black, fadeEnd ? .clear : .black], startPoint: .leading,
          endPoint: .trailing
        )
        .frame(width: 28)
      }
    }
    .padding(.horizontal, -edge)
    .accessibilityElement(children: .contain)
    .accessibilityLabel(label)
  }

  // An article can carry the same topic twice in different capitals.
  private var uniqueChips: [FilterChipItem] {
    var seen = Set<String>()
    return chips.filter { chip in seen.insert(chip.id).inserted }
  }
}

/// The filter chips of an article or a view: a row of sections, then one row per group of topics.
struct FilterRows: View {
  /// Section chips.
  let sections: [FilterChipItem]
  /// Topic chips, one row per group.
  let topics: [[FilterChipItem]]
  /// How far each row runs past its box's sides.
  var edge: CGFloat = 20

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      if !sections.isEmpty {
        FilterRow(label: Copy.sections, chips: sections, section: true, edge: edge)
      }
      ForEach(topics.indices, id: \.self) { index in
        FilterRow(label: Copy.topics, chips: topics[index], edge: edge)
      }
    }
  }
}
